import Darwin
import Foundation
import SwiftUI

/// A process, identified by pid and start time, so a reused pid is never mistaken for the process the user saw.
struct ProcessIdentity: Hashable {
    var pid: Int32
    var start: UInt64 // microseconds since 1970
}

struct ProcInfo {
    var pid: Int32
    var ppid: Int32
    var uid: UInt32
    var start: UInt64
    var cpu: Double
    var command: String
    var path: String
    var footprint: Int64

    var identity: ProcessIdentity { ProcessIdentity(pid: pid, start: start) }
    var name: String { (path as NSString).lastPathComponent }
    var startDate: Date { Date(timeIntervalSince1970: Double(start) / 1_000_000) }
    func uptime(_ now: Date) -> TimeInterval { now.timeIntervalSince(startDate) }
}

/// The current user's processes, with parent/child links.
struct ProcessTable {
    let byPID: [Int32: ProcInfo]
    let children: [Int32: [Int32]]

    init(_ processes: [ProcInfo]) {
        byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var kids: [Int32: [Int32]] = [:]
        for process in processes { kids[process.ppid, default: []].append(process.pid) }
        children = kids
    }

    var all: [ProcInfo] { byPID.values.sorted { $0.pid < $1.pid } }

    subscript(pid: Int32) -> ProcInfo? { byPID[pid] }

    /// The process and everything it started.
    func subtree(_ pid: Int32) -> [ProcInfo] {
        var result: [ProcInfo] = []
        var stack = [pid]
        var seen = Set<Int32>()
        while let next = stack.popLast() {
            guard seen.insert(next).inserted, let process = byPID[next] else { continue }
            result.append(process)
            stack += children[next] ?? []
        }
        return result
    }

    func ancestors(_ pid: Int32) -> [Int32] {
        var result: [Int32] = []
        var current = byPID[pid]?.ppid ?? 0
        while current > 1, !result.contains(current) {
            result.append(current)
            current = byPID[current]?.ppid ?? 0
        }
        return result
    }

    /// One `ps` call for arguments and CPU; pid, parent, start time and memory come from the kernel.
    static func take() -> ProcessTable {
        let me = getuid()
        var list: [ProcInfo] = []
        for line in Shell.run("/bin/ps", ["-axww", "-o", "pid=,uid=,pcpu=,command="]).output.split(separator: "\n") {
            var rest = Substring(line)
            func token() -> Substring {
                rest = rest.drop { $0 == " " }
                let end = rest.firstIndex(of: " ") ?? rest.endIndex
                defer { rest = rest[end...] }
                return rest[..<end]
            }
            guard let pid = Int32(token()), let uid = UInt32(token()), uid == me,
                  let info = ProcessControl.bsdInfo(pid), !info.zombie else { continue }
            let cpu = Double(token().replacingOccurrences(of: ",", with: ".")) ?? 0
            list.append(ProcInfo(
                pid: pid, ppid: info.ppid, uid: uid, start: info.start, cpu: cpu,
                command: String(rest.drop { $0 == " " }), path: ProcessControl.path(pid) ?? "",
                footprint: ProcessControl.footprint(pid) ?? 0))
        }
        return ProcessTable(list)
    }
}

/// Kernel lookups and the only place that sends signals.
enum ProcessControl {
    struct BSDInfo {
        var ppid: Int32
        var uid: UInt32
        var start: UInt64
        var zombie: Bool
    }

