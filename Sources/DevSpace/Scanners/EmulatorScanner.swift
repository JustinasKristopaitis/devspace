import Foundation

enum EmulatorScanner {
    struct AVD {
        var dir: URL
        var ini: URL
        var name: String
        var systemImage: String?
        var lastUsed: Date?
    }

    static func avdHome(_ ctx: ScanContext) -> URL {
        if let custom = ProcessInfo.processInfo.environment["ANDROID_AVD_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        return ctx.url(".android/avd")
    }

    static func avds(_ ctx: ScanContext) -> [AVD] {
        let home = avdHome(ctx)
        return FS.directories(home).filter { $0.pathExtension == "avd" }.map { dir in
            let config = FS.read(dir.appendingPathComponent("config.ini")) ?? ""
            let display = Version.first(in: config, pattern: #"avd\.ini\.displayname\s*=\s*(.+)"#)
            let image = Version.first(in: config, pattern: #"image\.sysdir\.1\s*=\s*(.+)"#)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let id = dir.deletingPathExtension().lastPathComponent
            let used = [dir.appendingPathComponent("userdata-qemu.img.qcow2"), dir.appendingPathComponent("userdata-qemu.img")]
                .compactMap(FS.modified).max()
            return AVD(dir: dir, ini: home.appendingPathComponent("\(id).ini"), name: display ?? id, systemImage: image, lastUsed: used)
        }
    }

    static func systemImagesInUse(_ ctx: ScanContext) -> Set<String> {
        Set(avds(ctx).compactMap(\.systemImage))
    }

    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        var items: [CleanItem] = []
        let running = ctx.processes.runningAVDs
        for avd in avds(ctx) {
            let id = avd.dir.lastPathComponent
            let avdID = avd.dir.deletingPathExtension().lastPathComponent
            let isRunning = running.contains(avdID)
            let group = "\(avd.name)"
            let lastUsed = isRunning ? "Running now" : avd.lastUsed.map { "Last used \($0.relative)" }
            let badge = isRunning ? Badge.running : Badge.recency(avd.lastUsed)
            let locked = isRunning ? "Running now. Close the emulator first." : nil
            let before = items.count
            defer {
                for i in before..<items.count {
                    items[i].badge = badge
                    items[i].lockedReason = locked
                    items[i].blockers = []
                }
            }

            let snapshots = avd.dir.appendingPathComponent("snapshots")
            if FS.exists(snapshots) {
                items.append(CleanItem(
                    id: "avd-snap-\(id)", category: .emulators, group: group, groupDetail: avd.systemImage,
                    title: "Quick Boot snapshots", detail: lastUsed,
                    note: "Saved RAM state. The next start is a cold boot (about a minute); apps and data stay.",
                    impact: .rebuild, recommended: !isRunning && ctx.isStale(avd.lastUsed),
                    action: .remove(FS.children(snapshots, includeHidden: true)), sizeURLs: [snapshots],
                    lastUsed: avd.lastUsed, revealURL: snapshots, blockers: [.emulator],
                    countsInTotal: false, parentID: "avd-delete-\(id)"))
            }

            let wipeFiles = ["userdata-qemu.img.qcow2", "userdata-qemu.img", "cache.img.qcow2", "cache.img",
                             "encryptionkey.img.qcow2", "encryptionkey.img", "sdcard.img.qcow2"]
                .map { avd.dir.appendingPathComponent($0) }
                .filter(FS.exists)
            if !wipeFiles.isEmpty {
                items.append(CleanItem(
                    id: "avd-wipe-\(id)", category: .emulators, group: group, groupDetail: avd.systemImage,
                    title: "Wipe data (factory reset)", detail: lastUsed,
                    note: "Same as “Wipe Data” in Device Manager: installed apps, accounts and files are removed. The emulator stays.",
                    impact: .data, recommended: false,
                    action: .remove(wipeFiles + FS.children(snapshots, includeHidden: true)), sizeURLs: wipeFiles,
                    lastUsed: avd.lastUsed, revealURL: avd.dir, blockers: [.emulator],
                    countsInTotal: false, parentID: "avd-delete-\(id)"))
            }

            items.append(CleanItem(
                id: "avd-delete-\(id)", category: .emulators, group: group, groupDetail: avd.systemImage,
                title: "Delete emulator", detail: avd.dir.tildePath,
                note: "Removes this virtual device completely. Create it again in Device Manager.",
                impact: .data, recommended: false,
                action: .remove([avd.dir, avd.ini]), sizeURLs: [avd.dir],
                lastUsed: avd.lastUsed, revealURL: avd.dir, blockers: [.emulator]))
        }
        return items
    }
}
