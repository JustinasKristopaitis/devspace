import AppKit
import Foundation

enum ToolGroup: Int, CaseIterable, Identifiable, Hashable {
    case daemons, devServers, simulators, emulators, docker, xcode, ides, claude

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .daemons: "Gradle & Kotlin daemons"
        case .devServers: "Dev servers & scripts"
        case .simulators: "iOS Simulators"
        case .emulators: "Android Emulators"
        case .docker: "Docker"
        case .xcode: "Xcode helpers"
        case .ides: "Open IDEs & editors"
        case .claude: "Claude Code sessions"
        }
    }

    var symbol: String {
        switch self {
        case .daemons: "gearshape.2"
        case .devServers: "terminal"
        case .simulators: "iphone"
        case .emulators: "candybarphone"
        case .docker: "shippingbox"
        case .xcode: "hammer"
        case .ides: "macwindow"
        case .claude: "sparkle"
        }
    }
}

enum StopAction: Hashable {
    case none
    case terminate([ProcessIdentity])
    case quitApp(String)
    case shutdownSimulator(String)
    case stopEmulator(avd: String, process: ProcessIdentity)
}

/// A developer tool in memory, with what stopping it costs.
struct ToolProcess: Identifiable, Hashable {
    var id: String
    var group: ToolGroup
    var title: String
    var detail: String?
    var note: String
    var footprint: Int64
    var impact: Impact = .rebuild
    var recommended = false
    var action: StopAction = .none
    var actionTitle = "Stop"
    var badge: Badge?
    var lockedReason: String?
    /// Only idle build daemons may be stopped by the opt-in automatic mode.
    var autoStoppable = false
    var folder: String?
    var processCount = 1

    var canStop: Bool { action != .none && lockedReason == nil }
    var isSuggested: Bool { recommended && canStop }
}

struct RunningApp: Hashable {
    var bundleID: String
    var name: String
    var bundlePath: String
    var pid: Int32
    var regular: Bool
}

/// Everything the classifier needs. Live values in `ToolScanner.live()`, fakes in the self-test.
struct ToolScanInput {
    var table: ProcessTable
    var now = Date()
    var ownPID = getpid()
    var apps: [RunningApp] = []
    var launchdPIDs: Set<Int32> = []
    var ports: ([Int32]) -> [Int32: [Int]] = { _ in [:] }
    var arguments: (Int32) -> [String]? = { _ in nil }
    var workingDirectory: (Int32) -> String? = { _ in nil }
    /// Last "Marking the daemon as busy/idle" in the daemon's log.
    var gradleState: (_ version: String, _ pid: Int32) -> GradleDaemonLog.State? = { _, _ in nil }
    var simulator: (_ deviceDir: String) -> (name: String, runtime: String)? = { _ in nil }
    var avdName: (String) -> String = { $0.replacingOccurrences(of: "_", with: " ") }
    var runningContainers: () -> Int? = { nil }
}

enum ToolScanner {
    static let forgottenAfter: TimeInterval = 2 * 3600
    static let daemonIdleSuggestion: TimeInterval = 3600

    static func live() -> [ToolProcess] {
        let table = ProcessTable.take()
        let ctx = ScanContext(home: FileManager.default.homeDirectoryForCurrentUser, staleDays: 0, repos: [])
        var input = ToolScanInput(table: table)
        input.apps = NSWorkspace.shared.runningApplications.compactMap { app in
            guard let id = app.bundleIdentifier, let url = app.bundleURL else { return nil }
            return RunningApp(bundleID: id, name: app.localizedName ?? url.deletingPathExtension().lastPathComponent,
                              bundlePath: url.path, pid: app.processIdentifier, regular: app.activationPolicy == .regular)
        }
        input.launchdPIDs = ProcessControl.launchdJobPIDs()
        input.ports = ProcessControl.listeningPorts
        input.arguments = ProcessControl.arguments
        input.workingDirectory = ProcessControl.workingDirectory
        input.gradleState = { version, pid in
            // The daemon runs in its log folder, which also covers a custom GRADLE_USER_HOME.
            let folder = ProcessControl.workingDirectory(pid).map(URL.init(fileURLWithPath:))
                ?? ctx.gradleHome.appendingPathComponent("daemon/\(version)")
            return GradleDaemonLog.lastState(folder.appendingPathComponent("daemon-\(pid).out.log"))
        }
        input.simulator = { dir in
            guard let plist = NSDictionary(contentsOfFile: dir + "/device.plist") else { return nil }
            let runtime = (plist["runtime"] as? String ?? "").replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
            let parts = runtime.split(separator: "-")
            let pretty = parts.isEmpty ? runtime : "\(parts[0]) " + parts.dropFirst().joined(separator: ".")
            return (plist["name"] as? String ?? "Simulator", pretty)
        }
        let avds = Dictionary(EmulatorScanner.avds(ctx).map { ($0.dir.deletingPathExtension().lastPathComponent, $0.name) },
                              uniquingKeysWith: { a, _ in a })
        input.avdName = { avds[$0] ?? $0.replacingOccurrences(of: "_", with: " ") }
        input.runningContainers = {
            guard let docker = DockerScanner.cli(home: ctx.home.path) else { return nil }
            let result = Shell.run(docker, ["ps", "-q"], timeout: 5)
            return result.status == 0 ? result.output.split(separator: "\n").count : nil
        }
        return scan(input)
    }

