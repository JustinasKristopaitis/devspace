import Foundation

/// `DevSpace --dump [--repos] [--stale-days N] [--old-days N] [--only xcode,editors] [--paths] [--details]`: prints what would be offered. Read-only.
enum DumpCommand {
    static func run() -> Never {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { args[safe: $0 + 1] } }
        let defaults = UserDefaults.standard
        let staleDays = value("--stale-days").flatMap(Int.init) ?? (defaults.object(forKey: "staleDays") as? Int ?? 14)
        let oldDays = value("--old-days").flatMap(Int.init) ?? (defaults.object(forKey: "oldDays") as? Int ?? 90)
        let roots = (defaults.stringArray(forKey: "repoRoots") ?? [NSHomeDirectory()]).map { URL(fileURLWithPath: $0) }
        let only = value("--only").map { Set($0.split(separator: ",").compactMap { Category(rawValue: String($0)) }) }
        let excluded = Set((defaults.dictionary(forKey: "excluded") as? [String: String] ?? [:]).keys)
        let custom = defaults.data(forKey: "customFolders").flatMap { try? JSONDecoder().decode([CustomFolder].self, from: $0) } ?? []
        let options = ScanEngine.Options(staleDays: staleDays, repoRoots: roots, customFolders: custom,
                                         categories: only ?? Set(Category.allCases), excludedIDs: excluded, oldDays: oldDays)

        let started = Date()
        var items: [CleanItem] = []
        var repos: [Repo] = []
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            if args.contains("--repos") { repos = RepoScanner.findRepos(roots: roots) }
            items = await ScanEngine.run(options)
            let scanned = Date()
            await withTaskGroup(of: (Int, Int64).self) { group in
                for (i, item) in items.enumerated() where item.bytes == nil {
                    group.addTask { (i, await Sizer.shared.size(of: item.sizeURLs)) }
                }
                for await (i, bytes) in group { items[i].bytes = bytes }
            }
            print(String(format: "Scan %.1fs · measure %.1fs", scanned.timeIntervalSince(started), Date().timeIntervalSince(scanned)))
            semaphore.signal()
        }
        semaphore.wait()

        let disk = DiskInfo.current()
        print("Free: \(disk.free.formattedBytes) of \(disk.total.formattedBytes)")
        for repo in repos {
            let tools = [repo.gradleVersion.map { "gradle \($0)" }, repo.kotlinVersion.map { "kotlin \($0)" }].compactMap { $0 }
            let stale = (repo.lastActivity ?? .distantFuture) < Calendar.current.date(byAdding: .day, value: -staleDays, to: Date())!
            print("  \(repo.url.tildePath)  \(tools.joined(separator: ", "))  \(repo.lastActivity?.relative ?? "")\(stale ? " (stale)" : "")")
        }
        print("")
        let marks: [Impact: String] = [.safe: "🟢", .rebuild: "🟠", .data: "🔴"]
        for category in Category.allCases {
            let list = items.filter { $0.category == category && ($0.size >= 1_000_000 || $0.isLocked) }.sorted { $0.size > $1.size }
            guard !list.isEmpty else { continue }
            print("== \(category.title)")
            for item in list {
                let size = item.size.formattedBytes.padding(toLength: 10, withPad: " ", startingAt: 0)
                let smart = item.isSmart ? "★" : " "
                let badge = item.badge.map { " [\($0.text)]" } ?? ""
                let lock = item.isLocked ? " 🔒" : ""
                let blockers = item.blockers.isEmpty ? "" : " ⏸ " + item.blockers.map(\.title).sorted().joined(separator: ", ")
                print("  \(marks[item.impact]!)\(smart) \(size) \(item.group.map { "\($0) › " } ?? "")\(item.title)\(badge)\(lock)\(blockers)")
                if args.contains("--details") {
                    print("        \(item.detail ?? "")")
                    print("        \(item.lockedReason.map { "🔒 \($0)" } ?? item.note)")
                }
                if args.contains("--paths") {
                    for path in item.action.paths.prefix(10) { print("        \(path.tildePath)") }
                    for command in item.action.commandLines { print("        $ \(command)") }
                }
            }
        }
        let smart = ScanEngine.total(items.filter(\.isSmart))
        print("\n★ Smart Clean total: \(smart.formattedBytes)")
        exit(0)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
