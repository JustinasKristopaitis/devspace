import Foundation

/// Versions of Node, Python, Ruby, Java, Go, Rust, Terraform… that version managers keep side by side
/// (nvm, fnm, Volta, pyenv, uv, rbenv, rvm, chruby, SDKMAN!, goenv, rustup, tfenv, mise, asdf), and JDKs Gradle and IntelliJ downloaded.
/// Like Gradle versions: what your repos pin is kept, your default version is never offered.
enum RuntimeScanner {
    struct Options {
        var home: URL
        var now = Date()
        var staleDays = 14
        var repos: [Repo] = []
        var gradleHome: URL?
        /// Command lines of running processes: a version something runs from right now is locked.
        var running: [String] = []

        var staleDate: Date { now.addingTimeInterval(-Double(staleDays) * 86400) }

        /// Unknown dates are never stale: nothing is recommended on a guess.
        func isStale(_ date: Date?) -> Bool {
            guard let date else { return false }
            return date < staleDate
        }
    }

    /// One installed version.
    struct Install {
        /// "node", "python", "ruby", "java", "go", "rust", "terraform", or another SDKMAN!/mise/asdf tool.
        var runtime: String
        var manager: String
        var version: String
        var url: URL
        /// The command that installs it again.
        var reinstall: String
    }

    struct Manager {
        var name: String
        /// nil: one folder per tool inside `root` (SDKMAN!, mise, asdf).
        var runtime: String?
        var root: String
        /// The version a folder holds; nil skips the folder.
        var version: (String) -> String?
        var reinstall: (_ tool: String, _ version: String) -> String
    }

    /// "v20.15.0" → "20.15.0", "ruby-3.4.4" → "3.4.4". Folders that don't start with a number after that are skipped.
    private static func numbered(_ prefix: String = "") -> (String) -> String? {
        { name in
            let rest = name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
            return rest.first?.isNumber == true ? rest : nil
        }
    }

    private static let host = #"-(aarch64|x86_64)-apple-darwin$"#

