import Foundation

/// Apps that haven't been used for a long time, and big data folders left behind by apps that are gone.
/// Only listed: never part of Smart Clean, and removing one moves it to the Trash.
enum AppsScanner {
    struct App: Hashable {
        var url: URL
        var bundleID: String?
        /// The name Finder shows.
        var name: String
        /// Display name, bundle name and file name: the names an app's data folders use.
        var names: [String]
        var executable: String?
        /// Somewhere the user installed it: /Applications or ~/Applications, not Apple's system apps or Utilities.
        var userInstalled: Bool
    }

    struct Options {
        var home: URL
        var now = Date()
        var oldDays = 90
        /// Leftovers count after this many days without a change.
        var leftoverDays = 14
        var minAppBytes: Int64 = 50_000_000
        var minLeftoverBytes: Int64 = 100_000_000
        /// Full command lines of running processes.
        var running: [String] = []
        var runningBundleIDs: Set<String> = []

        var oldDate: Date { now.addingTimeInterval(-Double(oldDays) * 86400) }
        var leftoverDate: Date { now.addingTimeInterval(-Double(leftoverDays) * 86400) }
    }

    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        var options = Options(home: ctx.home, oldDays: ctx.oldDays, leftoverDays: ctx.staleDays)
        options.running = ctx.processes.entries.map(\.command)
        options.runningBundleIDs = ctx.processes.bundleIDs
        let apps = installedApps()
        return unused(apps.filter(\.userInstalled), options) + leftovers(apps, options)
    }

    // MARK: Installed apps

    static func installedApps() -> [App] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var apps: [App] = []
        for (root, userInstalled) in [("/Applications", true), (home.appendingPathComponent("Applications").path, true),
                                      ("/System/Applications", false)] {
            for child in FS.children(URL(fileURLWithPath: root)) where !FS.isSymlink(child) {
                if child.pathExtension == "app" {
                    apps.append(app(child, userInstalled: userInstalled))
                } else if FS.isDirectory(child) {
                    // One folder down: /Applications/Microsoft Office/…, ~/Applications/JetBrains Toolbox/…, Apple's Utilities.
                    let mine = userInstalled && child.lastPathComponent != "Utilities"
                    apps += FS.children(child).filter { $0.pathExtension == "app" && !FS.isSymlink($0) }.map { app($0, userInstalled: mine) }
                }
            }
        }
        return apps
    }

    static func app(_ url: URL, userInstalled: Bool) -> App {
        let info = FS.plist(url.appendingPathComponent("Contents/Info.plist")) ?? [:]
        let fileName = url.deletingPathExtension().lastPathComponent
        var names: [String] = []
        for name in [info["CFBundleDisplayName"] as? String, info["CFBundleName"] as? String, fileName].compactMap({ $0 })
        where !name.isEmpty && !names.contains(name) {
            names.append(name)
        }
        return App(url: url, bundleID: info["CFBundleIdentifier"] as? String, name: fileName, names: names,
                   executable: info["CFBundleExecutable"] as? String, userInstalled: userInstalled)
    }

    /// Names too generic to say a folder belongs to one app.
    static let genericNames: Set<String> = ["google", "microsoft", "apple", "adobe", "jetbrains", "electron", "caches", "logs", "data", "helper"]

    /// Editors keep extensions and settings in a dot folder in the home folder.
    static let dotFolders: [String: [String]] = [
        "com.todesktop.230313mzl4w4u92": [".cursor"],
        "com.microsoft.VSCode": [".vscode"],
        "com.vscodium": [".vscode-oss"],
        "com.exafunction.windsurf": [".windsurf"],
    ]

    /// The app's own folders in ~/Library (and an editor's dot folder). Sandboxed apps' containers are left alone.
    static func dataFolders(_ app: App, home: URL) -> [URL] {
        let library = home.appendingPathComponent("Library")
        var paths: [String] = []
        if let id = app.bundleID, id.contains(".") {
            paths += ["Application Support/\(id)", "Caches/\(id)", "Logs/\(id)", "HTTPStorages/\(id)", "HTTPStorages/\(id).binarycookies",
                      "WebKit/\(id)", "Saved Application State/\(id).savedState", "Preferences/\(id).plist"]
        }
        for name in app.names where name.count >= 3 && !genericNames.contains(name.lowercased()) {
            paths += ["Application Support/\(name)", "Caches/\(name)", "Logs/\(name)"]
        }
        let urls = paths.map { library.appendingPathComponent($0) }
            + (dotFolders[app.bundleID ?? ""] ?? []).map { home.appendingPathComponent($0) }
        var seen = Set<String>()
        return urls.filter { FS.exists($0) && !FS.isSymlink($0) && seen.insert($0.path.lowercased()).inserted }
    }

    // MARK: Unused apps

    static func isRunning(_ app: App, _ o: Options) -> Bool {
        if let id = app.bundleID, o.runningBundleIDs.contains(id) { return true }
        let prefix = app.url.path + "/"
        return o.running.contains { $0.hasPrefix(prefix) }
    }

    /// The latest sign of use: opened (Spotlight's record), updated, or its data or settings written.
    static func lastActivity(_ app: App, data: [URL]) -> Date? {
        let values = try? app.url.resourceValues(forKeys: [.addedToDirectoryDateKey, .contentModificationDateKey])
        var dates = [FilesScanner.lastOpened(app.url), values?.addedToDirectoryDate, values?.contentModificationDate]
        for folder in data {
            dates.append(FS.modified(folder))
            // Folder dates change only when something directly inside is added or removed, so look one level down too.
            dates += FS.children(folder, includeHidden: true).prefix(200).map(FS.modified)
        }
        return dates.compactMap { $0 }.max()
    }

    static func unused(_ apps: [App], _ o: Options) -> [CleanItem] {
        apps.compactMap { app -> CleanItem? in
            guard app.bundleID != Bundle.main.bundleIdentifier, app.bundleID != "com.devspace.cleaner", !isRunning(app, o) else { return nil }
            let data = dataFolders(app, home: o.home)
            guard let last = lastActivity(app, data: data), last < o.oldDate else { return nil }
            let appBytes = DiskUsage.allocatedSize(app.url)
            let dataBytes = data.reduce(Int64(0)) { $0 + DiskUsage.allocatedSize($1) }
            guard appBytes + dataBytes >= o.minAppBytes else { return nil }

            // Installers that run as root leave apps only an administrator can move.
            let movable = access(app.url.path, W_OK) == 0 && access(app.url.deletingLastPathComponent().path, W_OK) == 0
            var detail = ["Last used \(last.relative)", app.url.deletingLastPathComponent().tildePath]
            if !data.isEmpty { detail.append("its data \(dataBytes.formattedBytes)") }
            return CleanItem(
                id: "app-\(app.url.path)", category: .apps, group: "Not used for a long time", title: app.name,
                detail: detail.joined(separator: " · "),
                note: "Based on when it was last opened, updated or saved its settings. Never part of Smart Clean. "
                    + "Selected, the app and its data in your Library move to the Trash, so you can still put them back.",
                impact: .data, recommended: false, action: .trash([app.url] + data), sizeURLs: [app.url] + data,
                bytes: appBytes + dataBytes, lastUsed: last, revealURL: app.url,
                blockers: app.bundleID.map { [Blocker.app("app-\($0)", app.name, [$0])] } ?? [],
                lockedReason: movable ? nil : lockedReason(app))
        }
    }

    private static func lockedReason(_ app: App) -> String {
        let owner = (try? FileManager.default.attributesOfItem(atPath: app.url.path))?[.ownerAccountName] as? String
        return owner == NSUserName()
            ? "macOS lets only Finder (or apps you allow under Privacy & Security → App Management) remove apps. Drag it to the Trash in Finder."
            : "Installed for all users. Use its own uninstaller, or drag it to the Trash in Finder."
    }

    // MARK: Leftovers of removed apps

    /// Apple's own folders in ~/Library/Application Support that no app in /System/Applications is named after.
    static let appleFolders: Set<String> = [
        "accounts", "addressbook", "animoji", "app store", "appstore", "applemediaservices", "askpermission", "callhistorydb",
        "callhistorytransactions", "clouddocs", "coreparsec", "crashreporter", "differentialprivacy", "diskimages", "dock", "fileprovider",
        "homeenergyd", "icdd", "icloud", "identityservicesd", "knowledge", "locationaccessstored", "mobilesync", "networkserviceproxy",
        "quick look", "siri", "spotlight", "stickersd", "syncservices", "videosubscriptionsd", "wallpaper",
    ]

    /// Folder names that some installed app (or macOS) uses: its bundle id, names, executable, or its vendor ("Google", "JetBrains").
    static func knownNames(_ apps: [App]) -> Set<String> {
        var known = appleFolders
        let vendorParts: Set<String> = ["com", "org", "net", "io", "app", "dev", "co", "mac", "macos", "osx", "desktop"]
        for app in apps {
            for name in app.names + [app.executable].compactMap({ $0 }) {
                known.insert(name.lowercased())
                known.insert(FilesScanner.normalized(name))
            }
            if let id = app.bundleID?.lowercased() {
                known.insert(id)
                known.formUnion(id.split(separator: ".").map(String.init).filter { $0.count >= 3 && !vendorParts.contains($0) })
            }
        }
        return known
    }

    static func belongsToAnApp(_ name: String, known: Set<String>, bundleIDs: [String]) -> Bool {
        let lower = name.lowercased()
        if lower.hasPrefix("com.apple") || known.contains(lower) || known.contains(FilesScanner.normalized(lower)) { return true }
        // "com.google.Chrome.helper" style names: belongs to the app whose bundle id it starts with (or the other way round).
        if lower.contains("."), bundleIDs.contains(where: { lower.hasPrefix($0) || $0.hasPrefix(lower) }) { return true }
        // Any word of it is a known name: "Google Drive FS" while Google Drive is installed, "JetBrains" for any JetBrains app.
        return lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.count >= 4 && known.contains(String($0)) }
    }

    static func leftovers(_ apps: [App], _ o: Options) -> [CleanItem] {
        let known = knownNames(apps)
        let bundleIDs = apps.compactMap { $0.bundleID?.lowercased() }
        let support = o.home.appendingPathComponent("Library/Application Support")
        var candidates = FS.directories(support).filter {
            $0.lastPathComponent != "DevSpace" && !belongsToAnApp($0.lastPathComponent, known: known, bundleIDs: bundleIDs)
        }
        // An editor's dot folder (~/.cursor) after the editor itself was deleted.
        let installedIDs = Set(apps.compactMap(\.bundleID))
        for (id, folders) in dotFolders where !installedIDs.contains(id) {
            candidates += folders.map { o.home.appendingPathComponent($0) }.filter { FS.isDirectory($0) && !FS.isSymlink($0) }
        }
        return candidates.compactMap { folder -> CleanItem? in
            let stats = FilesScanner.folderStats(folder)
            let changed = [stats.newest, FS.modified(folder)].compactMap { $0 }.max() ?? o.now
            guard stats.bytes >= o.minLeftoverBytes, changed < o.leftoverDate else { return nil }
            return CleanItem(
                id: "leftover-\(folder.path)", category: .apps, group: "Left behind by removed apps", title: folder.lastPathComponent,
                detail: "\(folder.deletingLastPathComponent().tildePath) · changed \(changed.relative)",
                note: "No installed app goes by this name, and nothing in it has changed for a while: usually what's left after deleting an app. "
                    + "Never part of Smart Clean. Selected, it moves to the Trash, so you can still put it back.",
                impact: .data, recommended: false, action: .trash([folder]), sizeURLs: [folder], bytes: stats.bytes,
                lastUsed: changed, revealURL: folder, badge: Badge(text: "No app installed", kind: .info))
        }
    }
}
