import Foundation

/// Docker Desktop / OrbStack / Colima through the `docker` CLI. Sizes come from `docker system df`.
enum DockerScanner {
    struct DiskUsageRow: Equatable {
        var type: String
        var size: Int64
        var reclaimable: Int64
        var total: Int
        var active: Int
    }

    static func cli(home: String) -> String? {
        Shell.which("docker", extra: [
            "\(home)/.docker/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker",
            "\(home)/.orbstack/bin/docker", "/Applications/OrbStack.app/Contents/MacOS/xbin/docker",
        ])
    }

    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        guard let docker = cli(home: ctx.home.path) else { return leftovers(ctx) }

        let result = Shell.run(docker, ["system", "df", "--format", "{{json .}}"], timeout: 20)
        guard result.status == 0 else { return notRunning(ctx) }
        let rows = parse(result.output)
        func row(_ type: String) -> DiskUsageRow? { rows.first { $0.type == type } }

        var items: [CleanItem] = []
        let group = "Docker"
        let detail = "Docker gives freed space back to macOS within a few minutes."
        func item(_ id: String, _ title: String, _ note: String, _ impact: Impact, _ rec: Bool, _ args: [String], _ bytes: Int64,
                  parent: String? = nil) -> CleanItem {
            CleanItem(id: "docker-\(id)", category: .docker, group: group, groupDetail: detail, title: title,
                      detail: "docker " + args.joined(separator: " "), note: note, impact: impact, recommended: rec,
                      action: .command(docker, args), bytes: bytes, countsInTotal: parent == nil, parentID: parent)
        }

        if let cache = row("Build Cache"), cache.reclaimable > 0 {
            items.append(item("buildcache", "Build cache", "Layers cached by `docker build`. The next image builds are slower.",
                              .rebuild, false, ["builder", "prune", "-f"], cache.reclaimable))
        }
        if let images = row("Images"), images.reclaimable > 0 {
            items.append(item("images-unused", "Unused images (\(images.total - images.active) of \(images.total))",
                              "Images no container uses. Pulled or built again when you need them.",
                              .rebuild, false, ["image", "prune", "-a", "-f"], images.reclaimable))
            let dangling = danglingImagesSize(docker)
            if dangling > 0 {
                items.append(item("images-dangling", "Dangling images", "Untagged layers left over from rebuilds. Nothing uses them.",
                                  .safe, true, ["image", "prune", "-f"], dangling, parent: "docker-images-unused"))
            }
        }
        if let containers = row("Containers"), containers.reclaimable > 0 {
            items.append(item("containers", "Stopped containers (\(containers.total - containers.active))",
                              "Their file changes are lost. Images and volumes stay.",
                              .data, false, ["container", "prune", "-f"], containers.reclaimable))
        }
        if let volumes = row("Local Volumes"), volumes.reclaimable > 0 {
            items.append(item("volumes", "Unused volumes (\(volumes.total - volumes.active))",
                              "Volumes no container uses, often local databases. Their data is gone for good.",
                              .data, false, ["volume", "prune", "-a", "-f"], volumes.reclaimable))
        }
        return items
    }

    /// Parses `docker system df --format '{{json .}}'` lines.
    static func parse(_ output: String) -> [DiskUsageRow] {
        output.split(separator: "\n").compactMap { line in
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = json["Type"] as? String else { return nil }
            func number(_ key: String) -> Int { Int("\(json[key] ?? "0")") ?? 0 }
            return DiskUsageRow(
                type: type,
                size: bytes(json["Size"] as? String ?? ""),
                reclaimable: bytes(json["Reclaimable"] as? String ?? ""),
                total: number("TotalCount"), active: number("Active"))
        }
    }

    /// "1.234GB (45%)" → 1_234_000_000. Docker uses decimal units.
    static func bytes(_ text: String) -> Int64 {
        guard let value = Version.first(in: text, pattern: #"([\d.]+)"#).flatMap(Double.init) else { return 0 }
        let unit = Version.first(in: text, pattern: #"[\d.]+\s*([kKMGTP]?B)"#)?.uppercased() ?? "B"
        let multiplier: Double = switch unit {
        case "KB": 1e3
        case "MB": 1e6
        case "GB": 1e9
        case "TB": 1e12
        case "PB": 1e15
        default: 1
        }
        return Int64(value * multiplier)
    }

    private static func danglingImagesSize(_ docker: String) -> Int64 {
        Shell.run(docker, ["images", "-f", "dangling=true", "--format", "{{.Size}}"], timeout: 15).output
            .split(separator: "\n").reduce(0) { $0 + bytes(String($1)) }
    }

    /// Docker isn't running: show where its disk image is so the space isn't a mystery.
    private static func notRunning(_ ctx: ScanContext) -> [CleanItem] {
        let raw = ctx.url("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
        guard FS.exists(raw) else { return [] }
        return [CleanItem(
            id: "docker-vm-disk", category: .docker, group: "Docker", title: "Docker Desktop disk image",
            detail: raw.tildePath, note: "Holds all images, containers, volumes and build cache.",
            impact: .data, recommended: false, action: .remove([]), sizeURLs: [raw], revealURL: raw,
            badge: Badge(text: "Docker not running", kind: .info),
            lockedReason: "Start Docker Desktop and rescan to see what can be pruned.", countsInTotal: false)]
    }

    /// Docker Desktop was uninstalled but its VM disk is still there.
    private static func leftovers(_ ctx: ScanContext) -> [CleanItem] {
        let container = ctx.url("Library/Containers/com.docker.docker")
        guard FS.exists(container),
              AppLocator.isLeftover(bundleIDs: ["com.docker.docker"], appNames: ["Docker"], data: [container], staleDate: ctx.staleDate)
        else { return [] }
        let data = container.appendingPathComponent("Data")
        return [CleanItem(
            id: "docker-leftover", category: .docker, group: "Docker", groupDetail: "Not installed",
            title: "Docker Desktop data", detail: data.tildePath,
            note: "Docker Desktop isn't installed anymore. This is its VM disk with all images, containers and volumes.",
            impact: .data, recommended: false, action: .remove([data]), sizeURLs: [data], revealURL: container,
            badge: Badge(text: "Not installed", kind: .warning))]
    }
}