    static func bsdInfo(_ pid: Int32) -> BSDInfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return BSDInfo(ppid: Int32(bitPattern: info.pbi_ppid), uid: info.pbi_uid,
                       start: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec, zombie: info.pbi_status == 5 /* SZOMB */)
    }

    static func path(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    /// Memory the process is responsible for, including compressed and swapped pages (what Activity Monitor shows).
    static func footprint(_ pid: Int32) -> Int64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? Int64(info.ri_phys_footprint) : nil
    }

    static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
        return path.isEmpty || path == "/" ? nil : path
    }

    /// Exact arguments (paths with spaces intact), unlike the joined `ps` command line.
    static func arguments(_ pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = 4
        while index < size, buffer[index] != 0 { index += 1 } // executable path
        while index < size, buffer[index] == 0 { index += 1 } // padding
        var args: [String] = []
        var start = index
        while index < size, args.count < argc {
            if buffer[index] == 0 {
                args.append(String(decoding: buffer[start..<index], as: UTF8.self))
                start = index + 1
            }
            index += 1
        }
        return args
    }

    /// PIDs of launchd jobs (e.g. `brew services`): they are meant to keep running.
    static func launchdJobPIDs() -> Set<Int32> {
        Set(Shell.run("/bin/launchctl", ["list"], timeout: 5).output.split(separator: "\n").compactMap { line in
            Int32(line.split(separator: "\t").first ?? "")
        })
    }

    static func listeningPorts(_ pids: [Int32]) -> [Int32: [Int]] {
        guard !pids.isEmpty else { return [:] }
        let output = Shell.run("/usr/sbin/lsof", ["-nP", "-a", "-iTCP", "-sTCP:LISTEN", "-p", pids.map(String.init).joined(separator: ","), "-Fpn"],
                               timeout: 10).output
        var result: [Int32: [Int]] = [:]
        var current: Int32?
        for line in output.split(separator: "\n") {
            if line.hasPrefix("p") {
                current = Int32(line.dropFirst())
            } else if line.hasPrefix("n"), let pid = current, let port = Int(line.split(separator: ":").last ?? "") {
                if !(result[pid]?.contains(port) ?? false) { result[pid, default: []].append(port) }
            }
        }
        return result
    }

    static func isAlive(_ identity: ProcessIdentity) -> Bool {
        guard let info = bsdInfo(identity.pid) else { return false }
        return info.start == identity.start && !info.zombie
    }

    static func ancestorsOfSelf() -> Set<Int32> {
        var result = Set<Int32>()
        var current = getppid()
        while current > 1, result.insert(current).inserted {
            current = bsdInfo(current)?.ppid ?? 0
        }
        return result
    }

    /// Why DevSpace must not signal this process, or nil if it may.
    static func refusal(_ identity: ProcessIdentity) -> String? {
        guard identity.pid > 1 else { return "it's a system process" }
        guard identity.pid != getpid() else { return "it's DevSpace itself" }
        guard let info = bsdInfo(identity.pid), !info.zombie else { return "no longer running" }
        guard info.start == identity.start else { return "no longer running (another process now has its ID)" }
        guard info.uid == getuid() else { return "it belongs to another user" }
        if ancestorsOfSelf().contains(identity.pid) { return "DevSpace was started from it" }
        let path = self.path(identity.pid) ?? ""
        if ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/"].contains(where: path.hasPrefix) { return "it's part of macOS" }
        return nil
    }

    /// Polite stop: SIGTERM, then wait. Never SIGKILL: a process that ignores the request is left alone and reported.
    static func terminate(_ identities: [ProcessIdentity], timeout: TimeInterval = 8) -> [String] {
        var errors: [String] = []
        var sent: [ProcessIdentity] = []
        for identity in identities {
            if let reason = refusal(identity) {
                if !reason.hasPrefix("no longer running") { errors.append("refused to stop process \(identity.pid): \(reason)") }
                continue
            }
            if kill(identity.pid, SIGTERM) == 0 {
                sent.append(identity)
            } else {
                errors.append("process \(identity.pid): \(String(cString: strerror(errno)))")
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, sent.contains(where: isAlive) { Thread.sleep(forTimeInterval: 0.2) }
        for identity in sent where isAlive(identity) {
            errors.append("process \(identity.pid) didn't stop within \(Int(timeout)) s, so it was left running")
        }
        return errors
    }
}

// MARK: - System memory

struct MemoryStats: Equatable {
    enum Pressure: Int {
        case normal = 1, warning = 2, critical = 4

        var title: String {
            switch self {
            case .normal: "Normal"
            case .warning: "Elevated"
            case .critical: "High"
            }
        }

        var color: Color {
            switch self {
            case .normal: .green
            case .warning: .orange
            case .critical: .red
            }
        }
    }

    var total: Int64
    /// App memory + wired + compressed, like Activity Monitor's "Memory Used".
    var used: Int64
    var compressed: Int64
    var swapUsed: Int64
    var pressure: Pressure

    static func current() -> MemoryStats {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        let page = Int64(vm_kernel_page_size)
        let app = result == KERN_SUCCESS ? (Int64(stats.internal_page_count) - Int64(stats.purgeable_count)) * page : 0
        let wired = Int64(stats.wire_count) * page
        let compressed = Int64(stats.compressor_page_count) * page

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)

        var level: Int32 = 1
        var levelSize = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &levelSize, nil, 0)

        return MemoryStats(
            total: Int64(ProcessInfo.processInfo.physicalMemory), used: max(0, app) + wired + compressed, compressed: compressed,
            swapUsed: Int64(swap.xsu_used), pressure: Pressure(rawValue: Int(level)) ?? .normal)
    }
}

extension TimeInterval {
    /// "<1 min", "12 min", "3 h", "2 days"
    var shortDuration: String {
        let seconds = Int(max(0, self))
        if seconds < 60 { return "<1 min" }
        if seconds < 3600 { return "\(seconds / 60) min" }
        if seconds < 86400 { return "\(seconds / 3600) h" }
        let days = seconds / 86400
        return days == 1 ? "1 day" : "\(days) days"
    }
}