    static let managers: [Manager] = [
        Manager(name: "nvm", runtime: "node", root: ".nvm/versions/node", version: numbered("v"), reinstall: { "nvm install \($1)" }),
        Manager(name: "fnm", runtime: "node", root: "Library/Application Support/fnm/node-versions", version: numbered("v"), reinstall: { "fnm install \($1)" }),
        Manager(name: "fnm", runtime: "node", root: ".local/share/fnm/node-versions", version: numbered("v"), reinstall: { "fnm install \($1)" }),
        Manager(name: "fnm", runtime: "node", root: ".fnm/node-versions", version: numbered("v"), reinstall: { "fnm install \($1)" }),
        Manager(name: "Volta", runtime: "node", root: ".volta/tools/image/node", version: numbered(), reinstall: { "volta install node@\($1)" }),
        Manager(name: "pyenv", runtime: "python", root: ".pyenv/versions", version: { $0 }, reinstall: { "pyenv install \($1)" }),
        Manager(name: "uv", runtime: "python", root: ".local/share/uv/python",
                version: { Version.first(in: $0, pattern: #"^(?:cpython|pypy|graalpy)-(\d+\.\d+\.\d+[a-z0-9]*)"#) },
                reinstall: { "uv python install \($1)" }),
        Manager(name: "rbenv", runtime: "ruby", root: ".rbenv/versions", version: { $0 }, reinstall: { "rbenv install \($1)" }),
        Manager(name: "rvm", runtime: "ruby", root: ".rvm/rubies", version: numbered("ruby-"), reinstall: { "rvm install \($1)" }),
        Manager(name: "chruby", runtime: "ruby", root: ".rubies", version: numbered("ruby-"), reinstall: { "ruby-install ruby \($1)" }),
        Manager(name: "SDKMAN!", runtime: nil, root: ".sdkman/candidates", version: { $0 }, reinstall: { "sdk install \($0) \($1)" }),
        Manager(name: "goenv", runtime: "go", root: ".goenv/versions", version: numbered(), reinstall: { "goenv install \($1)" }),
        Manager(name: "go", runtime: "go", root: "sdk", version: { Version.first(in: $0, pattern: #"^go(\d+\.\d+(?:\.\d+)?(?:rc\d+)?)$"#) },
                reinstall: { "go install golang.org/dl/go\($1)@latest" }),
        Manager(name: "rustup", runtime: "rust", root: ".rustup/toolchains",
                version: { $0.replacingOccurrences(of: host, with: "", options: .regularExpression) }, reinstall: { "rustup toolchain install \($1)" }),
        Manager(name: "tfenv", runtime: "terraform", root: ".tfenv/versions", version: numbered(), reinstall: { "tfenv install \($1)" }),
        Manager(name: "mise", runtime: nil, root: ".local/share/mise/installs", version: { $0 }, reinstall: { "mise install \($0)@\($1)" }),
        Manager(name: "asdf", runtime: nil, root: ".asdf/installs", version: { $0 }, reinstall: { "asdf install \($0) \($1)" }),
    ]

    /// asdf and mise call some tools differently.
    static func runtimeName(_ tool: String) -> String {
        switch tool.lowercased() {
        case "nodejs": "node"
        case "golang": "go"
        default: tool.lowercased()
        }
    }

    static func displayName(_ runtime: String) -> String {
        switch runtime {
        case "node": "Node.js"
        case "python": "Python"
        case "ruby": "Ruby"
        case "java": "Java"
        case "go": "Go"
        case "rust": "Rust"
        case "terraform": "Terraform"
        case "sbt": "sbt"
        default: runtime.prefix(1).uppercased() + runtime.dropFirst()
        }
    }

    static func installs(_ o: Options) -> [Install] {
        var result: [Install] = []
        for manager in managers {
            let root = o.home.appendingPathComponent(manager.root)
            let tools: [(String, URL)] = manager.runtime.map { [($0, root)] } ?? FS.directories(root).map { ($0.lastPathComponent, $0) }
            for (tool, dir) in tools {
                // Hidden folders and symlinks ("current", "default", "latest") are skipped: they point at a real version.
                for folder in FS.directories(dir) {
                    guard let version = manager.version(folder.lastPathComponent), !version.isEmpty else { continue }
                    result.append(Install(runtime: runtimeName(tool), manager: manager.name, version: version, url: folder,
                                          reinstall: manager.reinstall(tool, version)))
                }
            }
        }
        return result
    }

    // MARK: Pins

    /// Files that pin one runtime's version for a folder.
    static let pinFiles: [String: String] = [
        ".nvmrc": "node", ".node-version": "node", ".python-version": "python", ".ruby-version": "ruby", ".java-version": "java",
        ".go-version": "go", ".terraform-version": "terraform", "rust-toolchain": "rust",
    ]

    /// Lines without comments.
    static func lines(_ url: URL) -> [String] {
        (FS.read(url) ?? "").split(whereSeparator: \.isNewline)
            .map { $0.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "" }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Every pin in one folder, as (runtime, pin).
    static func pins(in dir: URL, names: Set<String>) -> [(runtime: String, pin: String)] {
        var found: [(String, String)] = []
        for (file, runtime) in pinFiles where names.contains(file) {
            let all = lines(dir.appendingPathComponent(file))
            // .python-version may list several versions; the others hold one.
            found += (runtime == "python" ? all : Array(all.prefix(1))).map { (runtime, $0) }
        }
        if names.contains("rust-toolchain.toml"),
           let channel = Version.first(in: FS.read(dir.appendingPathComponent("rust-toolchain.toml")) ?? "", pattern: #"channel\s*=\s*"([^"]+)""#) {
            found.append(("rust", channel))
        }
        if names.contains(".tool-versions") {
            for line in lines(dir.appendingPathComponent(".tool-versions")) {
                let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
                guard parts.count > 1 else { continue }
                found += parts.dropFirst().map { (runtimeName(parts[0]), $0) }
            }
        }
        for file in ["mise.toml", ".mise.toml"] where names.contains(file) {
            found += miseTools(FS.read(dir.appendingPathComponent(file)) ?? "")
        }
        if names.contains(".sdkmanrc") {
            for line in lines(dir.appendingPathComponent(".sdkmanrc")) {
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, !parts[1].isEmpty { found.append((runtimeName(parts[0]), parts[1])) }
            }
        }
        if names.contains("package.json"),
           let json = FS.json(dir.appendingPathComponent("package.json")) as? [String: Any],
           let node = (json["volta"] as? [String: Any])?["node"] as? String {
            found.append(("node", node))
        }
        return found
    }

    /// `[tools]` in mise.toml: `node = "20"`, `python = ["3.12", "3.11"]`, `java = { version = "21" }`.
    static func miseTools(_ text: String) -> [(runtime: String, pin: String)] {
        var found: [(String, String)] = []
        var inTools = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inTools = line == "[tools]"
                continue
            }
            guard inTools, let eq = line.firstIndex(of: "=") else { continue }
            let tool = line[..<eq].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            let value = String(line[line.index(after: eq)...])
            let quoted = value.contains("version") ? Version.first(in: value, pattern: #"version\s*=\s*"([^"]+)""#).map { [$0] } ?? []
                : matches(of: #""([^"]+)""#, in: value)
            found += quoted.map { (runtimeName(tool), $0) }
        }
        return found
    }

    private static func matches(of pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    /// Folders not worth looking into for pins.
    static let skipWhenWalking: Set<String> = ["node_modules", "build", "Pods", "DerivedData", "vendor", "dist", "target", "venv", "Carthage", "out"]

    /// Python virtual environments: a folder that names the Python it runs on in pyvenv.cfg.
    static let venvNames = [".venv", "venv", "env", ".env"]

    /// The Python a virtual environment runs on (`home = …/bin`), with symlinks resolved:
    /// uv points venvs at `cpython-3.12-…`, a link to the newest 3.12.x it has.
    static func venvHome(_ venv: URL) -> String? {
        guard let text = FS.read(venv.appendingPathComponent("pyvenv.cfg")),
              let home = Version.first(in: text, pattern: #"(?m)^\s*home\s*=\s*(.+?)\s*$"#) else { return nil }
        return URL(fileURLWithPath: home).resolvingSymlinksInPath().path
    }

    /// Pins in a repo and its subfolders (a monorepo's backend/.nvmrc), a few levels deep,
    /// and the Pythons its virtual environments run on.
    static func repoPins(_ repo: URL, maxDepth: Int = 3) -> (pins: [(runtime: String, pin: String)], venvs: [String]) {
        var found: [(String, String)] = []
        var venvs: [String] = []
        var visited = 0
        func walk(_ dir: URL, depth: Int) {
            visited += 1
            guard visited <= 2000, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
            found += pins(in: dir, names: Set(names))
            venvs += venvNames.filter(names.contains).compactMap { venvHome(dir.appendingPathComponent($0)) }
            guard depth < maxDepth else { return }
            for name in names where !name.hasPrefix(".") && !skipWhenWalking.contains(name) {
                let child = dir.appendingPathComponent(name)
                if FS.isDirectory(child) && !FS.isSymlink(child) { walk(child, depth: depth + 1) }
            }
        }
        walk(repo, depth: 0)
        return (found, venvs)
    }

    /// Python tools and environments outside repos: pipx, `uv tool`, virtualenvwrapper, Pipenv, Poetry.
    static func toolVenvs(_ home: URL) -> [(name: String, python: String)] {
        let places: [(String, String)] = [
            (".local/pipx/venvs", "pipx"), (".local/share/uv/tools", "uv tool"), (".virtualenvs", "virtualenv"),
            (".local/share/virtualenvs", "Pipenv"), ("Library/Caches/pypoetry/virtualenvs", "Poetry"),
        ]
        return places.flatMap { path, kind in
            FS.directories(home.appendingPathComponent(path)).compactMap { venv in
                venvHome(venv).map { ("\(venv.lastPathComponent) (\(kind))", $0) }
            }
        }
    }

    /// What new terminals use: the managers' own default settings and pin files in the home folder.
    static func globalPins(_ o: Options) -> (pins: [(runtime: String, pin: String)], paths: Set<String>) {
        let home = o.home
        var found: [(String, String)] = []
        for (file, runtime) in [(".nvm/alias/default", "node"), (".pyenv/version", "python"), (".rbenv/version", "ruby"),
                                (".goenv/version", "go"), (".tfenv/version", "terraform")] {
            found += lines(home.appendingPathComponent(file)).map { (runtime, $0) }
        }
        if let names = try? FileManager.default.contentsOfDirectory(atPath: home.path) {
            found += pins(in: home, names: Set(names))
        }
        found += miseTools(FS.read(home.appendingPathComponent(".config/mise/config.toml")) ?? "")
        if let platform = FS.json(home.appendingPathComponent(".volta/tools/user/platform.json")) as? [String: Any],
           let node = (platform["node"] as? [String: Any])?["runtime"] as? String {
            found.append(("node", node))
        }
        if let toolchain = Version.first(in: FS.read(home.appendingPathComponent(".rustup/settings.toml")) ?? "",
                                         pattern: #"default_toolchain\s*=\s*"([^"]+)""#) {
            found.append(("rust", toolchain.replacingOccurrences(of: host, with: "", options: .regularExpression)))
        }

        // Links to the default version: fnm's aliases/default, rvm's rubies/default, SDKMAN!'s <candidate>/current.
        var links = ["Library/Application Support/fnm/aliases/default", ".local/share/fnm/aliases/default", ".fnm/aliases/default",
                     ".rvm/rubies/default"].map { home.appendingPathComponent($0) }
        links += FS.directories(home.appendingPathComponent(".sdkman/candidates")).map { $0.appendingPathComponent("current") }
        var paths = Set<String>()
        for link in links {
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else { continue }
            var url = URL(fileURLWithPath: target, relativeTo: link.deletingLastPathComponent()).standardizedFileURL
            if url.lastPathComponent == "installation" { url.deleteLastPathComponent() }
            paths.insert(url.path)
        }
        return (found, paths)
    }

    static let ltsCodenames: [String: Int] = [
        "argon": 4, "boron": 6, "carbon": 8, "dubnium": 10, "erbium": 12, "fermium": 14, "gallium": 16, "hydrogen": 18,
        "iron": 20, "jod": 22, "krypton": 24,
    ]

    static func newest(_ installs: [Install]) -> Install? {
        installs.max { Version.compare($0.version, $1.version) == .orderedAscending }
    }

    /// The installs of one manager a pin selects, the way version managers pick: the exact version,
    /// or the newest that starts with it ("20" → 20.15.0, "temurin-21" → temurin-21.0.2).
    /// Empty when nothing installed matches; nil when DevSpace can't tell ("lts/<new codename>", a virtualenv name).
    static func resolve(_ raw: String, _ installs: [Install]) -> [Install]? {
        var pin = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        for prefix in ["v", "ruby-", "node-", "python-", "go"] where pin.hasPrefix(prefix) && pin.dropFirst(prefix.count).first?.isNumber == true {
            pin.removeFirst(prefix.count)
            break
        }
        let lower = pin.lowercased()
        if lower.isEmpty || lower == "system" { return [] }
        let exact = installs.filter { $0.version == pin || $0.url.lastPathComponent == pin }
        if !exact.isEmpty { return exact }
        if ["node", "latest", "current", "lts", "lts/*"].contains(lower) || (lower == "stable" && installs.first?.runtime != "rust") {
            return newest(installs).map { [$0] } ?? []
        }
        // Rust channels that aren't installed: rustup installs them when a project needs them.
        if installs.first?.runtime == "rust", ["stable", "beta", "nightly"].contains(lower) { return [] }
        var label = String(pin.prefix { !$0.isNumber })
        var numbers = Version.numbers(pin)
        if lower.hasPrefix("lts/") {
            guard let major = ltsCodenames[String(lower.dropFirst(4))] else { return nil }
            label = ""
            numbers = [major]
        }
        guard !numbers.isEmpty else { return nil }
        // A vendor or flavor nothing installed has ("temurin64-17" from jenv, "miniconda3-latest") may name something DevSpace doesn't see.
        if !label.isEmpty, !installs.contains(where: { $0.version.hasPrefix(label) }) { return nil }
        let matching = installs.filter { install in
            String(install.version.prefix { !$0.isNumber }) == label
                && Array(Version.numbers(install.version).prefix(numbers.count)) == numbers
        }
        return newest(matching).map { [$0] } ?? []
    }

    // MARK: Scan

    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        var options = Options(home: ctx.home, staleDays: ctx.staleDays)
        options.repos = ctx.repos
        options.gradleHome = ctx.gradleHome
        options.running = ctx.processes.entries.map(\.command)
        return scan(options)
    }

    static func scan(_ o: Options) -> [CleanItem] {
        let all = installs(o)
        // Managers resolve pins on their own: "20" is the newest 20.x of nvm, and the newest of fnm.
        let groups = Dictionary(grouping: all) { "\($0.runtime)\n\($0.manager)" }
        func select(_ runtime: String, _ pin: String) -> [Install]? {
            var selected: [Install] = []
            for group in groups.values where group.first?.runtime == runtime {
                guard let some = resolve(pin, group) else { return nil }
                selected += some
            }
            return selected
        }

        var active: [String: Set<String>] = [:]
        var staleOnly: [String: Set<String>] = [:]
        var unreadable: [String: Set<String>] = [:]
        // A virtual environment stops working without the Python it was made from.
        let resolved = all.map { ($0.url.path, $0.url.resolvingSymlinksInPath().path) }
        func runsOn(_ home: String) -> String? {
            resolved.first { home == $0.1 || home.hasPrefix($0.1 + "/") }?.0
        }
        for repo in o.repos {
            let stale = o.isStale(repo.lastActivity)
            let use = repoPins(repo.url)
            var selected: [String] = use.venvs.compactMap(runsOn)
            for (runtime, pin) in use.pins {
                guard let some = select(runtime, pin) else {
                    unreadable[runtime, default: []].insert(repo.name)
                    continue
                }
                selected += some.map(\.url.path)
            }
            for path in selected {
                if stale { staleOnly[path, default: []].insert(repo.name) } else { active[path, default: []].insert(repo.name) }
            }
        }
        var tools: [String: Set<String>] = [:]
        for venv in toolVenvs(o.home) {
            if let path = runsOn(venv.python) { tools[path, default: []].insert(venv.name) }
        }
        let global = globalPins(o)
        var defaults = global.paths
        for (runtime, pin) in global.pins {
            guard let selected = select(runtime, pin) else {
                unreadable[runtime, default: []].insert("your default")
                continue
            }
            defaults.formUnion(selected.map(\.url.path))
        }

        var items: [CleanItem] = []
        for group in groups.values {
            // Rust toolchains are channels and dates, not one line of versions.
            let newestPath = group.first?.runtime == "rust" ? nil : newest(group)?.url.path
            for install in group {
                items.append(item(install, o, newest: install.url.path == newestPath, isDefault: defaults.contains(install.url.path),
                                  usedBy: active[install.url.path] ?? [], usedByStale: staleOnly[install.url.path] ?? [],
                                  tools: tools[install.url.path] ?? [], unreadable: unreadable[install.runtime] ?? []))
            }
        }
        // The group header names every place a language's versions come from: "Java · SDKMAN!, Gradle".
        let result = items + gradleJDKs(o) + ideJDKs(o)
        var sources: [String: [String]] = [:]
        for item in result {
            guard let group = item.group, let source = item.groupDetail, !(sources[group] ?? []).contains(source) else { continue }
            sources[group, default: []].append(source)
        }
        return result.map { item in
            var item = item
            item.groupDetail = item.group.flatMap { sources[$0]?.sorted().joined(separator: ", ") }
            return item
        }
    }

    private static func item(_ install: Install, _ o: Options, newest: Bool, isDefault: Bool, usedBy: Set<String>, usedByStale: Set<String>,
                             tools: Set<String>, unreadable: Set<String>) -> CleanItem {
        let name = displayName(install.runtime)
        let path = install.url.path
        let running = o.running.contains { $0.hasPrefix(path + "/") || $0.contains(" " + path + "/") }
        // pyenv virtualenvs and conda environments live inside the version.
        let envs = FS.directories(install.url.appendingPathComponent("envs")).map(\.lastPathComponent)
        let changed = AppCacheScanner.latestChange(install.url)
        let back = "`\(install.reinstall)` brings it back."
        var impact = Impact.rebuild
        var recommended = false
        var locked: String?
        var badge: Badge?
        let note: String
        if isDefault {
            locked = "Your default \(name): new terminals use it. Make another version the default first."
            badge = Badge(text: "Default", kind: .info)
            note = "The \(name) version \(install.manager) uses when a folder doesn't pin one."
        } else if running {
            locked = "Something runs from this version right now."
            badge = .running
            note = "In use by a running process."
        } else if !usedBy.isEmpty {
            note = "Used by \(usedBy.sorted().joined(separator: ", ")). Deleted, their next build fails until you run `\(install.reinstall)`."
        } else if !tools.isEmpty {
            note = "\(tools.sorted().joined(separator: ", ")) run\(tools.count == 1 ? "s" : "") on it. Deleted, \(tools.count == 1 ? "it stops" : "they stop") working until you install \(tools.count == 1 ? "it" : "them") again."
        } else if !envs.isEmpty {
            impact = .data
            note = "Has virtual environments (\(envs.sorted().joined(separator: ", "))) that go with it."
        } else if !unreadable.isEmpty {
            note = "\(unreadable.sorted().joined(separator: ", ")) pin a \(name) version DevSpace can't read, so no \(name) version is suggested."
        } else if !usedByStale.isEmpty {
            recommended = true
            note = "Only used by repos you haven't touched in \(o.staleDays)+ days (\(usedByStale.sorted().joined(separator: ", "))). \(back)"
        } else if newest {
            note = "No repo pins it, but it's the newest \(name) you have, so it stays out of Smart Clean."
        } else if !o.isStale(changed) {
            note = "No repo pins it, but it was installed or changed in the last \(o.staleDays) days."
        } else {
            recommended = true
            note = "No repo pins \(name) \(install.version). Packages you installed into it go with it; \(back)"
        }
        return CleanItem(
            id: "runtime-\(path)", category: .runtimes, group: name, groupDetail: install.manager,
            title: "\(name) \(install.version)", detail: "\(install.manager) · \(install.url.tildePath)",
            note: note, impact: impact, recommended: recommended, action: .remove([install.url]), sizeURLs: [install.url],
            lastUsed: changed, revealURL: install.url, badge: badge, lockedReason: locked)
    }

    // MARK: JDKs

    /// Java toolchains Gradle downloads for `jvmToolchain(…)`, and the archive it keeps after unpacking each one.
    private static func gradleJDKs(_ o: Options) -> [CleanItem] {
        guard let jdks = o.gradleHome?.appendingPathComponent("jdks"), FS.isDirectory(jdks) else { return [] }
        let entries = FS.children(jdks)
        let archives = entries.filter { url in
            let name = url.lastPathComponent.lowercased()
            return !FS.isDirectory(url) && [".tar.gz", ".tgz", ".zip"].contains(where: name.hasSuffix)
        }
        var items: [CleanItem] = []
        if !archives.isEmpty {
            items.append(CleanItem(
                id: "runtime-gradle-jdk-archives", category: .runtimes, group: "Java", groupDetail: "Gradle",
                title: "Downloaded JDK archives (\(archives.count))", detail: jdks.tildePath,
                note: "Gradle keeps the download after unpacking a JDK and doesn't need it again.",
                impact: .safe, recommended: true, action: .remove(archives), sizeURLs: archives, revealURL: jdks,
                blockers: [.gradleBuild], stopsGradle: true))
        }
        for dir in entries where FS.isDirectory(dir) && !FS.isSymlink(dir) {
            let path = dir.path
            let running = o.running.contains { $0.hasPrefix(path + "/") || $0.contains(" " + path + "/") }
            items.append(CleanItem(
                id: "runtime-\(path)", category: .runtimes, group: "Java", groupDetail: "Gradle",
                title: gradleJDKTitle(dir.lastPathComponent), detail: "Gradle · \(dir.tildePath)",
                note: "A Java toolchain Gradle downloaded for builds that ask for it. Downloaded again by the next build that needs it.",
                impact: .rebuild, recommended: false, action: .remove([dir]), sizeURLs: [dir], lastUsed: FS.modified(dir), revealURL: dir,
                blockers: [.gradleBuild], stopsGradle: true, badge: running ? .running : nil,
                lockedReason: running ? "Something runs from this JDK right now." : nil))
        }
        return items
    }

    /// "eclipse_adoptium-21-aarch64-os_x.2" → "JDK 21 · Eclipse Adoptium"; other names stay as they are.
    static func gradleJDKTitle(_ name: String) -> String {
        guard let vendor = Version.first(in: name, pattern: #"^([a-z_]+)-\d+-"#),
              let major = Version.first(in: name, pattern: #"^[a-z_]+-(\d+)-"#) else { return "JDK \(name)" }
        let pretty = vendor.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        return "JDK \(major) · \(pretty)"
    }

    /// JDKs IntelliJ IDEA and Android Studio downloaded (Project Structure → Download JDK).
    private static func ideJDKs(_ o: Options) -> [CleanItem] {
        let root = o.home.appendingPathComponent("Library/Java/JavaVirtualMachines")
        let jdks = FS.directories(root)
        guard !jdks.isEmpty else { return [] }
        // .idea/misc.xml names the JDK a project uses.
        var usedBy: [String: Set<String>] = [:]
        for repo in o.repos {
            let misc = FS.read(repo.url.appendingPathComponent(".idea/misc.xml")) ?? ""
            if let jdk = Version.first(in: misc, pattern: #"project-jdk-name="([^"]+)""#) { usedBy[jdk, default: []].insert(repo.name) }
        }
        return jdks.map { dir in
            let path = dir.path
            let running = o.running.contains { $0.hasPrefix(path + "/") || $0.contains(" " + path + "/") }
            let users = usedBy[dir.lastPathComponent] ?? []
            return CleanItem(
                id: "runtime-\(path)", category: .runtimes, group: "Java", groupDetail: "IDE downloads",
                title: "JDK \(dir.lastPathComponent)", detail: "IDE download · \(dir.tildePath)",
                note: users.isEmpty
                    ? "Downloaded by IntelliJ IDEA or Android Studio. Projects set to this JDK ask you to download it again."
                    : "Used by \(users.sorted().joined(separator: ", ")) (.idea/misc.xml). Deleted, the IDE asks you to download it again.",
                impact: .rebuild, recommended: false, action: .remove([dir]), sizeURLs: [dir], lastUsed: FS.modified(dir), revealURL: dir,
                badge: running ? .running : nil, lockedReason: running ? "Something runs from this JDK right now." : nil)
        }
    }
}
