import Foundation

/// `DevSpace --selftest`: checks the deletion guard and the cleaner on throwaway folders.
enum SelfTest {
    static func run() -> Never {
        var failures = 0
        func check(_ condition: Bool, _ message: String) {
            print(condition ? "  ✓ \(message)" : "  ✗ \(message)")
            if !condition { failures += 1 }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser

        print("Deletion guard")
        for path in ["/", "/Users", home.path, home.appendingPathComponent("Library").path,
                     home.appendingPathComponent("Documents").path, home.appendingPathComponent("Library/Caches").path,
                     home.appendingPathComponent("Library/Developer").path, home.appendingPathComponent(".ssh/id_rsa").path,
                     "/System/Library", "/Library/Developer/CoreSimulator/Volumes/x", "/Applications/Xcode.app",
                     home.appendingPathComponent(".gnupg/private-keys-v1.d").path, home.appendingPathComponent("Library/Mobile Documents/x").path,
                     home.appendingPathComponent(".aws/credentials").path, home.appendingPathComponent("Library/Containers").path] {
            check(!Cleaner.isSafeToDelete(URL(fileURLWithPath: path)), "refuses \(path)")
        }
        for rel in ["Library/Developer/Xcode/DerivedData/Foo-abc", ".gradle/caches/9.9.2", "Library/Caches/claude-cli-nodejs/x"] {
            check(Cleaner.isSafeToDelete(home.appendingPathComponent(rel)), "allows ~/\(rel)")
        }
        check(Cleaner.isSafeToDelete(URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Caches/dyld/x")), "allows simulator dyld cache")

        print("Cleaner")
        let root = home.appendingPathComponent("Library/Caches/DevSpace-selftest")
        let target = root.appendingPathComponent("build/intermediates")
        let keep = root.appendingPathComponent("keep.txt")
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: target.appendingPathComponent("a.o").path, contents: Data(count: 4096))
        let readOnly = target.appendingPathComponent("readonly.bin")
        FileManager.default.createFile(atPath: readOnly.path, contents: Data(count: 10))
        try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: target.path)
        FileManager.default.createFile(atPath: keep.path, contents: Data("keep".utf8))

        let item = CleanItem(id: "selftest", category: .other, title: "self test", note: "", impact: .safe, recommended: false,
                             action: .remove([root.appendingPathComponent("build")]))
        let semaphore = DispatchSemaphore(value: 0)
        var outcome = Cleaner.Outcome()
        Task.detached {
            outcome = await Cleaner.run([item]) { _, _ in }
            semaphore.signal()
        }
        semaphore.wait()
        check(outcome.failures.isEmpty, "no failures \(outcome.failures)")
        check(!FS.exists(root.appendingPathComponent("build")), "deleted folder incl. read-only content")
        check(FS.exists(keep), "kept sibling file")

        print("Repositories")
        let repo = root.appendingPathComponent("repo")
        func make(_ rel: String, _ text: String = "x") {
            let url = repo.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8))
        }
        make(".gitignore", "build/\n")
        make("build.gradle.kts"); make("build/out.class")
        make("app/build.gradle.kts"); make("app/build/keep-me.txt")
        make("lib/package.json"); make("lib/node_modules/pkg/index.js")
        Shell.run("/usr/bin/git", ["-C", repo.path, "init", "-q"])
        Shell.run("/usr/bin/git", ["-C", repo.path, "add", "-f", "app/build/keep-me.txt"])
        // A repository whose .git/config would make git run a command.
        let planted = root.appendingPathComponent("fsmonitor-ran")
        Shell.run("/usr/bin/git", ["-C", repo.path, "config", "core.fsmonitor", "touch '\(planted.path)'"])
        let artifacts = RepoScanner.findArtifacts(in: repo)
        let safe = Set(RepoScanner.safeToDelete(artifacts, repo: repo).map { $0.url.lastPathComponent + "@" + $0.url.deletingLastPathComponent().lastPathComponent })
        check(!FileManager.default.fileExists(atPath: planted.path), "never runs commands from a repository's git config")
        check(artifacts.count == 3, "finds build, app/build and node_modules (\(artifacts.count))")
        check(safe == ["build@repo"], "offers only ignored folders without tracked files \(safe.sorted())")
        check(!Cleaner.isSafeToDelete(repo), "refuses to delete a repository itself")
        check(CustomFolder.problem(root) != nil, "refuses a cache folder that contains a repository")
        check(CustomFolder.problem(home.appendingPathComponent("Documents")) != nil, "refuses ~/Documents as a cache folder")
        let symlinkTarget = repo.appendingPathComponent("lib/node_modules")
        let link = root.appendingPathComponent("measure/link")
        try? FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: root.appendingPathComponent("measure/file.bin").path, contents: Data(count: 100_000))
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: symlinkTarget)
        let measured = DiskUsage.allocatedSize(link.deletingLastPathComponent())
        check(measured >= 100_000 && measured < 200_000, "measures folders without following symlinks (\(measured))")

        print("Parsing")
        let dirs = ["chromium-1105", "chromium-1112", "firefox-1400", "webkit_2.0", "webkit_10.1"].map { URL(fileURLWithPath: "/x/\($0)") }
        check(Set(Version.olderSiblings(dirs).map(\.lastPathComponent)) == ["chromium-1105", "webkit_2.0"], "finds older tool versions")
        check(DockerScanner.bytes("1.234GB (45%)") == 1_234_000_000 && DockerScanner.bytes("512kB") == 512_000
              && DockerScanner.bytes("0B") == 0, "parses Docker sizes")
        let ext = root.appendingPathComponent("extensions")
        for name in ["pub.ext-1.0.0", "pub.ext-0.9.0", "other.ext-2.0.0"] {
            try? FileManager.default.createDirectory(at: ext.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try? Data(#"[{"relativeLocation":"pub.ext-1.0.0"},{"relativeLocation":"other.ext-2.0.0"}]"#.utf8).write(to: ext.appendingPathComponent("extensions.json"))
        check(EditorScanner.obsoleteExtensions(ext).map(\.lastPathComponent) == ["pub.ext-0.9.0"], "finds replaced editor extensions")
        try? Data(#"[{"relativeLocation":"renamed-format"}]"#.utf8).write(to: ext.appendingPathComponent("extensions.json"))
        check(EditorScanner.obsoleteExtensions(ext).isEmpty, "ignores an extensions list it doesn't understand")
        let storage = root.appendingPathComponent("workspaceStorage")
        for (name, target) in [("gone", "file:///nonexistent/devspace-selftest"), ("alive", repo.absoluteString)] {
            try? FileManager.default.createDirectory(at: storage.appendingPathComponent(name), withIntermediateDirectories: true)
            try? Data(#"{"folder":"\#(target)"}"#.utf8).write(to: storage.appendingPathComponent("\(name)/workspace.json"))
        }
        check(EditorScanner.orphanedWorkspaceStorage(storage).map(\.lastPathComponent) == ["gone"], "finds workspaces whose folder is gone")
        let busy = CleanItem(id: "g", category: .android, title: "g", note: "", impact: .rebuild, recommended: true,
                             action: .remove([]), stopsGradle: true)
        let processed = ScanEngine.postProcess([busy, busy], excluded: ["g"])
        check(processed.count == 1 && processed[0].blockers.contains(.gradleBuild) && !processed[0].isSmart,
              "waits for Gradle builds, removes duplicates, honours exclusions")
        try? FileManager.default.removeItem(at: root)

        print("Your apps & files")
        for path in [home.path, home.appendingPathComponent("Documents").path, home.appendingPathComponent("Downloads").path,
                     home.appendingPathComponent("Library/Application Support").path, home.appendingPathComponent("Library/Keychains/login.keychain-db").path,
                     home.appendingPathComponent(".ssh/id_ed25519").path, home.appendingPathComponent("Pictures/Photos Library.photoslibrary").path,
                     home.appendingPathComponent("Pictures/Photos Library.photoslibrary/originals/x.heic").path,
                     home.appendingPathComponent("Library/Containers/com.example").path, home.appendingPathComponent(".gradle").path,
                     "/Applications", "/Applications/Utilities/Terminal.app", "/System/Applications/Mail.app", "/usr/local/bin/x"] {
            check(!Cleaner.isSafeToTrash(URL(fileURLWithPath: path)), "won't move \(path) to the Trash")
        }
        for path in [home.appendingPathComponent("Downloads/old.dmg").path, home.appendingPathComponent("Library/Application Support/SomeApp").path,
                     home.appendingPathComponent(".cursor").path, "/Applications/Some.app", "/Applications/Some Suite/Some.app"] {
            check(Cleaner.isSafeToTrash(URL(fileURLWithPath: path)), "may move \(path) to the Trash")
        }

        // A heap dump straight in the home folder may be deleted; nothing else there.
        let dump = home.appendingPathComponent("DevSpace-selftest-\(getpid()).hprof")
        FileManager.default.createFile(atPath: dump.path, contents: Data(count: 4096))
        check(Cleaner.isSafeToDelete(dump) && !Cleaner.isSafeToDelete(home.appendingPathComponent("notes.txt"))
              && !Cleaner.isSafeToDelete(home.appendingPathComponent("missing.hprof")), "allows a heap dump in the home folder, nothing else there")
        try? FileManager.default.removeItem(at: dump)

        let fake = root.appendingPathComponent("home")
        func file(_ rel: String, bytes: Int = 4096, modified: Date? = nil) {
            let url = fake.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data(count: bytes))
            if let modified { try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        }
        let later = Date().addingTimeInterval(200 * 86400)
        for rel in ["Downloads/old.dmg", "Downloads/Xcode_99.1.xip", "Downloads/OldFolder/a.bin", "Downloads/OldFolder/b.bin",
                    "Downloads/Project/.git/HEAD", "Downloads/Project/big.bin", "Movies/Trips/trip.mov", "Documents/repo/.git/HEAD",
                    "Documents/repo/big.bin", "Documents/web/node_modules/big.bin", "Pictures/Photos Library.photoslibrary/x.heic",
                    "java_error_in_idea.hprof", "Library/Caches/Something/big.bin"] {
            file(rel)
        }
        file("Downloads/new.zip", modified: later.addingTimeInterval(-86400))
        var fileOptions = FilesScanner.Options(home: fake, now: later, oldDays: 90, installerDays: 14, minBytes: 1000)
        fileOptions.installedApps = ["xcode"]
        let files = FilesScanner.scan(fileOptions)
        let titles = Set(files.map(\.title))
        check(titles == ["old.dmg", "Xcode_99.1.xip", "OldFolder", "trip.mov"], "finds old files and folders, nothing else (\(titles.sorted()))")
        check(files.first { $0.title == "Xcode_99.1.xip" }?.badge?.text == "App installed", "knows the installer's app is installed")
        check(files.first { $0.title == "OldFolder" }?.group == "Folders" && files.first { $0.title == "trip.mov" }?.group == "Videos",
              "groups by kind")
        check(files.allSatisfy { $0.movesToTrash && !$0.recommended }, "old files only go to the Trash, never Smart Clean")

        func plist(_ app: String, _ id: String) {
            let url = fake.appendingPathComponent("Apps/\(app).app/Contents/Info.plist")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            (["CFBundleIdentifier": id, "CFBundleName": app] as NSDictionary).write(to: url, atomically: true)
            file("Apps/\(app).app/Contents/MacOS/\(app)")
        }
        plist("OldTool", "com.example.oldtool")
        plist("Google Chrome", "com.google.Chrome")
        for rel in ["Library/Application Support/OldTool/data.bin", "Library/Application Support/GoneApp/data.bin",
                    "Library/Application Support/Google/Chrome/x.bin", "Library/Application Support/com.apple.something/x.bin",
                    "Library/Application Support/MobileSync/Backup/x.bin", ".cursor/extensions/x.bin"] {
            file(rel)
        }
        let apps = ["OldTool", "Google Chrome"].map { AppsScanner.app(fake.appendingPathComponent("Apps/\($0).app"), userInstalled: true) }
        var appOptions = AppsScanner.Options(home: fake, now: later, oldDays: 90, leftoverDays: 14, minAppBytes: 1000, minLeftoverBytes: 1000)
        let leftovers = Set(AppsScanner.leftovers(apps, appOptions).map(\.title))
        check(leftovers == ["GoneApp", ".cursor"], "finds data of removed apps only (\(leftovers.sorted()))")
        let unused = AppsScanner.unused([apps[0]], appOptions)
        check(unused.first?.action.paths.map(\.lastPathComponent) == ["OldTool.app", "OldTool"], "an unused app goes with its data")
        appOptions.running = [fake.appendingPathComponent("Apps/OldTool.app/Contents/MacOS/OldTool").path]
        check(AppsScanner.unused([apps[0]], appOptions).isEmpty, "never lists a running app")

        // The real Trash, with a throwaway file.
        let trashMe = root.appendingPathComponent("DevSpace-selftest-\(getpid()).bin")
        FileManager.default.createFile(atPath: trashMe.path, contents: Data(count: 10))
        let repoFolder = root.appendingPathComponent("trash-repo")
        try? FileManager.default.createDirectory(at: repoFolder.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let trashItem = CleanItem(id: "selftest-trash", category: .files, title: "trash", note: "", impact: .data, recommended: false,
                                  action: .trash([trashMe, repoFolder]))
        var trashOutcome = Cleaner.Outcome()
        Task.detached {
            trashOutcome = await Cleaner.run([trashItem]) { _, _ in }
            semaphore.signal()
        }
        semaphore.wait()
        check(!FS.exists(trashMe) && FS.exists(repoFolder) && trashOutcome.failures.count == 1,
              "moves a file to the Trash, refuses a git repo \(trashOutcome.failures)")
        try? FileManager.default.removeItem(at: home.appendingPathComponent(".Trash/\(trashMe.lastPathComponent)"))
        try? FileManager.default.removeItem(at: fake)
        try? FileManager.default.removeItem(at: repoFolder)

        print("App caches")
        let cacheHome = root.appendingPathComponent("apphome")
        func put(_ rel: String) {
            let url = cacheHome.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data(count: 4096))
        }
        func fakeApp(_ name: String, _ id: String, bundleName: String? = nil) -> AppsScanner.App {
            let url = cacheHome.appendingPathComponent("Apps/\(name).app")
            try? FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            (["CFBundleIdentifier": id, "CFBundleName": bundleName ?? name] as NSDictionary).write(to: url.appendingPathComponent("Contents/Info.plist"), atomically: true)
            return AppsScanner.app(url, userInstalled: true)
        }
        let support = "Library/Application Support/"
        for rel in ["Slack/Cache/Cache_Data/a", "Slack/Code Cache/js/a", "Slack/GPUCache/a", "Slack/Local Storage/leveldb/a", "Slack/IndexedDB/x/a",
                    "Slack/Cookies", "Slack/Service Worker/CacheStorage/a", "Slack/Service Worker/Database/a",
                    "Slack/Partitions/workspace/Code Cache/a", "Slack/Partitions/workspace/Local Storage/a",
                    "Figma/DesktopProfile/v43/Preferences", "Figma/DesktopProfile/v44/Code Cache/a", "Figma/DesktopProfile/v44/Cache/Cache_Data/a",
                    "Figma/DesktopProfile/v44/Local Storage/a", "Docker Desktop/GPUCache/a", "Bear/Cache/a",
                    "Unknown/Code Cache/a", "Code/Code Cache/a", "Notion/GPUCache/a", "Notion/Cache/notes.db",
                    "Google/Chrome/Default/GPUCache/a", "Adobe/Common/Media Cache Files/clip.cfa"].map({ support + $0 })
            + ["Library/Caches/com.tinyspeck.slackmacgap/a", "Library/Caches/com.tinyspeck.slackmacgap.ShipIt/update.x/a",
               "Library/Caches/Google/Chrome/Default/Cache/Cache_Data/a", "Library/iTunes/iPhone Software Updates/iPhone_26.2_Restore.ipsw"] {
            put(rel)
        }
        var cacheOptions = AppCacheScanner.Options(home: cacheHome, now: later, staleDays: 14, askLaunchServices: false)
        cacheOptions.apps = [fakeApp("Slack", "com.tinyspeck.slackmacgap"), fakeApp("Figma", "com.figma.Desktop"),
                             fakeApp("Docker", "com.docker.docker"), fakeApp("Notion", "notion.id"),
                             fakeApp("Visual Studio Code", "com.microsoft.VSCode", bundleName: "Code"),
                             fakeApp("Google Chrome", "com.google.Chrome", bundleName: "Chrome")]
        // Bear is installed too, but a folder called Cache doesn't make it a Chromium app.
        cacheOptions.apps.append(fakeApp("Bear", "net.shinyfrog.bear"))
        let caches = AppCacheScanner.scan(cacheOptions)
        func cacheItem(_ id: String) -> CleanItem? { caches.first { $0.id == id } }
        func relative(_ item: CleanItem?) -> Set<String> {
            Set((item?.action.paths ?? []).map { String($0.path.dropFirst(cacheHome.path.count + 1)) })
        }
        let slack = cacheItem("appcache-electron-com.tinyspeck.slackmacgap")
        check(relative(slack) == Set(["Slack/Cache", "Slack/Code Cache", "Slack/GPUCache", "Slack/Service Worker/CacheStorage",
                                      "Slack/Partitions/workspace/Code Cache"].map { support + $0 } + ["Library/Caches/com.tinyspeck.slackmacgap"]),
              "takes only Chromium's cache folders, never storage, cookies or settings \(relative(slack).sorted())")
        check(slack?.impact == .safe && slack?.isSmart == true && slack?.blockers.contains { $0.title == "Slack" } == true,
              "app caches are Smart Clean, only while the app is closed")
        let figma = cacheItem("appcache-electron-com.figma.Desktop")
        check(relative(figma) == [support + "Figma/DesktopProfile/v44/Cache", support + "Figma/DesktopProfile/v44/Code Cache"]
              && relative(cacheItem("appcache-oldprofiles-com.figma.Desktop")) == [support + "Figma/DesktopProfile/v43"],
              "keeps the profile in use, offers profiles of old versions")
        check(cacheItem("appcache-electron-com.docker.docker") != nil, "knows “Docker Desktop” is Docker's folder")
        check(relative(cacheItem("appcache-electron-notion.id")) == [support + "Notion/GPUCache"], "leaves a folder called Cache alone unless it's Chromium's")
        check(!caches.contains { $0.id.contains("bear") || $0.id.contains("VSCode") || $0.detail?.contains("Unknown") == true },
              "skips apps it can't name and apps listed in their own source")
        let shipIt = cacheItem("appcache-shipit-com.tinyspeck.slackmacgap")
        check(shipIt?.group == "Slack" && shipIt?.isSmart == true && shipIt?.blockers == [Blocker.appUpdate("com.tinyspeck.slackmacgap", "Slack")],
              "offers update downloads that were installed")
        var waiting = cacheOptions
        waiting.running = ["/Applications/Slack.app/Contents/Frameworks/Squirrel.framework/Resources/ShipIt com.tinyspeck.slackmacgap.ShipIt /x/ShipItState.plist"]
        let pending = AppCacheScanner.scan(waiting).first { $0.id == "appcache-shipit-com.tinyspeck.slackmacgap" }
        check(pending?.isLocked == true && pending?.countsInTotal == false
              && ProcessSnapshot(entries: [.init(cpu: 0, command: waiting.running[0], executable: "ShipIt")], bundleIDs: [])
                .isActive(Blocker.appUpdate("com.tinyspeck.slackmacgap", "Slack"))
              && !ProcessSnapshot(entries: [.init(cpu: 0, command: waiting.running[0], executable: "ShipIt")], bundleIDs: [])
                .isActive(Blocker.appUpdate("com.figma.Desktop", "Figma")),
              "never deletes an update that's waiting to be installed, and waits only for that app's updater")
        var chrome = cacheItem("appcache-browser-com.google.Chrome")
        check(chrome?.impact == .rebuild && chrome?.recommended == true
              && relative(chrome).contains("Library/Caches/Google/Chrome") && relative(chrome).contains(support + "Google/Chrome/Default/GPUCache"),
              "a browser's web cache is in Smart Clean only when the browser wasn't used for a while")
        cacheOptions.runningBundleIDs = ["com.google.Chrome"]
        chrome = AppCacheScanner.scan(cacheOptions).first { $0.id == "appcache-browser-com.google.Chrome" }
        check(chrome?.recommended == false && chrome?.detail?.hasPrefix("Open now") == true, "never recommends the cache of an open browser")
        check(cacheItem("appcache-adobe-media")?.action.paths.map(\.lastPathComponent) == ["clip.cfa"]
              && cacheItem("appcache-ipsw-\(cacheHome.path)/Library/iTunes/iPhone Software Updates/iPhone_26.2_Restore.ipsw") != nil,
              "finds Adobe's media cache and iPhone updates")
        check(caches.allSatisfy { $0.action.paths.allSatisfy(Cleaner.isSafeToDelete) && $0.category == Category.appCaches && !$0.movesToTrash },
              "every app cache passes the deletion guard")

        print("Runtime versions")
        let rtHome = root.appendingPathComponent("rthome")
        func place(_ rel: String, _ text: String = "x", modified: Date? = nil) {
            let url = rtHome.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8))
            if let modified { try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        }
        for rel in [".nvm/versions/node/v16.0.0/bin/node", ".nvm/versions/node/v18.20.4/bin/node", ".nvm/versions/node/v20.15.0/bin/node",
                    ".nvm/versions/node/v22.1.0/bin/node", ".local/share/mise/installs/node/20.0.0/bin/node",
                    ".rbenv/versions/3.4.4/bin/ruby", ".rbenv/versions/3.4.5/bin/ruby", ".rbenv/versions/4.0.10/bin/ruby",
                    ".pyenv/versions/3.8.10/bin/python", ".pyenv/versions/3.9.1/bin/python", ".pyenv/versions/3.10.4/envs/proj/bin/python",
                    ".pyenv/versions/3.11.9/bin/python", ".pyenv/versions/3.12.1/bin/python",
                    ".sdkman/candidates/java/11.0.2-tem/bin/java", ".sdkman/candidates/java/17.0.9-tem/bin/java",
                    ".sdkman/candidates/java/21.0.2-tem/bin/java", ".sdkman/candidates/gradle/8.5/bin/gradle",
                    "sdk/go1.21.0/bin/go", "sdk/go1.22.1/bin/go", "sdk/gotools/x",
                    ".rustup/toolchains/stable-aarch64-apple-darwin/bin/rustc", ".rustup/toolchains/nightly-2024-01-01-aarch64-apple-darwin/bin/rustc",
                    ".gradle/jdks/OpenJDK21U-jdk_aarch64_mac_hotspot_21.0.7_6.tar.gz", ".gradle/jdks/eclipse_adoptium-21-aarch64-os_x.2/bin/java",
                    "Library/Java/JavaVirtualMachines/corretto-17.0.9/Contents/Home/bin/java"] {
            place(rel)
        }
        place(".rbenv/versions/3.3.0/installed", modified: later)
        place(".rbenv/version", "system\n")
        place(".nvm/alias/default", "18")
        place(".rustup/settings.toml", "version = \"12\"\ndefault_toolchain = \"stable-aarch64-apple-darwin\"\n")
        try? FileManager.default.createSymbolicLink(atPath: rtHome.appendingPathComponent(".sdkman/candidates/java/current").path, withDestinationPath: "21.0.2-tem")
        try? FileManager.default.createSymbolicLink(atPath: rtHome.appendingPathComponent(".local/share/mise/installs/node/latest").path, withDestinationPath: "20.0.0")
        place(".local/pipx/venvs/black/pyvenv.cfg", "home = \(rtHome.path)/.pyenv/versions/3.9.1/bin\n")
        place("repos/web/.nvmrc", "v20 # LTS\n")
        place("repos/web/.sdkmanrc", "java=17.0.9-tem\n")
        place("repos/web/.venv/pyvenv.cfg", "home = \(rtHome.path)/.pyenv/versions/3.11.9/bin\nversion = 3.11.9\n")
        place("repos/web/.idea/misc.xml", #"<component name="ProjectRootManager" project-jdk-name="corretto-17.0.9" project-jdk-type="JavaSDK" />"#)
        place("repos/web/node_modules/x/.ruby-version", "3.4.5")
        place("repos/old/backend/.ruby-version", "ruby-3.4.4\n")
        place("repos/odd/.python-version", "miniconda3-latest\n")
        let web = Repo(url: rtHome.appendingPathComponent("repos/web"), lastActivity: later)
        let old = Repo(url: rtHome.appendingPathComponent("repos/old"), lastActivity: Date())
        var rtOptions = RuntimeScanner.Options(home: rtHome, now: later)
        rtOptions.repos = [web, old]
        rtOptions.gradleHome = rtHome.appendingPathComponent(".gradle")
        rtOptions.running = ["\(rtHome.path)/.nvm/versions/node/v16.0.0/bin/node server.js"]
        var runtimes = RuntimeScanner.scan(rtOptions)
        func rt(_ rel: String) -> CleanItem? { runtimes.first { $0.id == "runtime-" + rtHome.appendingPathComponent(rel).path } }
        func offered(_ rel: String) -> Bool { rt(rel)?.recommended == true && rt(rel)?.lockedReason == nil }
        check(offered(".rbenv/versions/3.4.5") && offered(".pyenv/versions/3.8.10") && offered(".sdkman/candidates/java/11.0.2-tem")
              && offered("sdk/go1.21.0") && offered(".rustup/toolchains/nightly-2024-01-01-aarch64-apple-darwin")
              && rt(".rbenv/versions/3.4.5")?.note.contains("rbenv install 3.4.5") == true,
              "offers versions no repo pins, with the command that brings them back")
        check(rt(".nvm/versions/node/v18.20.4")?.lockedReason != nil && rt(".sdkman/candidates/java/21.0.2-tem")?.lockedReason != nil
              && rt(".rustup/toolchains/stable-aarch64-apple-darwin")?.lockedReason != nil,
              "never offers the default version (nvm alias, SDKMAN! current, rustup default)")
        check(rt(".nvm/versions/node/v20.15.0")?.recommended == false && rt(".local/share/mise/installs/node/20.0.0")?.recommended == false
              && rt(".sdkman/candidates/java/17.0.9-tem")?.recommended == false && rt(".nvm/versions/node/v20.15.0")?.impact == .rebuild,
              "keeps what an active repo pins (.nvmrc \"v20\" → newest 20.x of each manager, .sdkmanrc)")
        check(rt(".pyenv/versions/3.11.9")?.recommended == false && rt(".pyenv/versions/3.11.9")?.note.contains("web") == true
              && rt(".pyenv/versions/3.9.1")?.recommended == false && rt(".pyenv/versions/3.9.1")?.note.contains("black (pipx)") == true,
              "keeps the Python a repo's .venv or a pipx tool runs on")
        check(rt(".rbenv/versions/3.4.4")?.recommended == true && rt(".rbenv/versions/3.4.4")?.impact == .rebuild
              && rt(".rbenv/versions/3.4.4")?.note.contains("old") == true,
              "a version only stale repos pin (in a subfolder) is in Smart Clean, marked as a rebuild")
        check(rt(".pyenv/versions/3.10.4")?.impact == .data && rt(".pyenv/versions/3.10.4")?.recommended == false
              && rt(".nvm/versions/node/v16.0.0")?.lockedReason != nil && rt(".rbenv/versions/3.3.0")?.recommended == false
              && rt(".nvm/versions/node/v22.1.0")?.recommended == false && rt(".rbenv/versions/4.0.10")?.recommended == false,
              "keeps a version with virtualenvs, one in use, one just installed and the newest one")
        check(rt(".local/share/mise/installs/node/latest") == nil && rt("sdk/gotools") == nil && rt(".sdkman/candidates/java/current") == nil,
              "skips links to versions and folders that aren't versions")
        let gradleJDK = runtimes.first { $0.id == "runtime-gradle-jdk-archives" }
        check(gradleJDK?.impact == .safe && gradleJDK?.recommended == true && gradleJDK?.action.paths.map(\.lastPathComponent) == ["OpenJDK21U-jdk_aarch64_mac_hotspot_21.0.7_6.tar.gz"]
              && rt(".gradle/jdks/eclipse_adoptium-21-aarch64-os_x.2")?.title == "JDK 21 · Eclipse Adoptium"
              && rt("Library/Java/JavaVirtualMachines/corretto-17.0.9")?.note.contains("web") == true,
              "offers Gradle's leftover JDK downloads; keeps its JDKs and the IDE's out of Smart Clean")
        rtOptions.repos.append(Repo(url: rtHome.appendingPathComponent("repos/odd"), lastActivity: later))
        runtimes = RuntimeScanner.scan(rtOptions)
        check(rt(".pyenv/versions/3.8.10")?.recommended == false && offered(".rbenv/versions/3.4.5"),
              "a pin DevSpace can't read (miniconda3-latest) keeps every Python out of Smart Clean, and only Python")
        let pins = RuntimeScanner.pins(in: rtHome, names: []) + RuntimeScanner.miseTools("[env]\nnode = \"1\"\n[tools]\nnode = \"20\"\npython = [\"3.12\", \"3.11\"]\njava = { version = \"temurin-21\" }\n")
        let lts = RuntimeScanner.resolve("lts/iron", RuntimeScanner.installs(rtOptions).filter { $0.manager == "nvm" })
        check(pins.map { "\($0.runtime) \($0.pin)" } == ["node 20", "python 3.12", "python 3.11", "java temurin-21"] && lts?.first?.version == "20.15.0",
              "reads mise.toml and resolves nvm's lts/iron")
        check(runtimes.allSatisfy { $0.action.paths.allSatisfy(Cleaner.isSafeToDelete) && $0.category == Category.runtimes && !$0.movesToTrash },
              "every runtime version passes the deletion guard")
        try? FileManager.default.removeItem(at: root)

        print("Processes")
        check(ProcessControl.refusal(ProcessIdentity(pid: 1, start: 0)) != nil, "refuses to stop launchd")
        if let me = ProcessControl.bsdInfo(getpid()) {
            check(ProcessControl.refusal(ProcessIdentity(pid: getpid(), start: me.start)) != nil, "refuses to stop itself")
        }
        if let parent = ProcessControl.bsdInfo(getppid()) {
            check(ProcessControl.refusal(ProcessIdentity(pid: getppid(), start: parent.start)) != nil, "refuses to stop what started it")
        }
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["300"]
        try? sleeper.run()
        if let info = ProcessControl.bsdInfo(sleeper.processIdentifier) {
            let identity = ProcessIdentity(pid: sleeper.processIdentifier, start: info.start)
            check(ProcessControl.refusal(ProcessIdentity(pid: identity.pid, start: identity.start + 1)) != nil, "refuses a reused process ID")
            check(ProcessControl.refusal(identity) == nil, "allows a process of its own user")
            let errors = ProcessControl.terminate([identity], timeout: 5)
            check(errors.isEmpty && !ProcessControl.isAlive(identity), "stops a process politely with SIGTERM \(errors)")
        } else {
            check(false, "could start a test process")
        }

        let log = """
        2026-12-10T15:45:41.264+0200 [INFO] [org.gradle.launcher.daemon.server.DaemonRegistryUpdater] Marking the daemon as busy, address: x
        2026-12-10T15:50:11.742+0200 [INFO] [org.gradle.launcher.daemon.server.DaemonRegistryUpdater] Marking the daemon as idle, address: x
        2026-12-10T16:25:40.540+0200 [DEBUG] [org.gradle.launcher.daemon.server.Daemon] Finished periodic daemon health check.
        """
        let state = GradleDaemonLog.parse(log)
        let expected = ISO8601DateFormatter().date(from: "2026-12-10T13:50:11Z")!
        check(state?.busy == false && abs((state?.date ?? .distantPast).timeIntervalSince(expected)) < 1,
              "reads Gradle's own idle marker, not its health checks")

        let now = Date()
        func proc(_ pid: Int32, _ ppid: Int32, _ path: String, _ command: String, age: TimeInterval, cpu: Double = 0, mb: Int64 = 100) -> ProcInfo {
            ProcInfo(pid: pid, ppid: ppid, uid: getuid(), start: UInt64((now.timeIntervalSince1970 - age) * 1_000_000), cpu: cpu,
                     command: command, path: path, footprint: mb * 1_000_000)
        }
        var procs = [
            proc(50, 1, "/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", "Terminal", age: 90_000),
            proc(51, 50, "/bin/zsh", "-zsh", age: 9000),
            proc(100, 1, "/opt/homebrew/bin/node", "node /p/web/node_modules/astro/bin/astro.mjs preview --port 4329", age: 3 * 86400),
            proc(101, 1, "/opt/homebrew/bin/node", "node /opt/homebrew/lib/node_modules/some-service/index.js", age: 86400),
            proc(102, 1, "/Applications/Foo.app/Contents/MacOS/node", "node helper.js", age: 86400),
            proc(103, 1, "/opt/homebrew/bin/node", "node /usr/local/lib/node_modules/pm2/lib/Daemon.js", age: 86400),
            proc(200, 51, "/Users/u/.local/share/claude/versions/2.1.0", "claude", age: 3600),
            proc(201, 200, "/opt/homebrew/bin/node", "node /opt/homebrew/bin/firebase mcp", age: 3600),
            proc(300, 51, "/opt/homebrew/bin/node", "node /p/app/node_modules/.bin/vite --port 5173", age: 600),
            proc(301, 51, "/opt/homebrew/bin/node", "node build.js --watch", age: 600),
            proc(400, 1, "/jdk/bin/java", "java -Xmx8g -cp /g/lib/gradle-daemon-main-9.9.3.jar org.gradle.launcher.daemon.bootstrap.GradleDaemon 9.9.3",
                 age: 7200, mb: 8000),
            proc(401, 1, "/jdk/bin/java", "java -cp /k/kotlin-compiler-embeddable-2.3.0.jar org.jetbrains.kotlin.daemon.KotlinCompileDaemon",
                 age: 7200, mb: 1000),
        ]
        var input = ToolScanInput(table: ProcessTable(procs), now: now)
        input.ownPID = 99_999
        input.launchdPIDs = [101]
        input.ports = { _ in [100: [4329], 300: [5173]] }
        input.gradleState = { _, _ in GradleDaemonLog.State(busy: false, date: now.addingTimeInterval(-2 * 3600)) }
        let tools = ToolScanner.scan(input)
        func tool(_ prefix: String) -> ToolProcess? { tools.first { $0.id.hasPrefix(prefix) } }
        check(tool("dev-100-")?.isSuggested == true && tool("dev-100-")?.title == "astro preview",
              "suggests a dev server whose terminal was closed days ago (\(tool("dev-100-")?.title ?? "missing"))")
        check(tool("dev-101-") == nil && tool("dev-102-") == nil && tool("dev-103-") == nil,
              "skips launchd services, runtimes inside apps and process managers")
        check(tool("dev-300-")?.recommended == false && tool("dev-301-") == nil,
              "lists a server in an open terminal without suggesting it; ignores scripts without a port")
        check(tool("claude-200-")?.action == StopAction.none && tool("dev-201-") == nil, "never offers to stop Claude Code or its MCP servers")
        check(tool("gradle-400-")?.isSuggested == true && tool("kotlin-401-")?.isSuggested == true, "suggests daemons idle for 2 hours")
        procs.append(proc(500, 51, "/jdk/bin/java", "java -cp gradle-wrapper.jar org.gradle.wrapper.GradleWrapperMain assembleDebug", age: 30, cpu: 50))
        input.table = ProcessTable(procs)
        let building = ToolScanner.scan(input)
        check(building.first { $0.id.hasPrefix("gradle-400-") }?.lockedReason != nil && !building.contains { $0.autoStoppable && $0.canStop },
              "never stops daemons during a Gradle build")

        // End to end with a real process: a local web server whose "terminal" (sh) is gone, like after closing a tab.
        if Shell.run("/usr/bin/xcode-select", ["-p"]).status == 0 {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("devspace-selftest-\(getpid())")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // `;` (not `&&`) so only python goes to the background and sh exits right away, leaving python to launchd.
            Shell.run("/bin/sh", ["-c", "cd '\(folder.path)' || exit 1; nohup /usr/bin/python3 -m http.server 0 --bind 127.0.0.1 </dev/null >/dev/null 2>&1 &"],
                      timeout: 10)
            var found: ToolProcess?
            for _ in 0..<50 where found == nil {
                Thread.sleep(forTimeInterval: 0.2)
                found = ToolScanner.live().first {
                    $0.group == .devServers && $0.folder.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
                        == folder.resolvingSymlinksInPath().path && ($0.detail ?? "").contains("port")
                }
            }
            // Right after start-up it may still use CPU: then it's locked as "working", which is the safe answer too.
            check(found?.title == "http.server" && found?.badge?.text == "Terminal closed" && found?.recommended == false
                  && (found?.lockedReason == nil || found?.lockedReason?.hasPrefix("Working right now") == true),
                  "finds a live server with its folder and port, not suggested while young "
                      + "(\(found?.title ?? "not found"), \(found?.badge?.text ?? "no badge"), \(found?.lockedReason ?? "unlocked"))")
            if let found, case .terminate(let identities) = found.action {
                let errors = ProcessControl.terminate(identities)
                check(errors.isEmpty && identities.allSatisfy { !ProcessControl.isAlive($0) }, "stops it \(errors)")
            }
            try? FileManager.default.removeItem(at: folder)
        }

        print("\nFeedback")
        let subject = Feedback.subject(version: "1.2.3")
        let mailBody = Feedback.body(details: ["DevSpace 1.2.3 · a&b=c?d+e#f 100%"])
        let mail = Feedback.url(subject: subject, body: mailBody)
        let query = mail.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        check(mail?.scheme == "mailto" && query?.path == Feedback.address, "opens a new email to \(Feedback.address)")
        check(query?.queryItems?.count == 2 && query?.queryItems?.first { $0.name == "subject" }?.value == subject
              && query?.queryItems?.first { $0.name == "body" }?.value == mailBody,
              "subject and body survive &, =, ?, +, #, % and line breaks")
        check(Feedback.questions.allSatisfy { mailBody.contains($0) } && mailBody.contains("Show Cleanup Log"),
              "has every question and points to the log")

        print(failures == 0 ? "\nAll checks passed" : "\n\(failures) checks FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
