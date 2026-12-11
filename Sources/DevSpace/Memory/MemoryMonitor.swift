import AppKit
import Foundation

@MainActor
final class MemoryMonitor: ObservableObject {
    static let shared = MemoryMonitor()

    struct StopResult: Equatable {
        var freed: Int64
        var stopped: Int
        var notes: [String]
    }

    @Published var stats = MemoryStats.current()
    @Published var tools: [ToolProcess] = []
    @Published var lastUpdate: Date?
    @Published var refreshing = false
    @Published var stopping: Set<String> = []
    @Published var result: StopResult?
    /// Items waiting for the user to confirm stopping them.
    @Published var pendingConfirm: [ToolProcess]?

    private var timer: Timer?
    private var lastAutoStop: Date?

    private init() {
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in await MemoryMonitor.shared.tick() }
        }
        Task { await refresh() }
    }

    var suggested: [ToolProcess] { tools.filter(\.isSuggested) }
    var devTotal: Int64 { tools.reduce(0) { $0 + $1.footprint } }

    func total(_ items: [ToolProcess]) -> Int64 { items.reduce(0) { $0 + $1.footprint } }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        let (fresh, stats) = await ScanEngine.background { (ToolScanner.live(), MemoryStats.current()) }
        tools = fresh
        self.stats = stats
        lastUpdate = Date()
        refreshing = false
    }

    /// Keeps the list current while a view showing it is on screen.
    func watch() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// Suggested items stop right away; anything else (a simulator you may be using, an open terminal) asks first.
    func confirm(_ items: [ToolProcess]) {
        let stoppable = items.filter(\.canStop)
        guard !stoppable.isEmpty else { return }
        if stoppable.count == 1, stoppable[0].isSuggested {
            Task { await stop(stoppable) }
        } else {
            pendingConfirm = stoppable
        }
    }

    // MARK: Automatic

    private func tick() async {
        await refresh()
        let settings = Store.shared.settings
        guard settings.autoStopDaemons, stats.pressure != .normal else { return }
        if let last = lastAutoStop, Date().timeIntervalSince(last) < 15 * 60 { return }
        let candidates = suggested.filter(\.autoStoppable)
        guard total(candidates) >= 500_000_000 else { return }
        lastAutoStop = Date()
        let freed = await stop(candidates, automatic: true)
        if freed > 0 {
            Notifier.send(title: "DevSpace stopped idle Gradle daemons",
                          body: "Memory was running low. Freed about \(freed.formattedMemory); the next build starts them again.",
                          withSmartCleanAction: false)
        }
    }

    // MARK: Stop

    @discardableResult
    func stop(_ chosen: [ToolProcess], automatic: Bool = false) async -> Int64 {
        let ids = Set(chosen.map(\.id))
        guard !chosen.isEmpty, stopping.isDisjoint(with: ids) else { return 0 }
        stopping.formUnion(ids)
        defer { stopping.subtract(ids) }

        // Check again right before: only what is still running, unlocked and the very same process gets stopped.
        let fresh = Dictionary(await ScanEngine.background { ToolScanner.live() }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var freed: Int64 = 0
        var stopped = 0
        var notes: [String] = []
        var log: [String] = []
        for item in chosen {
            guard let now = fresh[item.id] else {
                notes.append("\(item.title): already stopped")
                continue
            }
            if let locked = now.lockedReason {
                notes.append("\(item.title): \(locked)")
                continue
            }
            guard let action = Self.stillValid(item.action, now: now.action) else {
                notes.append("\(item.title): changed since you looked, so it was left running")
                continue
            }
            let errors = await perform(action)
            if errors.isEmpty {
                stopped += 1
                freed += now.footprint
                log.append("stopped \(item.group.title) › \(item.title) (\(now.footprint.formattedMemory)) \(Self.describe(action))")
            } else {
                notes.append("\(item.title): \(errors.joined(separator: "; "))")
                log.append("failed \(item.title): \(errors.joined(separator: "; "))")
            }
        }
        let stamp = ISO8601DateFormatter().string(from: Date())
        CleanHistory.write(["", "=== \(stamp) \(automatic ? "automatic " : "")memory: stopped \(stopped), freed about \(freed.formattedMemory)"]
            + log.map { "  " + $0 } + notes.map { "  note: " + $0 })
        if !automatic { result = StopResult(freed: freed, stopped: stopped, notes: notes) }
        await refresh()
        return freed
    }

    /// Terminate only processes that were in the list the user saw and are still there; other actions must be unchanged.
    static func stillValid(_ seen: StopAction, now: StopAction) -> StopAction? {
        if case .terminate(let before) = seen, case .terminate(let after) = now {
            let still = before.filter(Set(after).contains)
            return still.isEmpty ? nil : .terminate(still)
        }
        return seen == now ? seen : nil
    }

    private static func describe(_ action: StopAction) -> String {
        switch action {
        case .none: ""
        case .terminate(let ids): "pids " + ids.map { String($0.pid) }.joined(separator: ",")
        case .quitApp(let id): "quit \(id)"
        case .shutdownSimulator(let udid): "simctl shutdown \(udid)"
        case .stopEmulator(let avd, let process): "emulator \(avd) pid \(process.pid)"
        }
    }

    private func perform(_ action: StopAction) async -> [String] {
        switch action {
        case .none:
            return ["nothing to stop"]
        case .terminate(let identities):
            return await ScanEngine.background { ProcessControl.terminate(identities) }
        case .quitApp(let bundleID):
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            apps.forEach { $0.terminate() }
            for _ in 0..<50 where apps.contains(where: { !$0.isTerminated }) {
                try? await Task.sleep(for: .milliseconds(200))
            }
            return apps.contains(where: { !$0.isTerminated }) ? ["still open, maybe asking you to save your work"] : []
        case .shutdownSimulator(let udid):
            return await ScanEngine.background {
                let result = Shell.run(Tool.xcrun, ["simctl", "shutdown", udid], timeout: 60)
                return result.status == 0 || result.error.contains("current state: Shutdown") ? [] : [result.error.trimmingCharacters(in: .whitespacesAndNewlines)]
            }
        case .stopEmulator(let avd, let process):
            return await ScanEngine.background { Self.stopEmulator(avd: avd, process: process) }
        }
    }

    /// `adb emu kill` for the matching emulator (it shuts down cleanly), SIGTERM to its process as a fallback.
    nonisolated private static func stopEmulator(avd: String, process: ProcessIdentity) -> [String] {
        let ctx = ScanContext(home: FileManager.default.homeDirectoryForCurrentUser, staleDays: 0, repos: [])
        let bundled = ctx.androidSDK?.appendingPathComponent("platform-tools/adb").path
        if let adb = Shell.which("adb", extra: [bundled].compactMap { $0 }) {
            for line in Shell.run(adb, ["devices"], timeout: 10).output.split(separator: "\n") where line.hasPrefix("emulator-") {
                let serial = String(line.split(separator: "\t").first ?? "")
                let name = Shell.run(adb, ["-s", serial, "emu", "avd", "name"], timeout: 10).output
                    .split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard name == avd else { continue }
                Shell.run(adb, ["-s", serial, "emu", "kill"], timeout: 10)
                for _ in 0..<100 where ProcessControl.isAlive(process) { Thread.sleep(forTimeInterval: 0.2) }
                if !ProcessControl.isAlive(process) { return [] }
            }
        }
        return ProcessControl.terminate([process], timeout: 15)
    }
}
