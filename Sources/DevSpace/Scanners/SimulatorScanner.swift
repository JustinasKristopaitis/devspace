import Foundation

enum SimulatorScanner {
    struct Device {
        var udid: String
        var name: String
        var runtime: String
        var available: Bool
        var booted: Bool
        var dataPath: URL
        var lastBooted: Date?
        var deviceDir: URL { dataPath.deletingLastPathComponent() }
    }

    struct Runtime {
        var id: String
        var identifier: String
        var platform: String
        var version: String
        var build: String
        var bytes: Int64
        var lastUsed: Date?
        var deletable: Bool
    }

    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        guard Tool.xcodeInstalled else { return [] }
        let devices = loadDevices()
        let runtimes = loadRuntimes()
        let bootedRuntimes = Set(devices.filter(\.booted).map(\.runtime))
        let bootedNames = devices.filter(\.booted).map(\.name)
        return deviceItems(ctx, devices)
            + runtimeItems(ctx, runtimes, booted: bootedRuntimes)
            + dyldItems(runtimes, bootedRuntimes: bootedRuntimes)
            + logItems(ctx, bootedNames: bootedNames)
    }

    // MARK: Devices

    private static func deviceItems(_ ctx: ScanContext, _ devices: [Device]) -> [CleanItem] {
        var items: [CleanItem] = []

        let unavailable = devices.filter { !$0.available }
        if !unavailable.isEmpty {
            items.append(CleanItem(
                id: "sim-unavailable", category: .simulators, group: "Simulators",
                title: "Unavailable simulators (\(unavailable.count))",
                detail: "Their iOS runtime is no longer installed",
                note: "These can't be booted anymore. Removing them has no side effects.",
                impact: .safe, recommended: true,
                action: .command(Tool.xcrun, ["simctl", "delete", "unavailable"]),
                sizeURLs: unavailable.map(\.deviceDir)))
        }

        let idle = devices.filter { $0.available && !$0.booted }
        var cacheURLs: [URL] = []
        for device in idle {
            cacheURLs += FS.children(device.dataPath.appendingPathComponent("Library/Caches"), includeHidden: true)
            cacheURLs += FS.children(device.dataPath.appendingPathComponent("tmp"), includeHidden: true)
            for app in FS.directories(device.dataPath.appendingPathComponent("Containers/Data/Application")) {
                cacheURLs += FS.children(app.appendingPathComponent("Library/Caches"), includeHidden: true)
                cacheURLs += FS.children(app.appendingPathComponent("tmp"), includeHidden: true)
            }
        }
        if !cacheURLs.isEmpty {
            items.append(CleanItem(
                id: "sim-caches", category: .simulators, group: "Simulators",
                title: "Caches & temp files in all simulators",
                detail: "\(idle.count) shut-down simulators · running ones are always skipped",
                note: "System and app caches inside simulators. Apps and their data stay installed.",
                impact: .safe, recommended: true, action: .remove(cacheURLs), sizeURLs: cacheURLs))
        }

        for device in devices where device.available {
            let lastUsed = device.lastBooted ?? FS.modified(device.dataPath)
            let detail = device.booted
                ? "Running now"
                : lastUsed.map { "Last used \($0.relative)" } ?? "Never booted"
            items.append(CleanItem(
                id: "sim-erase-\(device.udid)", category: .simulators, group: "Erase simulator",
                title: "\(device.name) · \(device.runtime)",
                detail: detail + " · \(device.udid.prefix(8))",
                note: "Removes installed apps and their data; the simulator stays. Xcode reinstalls your app on next run.",
                impact: .data, recommended: false,
                action: .sequence([
                    .command(Tool.xcrun, ["simctl", "shutdown", device.udid]),
                    .command(Tool.xcrun, ["simctl", "erase", device.udid]),
                ]),
                sizeURLs: [device.dataPath], lastUsed: lastUsed, revealURL: device.deviceDir,
                badge: device.booted ? .running : Badge.recency(lastUsed),
                lockedReason: device.booted ? "Running now. Shut it down to erase it." : nil))
        }
        return items
    }

    // MARK: Runtimes

    private static func runtimeItems(_ ctx: ScanContext, _ runtimes: [Runtime], booted: Set<String>) -> [CleanItem] {
        let newestByPlatform = Dictionary(grouping: runtimes, by: \.platform).mapValues { Version.newest($0.map(\.version)) }
        return runtimes.filter(\.deletable).map { runtime in
            let inUse = booted.contains("\(runtime.platform) \(runtime.version)")
            let isNewest = newestByPlatform[runtime.platform] == runtime.version
            let unused = runtime.lastUsed == nil || ctx.isStale(runtime.lastUsed)
            let recommended = !isNewest && unused
            var note = "Download again in Xcode ▸ Settings ▸ Components if you need this OS version. Simulators that use it become unavailable."
            if isNewest { note = "Newest runtime for this platform: you most likely need it. " + note }
            return CleanItem(
                id: "runtime-\(runtime.id)", category: .simulators, group: "Simulator runtimes",
                title: "\(runtime.platform) \(runtime.version) (\(runtime.build))",
                detail: runtime.lastUsed.map { "Last used \($0.relative)" } ?? "No recorded use",
                note: note, impact: .rebuild, recommended: recommended,
                action: .command(Tool.xcrun, ["simctl", "runtime", "delete", runtime.id]),
                bytes: runtime.bytes, lastUsed: runtime.lastUsed,
                badge: inUse ? Badge(text: "Simulator running", kind: .active) : Badge.recency(runtime.lastUsed),
                lockedReason: inUse ? "A simulator on this runtime is running." : nil)
        }
    }

    /// Simulator dyld caches live in /Library and are owned by root.
    private static func dyldItems(_ runtimes: [Runtime], bootedRuntimes: Set<String>) -> [CleanItem] {
        let root = URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Caches/dyld")
        let installed = Set(runtimes.map { "\($0.identifier).\($0.build)" })
        let hostBuild = Shell.run("/usr/bin/sw_vers", ["-buildVersion"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        var items: [CleanItem] = []
        for hostDir in FS.directories(root) {
            let currentHost = hostDir.lastPathComponent == hostBuild
            for cache in FS.directories(hostDir) {
                let stale = !currentHost || !installed.contains(cache.lastPathComponent)
                let label = cache.lastPathComponent.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
                let runtimeName = prettyRuntime(cache.lastPathComponent.split(separator: ".").dropLast().joined(separator: "."))
                let inUse = !stale && bootedRuntimes.contains(runtimeName)
                items.append(CleanItem(
                    id: "dyld-\(cache.path)", category: .simulators, group: "Simulator dyld caches",
                    title: label, detail: cache.path,
                    note: stale
                        ? "Left over from an older macOS or a removed runtime. Not used anymore."
                        : "Rebuilt on the next simulator boot, so the first boot takes 1–2 min longer.",
                    impact: stale ? .safe : .rebuild, recommended: stale,
                    action: .adminRemove([cache]), sizeURLs: [cache], revealURL: cache,
                    badge: inUse ? Badge(text: "Simulator running", kind: .active) : nil,
                    lockedReason: inUse ? "A simulator on this runtime is running." : nil))
            }
        }
        return items
    }

    private static func logItems(_ ctx: ScanContext, bootedNames: [String]) -> [CleanItem] {
        [("Library/Logs/CoreSimulator", "Simulator logs"), ("Library/Developer/CoreSimulator/Caches", "CoreSimulator caches")]
            .compactMap { rel, title in
                let url = ctx.url(rel)
                guard FS.exists(url) else { return nil }
                return CleanItem(
                    id: "sim-\(rel)", category: .simulators, group: "Simulators", title: title, detail: url.tildePath,
                    note: "Logs and caches. Recreated automatically.", impact: .safe, recommended: true,
                    action: .remove(FS.children(url, includeHidden: true)), sizeURLs: [url], revealURL: url)
            }
    }

    // MARK: simctl

    private static func loadDevices() -> [Device] {
        let result = Shell.run(Tool.xcrun, ["simctl", "list", "devices", "-j"])
        guard let json = try? JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any],
              let byRuntime = json["devices"] as? [String: [[String: Any]]] else { return [] }
        let iso = ISO8601DateFormatter()
        return byRuntime.flatMap { runtimeKey, list in
            list.compactMap { d -> Device? in
                guard let udid = d["udid"] as? String, let dataPath = d["dataPath"] as? String else { return nil }
                return Device(
                    udid: udid, name: d["name"] as? String ?? udid,
                    runtime: prettyRuntime(runtimeKey), available: d["isAvailable"] as? Bool ?? false,
                    booted: (d["state"] as? String) == "Booted", dataPath: URL(fileURLWithPath: dataPath),
                    lastBooted: (d["lastBootedAt"] as? String).flatMap(iso.date(from:)))
            }
        }
    }

    private static func loadRuntimes() -> [Runtime] {
        let result = Shell.run(Tool.xcrun, ["simctl", "runtime", "list", "-j"])
        guard let json = try? JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: [String: Any]] else { return [] }
        let iso = ISO8601DateFormatter()
        return json.values.compactMap { r in
            guard let id = r["identifier"] as? String else { return nil }
            let identifier = r["runtimeIdentifier"] as? String ?? ""
            return Runtime(
                id: id, identifier: identifier, platform: prettyRuntime(identifier).split(separator: " ").first.map(String.init) ?? "",
                version: r["version"] as? String ?? "", build: r["build"] as? String ?? "",
                bytes: (r["sizeBytes"] as? NSNumber)?.int64Value ?? 0,
                lastUsed: (r["lastUsedAt"] as? String).flatMap(iso.date(from:)),
                deletable: r["deletable"] as? Bool ?? false)
        }
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-27-1" → "iOS 27.1"
    private static func prettyRuntime(_ key: String) -> String {
        let last = key.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
        let parts = last.split(separator: "-")
        guard let platform = parts.first else { return last }
        return "\(platform) \(parts.dropFirst().joined(separator: "."))"
    }
}
