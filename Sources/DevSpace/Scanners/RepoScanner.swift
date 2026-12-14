import Foundation

enum RepoScanner {
    private static let skipDirs: Set<String> = [
        "Library", "Applications", "Pictures", "Music", "Movies", "node_modules", "Pods", "build", "DerivedData",
        "Public", "Downloads",
    ]

    /// Finds git repositories under the given roots (not inside other repos).
    static func findRepos(roots: [URL], maxDepth: Int = 4) -> [Repo] {
        var found: [URL] = []
        var seen = Set<String>()
        func walk(_ dir: URL, depth: Int) {
            guard seen.insert(dir.standardizedFileURL.path).inserted else { return }
            if FS.exists(dir.appendingPathComponent(".git")) {
                found.append(dir)
                return
            }
            guard depth < maxDepth else { return }
            for child in FS.directories(dir) where !skipDirs.contains(child.lastPathComponent) {
                if (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
                if child.pathExtension == "app" || child.pathExtension == "xcodeproj" { continue }
                walk(child, depth: depth + 1)
            }
        }
        for root in roots { walk(root, depth: 0) }
        return found.map(describe)
    }

    /// The first git repository at or below `url`, if any. Used to keep repos out of "cache folders".
    static func firstRepo(under url: URL, maxDepth: Int = 4) -> URL? {
        if FS.exists(url.appendingPathComponent(".git")) { return url }
        guard maxDepth > 0 else { return nil }
        for child in FS.directories(url) where child.pathExtension != "app" {
            if let repo = firstRepo(under: child, maxDepth: maxDepth - 1) { return repo }
        }
        return nil
    }

    private static func describe(_ url: URL) -> Repo {
        var git = url.appendingPathComponent(".git")
        // Worktrees: .git is a file pointing at the real git dir.
        if !FS.isDirectory(git), let pointer = FS.read(git),
           let path = Version.first(in: pointer, pattern: #"gitdir:\s*(.+)"#)?.trimmingCharacters(in: .whitespacesAndNewlines) {
            git = URL(fileURLWithPath: path, relativeTo: url).standardizedFileURL
        }
        // Commits, checkouts and pulls. Not FETCH_HEAD: IDEs fetch in the background.
        let activity = [git.appendingPathComponent("logs/HEAD"), git.appendingPathComponent("HEAD")]
            .compactMap(FS.modified).max()
        let wrapper = FS.read(url.appendingPathComponent("gradle/wrapper/gradle-wrapper.properties")) ?? ""
        let gradle = Version.first(in: wrapper, pattern: #"gradle-([\d.]+(?:-[\w.]+)?)-(?:bin|all)\.zip"#)
        let toml = FS.read(url.appendingPathComponent("gradle/libs.versions.toml")) ?? ""
        let kotlin = Version.first(in: toml, pattern: #"(?m)^\s*kotlin\s*=\s*"([^"]+)""#)
        return Repo(url: url, lastActivity: activity, gradleVersion: gradle, kotlinVersion: kotlin)
    }

    // MARK: Build outputs

    struct Artifact {
        var url: URL
        var kind: Kind
        var ecosystem: String
        enum Kind { case build, dependencies }
    }

    /// Folder name(s) + a file that must sit next to it, so a folder called `build` is only touched in a Gradle/Flutter project, etc.
    struct Rule {
        var names: Set<String> = []
        var prefix: String?
        var siblings: [String] = []
        var siblingExtensions: [String] = []
        var kind: Artifact.Kind
        var ecosystem: String
        var reinstall: String? = nil
    }

    static let gradleFiles = ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]

    static let rules: [Rule] = [
        Rule(names: ["build", ".gradle"], siblings: gradleFiles, kind: .build, ecosystem: "Gradle"),
        Rule(names: [".kotlin"], kind: .build, ecosystem: "Gradle"),
        Rule(names: [".cxx", ".externalNativeBuild"], kind: .build, ecosystem: "Gradle"),
        Rule(names: ["DerivedData"], kind: .build, ecosystem: "Xcode"),
        Rule(names: [".build"], siblings: ["Package.swift"], kind: .build, ecosystem: "SwiftPM"),
        Rule(names: ["target"], siblings: ["Cargo.toml", "pom.xml", "build.sbt"], kind: .build, ecosystem: "Rust / Maven"),
        Rule(names: [".dart_tool", "build"], siblings: ["pubspec.yaml"], kind: .build, ecosystem: "Flutter"),
        Rule(names: [".next", ".nuxt", ".svelte-kit", ".turbo", ".parcel-cache", ".angular", ".expo", ".docusaurus", ".output", "dist"],
             siblings: ["package.json"], kind: .build, ecosystem: "JavaScript"),
        Rule(names: [".nx"], siblings: ["nx.json"], kind: .build, ecosystem: "JavaScript"),
        Rule(names: [".pytest_cache", ".mypy_cache", ".ruff_cache"], kind: .build, ecosystem: "Python"),
        Rule(names: [".terragrunt-cache"], kind: .build, ecosystem: "Terraform"),
        Rule(names: [".serverless"], siblings: ["serverless.yml", "serverless.yaml", "serverless.ts", "serverless.js"], kind: .build, ecosystem: "Serverless"),
        Rule(names: [".aws-sam"], siblings: ["template.yaml", "template.yml", "samconfig.toml"], kind: .build, ecosystem: "AWS SAM"),
        Rule(names: ["bin", "obj"], siblingExtensions: ["csproj", "fsproj"], kind: .build, ecosystem: ".NET"),
        Rule(names: ["zig-cache", ".zig-cache", "zig-out"], siblings: ["build.zig"], kind: .build, ecosystem: "Zig"),
        Rule(prefix: "cmake-build-", siblings: ["CMakeLists.txt"], kind: .build, ecosystem: "CMake"),
        Rule(names: [".stack-work"], siblings: ["stack.yaml"], kind: .build, ecosystem: "Haskell"),
        Rule(names: ["Pods"], siblings: ["Podfile"], kind: .dependencies, ecosystem: "CocoaPods", reinstall: "pod install"),
        Rule(names: ["node_modules"], siblings: ["package.json"], kind: .dependencies, ecosystem: "Node.js", reinstall: "npm / pnpm / yarn install"),
        Rule(names: [".venv", "venv", ".tox", ".nox"], siblings: ["pyproject.toml", "requirements.txt", "setup.py", "Pipfile", "tox.ini", "noxfile.py"],
             kind: .dependencies, ecosystem: "Python", reinstall: "uv sync / pip install"),
        Rule(names: ["vendor"], siblings: ["composer.json"], kind: .dependencies, ecosystem: "PHP", reinstall: "composer install"),
        Rule(names: [".terraform"], kind: .dependencies, ecosystem: "Terraform", reinstall: "terraform init"),
    ]

    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        var items: [CleanItem] = []
        for repo in ctx.repos {
            let artifacts = safeToDelete(findArtifacts(in: repo.url), repo: repo.url)
            let stale = ctx.isStale(repo.lastActivity)
            let activity = repo.lastActivity.map { "Last git activity \($0.relative)" }
            let group = repo.name
            let build = artifacts.filter { $0.kind == .build }
            if !build.isEmpty {
                let names = Set(build.map(\.url.lastPathComponent)).sorted().joined(separator: ", ")
                var blockers: Set<Blocker> = []
                if !stale {
                    if build.contains(where: { $0.ecosystem == "Gradle" }) { blockers.insert(.gradleBuild) }
                    if build.contains(where: { $0.ecosystem == "Xcode" || $0.ecosystem == "SwiftPM" }) { blockers.insert(.xcodeBuild) }
                }
                items.append(CleanItem(
                    id: "repo-build-\(repo.url.path)", category: .repos, group: group, groupDetail: repo.url.tildePath,
                    title: "Build outputs · \(build.count) \(build.count == 1 ? "folder" : "folders")",
                    detail: "\(names)\(activity.map { " · \($0)" } ?? "")",
                    note: stale
                        ? "You haven't worked in this repo for over \(ctx.staleDays) days. Next build is a clean build."
                        : "Active repo: the next build is a full clean build. Prefer cleaning old repos first.",
                    impact: .rebuild, recommended: stale, action: .remove(build.map(\.url)), sizeURLs: build.map(\.url),
                    lastUsed: repo.lastActivity, revealURL: repo.url, blockers: blockers, badge: Badge.recency(repo.lastActivity)))
            }
            let deps = artifacts.filter { $0.kind == .dependencies }
            if !deps.isEmpty {
                let names = Set(deps.map(\.url.lastPathComponent)).sorted().joined(separator: ", ")
                let commands = Set(deps.compactMap { artifact in rules.first { $0.ecosystem == artifact.ecosystem }?.reinstall }).sorted()
                items.append(CleanItem(
                    id: "repo-deps-\(repo.url.path)", category: .repos, group: group, groupDetail: repo.url.tildePath,
                    title: "Installed dependencies · \(names)", detail: activity,
                    note: "Run \(commands.map { "`\($0)`" }.joined(separator: ", ")) again before the next build.",
                    impact: .rebuild, recommended: false, action: .remove(deps.map(\.url)), sizeURLs: deps.map(\.url),
                    lastUsed: repo.lastActivity, revealURL: repo.url, badge: Badge.recency(repo.lastActivity)))
            }
        }
        return items
    }

    static func findArtifacts(in repo: URL, maxDepth: Int = 5) -> [Artifact] {
        var result: [Artifact] = []
        func walk(_ dir: URL, depth: Int) {
            let children = FS.children(dir, includeHidden: true)
            let fileNames = Set(children.map(\.lastPathComponent))
            let extensions = Set(children.map(\.pathExtension))
            for child in children where FS.isDirectory(child) && !FS.isSymlink(child) {
                let name = child.lastPathComponent
                if name == ".git" || name == ".idea" || name == ".swiftpm" { continue }
                let rule = rules.first { rule in
                    (rule.names.contains(name) || rule.prefix.map(name.hasPrefix) == true)
                        && (rule.siblings.isEmpty && rule.siblingExtensions.isEmpty
                            || rule.siblings.contains(where: fileNames.contains)
                            || rule.siblingExtensions.contains(where: extensions.contains))
                }
                if let rule {
                    result.append(Artifact(url: child, kind: rule.kind, ecosystem: rule.ecosystem))
                    continue
                }
                if name.hasPrefix(".") || name == "node_modules" || name == "Pods" { continue }
                if depth < maxDepth { walk(child, depth: depth + 1) }
            }
        }
        walk(repo, depth: 0)
        return result
    }

    /// Safety net: keep only folders git ignores and that contain no tracked files, so nothing in git is ever deleted.
    static func safeToDelete(_ artifacts: [Artifact], repo: URL) -> [Artifact] {
        guard !artifacts.isEmpty else { return [] }
        let paths = artifacts.map(\.url.path)
        let ignored = Set(git(repo, ["check-ignore", "--stdin"], input: paths.joined(separator: "\n"))
            .split(separator: "\n").map { URL(fileURLWithPath: String($0)).standardizedFileURL.path })
        let candidates = artifacts.filter { ignored.contains($0.url.standardizedFileURL.path) }
        guard !candidates.isEmpty else { return [] }
        let root = repo.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        let relative = candidates.map { artifact -> String in
            let path = artifact.url.standardizedFileURL.resolvingSymlinksInPath().path
            return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
        }
        // Force-added files inside ignored folders still count as tracked.
        let tracked = git(repo, ["ls-files", "--"] + relative).split(separator: "\n").map(String.init)
        return zip(candidates, relative).filter { _, rel in
            !tracked.contains { $0 == rel || $0.hasPrefix(rel + "/") }
        }.map(\.0)
    }

    private static func git(_ repo: URL, _ args: [String], input: String? = nil) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        // core.fsmonitor in a repository's own .git/config is a command git would run for us: never let it.
        process.arguments = ["-c", "core.fsmonitor=false", "-C", repo.path] + args
        let inPipe = Pipe(), outPipe = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : inPipe
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        if let input {
            DispatchQueue.global().async {
                inPipe.fileHandleForWriting.write(Data(input.utf8))
                try? inPipe.fileHandleForWriting.close()
            }
        }
        let output = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return output
    }
}
