import AppKit
import Foundation
import ServiceManagement
import SwiftUI
import UserNotifications

@MainActor
final class AppSettings: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var staleDays: Int { didSet { defaults.set(staleDays, forKey: "staleDays") } }
    @Published var oldDays: Int { didSet { defaults.set(oldDays, forKey: "oldDays") } }
    @Published var lowSpaceGB: Int { didSet { defaults.set(lowSpaceGB, forKey: "lowSpaceGB") } }
    @Published var notifyLowSpace: Bool { didSet { defaults.set(notifyLowSpace, forKey: "notifyLowSpace") } }
    @Published var autoCleanSafe: Bool { didSet { defaults.set(autoCleanSafe, forKey: "autoCleanSafe") } }
    @Published var autoStopDaemons: Bool { didSet { defaults.set(autoStopDaemons, forKey: "autoStopDaemons") } }
    @Published var repoRoots: [String] { didSet { defaults.set(repoRoots, forKey: "repoRoots") } }
    @Published var disabledCategories: Set<Category> {
        didSet { defaults.set(disabledCategories.map(\.rawValue), forKey: "disabledCategories") }
    }
    @Published var customFolders: [CustomFolder] {
        didSet { defaults.set(try? JSONEncoder().encode(customFolders), forKey: "customFolders") }
    }
    /// Item id → label, for items the user never wants in Smart Clean.
    @Published var excluded: [String: String] { didSet { defaults.set(excluded, forKey: "excluded") } }

    init() {
        staleDays = defaults.object(forKey: "staleDays") as? Int ?? 14
        oldDays = defaults.object(forKey: "oldDays") as? Int ?? 90
        lowSpaceGB = defaults.object(forKey: "lowSpaceGB") as? Int ?? 20
        notifyLowSpace = defaults.object(forKey: "notifyLowSpace") as? Bool ?? true
        autoCleanSafe = defaults.object(forKey: "autoCleanSafe") as? Bool ?? false
        autoStopDaemons = defaults.object(forKey: "autoStopDaemons") as? Bool ?? false
        repoRoots = defaults.stringArray(forKey: "repoRoots") ?? [NSHomeDirectory()]
        disabledCategories = Set((defaults.stringArray(forKey: "disabledCategories") ?? []).compactMap(Category.init(rawValue:)))
        customFolders = (defaults.data(forKey: "customFolders")).flatMap { try? JSONDecoder().decode([CustomFolder].self, from: $0) } ?? []
        excluded = defaults.dictionary(forKey: "excluded") as? [String: String] ?? [:]
    }

    var enabledCategories: Set<Category> { Set(Category.allCases).subtracting(disabledCategories) }

    var scanOptions: ScanEngine.Options {
        ScanEngine.Options(
            staleDays: staleDays, repoRoots: repoRoots.map { URL(fileURLWithPath: $0) }, customFolders: customFolders,
            categories: enabledCategories, excludedIDs: Set(excluded.keys), oldDays: oldDays)
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            if newValue { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
        }
    }
}

struct CleanProgress: Equatable {
    var done: Int
    var total: Int
    var current: String
}

struct CleanResult: Equatable {
    var freed: Int64
    /// Moved to the Trash: takes space until the Trash is emptied.
    var trashed: Int64 = 0
    var cleaned: Int
    var skipped: [String]
    var failures: [String]
    var localSnapshots: Int
}

