import Foundation

/// Caches of the apps everyone uses, developer or not: browsers, Slack, Teams, Figma, Notion, Postman…
/// Any Chromium or Electron app is recognised by the cache folders Chromium makes, and only those folders are offered:
/// never cookies, local storage, IndexedDB or settings, so people stay signed in and keep their data.
/// Also update downloads apps leave behind, Adobe's media cache and iPhone/iPad software updates.
enum AppCacheScanner {
    struct Options {
        var home: URL
        var now = Date()
        var staleDays = 14
        /// Installed apps (see `AppsScanner.installedApps`).
        var apps: [AppsScanner.App] = []
        var runningBundleIDs: Set<String> = []
        /// Command lines of running processes.
        var running: [String] = []
        /// Asks Launch Services whether an app missing from `apps` is installed somewhere else. Off in the self-test.
        var askLaunchServices = true

        var staleDate: Date { now.addingTimeInterval(-Double(staleDays) * 86400) }

        /// Unknown dates are never stale: nothing is recommended on a guess.
        func isStale(_ date: Date?) -> Bool {
            guard let date else { return false }
            return date < staleDate
        }
    }

    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        var options = Options(home: ctx.home, staleDays: ctx.staleDays)
        options.apps = AppsScanner.installedApps()
        options.runningBundleIDs = ctx.processes.bundleIDs
        options.running = ctx.processes.entries.map(\.command)
        return scan(options)
    }

    static func scan(_ o: Options) -> [CleanItem] {
        let index = index(o.apps)
        return browserCaches(o, index) + electronCaches(o, index) + updateDownloads(o, index) + adobeMediaCache(o) + deviceUpdates(o)
    }

    // MARK: Which app a folder belongs to

    /// Apps with a source of their own (editors, IDEs, Claude): their caches are listed there.
    static var handledElsewhere: Set<String> {
        var ids: Set<String> = ["com.anthropic.claudefordesktop", "dev.zed.Zed", "dev.zed.Zed-Preview", "com.sublimetext.4",
                                "com.sublimemerge", "com.devspace.cleaner"]
        ids.formUnion(EditorScanner.electronEditors.flatMap(\.bundleIDs))
        ids.formUnion(EditorScanner.jetBrainsProducts.values.flatMap(\.bundleIDs))
        if let own = Bundle.main.bundleIdentifier { ids.insert(own) }
        return ids
    }

    /// Installed apps by every name their data folders go by: bundle id, and names and executable as letters only.
    static func index(_ apps: [AppsScanner.App]) -> [String: AppsScanner.App] {
        var index: [String: AppsScanner.App] = [:]
        for app in apps {
            guard let id = app.bundleID else { continue }
            if index[id.lowercased()] == nil { index[id.lowercased()] = app }
            for name in app.names + [app.executable].compactMap({ $0 }) {
                let key = FilesScanner.normalized(name)
                guard key.count >= 3, !AppsScanner.genericNames.contains(key), index[key] == nil else { continue }
                index[key] = app
            }
        }
        return index
    }

    /// "Slack" is Slack, "com.operasoftware.Opera" is Opera, "Docker Desktop" is Docker, "figma-desktop" is Figma.
    static func owner(ofFolder name: String, _ index: [String: AppsScanner.App]) -> AppsScanner.App? {
        if let app = index[name.lowercased()] { return app }
        let key = FilesScanner.normalized(name)
        guard key.count >= 3, !AppsScanner.genericNames.contains(key) else { return nil }
        if let app = index[key] { return app }
        if key.hasSuffix("desktop"), key.count >= "desktop".count + 3 { return index[String(key.dropLast("desktop".count))] }
        return nil
    }

    static func blocker(_ app: AppsScanner.App) -> Set<Blocker> {
        guard let id = app.bundleID else { return [] }
        return [.app("app-\(id)", app.name, [id])]
    }

    // MARK: Chromium cache folders

    /// Folders Chromium keeps caches in, in each profile and at the top of an app's data folder. Always made again when needed.
    static let cacheFolders = ["Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "GraphiteDawnCache",
                               "GPUPersistentCache", "GrShaderCache", "ShaderCache", "Shared Dictionary", "Crashpad", "component_crx_cache",
                               "extensions_crx_cache", "Service Worker/CacheStorage", "Service Worker/ScriptCache"]

    /// Only Chromium (and so every Electron app) makes these.
    static let fingerprint = ["Code Cache", "GPUCache", "GrShaderCache"]

    /// Never walked into: user data, not profiles, and sometimes thousands of folders.
    static let notProfiles: Set<String> = ["IndexedDB", "Local Storage", "Session Storage", "Service Worker", "blob_storage", "File System",
                                           "databases", "WebStorage", "Extensions", "Local Extension Settings", "Extension State", "Sync Data",
                                           "Storage", "node_modules", "logs"]

    /// Every Chromium profile and data folder under `root`: the app's own, its partitions (Slack workspaces, Teams tenants)
    /// and versioned profiles (Figma's DesktopProfile/v44).
    static func chromiumFolders(under root: URL, maxDepth: Int = 3) -> [URL] {
        var found: [URL] = []
        var visited = 0
        func walk(_ dir: URL, depth: Int) {
            visited += 1
            // A folder macOS doesn't let DevSpace read (Chrome protects its profile) is left out: it couldn't be cleaned either.
            guard visited <= 400, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
            if fingerprint.contains(where: { names.contains($0) && FS.isDirectory(dir.appendingPathComponent($0)) }) { found.append(dir) }
            guard depth < maxDepth else { return }
            for name in names.sorted() where !name.hasPrefix(".") && !notProfiles.contains(name) && !cacheFolders.contains(name) {
                let child = dir.appendingPathComponent(name)
                if FS.isDirectory(child) && !FS.isSymlink(child) { walk(child, depth: depth + 1) }
            }
        }
        walk(root, depth: 0)
        return found
    }

    /// The cache folders inside one Chromium folder. Cookies, storage, history and settings next to them stay.
    static func caches(in dir: URL) -> [URL] {
        cacheFolders.map { dir.appendingPathComponent($0) }.filter { url in
            guard FS.isDirectory(url), !FS.isSymlink(url) else { return false }
            // "Cache" is a common word: only Chromium's own disk cache.
            if url.lastPathComponent == "Cache" {
                return ["Cache_Data", "index", "index-dir"].contains { FS.exists(url.appendingPathComponent($0)) }
            }
            return true
        }
    }

    /// Figma keeps its profile in DesktopProfile/v44 and leaves v37…v43 behind when it moves to a new one.
    /// Older `vN` siblings of a profile in use, unchanged for a while, are never read again.
    static func oldVersionedProfiles(_ profiles: [URL], staleDate: Date) -> [URL] {
        let inUse = Set(profiles.map(\.standardizedFileURL.path))
        var old: [URL] = []
        for parent in Set(profiles.map { $0.deletingLastPathComponent().standardizedFileURL }) {
            let versioned = FS.directories(parent).compactMap { dir -> (url: URL, number: Int)? in
                let name = dir.lastPathComponent
                guard name.count > 1, name.first == "v", let number = Int(name.dropFirst()) else { return nil }
                return (dir, number)
            }
            guard versioned.count > 1, let newest = versioned.max(by: { $0.number < $1.number }),
                  inUse.contains(newest.url.standardizedFileURL.path) else { continue }
            old += versioned.filter { $0.number < newest.number && (latestChange($0.url) ?? .distantFuture) < staleDate }.map(\.url)
        }
        return old.sorted { $0.path < $1.path }
    }

    /// When the folder or anything directly inside it last changed (folder dates alone miss changes deeper down).
    static func latestChange(_ url: URL) -> Date? {
        ([url] + FS.children(url, includeHidden: true).prefix(200)).compactMap(FS.modified).max()
    }

    /// The newest modification date of a folder and the folders below it (not files: cheap even for big caches).
    static func newestFolder(_ url: URL, depth: Int) -> Date? {
        let here = FS.modified(url)
        guard depth > 0 else { return here }
        return ([here] + FS.directories(url, includeHidden: true).prefix(50).map { newestFolder($0, depth: depth - 1) }).compactMap { $0 }.max()
    }

    /// ~/Library/Caches/<bundle id>: caches by Apple's definition.
    static func bundleCache(_ app: AppsScanner.App, _ o: Options) -> [URL] {
        guard let id = app.bundleID else { return [] }
        let url = o.home.appendingPathComponent("Library/Caches/\(id)")
        return FS.isDirectory(url) && !FS.isSymlink(url) ? [url] : []
    }

    // MARK: Browsers

    struct Browser {
        var name: String
        /// Profile folder, relative to ~/Library/Application Support.
        var support: String
        /// Web cache, relative to ~/Library/Caches. Everything in it is cache.
        var cache: String
        var bundleIDs: [String]
    }

    static let browsers: [Browser] = {
        func chromium(_ name: String, _ path: String, _ id: String) -> Browser { Browser(name: name, support: path, cache: path, bundleIDs: [id]) }
        return [
            chromium("Google Chrome", "Google/Chrome", "com.google.Chrome"),
            chromium("Chrome Beta", "Google/Chrome Beta", "com.google.Chrome.beta"),
            chromium("Chrome Dev", "Google/Chrome Dev", "com.google.Chrome.dev"),
            chromium("Chrome Canary", "Google/Chrome Canary", "com.google.Chrome.canary"),
            chromium("Microsoft Edge", "Microsoft Edge", "com.microsoft.edgemac"),
            chromium("Edge Beta", "Microsoft Edge Beta", "com.microsoft.edgemac.Beta"),
            chromium("Edge Dev", "Microsoft Edge Dev", "com.microsoft.edgemac.Dev"),
            chromium("Edge Canary", "Microsoft Edge Canary", "com.microsoft.edgemac.Canary"),
            chromium("Brave", "BraveSoftware/Brave-Browser", "com.brave.Browser"),
            chromium("Arc", "Arc/User Data", "company.thebrowser.Browser"),
            chromium("Vivaldi", "Vivaldi", "com.vivaldi.Vivaldi"),
            chromium("Opera", "com.operasoftware.Opera", "com.operasoftware.Opera"),
            chromium("Chromium", "Chromium", "org.chromium.Chromium"),
            chromium("Firefox", "Firefox", "org.mozilla.firefox"),
        ]
    }()

    private static let browserNote = "Pages, images and scripts of sites you visited, kept so they open faster. "
        + "Sites load a little slower the first time; you stay signed in, and bookmarks, passwords, history and open tabs are kept."

    private static func browserCaches(_ o: Options, _ index: [String: AppsScanner.App]) -> [CleanItem] {
        let support = o.home.appendingPathComponent("Library/Application Support")
        let library = o.home.appendingPathComponent("Library/Caches")
        var items: [CleanItem] = []
        for browser in browsers {
            let root = support.appendingPathComponent(browser.support)
            let cache = library.appendingPathComponent(browser.cache)
            let webCache = FS.isDirectory(cache) && !FS.isSymlink(cache) ? [cache] : []
            let id = "appcache-browser-\(browser.bundleIDs[0])"

            guard let app = browser.bundleIDs.lazy.compactMap({ index[$0.lowercased()] }).first else {
                // Not installed: its web cache is only a leftover. Launch Services also knows apps outside /Applications.
                let installed = o.askLaunchServices && AppLocator.isInstalled(browser.bundleIDs, appNames: [browser.name])
                guard !installed, !webCache.isEmpty, o.isStale(latestChange(cache)) else { continue }
                items.append(CleanItem(
                    id: id, category: .appCaches, group: browser.name, groupDetail: "Not installed",
                    title: "Web cache", detail: cache.tildePath,
                    note: "\(browser.name) isn't installed anymore. Its web cache is a leftover nothing uses.",
                    impact: .safe, recommended: true, action: .remove(webCache), sizeURLs: webCache, revealURL: cache,
                    badge: Badge(text: "Not installed", kind: .warning)))
                continue
            }

            var paths = webCache + chromiumFolders(under: root).flatMap(caches(in:)) + bundleCache(app, o)
            paths = unique(paths)
            guard !paths.isEmpty else { continue }
            let running = !o.runningBundleIDs.isDisjoint(with: browser.bundleIDs)
            // Cache folders a few levels down (Default/Cache/Cache_Data) change whenever the browser is used.
            let lastUsed = running ? o.now : ([FilesScanner.lastOpened(app.url)] + paths.map { newestFolder($0, depth: 3) }).compactMap { $0 }.max()
            let stale = !running && o.isStale(lastUsed)
            let when = running ? "Open now" : lastUsed.map { "Last used \($0.relative)" }
            items.append(CleanItem(
                id: id, category: .appCaches, group: app.name, groupDetail: "Browser",
                title: "Web cache",
                detail: [when, (webCache.first ?? root).tildePath].compactMap { $0 }.joined(separator: " · "),
                note: (stale ? "You haven't used \(app.name) for over \(o.staleDays) days. " : "") + browserNote,
                impact: .rebuild, recommended: stale, action: .remove(paths), sizeURLs: paths,
                lastUsed: lastUsed, revealURL: webCache.first ?? root, blockers: blocker(app), badge: Badge.recency(lastUsed)))
        }
        return items
    }

    // MARK: Electron apps (Slack, Teams, Figma, Notion, Postman, Discord…)

    private static func electronCaches(_ o: Options, _ index: [String: AppsScanner.App]) -> [CleanItem] {
        let support = o.home.appendingPathComponent("Library/Application Support")
        // Browsers are above; Apple's apps aren't Chromium.
        let skipIDs = handledElsewhere.union(browsers.flatMap(\.bundleIDs))

        // Each app's data folders: "Slack", or one level down in a vendor folder ("Microsoft/Teams").
        var folders: [String: (app: AppsScanner.App, roots: [URL])] = [:]
        func add(_ app: AppsScanner.App, _ root: URL) {
            guard let id = app.bundleID, !skipIDs.contains(id), !id.hasPrefix("com.apple.") else { return }
            folders[id, default: (app, [])].roots.append(root)
        }
        for top in FS.directories(support) {
            let name = top.lastPathComponent
            let lower = name.lowercased()
            guard !lower.hasPrefix("com.apple."), !AppsScanner.appleFolders.contains(lower), name != "DevSpace" else { continue }
            if let app = owner(ofFolder: name, index) {
                add(app, top)
            } else {
                for child in FS.directories(top) {
                    if let app = owner(ofFolder: child.lastPathComponent, index) { add(app, child) }
                }
            }
        }

        var items: [CleanItem] = []
        for (bundleID, entry) in folders {
            let app = entry.app
            let profiles = entry.roots.flatMap { chromiumFolders(under: $0) }
            guard !profiles.isEmpty else { continue }
            let old = oldVersionedProfiles(profiles, staleDate: o.staleDate)
            let oldPaths = old.map(\.standardizedFileURL.path)
            let current = profiles.filter { profile in
                let path = profile.standardizedFileURL.path
                return !oldPaths.contains { path == $0 || path.hasPrefix($0 + "/") }
            }
            let paths = unique(current.flatMap(caches(in:)) + bundleCache(app, o))
            let roots = entry.roots.filter { root in profiles.contains { $0.path == root.path || $0.path.hasPrefix(root.path + "/") } }
                .sorted { $0.path < $1.path }
            if !paths.isEmpty {
                items.append(CleanItem(
                    id: "appcache-electron-\(bundleID)", category: .appCaches, group: app.name,
                    title: "Caches", detail: roots.map(\.tildePath).joined(separator: ", "),
                    note: "Web pages, compiled code and graphics \(app.name) keeps to start faster. Made again automatically; "
                        + "you stay signed in and keep your data and settings.",
                    impact: .safe, recommended: true, action: .remove(paths), sizeURLs: paths,
                    revealURL: roots.first, blockers: blocker(app)))
            }
            if !old.isEmpty {
                items.append(CleanItem(
                    id: "appcache-oldprofiles-\(bundleID)", category: .appCaches, group: app.name,
                    title: "Profiles of old versions (\(old.count))", detail: old.map(\.lastPathComponent).joined(separator: ", "),
                    note: "\(app.name) moved to a new profile folder after an update and never reads these again.",
                    impact: .safe, recommended: true, action: .remove(old), sizeURLs: old,
                    revealURL: old.first?.deletingLastPathComponent(), blockers: blocker(app)))
            }
        }
        return items
    }

    // MARK: Update downloads

    /// Squirrel (the updater of most Electron apps) keeps each downloaded update in ~/Library/Caches/<bundle id>.ShipIt.
    /// While its ShipIt runs, the update is waiting for the app to quit to be installed: then it's not a leftover yet.
    private static func updateDownloads(_ o: Options, _ index: [String: AppsScanner.App]) -> [CleanItem] {
        let library = o.home.appendingPathComponent("Library/Caches")
        let skipIDs = handledElsewhere
        return FS.directories(library, includeHidden: false).compactMap { dir -> CleanItem? in
            let name = dir.lastPathComponent
            guard name.hasSuffix(".ShipIt") else { return nil }
            let bundleID = String(name.dropLast(".ShipIt".count))
            let contents = FS.children(dir, includeHidden: true)
            guard !bundleID.isEmpty, !skipIDs.contains(bundleID), !contents.isEmpty else { return nil }
            let app = index[bundleID.lowercased()]
            let appName = app?.name ?? bundleID
            let updater = Blocker.appUpdate(bundleID, appName)
            let pending = o.running.contains { $0.contains("\(bundleID).ShipIt") }
            return CleanItem(
                id: "appcache-shipit-\(bundleID)", category: .appCaches, group: appName, groupDetail: app == nil ? "Not installed" : nil,
                title: pending ? "Update waiting to be installed" : "Downloaded updates", detail: dir.tildePath,
                note: "Update packages \(app?.name ?? "an app") downloaded. They stay after the update is installed.",
                impact: .safe, recommended: true, action: .remove(contents), sizeURLs: [dir], revealURL: dir,
                blockers: [updater], badge: app == nil ? Badge(text: "Not installed", kind: .warning) : nil,
                lockedReason: pending ? "\(appName) installs this update when you quit it. Quit \(appName) first; what's left afterwards can be cleaned." : nil,
                // Not space you can get back until the update is installed.
                countsInTotal: !pending)
        }
    }

    // MARK: Adobe

    static let adobeVideoApps = ["com.adobe.PremierePro", "com.adobe.AfterEffects", "com.adobe.ame", "com.adobe.Audition",
                                 "com.adobe.PremiereRush", "com.adobe.Character-Animator"]

    /// Premiere Pro, After Effects and Media Encoder write audio previews and indexes for every clip ever imported, without limit.
    private static func adobeMediaCache(_ o: Options) -> [CleanItem] {
        let common = o.home.appendingPathComponent("Library/Application Support/Adobe/Common")
        let folders = ["Media Cache Files", "Media Cache", "Peak Files"].map { common.appendingPathComponent($0) }
            .filter { FS.isDirectory($0) && !FS.isSymlink($0) }
        let contents = folders.flatMap { FS.children($0, includeHidden: true) }
        guard !contents.isEmpty else { return [] }
        let ids = o.apps.compactMap(\.bundleID).filter { id in adobeVideoApps.contains { id.hasPrefix($0) } }
        let running = !o.runningBundleIDs.isDisjoint(with: ids)
        let lastUsed = running ? o.now : folders.compactMap(latestChange).max()
        let stale = !running && o.isStale(lastUsed)
        return [CleanItem(
            id: "appcache-adobe-media", category: .appCaches, group: "Adobe",
            title: "Media cache (Premiere Pro, After Effects)",
            detail: [lastUsed.map { "Last written \($0.relative)" }, common.tildePath].compactMap { $0 }.joined(separator: " · "),
            note: (stale ? "Not written for over \(o.staleDays) days. " : "")
                + "Audio previews and indexes made for every clip you imported. They're made again when you open a project, "
                + "which takes a while for big ones. Your projects and media files are not touched.",
            impact: .rebuild, recommended: stale, action: .remove(contents), sizeURLs: folders, lastUsed: lastUsed, revealURL: common,
            blockers: ids.isEmpty ? [] : [.app("adobe-video", "Premiere Pro or After Effects", ids)], badge: Badge.recency(lastUsed))]
    }

    // MARK: iPhone & iPad software updates

    /// Finder keeps every iOS/iPadOS version it downloaded to update or restore a device: several GB each.
    private static func deviceUpdates(_ o: Options) -> [CleanItem] {
        ["iPhone", "iPad", "iPod"].flatMap { device -> [CleanItem] in
            let folder = o.home.appendingPathComponent("Library/iTunes/\(device) Software Updates")
            return FS.children(folder).filter { $0.pathExtension.lowercased() == "ipsw" && !FS.isSymlink($0) }.map { file in
                let date = FS.modified(file)
                return CleanItem(
                    id: "appcache-ipsw-\(file.path)", category: .appCaches, group: "iPhone & iPad updates", title: file.lastPathComponent,
                    detail: [date.map { "Downloaded \($0.relative)" }, folder.tildePath].compactMap { $0 }.joined(separator: " · "),
                    note: "A system update Finder downloaded to update or restore a device. If you need it again, Finder downloads it again (several GB).",
                    impact: .rebuild, recommended: o.isStale(date), action: .remove([file]), sizeURLs: [file], lastUsed: date, revealURL: file)
            }
        }
    }

    private static func unique(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }
}