    static func scan(_ input: ToolScanInput) -> [ToolProcess] {
        let table = input.table
        let now = input.now
        let snapshot = ProcessSnapshot(
            entries: table.all.map { process in
                let executable = process.command.split(separator: " ").first.map { URL(fileURLWithPath: String($0)).lastPathComponent } ?? ""
                return ProcessSnapshot.Entry(cpu: process.cpu, command: process.command, executable: executable)
            },
            bundleIDs: Set(input.apps.map(\.bundleID)))
        let gradleBuilding = snapshot.gradleBuilding
        let xcodeBuilding = snapshot.xcodeBuilding

        var claimed = Set<Int32>()
        func claim(_ processes: [ProcInfo]) -> [ProcInfo] {
            let fresh = processes.filter { !claimed.contains($0.pid) }
            claimed.formUnion(fresh.map(\.pid))
            return fresh
        }
        func total(_ processes: [ProcInfo]) -> Int64 { processes.reduce(0) { $0 + $1.footprint } }
        var items: [ToolProcess] = []

        // Gradle and Kotlin daemons: the biggest and safest wins.
        var gradle: [ToolProcess] = []
        for process in table.all where process.command.contains("org.gradle.launcher.daemon.bootstrap.GradleDaemon") {
            let processes = claim(table.subtree(process.pid))
            guard !processes.isEmpty else { continue }
            let version = gradleVersion(process.command) ?? "?"
            let state = input.gradleState(version, process.pid)
            let lastActive = max(state?.date ?? process.startDate, process.startDate)
            let idle = now.timeIntervalSince(lastActive)
            let busy = state?.busy == true || processes.reduce(0) { $0 + $1.cpu } >= 5
            let locked = gradleBuilding ? "A Gradle build is running" : busy ? "Working right now" : nil
            gradle.append(ToolProcess(
                id: "gradle-\(process.pid)-\(process.start)", group: .daemons, title: "Gradle \(version) daemon",
                detail: ["Started by \(starter(process, table, input.apps))",
                         busy ? "building now" : state == nil ? "no build yet" : "last build \(idle.shortDuration) ago", heap(process.command)]
                    .compactMap { $0 }.joined(separator: " · "),
                note: "Keeps your last build warm in memory. Stopped, the next Gradle build starts a new daemon and takes about 10–30 s longer once. Gradle itself stops idle daemons only after 3 hours.",
                footprint: total(processes), recommended: idle >= daemonIdleSuggestion && locked == nil,
                action: .terminate([process.identity]),
                badge: busy ? Badge(text: "Working", kind: .active) : Badge(text: "Idle \(idle.shortDuration)", kind: .info),
                lockedReason: locked, autoStoppable: true, processCount: processes.count))
        }
        items += gradle
        for process in table.all where process.command.contains("KotlinCompileDaemon") && !claimed.contains(process.pid) {
            let processes = claim(table.subtree(process.pid))
            let busy = processes.reduce(0) { $0 + $1.cpu } >= 5
            let locked = gradleBuilding ? "A Gradle build is running" : busy ? "Working right now" : nil
            let version = Version.first(in: process.command, pattern: #"kotlin-(?:compiler-embeddable|daemon)-(\d+\.\d+\.\d+[\w.-]*?)\.jar"#)
            items.append(ToolProcess(
                id: "kotlin-\(process.pid)-\(process.start)", group: .daemons,
                title: "Kotlin compile daemon" + (version.map { " \($0)" } ?? ""),
                detail: ["Used by Gradle builds", "running \(process.uptime(now).shortDuration)", heap(process.command)]
                    .compactMap { $0 }.joined(separator: " · "),
                note: "Compiles Kotlin for Gradle builds. Starts again on the next build, which takes a few seconds longer.",
                footprint: total(processes),
                // Only suggested together with the Gradle daemons it serves.
                recommended: locked == nil && gradle.allSatisfy(\.recommended),
                action: .terminate([process.identity]),
                badge: busy ? Badge(text: "Working", kind: .active) : nil,
                lockedReason: locked, autoStoppable: true, processCount: processes.count))
        }

        // Booted simulators: never suggested, you may be using one.
        for process in table.all where process.name == "launchd_sim" {
            let args = input.arguments(process.pid) ?? process.command.split(separator: " ").map(String.init)
            guard let arg = args.first(where: { $0.range(of: #"/(XCTest)?Devices/[0-9A-F-]{36}"#, options: .regularExpression) != nil }),
                  let range = arg.range(of: #"^.*/(XCTest)?Devices/[0-9A-F-]{36}"#, options: .regularExpression) else { continue }
            let deviceDir = String(arg[range])
            let udid = URL(fileURLWithPath: deviceDir).lastPathComponent
            let processes = claim(table.subtree(process.pid))
            let device = input.simulator(deviceDir)
            items.append(ToolProcess(
                id: "sim-\(udid)", group: .simulators, title: device?.name ?? "Simulator",
                detail: [device?.runtime, "booted \(process.uptime(now).shortDuration) ago"].compactMap { $0 }.joined(separator: " · "),
                note: "Apps running in it stop. Its apps and data stay; boot it again from Xcode or Simulator.",
                footprint: total(processes), action: .shutdownSimulator(udid), actionTitle: "Shut Down", badge: .running,
                lockedReason: xcodeBuilding ? "An Xcode build or test run is in progress" : nil, processCount: processes.count))
        }

        // Running emulators: never suggested either.
        for process in table.all where process.name.hasPrefix("qemu-system") {
            let args = input.arguments(process.pid) ?? process.command.split(separator: " ").map(String.init)
            let avd = args.firstIndex(of: "-avd").flatMap { args[safe: $0 + 1] }
                ?? args.first { $0.hasPrefix("@") && $0.count > 1 }.map { String($0.dropFirst()) }
            var processes = claim(table.subtree(process.pid))
            if let parent = table[process.ppid], parent.name == "emulator" { processes += claim([parent]) }
            items.append(ToolProcess(
                id: "emu-\(avd ?? String(process.pid))", group: .emulators, title: avd.map(input.avdName) ?? "Android emulator",
                detail: "running \(process.uptime(now).shortDuration)",
                note: "Apps running in it stop. Its data stays.",
                footprint: total(processes), action: .stopEmulator(avd: avd ?? "", process: process.identity), actionTitle: "Shut Down",
                badge: .running, lockedReason: gradleBuilding ? "A Gradle build may be installing or testing on it" : nil,
                processCount: processes.count))
        }

        // Claude Code sessions and what they started (MCP servers, language servers): shown, never touched.
        let sessions = table.all.filter(isClaudeCode).filter { session in
            !table.ancestors(session.pid).contains { table[$0].map(isClaudeCode) ?? false }
        }
        for session in sessions {
            let processes = claim(table.subtree(session.pid))
            guard !processes.isEmpty else { continue }
            let mcp = processes.filter { $0.pid != session.pid && $0.command.localizedCaseInsensitiveContains("mcp") }.count
            let folder = input.workingDirectory(session.pid)
            items.append(ToolProcess(
                id: "claude-\(session.pid)-\(session.start)", group: .claude,
                title: folder.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Claude Code session",
                detail: [folder.map { URL(fileURLWithPath: $0).tildePath }, mcp > 0 ? "\(mcp) MCP \(mcp == 1 ? "server" : "servers")" : nil,
                         "running \(session.uptime(now).shortDuration)"].compactMap { $0 }.joined(separator: " · "),
                note: "DevSpace never stops Claude Code. Type /exit in sessions you no longer use: their MCP servers stop with them.",
                footprint: total(processes), impact: .safe, folder: folder, processCount: processes.count))
        }

        // Docker Desktop / OrbStack, including their virtual machine when it's clearly theirs.
        let dockerApps = [("com.docker.docker", "Docker Desktop"), ("dev.kdrag0n.MacVirt", "OrbStack")]
        let vmApps: Set<String> = ["com.utmapp.UTM", "com.parallels.desktop.console", "com.vmware.fusion"]
        for (bundleID, label) in dockerApps {
            guard let app = input.apps.first(where: { $0.bundleID == bundleID }) else { continue }
            var processes = claim(table.all.filter { $0.pid == app.pid || $0.path.hasPrefix(app.bundlePath + "/") })
            let otherVMs = input.apps.contains { vmApps.contains($0.bundleID) || ($0.bundleID != bundleID && dockerApps.map(\.0).contains($0.bundleID)) }
                || table.all.contains { ["limactl", "colima", "tart", "container-apiserver"].contains($0.name) }
            if !otherVMs { processes += claim(table.all.filter { $0.name == "com.apple.Virtualization.VirtualMachine" }) }
            let containers = input.runningContainers()
            items.append(ToolProcess(
                id: "docker-\(bundleID)", group: .docker, title: label,
                detail: [containers.map { $0 == 0 ? "No containers running" : "\($0) \($0 == 1 ? "container" : "containers") running" },
                         otherVMs ? nil : "incl. its virtual machine"].compactMap { $0 }.joined(separator: " · "),
                note: containers == 0
                    ? "Nothing is running in it. Images, volumes and settings stay; it starts again when you open it."
                    : "Running containers stop. Images, volumes and settings stay.",
                footprint: total(processes), recommended: containers == 0, action: .quitApp(bundleID), actionTitle: "Quit",
                processCount: processes.count))
        }

        // Dev servers and scripts: forgotten ones (terminal closed long ago) are suggested; ones in an open terminal only listed.
        let protected = Set(table.ancestors(input.ownPID) + [input.ownPID])
        let candidates = table.all.filter {
            !claimed.contains($0.pid) && !protected.contains($0.pid) && isDevRuntime($0) && !input.launchdPIDs.contains($0.pid)
                && !knownDaemons.contains(where: $0.command.contains)
        }
        let candidateIDs = Set(candidates.map(\.pid))
        let ports = input.ports(candidates.map(\.pid))
        for root in candidates where !table.ancestors(root.pid).contains(where: candidateIDs.contains) {
            let tree = table.subtree(root.pid).filter { !claimed.contains($0.pid) && !protected.contains($0.pid) }
            let treePorts = Set(tree.flatMap { ports[$0.pid] ?? [] }).sorted()
            let orphan = root.ppid == 1
            guard orphan || !treePorts.isEmpty else { continue }
            let processes = claim(tree)
            let cpu = processes.reduce(0) { $0 + $1.cpu }
            let uptime = root.uptime(now)
            let forgotten = orphan && uptime >= forgottenAfter && cpu < 5
            let folder = input.workingDirectory(root.pid)
            items.append(ToolProcess(
                id: "dev-\(root.pid)-\(root.start)", group: .devServers, title: describe(root, args: input.arguments(root.pid)),
                detail: [folder.map { URL(fileURLWithPath: $0).tildePath },
                         treePorts.isEmpty ? nil : (treePorts.count == 1 ? "port " : "ports ") + treePorts.map(String.init).joined(separator: ", "),
                         "running \(uptime.shortDuration)"].compactMap { $0 }.joined(separator: " · "),
                note: orphan
                    ? "Its terminal was closed, but it kept running. Stop it, and start it again if you still need it."
                    : "Running in an open terminal or editor. Stop it here, or with Ctrl-C there.",
                footprint: total(processes), recommended: forgotten,
                action: .terminate(processes.reversed().map(\.identity)),
                badge: forgotten ? Badge(text: "Forgotten", kind: .warning) : orphan ? Badge(text: "Terminal closed", kind: .info) : nil,
                lockedReason: cpu >= 5 ? "Working right now (\(Int(cpu))% CPU)" : nil, folder: folder, processCount: processes.count))
        }

        // Xcode's background services after Xcode was closed.
        if !input.apps.contains(where: { $0.bundleID == "com.apple.dt.Xcode" }) {
            let lspInUse = table.all.contains { $0.name == "sourcekit-lsp" }
            let appPIDs = Set(input.apps.filter(\.regular).map(\.pid))
            let helpers = table.all.filter { process in
                process.ppid == 1 && !claimed.contains(process.pid) && !appPIDs.contains(process.pid)
                    && process.path.range(of: #"/Xcode[^/]*\.app/Contents/"#, options: .regularExpression) != nil
                    && !(lspInUse && process.name == "SourceKitService") // an editor or Claude Code still uses it
            }
            let processes = claim(helpers.flatMap { table.subtree($0.pid) })
            let size = total(processes)
            if size >= 50_000_000 {
                let names = Array(Set(helpers.map(\.name))).sorted()
                items.append(ToolProcess(
                    id: "xcode-helpers", group: .xcode, title: "Xcode background services",
                    detail: names.prefix(4).joined(separator: ", ") + (names.count > 4 ? " and \(names.count - 4) more" : ""),
                    note: "Xcode is closed, but these helpers stayed in memory. They start again when Xcode needs them.",
                    footprint: size, impact: .safe, recommended: size >= 200_000_000 && !xcodeBuilding,
                    action: .terminate(processes.reversed().map(\.identity)),
                    lockedReason: xcodeBuilding ? "An Xcode build is running" : nil, processCount: processes.count))
            }
        }

        // Open IDEs: listed so you see what they cost; quitting is up to you.
        for app in input.apps where isIDE(app.bundleID) {
            let processes = claim(table.all.filter { $0.pid == app.pid || $0.path.hasPrefix(app.bundlePath + "/") })
            guard !processes.isEmpty else { continue }
            let building = app.bundleID == "com.apple.dt.Xcode" ? xcodeBuilding
                : (app.bundleID.hasPrefix("com.google.android.studio") || app.bundleID.hasPrefix("com.jetbrains.")) && gradleBuilding
            items.append(ToolProcess(
                id: "app-\(app.bundleID)", group: .ides, title: app.name,
                detail: processes.count > 1 ? "\(processes.count) processes" : nil,
                note: "Quits normally: the app asks you to save unsaved work. Reopening it takes a moment.",
                footprint: total(processes), action: .quitApp(app.bundleID), actionTitle: "Quit",
                lockedReason: building ? "A build is running" : nil, processCount: processes.count))
        }

        return items
    }

    // MARK: Helpers

    /// Build daemons and process managers that are meant to run in the background.
    static let knownDaemons = ["pm2", "forever", "bazel", "bloop", "mvnd", "sbt-launch", "language-server", "languageserver", "lsp-server"]

    static func isDevRuntime(_ process: ProcInfo) -> Bool {
        let name = process.name.lowercased()
        let runtimes: Set<String> = ["node", "bun", "deno", "ruby", "php", "java", "dotnet", "python"]
        guard runtimes.contains(name) || name.hasPrefix("python3") else { return false }
        // Runtimes inside apps (Electron, IDE JBR) belong to the app. Python.framework's Python.app is the exception.
        return !process.path.contains(".app/Contents/") || name.hasPrefix("python")
    }

    static func isClaudeCode(_ process: ProcInfo) -> Bool {
        process.name == "claude" || process.path.contains("/claude/versions/") || process.command.contains("@anthropic-ai/claude-code")
            || process.command.split(separator: " ").first.map { ($0 as NSString).lastPathComponent == "claude" } == true
    }

    static func isIDE(_ bundleID: String) -> Bool {
        let ids: Set<String> = ["com.apple.dt.Xcode", "com.apple.dt.Devices", "com.apple.dt.Instruments", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92",
                                "com.exafunction.windsurf", "com.vscodium", "dev.zed.Zed", "dev.zed.Zed-Preview", "com.sublimetext.4"]
        return ids.contains(bundleID) || bundleID.hasPrefix("com.jetbrains.") || bundleID.hasPrefix("com.google.android.studio")
    }

    static func gradleVersion(_ command: String) -> String? {
        Version.first(in: command, pattern: #"gradle-(?:daemon-main|launcher)-(\d+(?:\.\d+)+(?:-[A-Za-z0-9.-]+?)?)\.jar"#)
            ?? Version.first(in: command, pattern: #"dists/gradle-(\d+(?:\.\d+)+(?:-[A-Za-z0-9.]+)?)-(?:bin|all)"#)
    }

    static func heap(_ command: String) -> String? {
        guard let value = Version.first(in: command, pattern: #"-Xmx(\d+[gGmM])"#), let number = Int(value.dropLast()) else { return nil }
        let gigabytes = value.last!.lowercased() == "g" ? Double(number) : Double(number) / 1024
        return gigabytes >= 1 ? "max \(Int(gigabytes)) GB" : "max \(number) MB"
    }

    static func starter(_ process: ProcInfo, _ table: ProcessTable, _ apps: [RunningApp]) -> String {
        guard process.ppid > 1, let parent = table[process.ppid] else { return "the command line" }
        if let app = apps.first(where: { $0.pid == parent.pid || parent.path.hasPrefix($0.bundlePath + "/") }) { return app.name }
        return parent.name
    }

    /// "astro preview", "npm run dev", "uvicorn main:app", "appium".
    static func describe(_ process: ProcInfo, args: [String]?) -> String {
        let args = args ?? process.command.split(separator: " ").map(String.init)
        let runtime = process.name.lowercased()
        /// A subcommand right after the script ("preview", "run dev"), skipping flags and their values.
        func firstWord(after index: Int) -> String? {
            var i = index + 1
            while i < args.count {
                let arg = args[i]
                if arg.hasPrefix("-") {
                    i += arg.contains("=") ? 1 : 2
                    continue
                }
                return !arg.contains("/") && arg.count <= 24 && arg.contains(where: \.isLetter) ? arg : nil
            }
            return nil
        }
        if runtime.hasPrefix("python"), let m = args.firstIndex(of: "-m"), let module = args[safe: m + 1] {
            return [module, firstWord(after: m + 1)].compactMap { $0 }.joined(separator: " ")
        }
        if runtime == "java" {
            if let jar = args.firstIndex(of: "-jar").flatMap({ args[safe: $0 + 1] }) { return (jar as NSString).lastPathComponent }
            if let main = args.dropFirst().first(where: { !$0.hasPrefix("-") && $0.contains(".") && !$0.contains("/") && !$0.contains(":") }) {
                return main.split(separator: ".").last.map(String.init) ?? main
            }
            return "java"
        }
        var index = args.indices.dropFirst().first { !args[$0].hasPrefix("-") }
        if let i = index, ["run", "task", "serve", "x", "exec"].contains(args[i]), runtime == "deno" || runtime == "bun" {
            index = args.indices.dropFirst(i + 1).first { !args[$0].hasPrefix("-") }
        }
        guard let scriptIndex = index else { return process.name }
        let script = args[scriptIndex]
        var name = ((script as NSString).lastPathComponent as NSString).deletingPathExtension
        if let range = script.range(of: "node_modules/", options: .backwards) {
            let parts = script[range.upperBound...].split(separator: "/")
            if let first = parts.first {
                name = first.hasPrefix("@") && parts.count > 1 ? "\(first)/\(parts[1])" : String(first)
                if name == ".bin", parts.count > 1 { name = String(parts[1]) }
            }
        }
        return [name, firstWord(after: scriptIndex)].compactMap { $0 }.joined(separator: " ")
    }
}

/// Reads a Gradle daemon's own busy/idle markers. Its log also gets health-check lines every few seconds,
/// so the file's modification date says nothing. Only new bytes are read on later calls.
enum GradleDaemonLog {
    struct State: Equatable {
        var busy: Bool
        var date: Date
    }

    private struct Cached {
        var state: State?
        var scannedTo: UInt64
    }

    private static var cache: [String: Cached] = [:]
    private static let lock = NSLock()
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        return formatter
    }()

    static func lastState(_ url: URL) -> State? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        lock.lock()
        let cached = cache[url.path]
        lock.unlock()
        // First look: the last 16 MB is plenty. Later: only what was appended.
        let start = cached.map { $0.scannedTo <= size ? $0.scannedTo : 0 } ?? (size > 16_000_000 ? size - 16_000_000 : 0)
        try? handle.seek(toOffset: start)
        let data = handle.readDataToEndOfFile()
        let state = parse(String(decoding: data, as: UTF8.self)) ?? (start > 0 ? cached?.state : nil)
        lock.lock()
        cache[url.path] = Cached(state: state, scannedTo: start + UInt64(data.count))
        lock.unlock()
        return state
    }

    /// The last "Marking the daemon as busy|idle" line.
    static func parse(_ text: String) -> State? {
        guard let marker = text.range(of: "Marking the daemon as ", options: .backwards) else { return nil }
        let lineStart = text[..<marker.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        let stamp = text[lineStart...].prefix(28)
        guard let date = formatter.date(from: String(stamp)) else { return nil }
        return State(busy: text[marker.upperBound...].hasPrefix("busy"), date: date)
    }
}