@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    @Published var items: [CleanItem] = []
    @Published var selection: Set<String> = []
    @Published var disk = DiskInfo.current()
    @Published var scanning = false
    @Published var scanStatus = ""
    @Published var lastScan: Date?
    @Published var progress: CleanProgress?
    @Published var result: CleanResult?
    @Published var showConfirm = false
    @Published var search = ""
    @Published var history: [CleanRecord] = CleanHistory.load()
    /// Bumped to ask the menu bar (always alive) to open the main window.
    @Published var openMainWindowRequest = 0
    /// A page the main window should show next (e.g. from the menu bar).
    @Published var sidebarRequest: SidebarItem?
    /// Running apps/builds that block some of the selected items, refreshed while the confirm sheet is open.
    @Published var activeBlockers: Set<Blocker> = []
    @Published var gradleDaemonsIdle = false

    let settings = AppSettings()
    private var timer: Timer?
    private var lastNotified: Date?
    private var lastAutoClean: Date?
    private var rescanQueued = false
    private(set) var cleaning = false

    static let minimumShownSize: Int64 = 1_000_000

    private init() {
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshDisk() }
        }
        Task { await scan() }
    }

    // MARK: Derived

    var visibleItems: [CleanItem] {
        items.filter { !($0.isSized && $0.size < Self.minimumShownSize && !$0.sizeIsEstimate) }
    }

    func items(in category: Category) -> [CleanItem] {
        visibleItems.filter { $0.category == category }
    }

    var searchResults: [CleanItem] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return visibleItems.filter { $0.matches(query) }
    }

    var recommendedItems: [CleanItem] { visibleItems.filter(\.isSmart) }

    var selectedItems: [CleanItem] { visibleItems.filter { selection.contains($0.id) } }

    func total(_ items: [CleanItem]) -> Int64 { ScanEngine.total(items) }

    var isLowOnSpace: Bool { disk.free < Int64(settings.lowSpaceGB) * 1_000_000_000 }

    var allSized: Bool { items.allSatisfy { $0.isSized && !$0.sizeIsEstimate } }

    var totalFreed: Int64 { history.reduce(0) { $0 + $1.freed } }

    // MARK: Selection

    func toggle(_ item: CleanItem) {
        guard !item.isLocked else { return }
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    func setSelected(_ items: [CleanItem], _ selected: Bool) {
        for item in items where !item.isLocked {
            if selected { selection.insert(item.id) } else { selection.remove(item.id) }
        }
    }

    func startSmartClean() {
        selection = Set(recommendedItems.map(\.id))
        result = nil
        showConfirm = true
    }

    func setExcluded(_ item: CleanItem, _ excluded: Bool) {
        if excluded {
            settings.excluded[item.id] = [item.category.title, item.group, item.title].compactMap { $0 }.joined(separator: " › ")
            selection.remove(item.id)
        } else {
            settings.excluded.removeValue(forKey: item.id)
        }
        for index in items.indices where items[index].id == item.id { items[index].excluded = excluded }
    }

    func requestOpenMain() {
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" || $0.title == "DevSpace" }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openMainWindowRequest += 1
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Disk & notifications

    func refreshDisk() {
        disk = DiskInfo.current()
        guard isLowOnSpace else { return }
        if settings.autoCleanSafe {
            autoClean()
        } else {
            notifyLowSpace()
        }
    }

    private func notifyLowSpace() {
        guard settings.notifyLowSpace else { return }
        if let last = lastNotified, Date().timeIntervalSince(last) < 6 * 3600 { return }
        lastNotified = Date()
        let smart = total(recommendedItems)
        Notifier.send(
            title: "Low disk space: \(disk.free.formattedBytes) free",
            body: smart > 0
                ? "Smart Clean can free about \(smart.formattedBytes) without slowing your active projects."
                : "Open DevSpace to see what takes space.",
            withSmartCleanAction: smart > 0)
    }

    /// Opt-in: when space runs low, clean only 🟢 Smart Clean items (nothing that slows a build or removes data).
    private func autoClean() {
        guard !cleaning, progress == nil, !scanning else { return }
        if let last = lastAutoClean, Date().timeIntervalSince(last) < 3600 { return }
        let candidates = recommendedItems.filter { $0.impact == .safe }
        guard total(candidates) > 100_000_000 else {
            notifyLowSpace()
            return
        }
        lastAutoClean = Date()
        Task {
            let freed = await clean(candidates, automatic: true)
            guard freed > 0 else { return }
            Notifier.send(
                title: "DevSpace freed \(freed.formattedBytes)",
                body: "Cleaned logs and leftovers automatically. \(disk.free.formattedBytes) free now.",
                withSmartCleanAction: false)
        }
    }

    // MARK: Scan

    func scan() async {
        guard !scanning else {
            rescanQueued = true
            return
        }
        scanning = true
        scanStatus = "Looking for caches…"
        disk = DiskInfo.current()

        let found = await ScanEngine.run(settings.scanOptions)

        // Show last known sizes right away (marked as estimates) and measure in the background.
        let cached = SizeCache.load()
        let previous = Dictionary(items.compactMap { item in item.bytes.map { (item.id, $0) } }, uniquingKeysWith: { a, _ in a })
        items = found.map { item in
            var copy = item
            if copy.bytes == nil, let old = previous[item.id] ?? cached[item.id] {
                copy.bytes = old
                copy.sizeIsEstimate = true
            }
            return copy
        }
        let lockedIDs = Set(items.filter(\.isLocked).map(\.id))
        selection = selection.intersection(Set(items.map(\.id))).subtracting(lockedIDs)

        // Smart Clean items first, then the biggest, so the important totals settle quickly.
        let toMeasure = found.filter { $0.bytes == nil }.sorted { a, b in
            if a.isSmart != b.isSmart { return a.isSmart }
            return (cached[a.id] ?? 0) > (cached[b.id] ?? 0)
        }
        var measured = 0
        scanStatus = "Measuring sizes…"
        await withTaskGroup(of: (String, Int64).self) { group in
            for item in toMeasure {
                group.addTask { (item.id, await Sizer.shared.size(of: item.sizeURLs)) }
            }
            for await (id, bytes) in group {
                measured += 1
                if let index = items.firstIndex(where: { $0.id == id }) {
                    items[index].bytes = bytes
                    items[index].sizeIsEstimate = false
                }
                if measured % 10 == 0 || measured == toMeasure.count {
                    scanStatus = "Measuring sizes… \(measured)/\(toMeasure.count)"
                }
            }
        }
        SizeCache.save(Dictionary(items.compactMap { item in item.bytes.map { (item.id, $0) } }, uniquingKeysWith: { a, _ in a }))

        lastScan = Date()
        scanning = false
        scanStatus = ""
        if rescanQueued {
            rescanQueued = false
            await scan()
        } else {
            refreshDisk()
        }
    }

    // MARK: Clean

    func refreshActiveBlockers() async {
        let needed = Set(selectedItems.flatMap(\.blockers))
        let needsGradle = selectedItems.contains(where: \.stopsGradle)
        let (active, daemons) = await ScanEngine.background { () -> (Set<Blocker>, Bool) in
            let snapshot = ProcessSnapshot.take()
            return (needed.filter(snapshot.isActive), needsGradle && snapshot.gradleDaemonsRunning)
        }
        activeBlockers = active
        gradleDaemonsIdle = daemons && !active.contains(.gradleBuild)
    }

    @discardableResult
    func clean(_ chosen: [CleanItem], automatic: Bool = false) async -> Int64 {
        guard !cleaning, !chosen.isEmpty else { return 0 }
        cleaning = true
        defer { cleaning = false }
        let before = DiskInfo.current().free
        func report(_ done: Int, _ total: Int, _ text: String) {
            if !automatic { progress = CleanProgress(done: done, total: total, current: text) }
        }
        report(0, chosen.count, "Checking that nothing changed since the scan…")

        // Pre-flight: scan the affected sources again and only clean what is still there and still unlocked.
        var options = settings.scanOptions
        options.categories = Set(chosen.map(\.category))
        let fresh = Dictionary(await ScanEngine.run(options).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var skipped: [String] = []
        var verified: [CleanItem] = []
        for item in chosen {
            guard var now = fresh[item.id] else {
                skipped.append("\(item.title): no longer there")
                continue
            }
            if let locked = now.lockedReason {
                skipped.append("\(item.title): \(locked)")
                continue
            }
            if item.recommended && !now.recommended && item.impact != .safe {
                skipped.append("\(item.title): used again since the scan. Select it manually if you still want to clean it.")
                continue
            }
            now.bytes = item.bytes
            verified.append(now)
        }

        // Apps that must be closed and builds that must finish.
        let snapshot = await ScanEngine.background { ProcessSnapshot.take() }
        let runnable = verified.filter { item in
            let active = item.blockers.filter(snapshot.isActive)
            guard active.isEmpty else {
                let reasons = active.map { $0.canQuit ? "\($0.title) is open" : "\($0.title) is running" }
                skipped.append("\(item.title): \(reasons.sorted().joined(separator: ", "))")
                return false
            }
            return true
        }

        let outcome = await Cleaner.run(runnable) { done, current in
            Task { @MainActor in report(done, runnable.count, current) }
        }
        skipped += outcome.skipped

        let freed = max(0, DiskInfo.current().free - before)
        let cleanedItems = runnable.filter { outcome.cleanedIDs.contains($0.id) }
        CleanHistory.log(cleanedItems, outcome: outcome, freed: freed, automatic: automatic)
        if outcome.cleaned > 0 {
            let record = CleanRecord(date: Date(), freed: freed, items: outcome.cleaned, automatic: automatic)
            CleanHistory.append(record)
            history.append(record)
        }

        // Update the list right away; a full rescan follows in the background.
        for id in outcome.cleanedIDs {
            if let index = items.firstIndex(where: { $0.id == id }) { items[index].bytes = 0 }
        }
        selection.subtract(outcome.cleanedIDs)
        if !automatic {
            let snapshots = freed < total(cleanedItems) / 2 ? await ScanEngine.background { LocalSnapshots.count() } : 0
            result = CleanResult(freed: freed, trashed: total(cleanedItems.filter(\.movesToTrash)), cleaned: outcome.cleaned,
                                 skipped: skipped, failures: outcome.failures, localSnapshots: snapshots)
            progress = nil
        }
        disk = DiskInfo.current()
        Task { await scan() }
        return freed
    }
}

enum LocalSnapshots {
    /// Time Machine local snapshots keep deleted files on disk until macOS thins them.
    static func count() -> Int {
        Shell.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"], timeout: 10).output
            .split(separator: "\n").filter { $0.contains("com.apple.TimeMachine") }.count
    }
}

enum Notifier {
    static let category = "LOW_SPACE"
    static let smartCleanAction = "SMART_CLEAN"

    static func registerCategories() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let action = UNNotificationAction(identifier: smartCleanAction, title: "Review Smart Clean…", options: [.foreground])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: category, actions: [action], intentIdentifiers: []),
        ])
    }

    static func send(title: String, body: String, withSmartCleanAction: Bool) {
        // Notifications need an app bundle (not available under `swift run`).
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if withSmartCleanAction { content.categoryIdentifier = category }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
