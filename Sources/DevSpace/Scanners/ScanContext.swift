import Foundation

struct Repo: Hashable {
    var url: URL
    var lastActivity: Date?
    var gradleVersion: String?
    var kotlinVersion: String?

    var name: String { url.lastPathComponent }
}

struct CustomFolder: Codable, Hashable, Identifiable {
    var path: String
    var impact: Impact
    var id: String { path }

    /// Why a folder can't be used as a cache folder, or nil if it can. Checked when adding it and again on every scan.
    static func problem(_ url: URL, repoRoots: [String] = []) -> String? {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard Cleaner.isSafeToDelete(url.appendingPathComponent("x")), Cleaner.isSafeToDelete(url) else {
            return "Choose a folder inside your home folder, at least two levels deep, that isn't a system folder."
        }
        if repoRoots.contains(where: { $0 == path || $0.hasPrefix(path + "/") }) {
            return "It contains your repositories folder."
        }
        if let repo = RepoScanner.firstRepo(under: url) {
            return "It contains a git repository (\(repo.tildePath)). Only add folders that hold nothing but caches."
        }
        return nil
    }
}

struct ScanContext {
    let home: URL
    let staleDays: Int
    let repos: [Repo]
    var processes: ProcessSnapshot = ProcessSnapshot(entries: [], bundleIDs: [])
    var customFolders: [CustomFolder] = []
    /// Personal files and apps count as unused after this many days.
    var oldDays = 90

    var staleDate: Date { Calendar.current.date(byAdding: .day, value: -staleDays, to: Date())! }

    func isStale(_ date: Date?) -> Bool {
        guard let date else { return false }
        return date < staleDate
    }

    func url(_ relative: String) -> URL { home.appendingPathComponent(relative) }

    var gradleHome: URL {
        if let custom = ProcessInfo.processInfo.environment["GRADLE_USER_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        return url(".gradle")
    }

    var androidSDK: URL? {
        let env = ProcessInfo.processInfo.environment
        for candidate in [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"]].compactMap({ $0 }) where FS.exists(URL(fileURLWithPath: candidate)) {
            return URL(fileURLWithPath: candidate)
        }
        let defaultSDK = url("Library/Android/sdk")
        return FS.exists(defaultSDK) ? defaultSDK : nil
    }

    var gradleVersionsInUse: Set<String> { Set(repos.compactMap(\.gradleVersion)) }
    var gradleVersionsInActiveRepos: Set<String> { Set(repos.filter { !isStale($0.lastActivity) }.compactMap(\.gradleVersion)) }
    var kotlinVersionsInUse: Set<String> { Set(repos.compactMap(\.kotlinVersion)) }

    func repoNames(usingGradle version: String) -> [String] {
        repos.filter { $0.gradleVersion == version }.map(\.name)
    }
}

enum FS {
    static let fm = FileManager.default

    static func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    static func children(_ url: URL, includeHidden: Bool = false) -> [URL] {
        let options: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
        return (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey], options: options)) ?? []
    }

    static func directories(_ url: URL, includeHidden: Bool = false) -> [URL] {
        children(url, includeHidden: includeHidden).filter { isDirectory($0) && !isSymlink($0) }
    }

    static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    static func read(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    static func plist(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    static func json(_ url: URL) -> Any? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}

enum Version {
    /// Compares dotted versions numerically: "9.10" > "9.9.3".
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let pa = numbers(a), pb = numbers(b)
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    static func numbers(_ s: String) -> [Int] {
        s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }

    static func newest(_ versions: [String]) -> String? {
        versions.max { compare($0, $1) == .orderedAscending }
    }

    static func first(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// Splits "chromium-1105" → ("chromium", "1105"), "kotlin-native-prebuilt-macos-aarch64-2.4.21" → (…, "2.4.21").
    static func splitNameVersion(_ name: String) -> (name: String, version: String)? {
        guard let version = first(in: name, pattern: #"[-_ ]v?(\d+(?:\.\d+)*)(?:[-_.][A-Za-z][\w.-]*)?$"#) else { return nil }
        guard let range = name.range(of: version, options: .backwards) else { return nil }
        let prefix = name[..<range.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: "-_ v"))
        return (prefix, version)
    }

    /// Folders that are older versions of something that also exists in a newer version.
    /// E.g. [chromium-1105, chromium-1112, firefox-1400] → [chromium-1105].
    static func olderSiblings(_ dirs: [URL]) -> [URL] {
        var byName: [String: [(URL, String)]] = [:]
        for dir in dirs {
            guard let (name, version) = splitNameVersion(dir.lastPathComponent) else { continue }
            byName[name, default: []].append((dir, version))
        }
        return byName.values.flatMap { list -> [URL] in
            guard list.count > 1, let newest = Version.newest(list.map(\.1)) else { return [] }
            return list.filter { $0.1 != newest }.map(\.0)
        }
    }
}
