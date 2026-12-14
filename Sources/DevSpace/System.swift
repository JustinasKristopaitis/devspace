import AppKit
import Darwin
import Foundation

enum Shell {
    struct Result {
        var status: Int32
        var output: String
        var error: String
    }

    @discardableResult
    static func run(_ executable: String, _ args: [String], timeout: TimeInterval = 600) -> Result {
        let process = Process()
        if executable.hasPrefix("/") {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [executable] + args
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "")
        process.environment = env
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice

        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            outData = out.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        do {
            try process.run()
        } catch {
            return Result(status: -1, output: "", error: error.localizedDescription)
        }
        if group.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
        }
        process.waitUntilExit()
        return Result(
            status: process.terminationStatus,
            output: String(decoding: outData, as: UTF8.self),
            error: String(decoding: errData, as: UTF8.self)
        )
    }

    static func runAsync(_ executable: String, _ args: [String], timeout: TimeInterval = 600) async -> Result {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: run(executable, args, timeout: timeout))
            }
        }
    }

    /// Absolute path of a tool, looking in the usual install locations. Never relies on the app's PATH.
    static func which(_ tool: String, extra: [String] = []) -> String? {
        let home = NSHomeDirectory()
        let candidates = extra + ["/usr/bin/\(tool)", "/opt/homebrew/bin/\(tool)", "/usr/local/bin/\(tool)", "\(home)/.local/bin/\(tool)"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

enum Tool {
    static let xcrun = "/usr/bin/xcrun"
    static var xcodeInstalled: Bool { FileManager.default.isExecutableFile(atPath: xcrun) && Shell.run(xcrun, ["--find", "simctl"]).status == 0 }
}

// MARK: - Sizes

/// Allocated size on disk, computed in-process with `getattrlistbulk` (1.5–3× faster than `du`, no process per folder).
enum DiskUsage {
    static func allocatedSize(_ url: URL) -> Int64 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return 0 }
        if (info.st_mode & S_IFMT) != S_IFDIR { return Int64(info.st_blocks) * 512 }
        return directorySize(url.path)
    }

    private static func directorySize(_ root: String) -> Int64 {
        var total: Int64 = 0
        var stack = [root]
        var attrs = attrlist()
        attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attrs.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
        attrs.fileattr = attrgroup_t(ATTR_FILE_ALLOCSIZE)
        let bufferSize = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }

        while let dir = stack.popLast() {
            let fd = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            while true {
                let count = getattrlistbulk(fd, &attrs, buffer, bufferSize, 0)
                guard count > 0 else { break }
                var entry = buffer
                for _ in 0..<count {
                    let length = entry.load(as: UInt32.self)
                    var field = entry + 4
                    let returned = field.loadUnaligned(as: attribute_set_t.self)
                    field += MemoryLayout<attribute_set_t>.size
                    var name = ""
                    if returned.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 {
                        let ref = field.loadUnaligned(as: attrreference_t.self)
                        name = String(cString: (field + Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                        field += MemoryLayout<attrreference_t>.size
                    }
                    var type: UInt32 = 0
                    if returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 {
                        type = field.loadUnaligned(as: UInt32.self)
                        field += MemoryLayout<fsobj_type_t>.size
                    }
                    if type == VDIR.rawValue {
                        stack.append(dir + "/" + name)
                    } else if returned.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 {
                        total += field.loadUnaligned(as: off_t.self)
                    }
                    entry += Int(length)
                }
            }
        }
        return total
    }
}

/// Measures several items in parallel, a few at a time so the disk isn't thrashed.
actor Sizer {
    static let shared = Sizer()
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let limit = 6

    func size(of urls: [URL]) async -> Int64 {
        guard !urls.isEmpty else { return 0 }
        await acquire()
        defer { release() }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: urls.reduce(0) { $0 + DiskUsage.allocatedSize($1) })
            }
        }
    }

    private func acquire() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            running -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

struct DiskInfo: Equatable {
    var total: Int64
    var free: Int64
    var freeWithPurgeable: Int64

    var used: Int64 { total - free }
    var purgeable: Int64 { max(0, freeWithPurgeable - free) }

    static func current() -> DiskInfo {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
        ]
        let values = try? url.resourceValues(forKeys: keys)
        let total = Int64(values?.volumeTotalCapacity ?? 0)
        let free = Int64(values?.volumeAvailableCapacity ?? 0)
        let important = values?.volumeAvailableCapacityForImportantUsage ?? free
        return DiskInfo(total: total, free: free, freeWithPurgeable: max(free, important))
    }
}

// MARK: - What's running

/// One `ps` call, answered many ways. Cheap enough to take right before every clean.
struct ProcessSnapshot {
    struct Entry {
        var cpu: Double
        var command: String
        var executable: String
    }

    let entries: [Entry]
    let bundleIDs: Set<String>

    static func take() -> ProcessSnapshot {
        let output = Shell.run("/bin/ps", ["-axww", "-o", "pcpu=,command="]).output
        let entries = output.split(separator: "\n").compactMap { line -> Entry? in
            let trimmed = line.drop { $0 == " " }
            guard let space = trimmed.firstIndex(of: " "), let cpu = Double(trimmed[..<space].replacingOccurrences(of: ",", with: ".")) else { return nil }
            let command = String(trimmed[space...].drop { $0 == " " })
            let executable = command.split(separator: " ").first.map { URL(fileURLWithPath: String($0)).lastPathComponent } ?? ""
            return Entry(cpu: cpu, command: command, executable: executable)
        }
        let apps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return ProcessSnapshot(entries: entries, bundleIDs: apps)
    }

