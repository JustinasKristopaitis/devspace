import Foundation

/// Runs the scanners. Shared by the app, `--dump` and the pre-flight check before every clean.
enum ScanEngine {
    struct Options {
        var staleDays: Int
        var repoRoots: [URL]
        var customFolders: [CustomFolder]
        var categories: Set<Category>
        var excludedIDs: Set<String>
        var oldDays = 90
    }

    static func scanner(for category: Category) -> (ScanContext) -> [CleanItem] {
        switch category {
        case .xcode: XcodeScanner.scan
        case .simulators: SimulatorScanner.scan
        case .android: AndroidScanner.scan
        case .emulators: EmulatorScanner.scan
        case .editors: EditorScanner.scan
        case .docker: DockerScanner.scan
        case .toolchains: ToolchainScanner.scan
        case .runtimes: RuntimeScanner.scan
        case .claude: ClaudeScanner.scan
        case .appCaches: AppCacheScanner.scan
        case .repos: RepoScanner.scan
        case .other: OtherScanner.scan
        case .apps: AppsScanner.scan
        case .files: FilesScanner.scan
        }
    }

    static func context(_ options: Options) -> ScanContext {
        // Repos are needed for the Repositories list and to know which Gradle/Kotlin/Node/Ruby… versions are in use.
        let needsRepos = !options.categories.isDisjoint(with: [.repos, .android, .runtimes])
        let repos = needsRepos ? RepoScanner.findRepos(roots: options.repoRoots) : []
        var ctx = ScanContext(home: FileManager.default.homeDirectoryForCurrentUser, staleDays: options.staleDays, repos: repos)
        ctx.processes = ProcessSnapshot.take()
        ctx.customFolders = options.customFolders
        ctx.oldDays = options.oldDays
        return ctx
    }

    /// Finds items (without measuring them), in parallel per category.
    static func run(_ options: Options) async -> [CleanItem] {
        let ctx = await background { context(options) }
        let found = await withTaskGroup(of: [CleanItem].self) { group in
            for category in options.categories {
                group.addTask { await background { scanner(for: category)(ctx) } }
            }
            var all: [CleanItem] = []
            for await batch in group { all += batch }
            return all
        }
        return postProcess(found, excluded: options.excludedIDs)
    }

    /// Rules that apply to every scanner.
    static func postProcess(_ items: [CleanItem], excluded: Set<String>) -> [CleanItem] {
        var seen = Set<String>()
        return items.compactMap { item in
            guard seen.insert(item.id).inserted else { return nil }
            var item = item
            // Never stop Gradle daemons in the middle of a build.
            if item.stopsGradle { item.blockers.insert(.gradleBuild) }
            item.excluded = excluded.contains(item.id)
            return item
        }
    }

    /// Sum for summaries. Parts of another item (e.g. "Wipe data" inside "Delete emulator") count only when the whole isn't listed;
    /// info-only items (e.g. Docker's disk image while Docker is stopped) never count.
    static func total(_ items: [CleanItem]) -> Int64 {
        let ids = Set(items.map(\.id))
        return items.reduce(0) { sum, item in
            if !item.countsInTotal && (item.parentID.map(ids.contains) ?? true) { return sum }
            return sum + item.size
        }
    }

    static func background<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }
}

// MARK: - Persistence

enum AppFiles {
    static var support: URL {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/DevSpace")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var logFile: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DevSpace")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cleanup.log")
    }
}

/// Last measured sizes, so the app shows numbers instantly on launch while it measures again.
enum SizeCache {
    private static var file: URL { AppFiles.support.appendingPathComponent("sizes.json") }

    static func load() -> [String: Int64] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: Int64].self, from: data)) ?? [:]
    }

    static func save(_ sizes: [String: Int64]) {
        try? JSONEncoder().encode(sizes).write(to: file, options: .atomic)
    }
}

struct CleanRecord: Codable, Hashable {
    var date: Date
    var freed: Int64
    var items: Int
    var automatic: Bool
}

enum CleanHistory {
    private static var file: URL { AppFiles.support.appendingPathComponent("history.json") }

    static func load() -> [CleanRecord] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([CleanRecord].self, from: data)) ?? []
    }

    static func append(_ record: CleanRecord) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let records = Array((load() + [record]).suffix(500))
        try? encoder.encode(records).write(to: file, options: .atomic)
    }

    /// Human-readable audit trail: what was deleted, when, and why it was allowed.
    static func log(_ items: [CleanItem], outcome: Cleaner.Outcome, freed: Int64, automatic: Bool) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        var lines = ["", "=== \(stamp) \(automatic ? "automatic " : "")clean: \(items.count) items, freed \(freed.formattedBytes)"]
        for item in items {
            lines.append("[\(item.impact.title)] \(item.category.title) › \(item.group ?? "") › \(item.title) (\(item.size.formattedBytes))")
            for path in item.action.paths.prefix(200) { lines.append("    rm \(path.path)") }
            if item.action.paths.count > 200 { lines.append("    … and \(item.action.paths.count - 200) more") }
            for command in item.action.commandLines { lines.append("    $ \(command)") }
        }
        lines += outcome.skipped.map { "  skipped: \($0)" } + outcome.failures.map { "  failed: \($0)" }
        write(lines)
    }

    static func write(_ lines: [String]) {
        let text = lines.joined(separator: "\n") + "\n"
        if let handle = try? FileHandle(forWritingTo: AppFiles.logFile) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? text.write(to: AppFiles.logFile, atomically: true, encoding: .utf8)
        }
    }
}
