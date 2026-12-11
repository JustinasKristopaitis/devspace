import Foundation

enum XcodeScanner {
    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        derivedData(ctx) + deviceSupport(ctx) + archives(ctx) + misc(ctx)
    }

    // MARK: DerivedData

    private static func derivedData(_ ctx: ScanContext) -> [CleanItem] {
        let root = ctx.url("Library/Developer/Xcode/DerivedData")
        var items: [CleanItem] = []
        let shared: [String: (String, String, Impact)] = [
            "ModuleCache.noindex": ("Module cache", "Shared by all projects. Rebuilt during the next build of any project.", .rebuild),
            "SDKExplicitPrecompiledModules": ("Precompiled SDK modules", "Shared by all projects. Rebuilt during the next build.", .rebuild),
            "CompilationCache.noindex": ("Compilation cache", "Shared by all projects. Rebuilt during the next build.", .rebuild),
            "SymbolCache.noindex": ("Symbol cache", "Debug symbol cache. Recreated when needed.", .safe),
            "SDKStatCaches.noindex": ("SDK stat cache", "Tiny lookup cache. Recreated instantly.", .safe),
        ]

        for dir in FS.directories(root) {
            let name = dir.lastPathComponent
            if let (title, note, impact) = shared[name] {
                items.append(CleanItem(
                    id: "dd-shared-\(name)", category: .xcode, group: "DerivedData · shared caches",
                    title: title, detail: dir.tildePath, note: note, impact: impact,
                    recommended: impact == .safe, action: .remove([dir]), sizeURLs: [dir],
                    revealURL: dir, blockers: [.xcodeBuild]))
                continue
            }

            let info = FS.plist(dir.appendingPathComponent("info.plist"))
            let workspace = (info?["WorkspacePath"] as? String).map { URL(fileURLWithPath: $0) }
            let lastUsed = (info?["LastAccessedDate"] as? Date) ?? FS.modified(dir)
            let project = name.split(separator: "-").dropLast().joined(separator: "-")
            let projectName = project.isEmpty ? name : project
            let group = "DerivedData · \(projectName)"
            let orphan = workspace.map { !FS.exists($0) } ?? false

            if orphan || ctx.isStale(lastUsed) || workspace == nil {
                let reason = orphan
                    ? "The project no longer exists at \(workspace!.tildePath)."
                    : "Not opened in Xcode for over \(ctx.staleDays) days. Its next build will be a clean build."
                items.append(CleanItem(
                    id: "dd-\(name)", category: .xcode, group: group, groupDetail: workspace?.tildePath,
                    title: "Entire build folder", detail: dir.tildePath, note: reason,
                    impact: orphan ? .safe : .rebuild, recommended: true,
                    action: .remove([dir]), sizeURLs: [dir], lastUsed: lastUsed, revealURL: dir, blockers: [.xcodeBuild]))
                continue
            }

            let parts: [(String, String, String, Impact, Bool)] = [
                ("Logs", "Build & test logs", "Old build logs and result bundles. Nothing to rebuild.", .safe, true),
                ("Index.noindex", "Code index", "Builds are not affected. Xcode re-indexes in the background, so search and autocomplete are slow for a few minutes.", .rebuild, false),
                ("Build", "Build products & intermediates", "The next build of this project is a full clean build.", .rebuild, false),
                ("SourcePackages", "Swift package checkouts", "Packages are fetched again and rebuilt on the next build.", .rebuild, false),
            ]
            for (sub, title, note, impact, rec) in parts {
                let url = dir.appendingPathComponent(sub)
                guard FS.exists(url) else { continue }
                items.append(CleanItem(
                    id: "dd-\(name)-\(sub)", category: .xcode, group: group, groupDetail: workspace?.tildePath,
                    title: title, detail: "Last opened \(lastUsed?.relative ?? "unknown")", note: note,
                    impact: impact, recommended: rec, action: .remove([url]), sizeURLs: [url],
                    lastUsed: lastUsed, revealURL: url, blockers: [.xcodeBuild], badge: Badge.recency(lastUsed)))
            }
        }
        return items
    }

    // MARK: Device support

    private static func deviceSupport(_ ctx: ScanContext) -> [CleanItem] {
        var items: [CleanItem] = []
        let base = ctx.url("Library/Developer/Xcode")
        for platformDir in FS.directories(base) where platformDir.lastPathComponent.hasSuffix("DeviceSupport") {
            let entries = FS.directories(platformDir)
            let versioned = entries.map { ($0, versionOf($0.lastPathComponent)) }
            let newest = Version.newest(versioned.compactMap(\.1))
            for (dir, version) in versioned {
                let old = version != nil && newest != nil && Version.compare(version!, newest!) == .orderedAscending
                let note = old
                    ? "Symbols for an older OS version (newest here: \(newest!)). Your device has probably been updated."
                    : "Symbols for the newest OS version. If deleted, Xcode copies them again (5–10 min) when this device connects."
                items.append(CleanItem(
                    id: "ds-\(dir.path)", category: .xcode, group: platformDir.lastPathComponent,
                    title: dir.lastPathComponent, detail: "Added \(FS.modified(dir)?.relative ?? "")",
                    note: note, impact: old ? .safe : .rebuild, recommended: old,
                    action: .remove([dir]), sizeURLs: [dir], lastUsed: FS.modified(dir), revealURL: dir))
            }
        }
        return items
    }

    /// "iPhone15,2 27.0.1 (24A446)" → "27.0.1"
    private static func versionOf(_ name: String) -> String? {
        Version.first(in: name, pattern: #"(?:^|\s)(\d+(?:\.\d+)+)(?:\s|$)"#)
    }

    // MARK: Archives

    private static func archives(_ ctx: ScanContext) -> [CleanItem] {
        let root = ctx.url("Library/Developer/Xcode/Archives")
        var items: [CleanItem] = []
        for day in FS.directories(root) {
            for archive in FS.children(day) where archive.pathExtension == "xcarchive" {
                let info = FS.plist(archive.appendingPathComponent("Info.plist"))
                let name = (info?["Name"] as? String) ?? archive.deletingPathExtension().lastPathComponent
                let props = info?["ApplicationProperties"] as? [String: Any]
                let version = [props?["CFBundleShortVersionString"], props?["CFBundleVersion"]]
                    .compactMap { $0 as? String }.joined(separator: " · ")
                let date = (info?["CreationDate"] as? Date) ?? FS.modified(archive)
                items.append(CleanItem(
                    id: "archive-\(archive.path)", category: .xcode, group: "Archives",
                    title: "\(name) \(version)".trimmingCharacters(in: .whitespaces),
                    detail: date.map { "Archived \($0.formatted(date: .abbreviated, time: .shortened))" },
                    note: "Contains the dSYMs needed to symbolicate crashes. Delete only if they were uploaded to App Store Connect / Crashlytics.",
                    impact: .data, recommended: false, action: .remove([archive]), sizeURLs: [archive],
                    lastUsed: date, revealURL: archive))
            }
        }
        return items
    }

    // MARK: Misc

    private static func misc(_ ctx: ScanContext) -> [CleanItem] {
        let entries: [(String, String, String, String, Impact, Bool, Set<Blocker>)] = [
            ("Library/Caches/com.apple.dt.Xcode", "Xcode app cache", "Xcode", "Download and UI caches. Recreated automatically.", .safe, true, [.xcode]),
            ("Library/Developer/Xcode/DocumentationCache", "Documentation cache", "Xcode", "Downloaded docs index. Re-downloaded when you open documentation.", .safe, true, [.xcode]),
            ("Library/Developer/Xcode/iOS Device Logs", "Device logs", "Xcode", "Logs pulled from connected devices.", .safe, true, []),
            ("Library/Developer/Xcode/UserData/Previews", "SwiftUI preview simulators", "Xcode", "Preview devices and their builds. Recreated the next time you open a preview, so the first preview is slower.", .rebuild, false, [.xcode]),
            ("Library/Developer/XCTestDevices", "Test device clones", "Xcode", "Clones made for parallel testing. Recreated when tests run in parallel.", .safe, true, []),
            ("Library/Caches/org.swift.swiftpm", "SwiftPM repository cache", "Package managers", "Shared package clones. Packages are fetched from the network again on the next resolve.", .rebuild, false, []),
            ("Library/Caches/CocoaPods", "CocoaPods cache", "Package managers", "Pods are downloaded again on the next `pod install`.", .rebuild, false, []),
            ("Library/Caches/org.carthage.CarthageKit", "Carthage cache", "Package managers", "Downloaded again on the next `carthage bootstrap`.", .rebuild, false, []),
        ]
        return entries.compactMap { rel, title, group, note, impact, rec, blockers in
            let url = ctx.url(rel)
            guard FS.exists(url) else { return nil }
            return CleanItem(
                id: "xc-\(rel)", category: .xcode, group: group, title: title, detail: url.tildePath,
                note: note, impact: impact, recommended: rec, action: .remove([url]), sizeURLs: [url],
                revealURL: url, blockers: blockers)
        }
    }
}
