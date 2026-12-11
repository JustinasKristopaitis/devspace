import Foundation

/// VS Code–family editors (VS Code, Cursor, Windsurf, VSCodium), Zed and JetBrains IDEs.
enum EditorScanner {
    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        vsCodeFamily(ctx) + zed(ctx) + jetBrains(ctx) + sublime(ctx)
    }

    // MARK: - VS Code family

    struct ElectronEditor {
        var name: String
        var supportDir: String
        var bundleIDs: [String]
        var extensionsDir: String
        var cacheIDs: [String]
        var appNames: [String]

        var blocker: Blocker { .app("editor-\(supportDir)", name, bundleIDs) }
    }

    static let electronEditors: [ElectronEditor] = [
        ElectronEditor(name: "VS Code", supportDir: "Code", bundleIDs: ["com.microsoft.VSCode"],
                       extensionsDir: ".vscode/extensions", cacheIDs: ["com.microsoft.VSCode", "com.microsoft.VSCode.ShipIt"],
                       appNames: ["Visual Studio Code"]),
        ElectronEditor(name: "VS Code Insiders", supportDir: "Code - Insiders", bundleIDs: ["com.microsoft.VSCodeInsiders"],
                       extensionsDir: ".vscode-insiders/extensions", cacheIDs: ["com.microsoft.VSCodeInsiders", "com.microsoft.VSCodeInsiders.ShipIt"],
                       appNames: ["Visual Studio Code - Insiders"]),
        ElectronEditor(name: "Cursor", supportDir: "Cursor", bundleIDs: ["com.todesktop.230313mzl4w4u92"],
                       extensionsDir: ".cursor/extensions", cacheIDs: ["com.todesktop.230313mzl4w4u92", "com.todesktop.230313mzl4w4u92.ShipIt"],
                       appNames: ["Cursor"]),
        ElectronEditor(name: "Windsurf", supportDir: "Windsurf", bundleIDs: ["com.exafunction.windsurf"],
                       extensionsDir: ".windsurf/extensions", cacheIDs: ["com.exafunction.windsurf", "com.exafunction.windsurf.ShipIt"],
                       appNames: ["Windsurf"]),
        ElectronEditor(name: "VSCodium", supportDir: "VSCodium", bundleIDs: ["com.vscodium", "com.visualstudio.code.oss"],
                       extensionsDir: ".vscode-oss/extensions", cacheIDs: ["com.vscodium", "com.vscodium.ShipIt"],
                       appNames: ["VSCodium"]),
    ]

    /// Chromium/Electron cache folders inside an app's support folder. Always recreated.
    static let electronCacheNames = ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "GraphiteDawnCache",
                                     "GPUPersistentCache", "Shared Dictionary", "CachedExtensionVSIXs", "CachedProfilesData",
                                     "Crashpad", "sentry", "logs", "Service Worker/CacheStorage", "Service Worker/ScriptCache"]

    private static func vsCodeFamily(_ ctx: ScanContext) -> [CleanItem] {
        var items: [CleanItem] = []
        for editor in electronEditors {
            let support = ctx.url("Library/Application Support/\(editor.supportDir)")
            let extensions = ctx.url(editor.extensionsDir)
            guard FS.exists(support) || FS.exists(extensions) else { continue }
            let group = editor.name
            let installed = !AppLocator.isLeftover(bundleIDs: editor.bundleIDs, appNames: editor.appNames,
                                                   data: [support, extensions], staleDate: ctx.staleDate)
            let cacheURLs = electronCacheNames.map { support.appendingPathComponent($0) }.filter(FS.exists)
                + editor.cacheIDs.map { ctx.url("Library/Caches/\($0)") }.filter(FS.exists)

            if !installed {
                let leftoverID = "editor-leftover-\(editor.supportDir)"
                let everything = [support, extensions].filter(FS.exists) + editor.cacheIDs.map { ctx.url("Library/Caches/\($0)") }.filter(FS.exists)
                items.append(CleanItem(
                    id: leftoverID, category: .editors, group: group, groupDetail: "Not installed",
                    title: "All \(editor.name) data", detail: support.tildePath,
                    note: "\(editor.name) isn't installed anymore. This is its settings, extensions, chat/AI history and caches. Keep it only if you plan to reinstall.",
                    impact: .data, recommended: false, action: .remove(everything), sizeURLs: everything, revealURL: support,
                    badge: Badge(text: "Not installed", kind: .warning)))
                if !cacheURLs.isEmpty {
                    items.append(CleanItem(
                        id: "editor-cache-\(editor.supportDir)", category: .editors, group: group, groupDetail: "Not installed",
                        title: "Caches & logs", detail: "Leftover caches of an app that's not installed",
                        note: "Safe to remove: caches are recreated if you install \(editor.name) again.",
                        impact: .safe, recommended: true, action: .remove(cacheURLs), sizeURLs: cacheURLs, revealURL: support,
                        countsInTotal: false, parentID: leftoverID))
                }
                continue
            }

            if !cacheURLs.isEmpty {
                items.append(CleanItem(
                    id: "editor-cache-\(editor.supportDir)", category: .editors, group: group,
                    title: "Caches & logs", detail: "Web, GPU and extension download caches, logs, crash reports",
                    note: "Recreated automatically. Settings, extensions and history are not touched.",
                    impact: .safe, recommended: true, action: .remove(cacheURLs), sizeURLs: cacheURLs,
                    revealURL: support, blockers: [editor.blocker]))
            }

            // Compiled code caches, one folder per app version; only the newest is used.
            let cachedData = FS.directories(support.appendingPathComponent("CachedData"))
                .sorted { (FS.modified($0) ?? .distantPast) > (FS.modified($1) ?? .distantPast) }
            if cachedData.count > 1 {
                let old = Array(cachedData.dropFirst())
                items.append(CleanItem(
                    id: "editor-cacheddata-\(editor.supportDir)", category: .editors, group: group,
                    title: "Code caches of old versions (\(old.count))", detail: support.appendingPathComponent("CachedData").tildePath,
                    note: "Each \(editor.name) update leaves one behind. Only the newest is used.",
                    impact: .safe, recommended: true, action: .remove(old), sizeURLs: old, revealURL: support.appendingPathComponent("CachedData")))
            }

            let orphans = orphanedWorkspaceStorage(support.appendingPathComponent("User/workspaceStorage"))
            if !orphans.isEmpty {
                items.append(CleanItem(
                    id: "editor-workspaces-\(editor.supportDir)", category: .editors, group: group,
                    title: "Data of deleted projects (\(orphans.count))", detail: support.appendingPathComponent("User/workspaceStorage").tildePath,
                    note: "Per-project state (open tabs, indexes, AI context) for folders that no longer exist.",
                    impact: .safe, recommended: true, action: .remove(orphans), sizeURLs: orphans))
            }

            let obsolete = obsoleteExtensions(extensions)
            if !obsolete.isEmpty {
                items.append(CleanItem(
                    id: "editor-extensions-\(editor.supportDir)", category: .editors, group: group,
                    title: "Old extension versions (\(obsolete.count))", detail: extensions.tildePath,
                    note: "Previous versions of updated or uninstalled extensions. The installed ones are kept.",
                    impact: .safe, recommended: true, action: .remove(obsolete), sizeURLs: obsolete, revealURL: extensions))
            }

            let backup = support.appendingPathComponent("User/globalStorage/state.vscdb.backup")
            if FS.exists(backup) {
                items.append(CleanItem(
                    id: "editor-statebackup-\(editor.supportDir)", category: .editors, group: group,
                    title: "State database backup", detail: FS.modified(backup).map { "Backup from \($0.relative)" },
                    note: "Copy of the editor's state database (settings state, chat history) kept for recovery. The live copy stays.",
                    impact: .data, recommended: false, action: .remove([backup]), sizeURLs: [backup],
                    revealURL: backup, blockers: [editor.blocker]))
            }
        }
        return items
    }

    /// workspaceStorage/<hash>/workspace.json points at a folder or .code-workspace file that no longer exists.
    static func orphanedWorkspaceStorage(_ root: URL) -> [URL] {
        FS.directories(root).filter { dir in
            guard let json = FS.json(dir.appendingPathComponent("workspace.json")) as? [String: Any],
                  let target = (json["folder"] ?? json["workspace"]) as? String,
                  let url = URL(string: target), url.isFileURL else { return false }
            return !FileManager.default.fileExists(atPath: url.path)
        }
    }

    /// Extension folders that extensions.json doesn't list (or that .obsolete marks).
    static func obsoleteExtensions(_ dir: URL) -> [URL] {
        let folders = FS.directories(dir)
        guard !folders.isEmpty else { return [] }
        var obsolete = Set((FS.json(dir.appendingPathComponent(".obsolete")) as? [String: Any])?.keys.map { $0 } ?? [])
        if let list = FS.json(dir.appendingPathComponent("extensions.json")) as? [[String: Any]] {
            let installed = Set(list.compactMap { entry -> String? in
                if let relative = entry["relativeLocation"] as? String { return relative }
                if let location = entry["location"] as? [String: Any], let path = location["path"] as? String {
                    return URL(fileURLWithPath: path).lastPathComponent
                }
                return nil
            })
            // Only trust the list if it matches at least one folder: otherwise the format changed.
            if !installed.isEmpty, folders.contains(where: { installed.contains($0.lastPathComponent) }) {
                obsolete.formUnion(folders.map(\.lastPathComponent).filter { !installed.contains($0) })
            }
        }
        return folders.filter { obsolete.contains($0.lastPathComponent) }
    }

    // MARK: - Zed

    private static func zed(_ ctx: ScanContext) -> [CleanItem] {
        let support = ctx.url("Library/Application Support/Zed")
        guard FS.exists(support) else { return [] }
        let blocker = Blocker.app("zed", "Zed", ["dev.zed.Zed", "dev.zed.Zed-Preview"])
        guard case .app(let ids) = blocker.kind else { return [] }
        if AppLocator.isLeftover(bundleIDs: ids, appNames: ["Zed", "Zed Preview"], data: [support], staleDate: ctx.staleDate) {
            return [CleanItem(
                id: "zed-leftover", category: .editors, group: "Zed", groupDetail: "Not installed",
                title: "All Zed data", detail: support.tildePath,
                note: "Zed isn't installed anymore: settings, extensions, language servers and history.",
                impact: .data, recommended: false, action: .remove([support, ctx.url("Library/Logs/Zed")].filter(FS.exists)),
                sizeURLs: [support, ctx.url("Library/Logs/Zed")].filter(FS.exists), revealURL: support,
                badge: Badge(text: "Not installed", kind: .warning))]
        }
        var items: [CleanItem] = []
        let logs = [ctx.url("Library/Logs/Zed"), ctx.url("Library/Caches/Zed")].filter(FS.exists)
        if !logs.isEmpty {
            items.append(CleanItem(
                id: "zed-logs", category: .editors, group: "Zed", title: "Logs & caches", detail: "~/Library/Logs/Zed",
                note: "Recreated automatically.", impact: .safe, recommended: true,
                action: .remove(logs.flatMap { FS.children($0, includeHidden: true) }), sizeURLs: logs, blockers: [blocker]))
        }
        let servers = ["languages", "node", "copilot", "prettier"].map { support.appendingPathComponent($0) }.filter(FS.exists)
        if !servers.isEmpty {
            items.append(CleanItem(
                id: "zed-servers", category: .editors, group: "Zed", title: "Language servers & Node runtime",
                detail: support.tildePath,
                note: "Downloaded again when you open a file that needs them.",
                impact: .rebuild, recommended: false, action: .remove(servers), sizeURLs: servers, blockers: [blocker]))
        }
        return items
    }

    // MARK: - Sublime Text

    private static func sublime(_ ctx: ScanContext) -> [CleanItem] {
        let caches = ["Library/Caches/com.sublimetext.4", "Library/Caches/com.sublimemerge"].map(ctx.url).filter(FS.exists)
        guard !caches.isEmpty else { return [] }
        return [CleanItem(
            id: "sublime-cache", category: .editors, group: "Sublime", title: "Index & caches", detail: caches.map(\.tildePath).joined(separator: ", "),
            note: "Sublime rebuilds its index in the background.", impact: .safe, recommended: true,
            action: .remove(caches), sizeURLs: caches,
            blockers: [.app("sublime", "Sublime", ["com.sublimetext.4", "com.sublimemerge"])])]
    }

    // MARK: - JetBrains IDEs

    struct JetBrainsProduct {
        var name: String
        var bundleIDs: [String]
        var appNames: [String] { [name, name.replacingOccurrences(of: " CE", with: " Community Edition")] }
    }

    static let jetBrainsProducts: [String: JetBrainsProduct] = {
        let list: [(String, String, String)] = [
            ("IntelliJIdea", "IntelliJ IDEA", "com.jetbrains.intellij"),
            ("IdeaIC", "IntelliJ IDEA CE", "com.jetbrains.intellij.ce"),
            ("PyCharm", "PyCharm", "com.jetbrains.pycharm"),
            ("PyCharmCE", "PyCharm CE", "com.jetbrains.pycharm.ce"),
            ("WebStorm", "WebStorm", "com.jetbrains.WebStorm"),
            ("GoLand", "GoLand", "com.jetbrains.goland"),
            ("Rider", "Rider", "com.jetbrains.rider"),
            ("CLion", "CLion", "com.jetbrains.CLion"),
            ("DataGrip", "DataGrip", "com.jetbrains.datagrip"),
            ("RubyMine", "RubyMine", "com.jetbrains.rubymine"),
            ("PhpStorm", "PhpStorm", "com.jetbrains.PhpStorm"),
            ("RustRover", "RustRover", "com.jetbrains.rustrover"),
            ("DataSpell", "DataSpell", "com.jetbrains.dataspell"),
            ("Writerside", "Writerside", "com.jetbrains.writerside"),
            ("AndroidStudio", "Android Studio", "com.google.android.studio"),
        ]
        return Dictionary(uniqueKeysWithValues: list.map { ($0.0, JetBrainsProduct(name: $0.1, bundleIDs: [$0.2, $0.2 + "-EAP"])) })
    }()

    private static func jetBrains(_ ctx: ScanContext) -> [CleanItem] {
        var items = versionedIDEFolders(
            ctx, vendorFolder: "JetBrains", category: .editors, skipProducts: ["AndroidStudio"])
        items += toolbox(ctx)
        return items
    }

    /// JetBrains-style folders: ~/Library/{Caches,Logs,Application Support}/<Vendor>/<Product><Year.Minor>.
    /// Old versions are leftovers; the current version's caches cost a re-index; uninstalled IDEs are leftovers.
    static func versionedIDEFolders(_ ctx: ScanContext, vendorFolder: String, category: Category, skipProducts: Set<String> = []) -> [CleanItem] {
        let locations: [(String, String)] = [
            ("Library/Caches/\(vendorFolder)", "caches"),
            ("Library/Logs/\(vendorFolder)", "logs"),
            ("Library/Application Support/\(vendorFolder)", "settings & plugins"),
        ]
        var byProduct: [String: [(url: URL, version: String, kind: String)]] = [:]
        for (rel, kind) in locations {
            for dir in FS.directories(ctx.url(rel)) {
                let name = dir.lastPathComponent
                guard let version = Version.first(in: name, pattern: #"(\d{4}\.\d+(?:\.\d+)?)$"#) else { continue }
                let product = String(name.dropLast(version.count))
                guard !product.isEmpty, product.first?.isLetter == true, !skipProducts.contains(product) else { continue }
                byProduct[product, default: []].append((dir, version, kind))
            }
        }

        var items: [CleanItem] = []
        for (product, entries) in byProduct {
            let known = jetBrainsProducts[product]
            let label = known?.name ?? product
            let group = "\(label)"
            let installed = known.map {
                !AppLocator.isLeftover(bundleIDs: $0.bundleIDs, appNames: $0.appNames, data: entries.map(\.url), staleDate: ctx.staleDate)
            } ?? true
            let blocker: Set<Blocker> = known.map { [Blocker.app("ide-\(product)", label, $0.bundleIDs)] } ?? []
            let newest = Version.newest(entries.map(\.version))

            if !installed {
                let caches = entries.filter { $0.kind != "settings & plugins" }.map(\.url)
                let settings = entries.filter { $0.kind == "settings & plugins" }.map(\.url)
                if !caches.isEmpty {
                    items.append(CleanItem(
                        id: "ide-leftover-cache-\(vendorFolder)-\(product)", category: category, group: group, groupDetail: "Not installed",
                        title: caches.count == 1 ? "Caches & logs" : "Caches & logs (\(caches.count) versions)", detail: "\(label) isn't installed anymore",
                        note: "Leftovers of an IDE that's not installed. Recreated if you install it again.",
                        impact: .safe, recommended: true, action: .remove(caches), sizeURLs: caches,
                        badge: Badge(text: "Not installed", kind: .warning)))
                }
                if !settings.isEmpty {
                    items.append(CleanItem(
                        id: "ide-leftover-settings-\(vendorFolder)-\(product)", category: category, group: group, groupDetail: "Not installed",
                        title: settings.count == 1 ? "Settings & plugins" : "Settings & plugins (\(settings.count) versions)", detail: "\(label) isn't installed anymore",
                        note: "Only needed if you reinstall \(label) and want your old settings and plugins back.",
                        impact: .data, recommended: false, action: .remove(settings), sizeURLs: settings,
                        badge: Badge(text: "Not installed", kind: .warning)))
                }
                continue
            }

            for entry in entries {
                let current = entry.version == newest
                let impact: Impact
                let note: String
                let rec: Bool
                switch (current, entry.kind) {
                case (false, _):
                    impact = .safe; rec = true
                    note = "Left over from \(label) \(entry.version); you are on \(newest ?? "a newer version")."
                case (true, "logs"):
                    impact = .safe; rec = true
                    note = "IDE logs."
                case (true, "caches"):
                    impact = .rebuild; rec = false
                    note = "Current IDE caches and indexes. The IDE re-indexes your projects on next launch (several minutes)."
                default:
                    continue
                }
                items.append(CleanItem(
                    id: "ide-\(entry.url.path)", category: category, group: group,
                    title: "\(label) \(entry.version) \(entry.kind)", detail: entry.url.tildePath, note: note,
                    impact: impact, recommended: rec, action: .remove([entry.url]), sizeURLs: [entry.url],
                    revealURL: entry.url, blockers: current && entry.kind == "caches" ? blocker : []))
            }
        }
        return items
    }

    private static func toolbox(_ ctx: ScanContext) -> [CleanItem] {
        let cache = ctx.url("Library/Caches/JetBrains/Toolbox")
        guard FS.exists(cache) else { return [] }
        var items: [CleanItem] = []
        let downloads = ["download", "temp"].map { cache.appendingPathComponent($0) }.filter(FS.exists)
        if !downloads.isEmpty {
            items.append(CleanItem(
                id: "toolbox-downloads", category: .editors, group: "JetBrains Toolbox", title: "Downloaded installers & temp files",
                detail: cache.tildePath, note: "Left over after IDE installs and updates.",
                impact: .safe, recommended: true, action: .remove(downloads.flatMap { FS.children($0, includeHidden: true) }),
                sizeURLs: downloads, revealURL: cache))
        }
        let backup = cache.appendingPathComponent("backup")
        let backups = FS.directories(backup)
        if !backups.isEmpty {
            let newestBackup = backups.compactMap(FS.modified).max()
            items.append(CleanItem(
                id: "toolbox-backup", category: .editors, group: "JetBrains Toolbox", title: "Previous IDE versions (\(backups.count))",
                detail: newestBackup.map { "Kept since \($0.relative)" },
                note: "Toolbox keeps the version before each update so you can roll back. After deleting, rollback isn't possible.",
                impact: .safe, recommended: ctx.isStale(newestBackup), action: .remove(backups), sizeURLs: backups,
                lastUsed: newestBackup, revealURL: backup))
        }
        return items
    }
}
