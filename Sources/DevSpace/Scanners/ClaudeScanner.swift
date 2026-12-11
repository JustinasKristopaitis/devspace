import Foundation

enum ClaudeScanner {
    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        desktop(ctx) + code(ctx)
    }

    // MARK: Claude desktop app

    private static func desktop(_ ctx: ScanContext) -> [CleanItem] {
        let support = ctx.url("Library/Application Support/Claude")
        var items: [CleanItem] = []

        let cacheNames = ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "GraphiteDawnCache",
                          "GPUPersistentCache", "Shared Dictionary", "Crashpad", "sentry", "fcache"]
        var cacheURLs = cacheNames.map { support.appendingPathComponent($0) }.filter(FS.exists)
        cacheURLs += [ctx.url("Library/Caches/com.anthropic.claudefordesktop"),
                      ctx.url("Library/Caches/com.anthropic.claudefordesktop.ShipIt"),
                      ctx.url("Library/Logs/Claude")].filter(FS.exists)
        if !cacheURLs.isEmpty {
            items.append(CleanItem(
                id: "claude-desktop-cache", category: .claude, group: "Claude app",
                title: "App caches & logs", detail: "Web caches, GPU shader caches, crash reports",
                note: "Recreated automatically. You stay signed in and keep your chats.",
                impact: .safe, recommended: true, action: .remove(cacheURLs), sizeURLs: cacheURLs,
                revealURL: support, blockers: [.claude]))
        }

        let vm = support.appendingPathComponent("vm_bundles")
        if FS.exists(vm) {
            items.append(CleanItem(
                id: "claude-vm", category: .claude, group: "Claude app",
                title: "Virtual machine image", detail: vm.tildePath,
                note: "The sandbox VM used for agent tasks. Downloaded again (several GB) the next time it's needed.",
                impact: .rebuild, recommended: false, action: .remove([vm]), sizeURLs: [vm],
                lastUsed: FS.modified(vm), revealURL: vm, blockers: [.claude]))
        }

        let builds = support.appendingPathComponent("simulator-builds")
        for dir in FS.directories(builds) {
            let lastUsed = FS.modified(dir.appendingPathComponent("DerivedData")) ?? FS.modified(dir)
            let stale = ctx.isStale(lastUsed)
            items.append(CleanItem(
                id: "claude-simbuild-\(dir.lastPathComponent)", category: .claude, group: "Claude app · simulator builds",
                title: "Build folder \(dir.lastPathComponent.prefix(8))", detail: lastUsed.map { "Last built \($0.relative)" },
                note: "Xcode DerivedData from app previews Claude built. The next preview build starts from scratch.",
                impact: .rebuild, recommended: stale, action: .remove([dir]), sizeURLs: [dir],
                lastUsed: lastUsed, revealURL: dir, blockers: [.claude], badge: Badge.recency(lastUsed)))
        }
        return items
    }

    // MARK: Claude Code (CLI)

    private static func code(_ ctx: ScanContext) -> [CleanItem] {
        var items: [CleanItem] = []

        let cliCache = ctx.url("Library/Caches/claude-cli-nodejs")
        if FS.exists(cliCache) {
            items.append(CleanItem(
                id: "claude-cli-logs", category: .claude, group: "Claude Code",
                title: "MCP & debug logs", detail: cliCache.tildePath,
                note: "Per-project log files written by Claude Code. Nothing depends on them.",
                impact: .safe, recommended: true, action: .remove(FS.children(cliCache, includeHidden: true)),
                sizeURLs: [cliCache], revealURL: cliCache))
        }

        let versionsDir = ctx.url(".local/share/claude/versions")
        let versions = FS.children(versionsDir)
        let current = (try? FileManager.default.destinationOfSymbolicLink(atPath: ctx.url(".local/bin/claude").path))
            .map { URL(fileURLWithPath: $0).lastPathComponent }
        let newest = Version.newest(versions.map(\.lastPathComponent))
        let old = versions.filter { $0.lastPathComponent != current && $0.lastPathComponent != newest }
        if !old.isEmpty {
            items.append(CleanItem(
                id: "claude-old-versions", category: .claude, group: "Claude Code",
                title: "Old Claude Code versions (\(old.count))",
                detail: "Keeping \(current ?? newest ?? "the current version")",
                note: "Previous builds kept by the auto-updater.",
                impact: .safe, recommended: true, action: .remove(old), sizeURLs: old, revealURL: versionsDir))
        }

        let dotClaude = ctx.url(".claude")
        for (name, title, note) in [("debug", "Debug logs", "Written when running with --debug."),
                                    ("shell-snapshots", "Shell snapshots", "Temporary shell environment snapshots."),
                                    ("paste-cache", "Paste cache", "Large pasted texts from past sessions.")] {
            let url = dotClaude.appendingPathComponent(name)
            guard FS.exists(url) else { continue }
            items.append(CleanItem(
                id: "claude-\(name)", category: .claude, group: "Claude Code", title: title, detail: url.tildePath,
                note: note, impact: .safe, recommended: true, action: .remove(FS.children(url, includeHidden: true)),
                sizeURLs: [url], revealURL: url))
        }

        let projects = dotClaude.appendingPathComponent("projects")
        let cutoff = Calendar.current.date(byAdding: .day, value: -max(30, ctx.staleDays), to: Date())!
        var oldSessions: [URL] = []
        for project in FS.directories(projects) {
            for entry in FS.children(project) {
                // Only transcripts (<uuid>.jsonl) and their <uuid>/ folders. Never memory/ or anything else.
                let name = entry.deletingPathExtension().lastPathComponent
                let isSession = UUID(uuidString: name) != nil && (entry.pathExtension == "jsonl" || (entry.pathExtension.isEmpty && FS.isDirectory(entry)))
                guard isSession, let modified = latestModification(entry), modified < cutoff else { continue }
                oldSessions.append(entry)
            }
        }
        if !oldSessions.isEmpty {
            items.append(CleanItem(
                id: "claude-old-sessions", category: .claude, group: "Claude Code",
                title: "Sessions older than \(max(30, ctx.staleDays)) days (\(oldSessions.count) files)",
                detail: projects.tildePath,
                note: "Old conversation transcripts. You can no longer /resume them. Memory and settings are not touched.",
                impact: .data, recommended: false, action: .remove(oldSessions), sizeURLs: oldSessions, revealURL: projects))
        }
        return items
    }

    private static func latestModification(_ url: URL) -> Date? {
        guard FS.isDirectory(url) else { return FS.modified(url) }
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey]) else { return FS.modified(url) }
        var latest = FS.modified(url)
        for case let file as URL in enumerator {
            if let date = FS.modified(file), date > (latest ?? .distantPast) { latest = date }
        }
        return latest
    }
}
