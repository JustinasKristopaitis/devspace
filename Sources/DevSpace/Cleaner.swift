import Foundation

enum Cleaner {
    struct Outcome {
        var cleaned = 0
        var cleanedIDs: [String] = []
        var skipped: [String] = []
        var failures: [String] = []
    }

    static func run(_ items: [CleanItem], progress: @escaping (Int, String) -> Void) async -> Outcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runSync(items, progress: progress))
            }
        }
    }

    private static func runSync(_ items: [CleanItem], progress: (Int, String) -> Void) -> Outcome {
        var outcome = Outcome()

        var items = items
        let processes = ProcessSnapshot.take()
        if items.contains(where: \.stopsGradle), processes.gradleDaemonsRunning {
            if processes.gradleBuilding {
                // Never kill a build. Skip what needs the daemons stopped.
                outcome.skipped += items.filter(\.stopsGradle).map { "\($0.title): a Gradle build is running" }
                items.removeAll(where: \.stopsGradle)
            } else {
                progress(0, "Stopping idle Gradle daemons…")
                Running.stopIdleGradleDaemons()
                Thread.sleep(forTimeInterval: 1)
            }
        }

        // Check again right before deleting: something may have started since the scan.
        let live = LiveState.current()

        // Root-owned files: one password prompt for all of them.
        let adminPaths = items.flatMap { item -> [URL] in
            if case .adminRemove(let urls) = item.action { return urls }
            return []
        }.filter(isSafeToDelete)
        var adminFailed = false
        if !adminPaths.isEmpty {
            progress(0, "Asking for administrator password…")
            adminFailed = !adminRemove(adminPaths)
        }

        for (index, item) in items.enumerated() {
            progress(index, item.title)
            if let reason = live.conflict(for: item) {
                outcome.skipped.append("\(item.title): \(reason)")
                continue
            }
            var errors: [String] = []
            perform(item.action, live: live, adminFailed: adminFailed, errors: &errors)
            if errors.isEmpty {
                outcome.cleaned += 1
                outcome.cleanedIDs.append(item.id)
            } else {
                outcome.failures.append("\(item.title): \(errors.prefix(2).joined(separator: "; "))")
            }
        }
        progress(items.count, "Done")
        return outcome
    }

    private static func perform(_ action: CleanAction, live: LiveState, adminFailed: Bool, errors: inout [String]) {
        switch action {
        case .remove(let urls):
            for url in urls where FS.exists(url) || isSymlink(url) {
                guard isSafeToDelete(url) else {
                    errors.append("refused to delete \(url.path)")
                    continue
                }
                if live.isProtected(url) { continue }
                remove(url, errors: &errors)
            }
        case .adminRemove:
            if adminFailed { errors.append("administrator permission was not granted") }
        case .trash(let urls):
            for url in urls where FS.exists(url) {
                guard isSafeToTrash(url) else {
                    errors.append("refused to move \(url.path) to the Trash")
                    continue
                }
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                } catch {
                    errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        case .command(let tool, let args):
            let result = Shell.run(tool, args)
            let benign = result.error.contains("Unable to shutdown device in current state: Shutdown")
            if result.status != 0 && !benign {
                errors.append(result.error.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").last ?? "exit \(result.status)")
            }
        case .sequence(let actions):
            for sub in actions { perform(sub, live: live, adminFailed: adminFailed, errors: &errors) }
        }
    }

    private static func remove(_ url: URL, errors: inout [String]) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            // Read-only files (Go modules, some Gradle caches) need write permission first.
            Shell.run("/bin/chmod", ["-R", "u+rwX", url.path])
            let result = Shell.run("/bin/rm", ["-rf", url.path])
            if result.status != 0 || FS.exists(url) {
                errors.append(result.error.isEmpty ? error.localizedDescription : result.error.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    private static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    private static func adminRemove(_ urls: [URL]) -> Bool {
        let quoted = urls.map { "'" + $0.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let script = "do shell script \"/bin/rm -rf \(quoted.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
        return Shell.run("/usr/bin/osascript", ["-e", script]).status == 0
    }

    static func isHeapDumpFile(_ path: String) -> Bool {
        var info = stat()
        return path.lowercased().hasSuffix(".hprof") && lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// Library packages that their app manages; never moved anywhere by DevSpace.
    static let managedLibraries: Set<String> = ["photoslibrary", "photolibrary", "migratedphotolibrary", "aplibrary", "musiclibrary", "tvlibrary"]

    /// Last line of defence for the Trash: the user's own files and apps, never system or app-managed data.
    static func isSafeToTrash(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let parts = path.split(separator: "/").map(String.init)
        if parts.contains(where: { managedLibraries.contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }) { return false }
        // Apps: directly in /Applications or one folder down (e.g. /Applications/Microsoft Office/…), never Apple's Utilities.
        if path.hasPrefix("/Applications/") {
            return path.hasSuffix(".app") && (parts.count == 2 || (parts.count == 3 && parts[1] != "Utilities"))
                && Bundle(path: path)?.bundleIdentifier.map { $0 != "com.devspace.cleaner" && $0 != Bundle.main.bundleIdentifier } ?? true
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath().path
        guard path.hasPrefix(home + "/") else { return false }
        let relative = Array(parts.dropFirst(home.split(separator: "/").count))
        guard let top = relative.first else { return false }
        let tree = relative.joined(separator: "/")
        let secrets = [".ssh", ".gnupg", ".aws", ".kube", ".config", ".local", "Library/Keychains", "Library/Mail", "Library/Messages",
                       "Library/Photos", "Library/Mobile Documents", "Library/CloudStorage", "Library/Containers", "Library/Group Containers",
                       "Library/Application Support/DevSpace"]
        guard !secrets.contains(where: { tree == $0 || tree.hasPrefix($0 + "/") }) else { return false }
        switch top {
        case "Library":
            // App data: ~/Library/Application Support/Name, ~/Library/Preferences/id.plist…
            guard relative.count >= 3 else { return false }
        case "Applications":
            guard relative.count == 2 || relative.count == 3, path.hasSuffix(".app") else { return false }
        default:
            // Directly in the home folder only files, packages and editors' own dot folders (~/.cursor); never a folder like ~/Documents.
            if relative.count == 1 {
                let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                let editorFolders: Set<String> = [".cursor", ".vscode", ".vscode-oss", ".windsurf"]
                guard values?.isDirectory == false || values?.isPackage == true || editorFolders.contains(top) else { return false }
            }
        }
        // Never a git repository (repos are cleaned with their own rules).
        if FileManager.default.fileExists(atPath: path + "/.git") { return false }
        return true
    }

    /// Last line of defence against deleting something important.
    static func isSafeToDelete(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath().path
        let allowedOutsideHome = ["/Library/Developer/CoreSimulator/Caches/"]
        let insideHome = path.hasPrefix(home + "/")
        guard insideHome || allowedOutsideHome.contains(where: path.hasPrefix) else { return false }
        guard insideHome else { return true }
        let relative = String(path.dropFirst(home.count + 1))
        // Everything DevSpace cleans is at least two levels below home, e.g. ~/.gradle/caches.
        // Only exception: Java heap dumps that Android Studio and IntelliJ write straight into the home folder.
        guard relative.split(separator: "/").count >= 2 || isHeapDumpFile(path) else { return false }
        let forbidden: Set<String> = ["Library/Application Support", "Library/Caches", "Library/Developer", "Library/Logs",
                                      "Library/Developer/Xcode", "Library/Preferences", "Library/Containers", "Library/Group Containers",
                                      ".claude/projects", ".android/avd", ".config", ".local/share", ".cache"]
        guard !forbidden.contains(relative) else { return false }
        // Secrets, mail, photos and synced folders are never touched, whatever a scanner says.
        let forbiddenTrees = [".ssh", ".gnupg", ".aws", ".kube/config", "Library/Keychains", "Library/Mail", "Library/Messages",
                              "Library/Photos", "Library/Mobile Documents", "Library/CloudStorage", "Pictures", "Music", "Movies"]
        guard !forbiddenTrees.contains(where: { relative == $0 || relative.hasPrefix($0 + "/") }) else { return false }
        // Never delete a git repository or worktree itself (only folders inside it that git ignores).
        if FileManager.default.fileExists(atPath: path + "/.git") { return false }
        return true
    }
}

/// What is running right now: booted simulators and emulators are never touched.
struct LiveState {
    var bootedSimulatorDirs: [String]
    var bootedUDIDs: Set<String>
    var runningAVDDirs: [String]

    static func current() -> LiveState {
        var dirs: [String] = []
        var udids = Set<String>()
        let output = Tool.xcodeInstalled ? Shell.run(Tool.xcrun, ["simctl", "list", "devices", "booted", "-j"]).output : ""
        if let json = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
           let devices = json["devices"] as? [String: [[String: Any]]] {
            for device in devices.values.flatMap({ $0 }) where (device["state"] as? String) == "Booted" {
                if let udid = device["udid"] as? String { udids.insert(udid) }
                if let data = device["dataPath"] as? String {
                    dirs.append(URL(fileURLWithPath: data).deletingLastPathComponent().path + "/")
                }
            }
        }
        let avdHome = EmulatorScanner.avdHome(ScanContext(home: FileManager.default.homeDirectoryForCurrentUser, staleDays: 0, repos: []))
        let avds = ProcessSnapshot.take().runningAVDs.map { avdHome.appendingPathComponent("\($0).avd").path + "/" }
        return LiveState(bootedSimulatorDirs: dirs, bootedUDIDs: udids, runningAVDDirs: avds)
    }

    func isProtected(_ url: URL) -> Bool {
        let path = url.path + (FS.isDirectory(url) ? "/" : "")
        return (bootedSimulatorDirs + runningAVDDirs).contains { path.hasPrefix($0) }
    }

    func conflict(for item: CleanItem) -> String? {
        if item.id.hasPrefix("sim-erase-"), bootedUDIDs.contains(String(item.id.dropFirst("sim-erase-".count))) {
            return "simulator is running now"
        }
        if item.id.hasPrefix("avd-"), runningAVDDirs.contains(where: { dir in item.sizeURLs.contains { ($0.path + "/").hasPrefix(dir) } }) {
            return "emulator is running now"
        }
        return nil
    }
}
