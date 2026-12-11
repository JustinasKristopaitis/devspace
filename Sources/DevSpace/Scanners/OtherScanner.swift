import Foundation

enum OtherScanner {
    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        homebrew(ctx) + heapDumps(ctx) + trash(ctx) + custom(ctx)
    }

    /// Java heap dumps: Android Studio, IntelliJ and Gradle write several GB when they run out of memory or crash,
    /// into the home folder, the project or the daemon's folder, and nothing ever removes them.
    static func heapDumps(_ ctx: ScanContext) -> [CleanItem] {
        let gradleDaemons = FS.directories(ctx.gradleHome.appendingPathComponent("daemon"), includeHidden: true)
        var files = Set<URL>()
        for dir in [ctx.home, ctx.url("Desktop")] + gradleDaemons + ctx.repos.map(\.url) {
            files.formUnion(FS.children(dir).filter { $0.pathExtension.lowercased() == "hprof" })
        }
        // Spotlight finds them anywhere else in the home folder.
        let found = Shell.run("/usr/bin/mdfind", ["-onlyin", ctx.home.path, "kMDItemFSName == \"*.hprof\"c"], timeout: 15).output
        files.formUnion(found.split(separator: "\n").map { URL(fileURLWithPath: String($0)) })
        return files.compactMap { url -> CleanItem? in
            guard Cleaner.isHeapDumpFile(url.path), let date = FS.modified(url) else { return nil }
            return CleanItem(
                id: "heapdump-\(url.path)", category: .other, group: "Crash heap dumps", title: url.lastPathComponent,
                detail: "\(url.deletingLastPathComponent().tildePath) · written \(date.relative)",
                note: "A Java memory dump written when Android Studio, IntelliJ or Gradle ran out of memory. "
                    + "Only useful to attach to a bug report; nothing reads it again.",
                impact: .safe, recommended: ctx.isStale(date), action: .remove([url]), sizeURLs: [url], lastUsed: date, revealURL: url)
        }
    }

    private static func homebrew(_ ctx: ScanContext) -> [CleanItem] {
        guard let brew = Shell.which("brew") else { return [] }
        let cache = URL(fileURLWithPath: Shell.run(brew, ["--cache"], timeout: 20).output.trimmingCharacters(in: .whitespacesAndNewlines))
        guard FS.exists(cache) else { return [] }
        return [CleanItem(
            id: "brew", category: .other, group: "Homebrew", title: "Homebrew downloads & old versions",
            detail: cache.tildePath, note: "Runs `brew cleanup --prune=all`. Installed packages keep working.",
            impact: .safe, recommended: true, action: .command(brew, ["cleanup", "--prune=all", "-s"]),
            sizeURLs: [cache], revealURL: cache)]
    }

    private static func trash(_ ctx: ScanContext) -> [CleanItem] {
        let trash = ctx.url(".Trash")
        let trashed = FS.children(trash, includeHidden: true).filter { $0.lastPathComponent != ".DS_Store" }
        guard !trashed.isEmpty else { return [] }
        return [CleanItem(
            id: "trash", category: .other, group: "Finder", title: "Empty Trash (\(trashed.count) items)",
            detail: trash.tildePath, note: "Files in the Trash still take up space until it's emptied. They can't be restored afterwards.",
            impact: .data, recommended: false, action: .remove(trashed), sizeURLs: trashed, revealURL: trash)]
    }

    /// Folders the user added in Settings. Their contents are deleted; the folder itself stays.
    private static func custom(_ ctx: ScanContext) -> [CleanItem] {
        ctx.customFolders.compactMap { folder in
            let url = URL(fileURLWithPath: folder.path)
            guard FS.isDirectory(url) else { return nil }
            let problem = CustomFolder.problem(url)
            return CleanItem(
                id: "custom-\(folder.path)", category: .other, group: "Your folders", title: url.lastPathComponent,
                detail: url.tildePath, note: "Added by you in Settings. Its contents are deleted; the folder stays.",
                impact: folder.impact, recommended: folder.impact == .safe && problem == nil,
                action: problem == nil ? .remove(FS.children(url, includeHidden: true)) : .remove([]),
                sizeURLs: [url], revealURL: url, lockedReason: problem)
        }
    }
}
