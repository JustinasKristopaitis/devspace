import Foundation

/// Package-manager and toolchain caches for any language. Entries whose folder doesn't exist are skipped,
/// so this list can safely cover tools nobody on the team uses yet. To add a tool, add a line to `entries`.
enum ToolchainScanner {
    struct Entry {
        var path: String
        var title: String
        var group: String
        var note: String
        var impact: Impact
        var recommended: Bool
        /// Delete the folder's contents instead of the folder itself (keeps permissions/config of the parent).
        var contentsOnly = false

        init(_ path: String, _ title: String, _ group: String, _ note: String, _ impact: Impact, _ recommended: Bool, contentsOnly: Bool = false) {
            self.path = path
            self.title = title
            self.group = group
            self.note = note
            self.impact = impact
            self.recommended = recommended
            self.contentsOnly = contentsOnly
        }
    }

    private static let redownload = "Downloaded again on the next install or build, so that one is slower."

    static let entries: [Entry] = [
        // Node / JavaScript
        Entry(".npm/_logs", "npm logs", "Node.js", "Debug logs from npm.", .safe, true, contentsOnly: true),
        Entry(".npm/_cacache", "npm cache", "Node.js", redownload, .rebuild, false),
        Entry("Library/Caches/Yarn", "Yarn cache", "Node.js", redownload, .rebuild, false),
        Entry(".yarn/berry/cache", "Yarn Berry cache", "Node.js", redownload, .rebuild, false),
        Entry("Library/pnpm/store", "pnpm store", "Node.js", redownload + " Projects keep working until their next `pnpm install`.", .rebuild, false),
        Entry(".local/share/pnpm/store", "pnpm store", "Node.js", redownload, .rebuild, false),
        Entry(".bun/install/cache", "Bun cache", "Node.js", redownload, .rebuild, false),
        Entry("Library/Caches/deno", "Deno cache", "Node.js", redownload, .rebuild, false),
        Entry(".npm/_npx", "npx packages", "Node.js", "Packages you ran with npx: create-* tools, MCP servers… Downloaded again the next time you run one.", .rebuild, false),
        Entry(".cache/node/corepack", "Corepack downloads", "Node.js", "pnpm and Yarn versions Corepack downloaded for projects. Downloaded again when a project needs one.", .rebuild, false),
        Entry("Library/Caches/pnpm", "pnpm metadata cache", "Node.js", "Package metadata. Downloaded again on the next install.", .safe, true),
        Entry("Library/Caches/node-gyp", "node-gyp headers", "Node.js", "Node headers for native modules. Downloaded again on the next native build.", .rebuild, false),
        Entry("Library/Caches/typescript", "TypeScript type cache", "Node.js", "Automatic type downloads for the editor. Recreated in the background.", .safe, true),
        Entry("Library/Caches/electron", "Electron downloads", "Node.js", redownload, .rebuild, false),
        Entry("Library/Caches/electron-builder", "electron-builder cache", "Node.js", redownload, .rebuild, false),
        Entry(".cache/puppeteer", "Puppeteer browsers", "Browser testing", "Downloaded again by `npx puppeteer browsers install` or the next install.", .rebuild, false),
        Entry(".cache/selenium", "Selenium drivers", "Browser testing", "Selenium Manager downloads them again when needed.", .rebuild, false),
        Entry("Library/Caches/ms-playwright", "Playwright browsers", "Browser testing", "Downloaded again by `npx playwright install`.", .rebuild, false),
        // Python
        Entry("Library/Caches/pip", "pip cache", "Python", redownload, .rebuild, false),
        Entry(".cache/uv", "uv cache", "Python", redownload, .rebuild, false),
        Entry("Library/Caches/pypoetry/cache", "Poetry cache", "Python", redownload, .rebuild, false),
        Entry("Library/Caches/pypoetry/artifacts", "Poetry artifacts", "Python", redownload, .rebuild, false),
        Entry("Library/Caches/pypoetry/virtualenvs", "Poetry virtualenvs", "Python", "Each project needs `poetry install` again.", .rebuild, false),
        Entry(".cache/pre-commit", "pre-commit hook environments", "Python", "Recreated the next time the hooks run.", .rebuild, false),
        Entry("miniconda3/pkgs", "Conda package cache", "Python", "Like `conda clean --all`. Environments keep working.", .rebuild, false, contentsOnly: true),
        Entry("miniforge3/pkgs", "Conda package cache", "Python", "Like `conda clean --all`. Environments keep working.", .rebuild, false, contentsOnly: true),
        Entry("anaconda3/pkgs", "Conda package cache", "Python", "Like `conda clean --all`. Environments keep working.", .rebuild, false, contentsOnly: true),
        // Go, Rust
        Entry("Library/Caches/go-build", "Go build cache", "Go", "Like `go clean -cache`. The next build compiles everything.", .rebuild, false),
        Entry("Library/Caches/golangci-lint", "golangci-lint cache", "Go", "Recreated on the next lint run.", .safe, true),
        Entry(".cargo/registry/cache", "Cargo crate downloads", "Rust", redownload, .rebuild, false),
        Entry(".cargo/registry/src", "Cargo extracted sources", "Rust", "Unpacked again from the download cache when needed.", .rebuild, false),
        Entry(".cargo/git/checkouts", "Cargo git checkouts", "Rust", redownload, .rebuild, false),
        Entry(".rustup/downloads", "rustup downloads", "Rust", "Toolchain downloads left after installing.", .safe, true, contentsOnly: true),
        Entry(".rustup/tmp", "rustup temp files", "Rust", "Leftover temp files.", .safe, true, contentsOnly: true),
        // JVM
        Entry(".m2/repository", "Maven local repository", "JVM", "Artifacts are downloaded again by Maven, or Gradle builds that use mavenLocal().", .rebuild, false),
        Entry(".ivy2/cache", "Ivy cache", "JVM", redownload, .rebuild, false),
        Entry("Library/Caches/Coursier", "Coursier cache (Scala)", "JVM", redownload, .rebuild, false),
        Entry(".sbt/boot", "sbt launcher", "JVM", redownload, .rebuild, false),
        Entry(".sdkman/archives", "SDKMAN! downloads", "JVM", "Installer archives. Installed SDKs keep working.", .safe, true, contentsOnly: true),
        Entry(".sdkman/tmp", "SDKMAN! temp files", "JVM", "Leftover temp files.", .safe, true, contentsOnly: true),
        // Others
        Entry(".pub-cache/hosted", "Dart/Flutter package cache", "Dart & Flutter", "Like `flutter pub cache clean`. Run `flutter pub get` in each project.", .rebuild, false),
        Entry(".nuget/packages", "NuGet packages", ".NET", "Restored again on the next build.", .rebuild, false),
        Entry(".bundle/cache", "Bundler cache", "Ruby", redownload, .rebuild, false),
        Entry("Library/Caches/ccache", "ccache", "C / C++", "Compiler cache. The next C/C++ builds are slower.", .rebuild, false),
        Entry("Library/Caches/Mozilla.sccache", "sccache", "C / C++", "Compiler cache. The next builds are slower.", .rebuild, false),
        Entry("Library/Caches/SwiftLint", "SwiftLint cache", "Swift tools", "Lint results cache. Recreated on the next run.", .safe, true),
        Entry(".terraform.d/plugin-cache", "Terraform provider cache", "Infrastructure", "Providers are downloaded again on `terraform init`.", .rebuild, false),
        Entry(".kube/cache", "kubectl discovery cache", "Infrastructure", "Recreated by the next kubectl command.", .safe, true),
        Entry("Library/Caches/helm", "Helm cache", "Infrastructure", "Chart repository indexes and charts. Downloaded again by `helm repo update` and the next install.", .rebuild, false),
        Entry(".pulumi/plugins", "Pulumi plugins", "Infrastructure", "Provider plugins. Downloaded again on the next `pulumi up`.", .rebuild, false),
        Entry(".minikube/cache", "minikube downloads", "Infrastructure", "ISO, Kubernetes binaries and preloaded images. Downloaded again by the next `minikube start`.", .rebuild, false),
        Entry(".config/gcloud/logs", "Google Cloud SDK logs", "Infrastructure", "gcloud command logs.", .safe, true, contentsOnly: true),
        // AI / ML
        Entry(".cache/huggingface/hub", "Hugging Face models & datasets", "AI models", "Downloaded again (often many GB) the next time a script needs them.", .rebuild, false),
        Entry(".cache/torch", "PyTorch hub cache", "AI models", "Downloaded again when needed.", .rebuild, false),
        Entry(".ollama/models", "Ollama models", "AI models", "Pull them again with `ollama pull`.", .rebuild, false),
        Entry(".lmstudio/models", "LM Studio models", "AI models", "Download them again in LM Studio.", .rebuild, false),
        Entry(".cache/lm-studio/models", "LM Studio models", "AI models", "Download them again in LM Studio.", .rebuild, false),
    ]

    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        var items: [CleanItem] = []
        for entry in entries {
            let url = ctx.url(entry.path)
            guard FS.isDirectory(url), !FS.isSymlink(url) else { continue }
            let targets = entry.contentsOnly ? FS.children(url, includeHidden: true) : [url]
            items.append(CleanItem(
                id: "tool-\(entry.path)", category: .toolchains, group: entry.group, title: entry.title,
                detail: url.tildePath, note: entry.note, impact: entry.impact, recommended: entry.recommended,
                action: .remove(targets), sizeURLs: [url], revealURL: url))
        }
        items += goModules(ctx) + playwrightOldRevisions(ctx) + cypressOldVersions(ctx)
        return items
    }

    /// GOMODCACHE files are read-only; the cleaner makes them writable first.
    private static func goModules(_ ctx: ScanContext) -> [CleanItem] {
        var modCache = ctx.url("go/pkg/mod")
        if let go = Shell.which("go", extra: ["/usr/local/go/bin/go"]) {
            let output = Shell.run(go, ["env", "GOMODCACHE"], timeout: 10).output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !output.isEmpty { modCache = URL(fileURLWithPath: output) }
        }
        guard FS.isDirectory(modCache) else { return [] }
        return [CleanItem(
            id: "tool-gomodcache", category: .toolchains, group: "Go", title: "Go module cache", detail: modCache.tildePath,
            note: "Like `go clean -modcache`. Modules are downloaded again on the next build.",
            impact: .rebuild, recommended: false, action: .remove([modCache]), sizeURLs: [modCache], revealURL: modCache)]
    }

    /// Playwright keeps every browser revision it ever downloaded; only the newest of each is used.
    private static func playwrightOldRevisions(_ ctx: ScanContext) -> [CleanItem] {
        let root = ctx.url("Library/Caches/ms-playwright")
        let old = Version.olderSiblings(FS.directories(root))
        guard !old.isEmpty else { return [] }
        return [CleanItem(
            id: "tool-playwright-old", category: .toolchains, group: "Browser testing",
            title: "Old Playwright browser revisions (\(old.count))", detail: old.map(\.lastPathComponent).sorted().joined(separator: ", "),
            note: "Each Playwright update downloads new browsers and keeps the old ones.",
            impact: .safe, recommended: true, action: .remove(old), sizeURLs: old, revealURL: root,
            countsInTotal: false, parentID: "tool-Library/Caches/ms-playwright")]
    }

    private static func cypressOldVersions(_ ctx: ScanContext) -> [CleanItem] {
        let root = ctx.url("Library/Caches/Cypress")
        let versions = FS.directories(root).filter { $0.lastPathComponent.first?.isNumber == true }
        guard versions.count > 1, let newest = Version.newest(versions.map(\.lastPathComponent)) else { return [] }
        let old = versions.filter { $0.lastPathComponent != newest }
        return [CleanItem(
            id: "tool-cypress-old", category: .toolchains, group: "Browser testing",
            title: "Old Cypress binaries (\(old.count))", detail: "Keeping \(newest)",
            note: "Like `cypress cache prune`. Projects on an old Cypress version download it again.",
            impact: .safe, recommended: true, action: .remove(old), sizeURLs: old, revealURL: root)]
    }
}