    /// Compilers or xcodebuild working on something in DerivedData.
    var xcodeBuilding: Bool {
        let compilers: Set<String> = ["swift-frontend", "swift-driver", "swiftc", "clang", "clang++", "ld", "ibtool", "actool", "xcodebuild"]
        return entries.contains { compilers.contains($0.executable) && ($0.executable == "xcodebuild" || $0.command.contains("/DerivedData/")) }
    }

    var gradleDaemonsRunning: Bool {
        entries.contains { $0.command.contains("GradleDaemon") || $0.command.contains("KotlinCompileDaemon") }
    }

    /// A Gradle build is running: a `gradlew` client is alive, or the daemons are busy.
    var gradleBuilding: Bool {
        if entries.contains(where: { $0.command.contains("org.gradle.wrapper.GradleWrapperMain") || $0.command.contains("org.gradle.launcher.GradleMain") }) {
            return true
        }
        let daemonCPU = entries.filter { $0.command.contains("GradleDaemon") || $0.command.contains("KotlinCompileDaemon") }.reduce(0) { $0 + $1.cpu }
        return daemonCPU > 25
    }

    var emulatorRunning: Bool {
        entries.contains { $0.executable.hasPrefix("qemu-system") }
    }

    /// AVD ids (folder name without .avd) of emulators that are running right now.
    var runningAVDs: Set<String> {
        var ids = Set<String>()
        for entry in entries where entry.executable.hasPrefix("qemu-system") || entry.executable == "emulator" {
            let args = entry.command.split(separator: " ").map(String.init)
            for (i, arg) in args.enumerated() {
                if arg == "-avd", i + 1 < args.count { ids.insert(args[i + 1]) }
                if arg.hasPrefix("@"), arg.count > 1 { ids.insert(String(arg.dropFirst())) }
            }
        }
        return ids
    }

    func isActive(_ blocker: Blocker) -> Bool {
        switch blocker.kind {
        case .app(let ids): return !bundleIDs.isDisjoint(with: ids)
        case .emulator: return emulatorRunning
        case .activity:
            if blocker == .xcodeBuild { return xcodeBuilding }
            if blocker == .gradleBuild { return gradleBuilding }
            return false
        case .process(let marker):
            return entries.contains { $0.command.contains(marker) }
        }
    }
}

enum Running {
    static func activeBlockers(among needed: Set<Blocker>) -> Set<Blocker> {
        guard !needed.isEmpty else { return [] }
        let snapshot = ProcessSnapshot.take()
        return needed.filter(snapshot.isActive)
    }

    static func quit(_ blocker: Blocker) {
        switch blocker.kind {
        case .app(let ids):
            for app in NSWorkspace.shared.runningApplications where ids.contains(app.bundleIdentifier ?? "") {
                app.terminate()
            }
        case .emulator:
            // Ask nicely first: adb saves state, qemu SIGTERM also shuts down cleanly.
            if let adb = Shell.which("adb", extra: [NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb"]) {
                for line in Shell.run(adb, ["devices"]).output.split(separator: "\n") where line.hasPrefix("emulator-") {
                    let serial = String(line.split(separator: "\t").first ?? "")
                    Shell.run(adb, ["-s", serial, "emu", "kill"], timeout: 10)
                }
            } else {
                Shell.run("/usr/bin/pkill", ["-f", "qemu-system"])
            }
        case .activity, .process:
            break
        }
    }

    /// Stops Gradle and Kotlin daemons. Only call when no build is running (see `ProcessSnapshot.gradleBuilding`).
    static func stopIdleGradleDaemons() {
        Shell.run("/usr/bin/pkill", ["-f", "GradleDaemon"])
        Shell.run("/usr/bin/pkill", ["-f", "KotlinCompileDaemon"])
    }
}

enum AppLocator {
    /// Conservative: an app counts as installed if Launch Services knows it, it's running,
    /// or an .app with one of these names is in /Applications or ~/Applications.
    static func isInstalled(_ bundleIDs: [String], appNames: [String] = []) -> Bool {
        if bundleIDs.contains(where: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }) { return true }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if !running.isDisjoint(with: bundleIDs) { return true }
        let folders = ["/Applications", NSHomeDirectory() + "/Applications", "/Applications/Utilities"]
        return appNames.contains { name in folders.contains { FileManager.default.fileExists(atPath: "\($0)/\(name).app") } }
    }

    /// "Not installed" also requires that nobody touched the data recently, so a mis-detected app is never treated as a leftover.
    static func isLeftover(bundleIDs: [String], appNames: [String], data: [URL], staleDate: Date) -> Bool {
        guard !isInstalled(bundleIDs, appNames: appNames) else { return false }
        let lastTouched = data.flatMap { [$0, $0.appendingPathComponent("logs")] }.compactMap(FS.modified).max()
        return (lastTouched ?? .distantPast) < staleDate
    }
}
