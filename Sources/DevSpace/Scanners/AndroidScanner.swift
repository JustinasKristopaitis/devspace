import Foundation

enum AndroidScanner {
    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        gradle(ctx) + kotlinNative(ctx) + ides(ctx) + sdk(ctx) + misc(ctx)
    }

    // MARK: Gradle

    private static func gradle(_ ctx: ScanContext) -> [CleanItem] {
        let home = ctx.gradleHome
        let caches = home.appendingPathComponent("caches")
        var items: [CleanItem] = []
        var inUse = ctx.gradleVersionsInUse
        let cacheVersions = FS.directories(caches).map(\.lastPathComponent).filter { $0.first?.isNumber == true }
        if inUse.isEmpty, let newest = Version.newest(cacheVersions) { inUse = [newest] }
        let inUseText = inUse.isEmpty ? "" : " Your repos use \(inUse.sorted().joined(separator: ", "))."

        let active = ctx.gradleVersionsInUse.isEmpty ? inUse : ctx.gradleVersionsInActiveRepos
        func describe(_ version: String, what: String) -> (String, Impact, Bool) {
            let users = ctx.repoNames(usingGradle: version)
            if active.contains(version) {
                return ("Used by \(users.isEmpty ? "your newest setup" : users.joined(separator: ", ")). Deleting forces a slow first build/sync.", .rebuild, false)
            }
            if inUse.contains(version) {
                return ("Only used by repos you haven't touched in \(ctx.staleDays)+ days (\(users.joined(separator: ", "))). \(what)", .rebuild, true)
            }
            return ("No repo uses Gradle \(version) anymore.\(inUseText)", .safe, true)
        }

        for dir in FS.directories(caches) {
            let name = dir.lastPathComponent
            if name.first?.isNumber == true {
                let (note, impact, rec) = describe(name, what: "Recreated if you build them again.")
                items.append(gradleItem("gradle-cache-\(name)", "Gradle \(name) caches", dir, note, impact, rec))
            }
        }
        let shared: [(String, String, String)] = [
            ("modules-2", "Downloaded dependencies", "Every library is downloaded again on the next sync. Can take a long time."),
            ("build-cache-1", "Local build cache", "Task outputs reused between builds. The next builds are slower until it refills."),
        ]
        for (name, title, note) in shared {
            let dir = caches.appendingPathComponent(name)
            if FS.exists(dir) { items.append(gradleItem("gradle-\(name)", title, dir, note, .rebuild, false)) }
        }
        for dir in FS.directories(caches) where ["transforms-", "jars-"].contains(where: dir.lastPathComponent.hasPrefix) {
            items.append(gradleItem("gradle-\(dir.lastPathComponent)", "Shared \(dir.lastPathComponent)", dir, "Recreated on the next build, so that build is slower.", .rebuild, false))
        }

        for dist in FS.directories(home.appendingPathComponent("wrapper/dists")) {
            let version = Version.first(in: dist.lastPathComponent, pattern: #"gradle-(.+)-(?:bin|all)"#) ?? dist.lastPathComponent
            let (note, impact, rec) = describe(version, what: "The wrapper downloads it again if needed.")
            items.append(gradleItem("gradle-dist-\(dist.lastPathComponent)", "Gradle \(version) distribution", dist, note, impact, rec))
        }

        let daemons = home.appendingPathComponent("daemon")
        var logFiles: [URL] = []
        for dir in FS.directories(daemons) {
            if inUse.contains(dir.lastPathComponent) {
                logFiles += FS.children(dir, includeHidden: true).filter { $0.pathExtension == "log" }
            } else {
                logFiles.append(dir)
            }
        }
        if !logFiles.isEmpty {
            items.append(gradleItem("gradle-daemon-logs", "Daemon logs", daemons, "Gradle daemon logs and folders of old versions.", .safe, true, urls: logFiles))
        }
        return items
    }

    private static func gradleItem(_ id: String, _ title: String, _ url: URL, _ note: String, _ impact: Impact, _ rec: Bool, urls: [URL]? = nil) -> CleanItem {
        CleanItem(
            id: id, category: .android, group: "Gradle", title: title, detail: url.tildePath, note: note,
            impact: impact, recommended: rec, action: .remove(urls ?? [url]), sizeURLs: urls ?? [url],
            revealURL: url, stopsGradle: true)
    }

    // MARK: Kotlin/Native

    private static func kotlinNative(_ ctx: ScanContext) -> [CleanItem] {
        let konan = ctx.url(".konan")
        let prebuilt = FS.directories(konan).filter { $0.lastPathComponent.hasPrefix("kotlin-native-prebuilt") }
        let versions = prebuilt.compactMap { Version.first(in: $0.lastPathComponent, pattern: #"-(\d+\.\d+\.\d+[\w.-]*)$"#) }
        var keep = ctx.kotlinVersionsInUse
        if keep.isEmpty, let newest = Version.newest(versions) { keep = [newest] }
        var items: [CleanItem] = []
        for dir in prebuilt {
            let version = Version.first(in: dir.lastPathComponent, pattern: #"-(\d+\.\d+\.\d+[\w.-]*)$"#) ?? ""
            let used = keep.contains(version)
            items.append(CleanItem(
                id: "konan-\(dir.lastPathComponent)", category: .android, group: "Kotlin/Native (KMP)",
                title: "Kotlin/Native \(version)", detail: dir.tildePath,
                note: used ? "Used by your projects. Downloaded again (~500 MB) on the next iOS build." : "No repo uses Kotlin \(version) anymore.",
                impact: used ? .rebuild : .safe, recommended: !used, action: .remove([dir]), sizeURLs: [dir],
                revealURL: dir, stopsGradle: true))
        }
        for (name, title, note) in [("dependencies", "Native toolchain dependencies", "LLVM and sysroots. Downloaded again on the next iOS build."),
                                    ("cache", "Kotlin/Native cache", "Precompiled platform libraries. Rebuilt on the next build.")] {
            let dir = konan.appendingPathComponent(name)
            guard FS.exists(dir) else { continue }
            items.append(CleanItem(
                id: "konan-\(name)", category: .android, group: "Kotlin/Native (KMP)", title: title, detail: dir.tildePath,
                note: note, impact: .rebuild, recommended: false, action: .remove([dir]), sizeURLs: [dir],
                revealURL: dir, stopsGradle: true))
        }
        return items
    }

    // MARK: Android Studio

    private static func ides(_ ctx: ScanContext) -> [CleanItem] {
        EditorScanner.versionedIDEFolders(ctx, vendorFolder: "Google", category: .android)
    }

    // MARK: SDK

    private static func sdk(_ ctx: ScanContext) -> [CleanItem] {
        guard let sdk = ctx.androidSDK else { return [] }
        var items: [CleanItem] = []
        let used = EmulatorScanner.systemImagesInUse(ctx)
        let images = sdk.appendingPathComponent("system-images")
        for api in FS.directories(images) {
            for tag in FS.directories(api) {
                for abi in FS.directories(tag) {
                    let rel = "system-images/\(api.lastPathComponent)/\(tag.lastPathComponent)/\(abi.lastPathComponent)"
                    let inUse = used.contains(rel)
                    items.append(CleanItem(
                        id: "sysimg-\(rel)", category: .android, group: "Android SDK",
                        title: "System image \(api.lastPathComponent) · \(tag.lastPathComponent)",
                        detail: abi.tildePath,
                        note: inUse ? "Used by one of your emulators: it will stop booting." : "No emulator uses this image. Download it again in SDK Manager if needed.",
                        impact: inUse ? .data : .safe, recommended: !inUse,
                        action: .remove([abi]), sizeURLs: [abi], revealURL: abi,
                        // Only an emulator built on this image can have it open.
                        blockers: inUse ? [.emulator] : []))
                }
            }
        }
        for folder in ["ndk", "build-tools"] {
            let dirs = FS.directories(sdk.appendingPathComponent(folder))
            let newest = Version.newest(dirs.map(\.lastPathComponent))
            for dir in dirs where dir.lastPathComponent != newest {
                items.append(CleanItem(
                    id: "sdk-\(folder)-\(dir.lastPathComponent)", category: .android, group: "Android SDK",
                    title: "\(folder == "ndk" ? "NDK" : "Build tools") \(dir.lastPathComponent)", detail: dir.tildePath,
                    note: "Older version. Projects that pin it download it again automatically on the next build.",
                    impact: .rebuild, recommended: false, action: .remove([dir]), sizeURLs: [dir], revealURL: dir))
            }
        }
        return items
    }

    private static func misc(_ ctx: ScanContext) -> [CleanItem] {
        let entries: [(String, String, String, Impact, Bool)] = [
            (".android/cache", "Android tools cache", "SDK manager download cache.", .safe, true),
        ]
        return entries.compactMap { rel, title, note, impact, rec in
            let url = ctx.url(rel)
            guard FS.exists(url) else { return nil }
            return CleanItem(
                id: "android-\(rel)", category: .android, group: "Other", title: title, detail: url.tildePath,
                note: note, impact: impact, recommended: rec, action: .remove([url]), sizeURLs: [url], revealURL: url)
        }
    }
}
