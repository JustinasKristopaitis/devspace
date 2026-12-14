# DevSpace

A small Mac app that shows what fills your disk and frees space safely: developer caches **without slowing down your next build**, plus apps and files you haven't used for months.

**[⬇ Download DevSpace for Mac](https://github.com/JustinasKristopaitis/devspace/releases/latest/download/DevSpace.dmg)** · macOS 14 or newer · free and open source · updates itself

The usual problem: the disk fills up mid-build, you delete all of DerivedData and `~/.gradle`, and the next builds take forever. DevSpace marks every item with what deleting it will cost you, and **Smart Clean** only picks what you won't notice.

It works for iOS, Android and KMP developers, and also for people on VS Code, Cursor, IntelliJ, Docker, Node, Python, Go, Rust, JVM and more: **Runtime versions** finds the Node, Python, Ruby and Java versions that nvm, pyenv, rbenv, SDKMAN! or mise keep and none of your projects pins. Not a developer? **App caches** cleans what your browser, Slack, Teams, Figma, Notion and other apps keep (you stay signed in), and **Unused apps** and **Old files** find forgotten installers, videos and apps. Everything you don't use can be turned off in Settings → Sources.

## Install

1. **[Download DevSpace.dmg](https://github.com/JustinasKristopaitis/devspace/releases/latest/download/DevSpace.dmg)**
2. Open it and drag **DevSpace** to **Applications**.
3. Open DevSpace from Applications (or Spotlight). It's signed and notarized by Apple, so it opens like any other app.

The first time, macOS asks whether DevSpace may look in Desktop, Documents and Downloads: that's for **Old files**. No Terminal, Xcode or Homebrew needed.

**Updates** come by themselves: when there's a new version, DevSpace offers to install it (or Settings → General → Check for Updates).

**Uninstall**: quit DevSpace (menu bar icon → Quit) and drag it from Applications to the Trash. Its settings and log are in `~/Library/Application Support/DevSpace`, `~/Library/Logs/DevSpace` and `~/Library/Preferences/com.devspace.cleaner.plist`.

## Privacy

DevSpace runs entirely on your Mac: no account, no analytics, no tracking. It looks at file names, sizes and dates to measure what can be cleaned, and nothing about your files leaves your Mac. The only network request is the daily update check to GitHub (`appcast.xml`), which you can turn off in Settings → General. Everything it cleans is written to a log (Help → Show Cleanup Log).

## What it finds

| Source | Examples |
|---|---|
| **Xcode** | DerivedData per project (with last-opened date and workspace path), split into index / build / packages / logs; old iOS DeviceSupport; archives; XCTest device clones; documentation cache; SwiftPM / CocoaPods / Carthage caches |
| **iOS Simulators** | Caches & tmp inside every simulator, unavailable simulators, erase per simulator, old runtimes, stale dyld caches |
| **Android & Gradle** | Gradle caches/distributions of versions no repo uses, daemon logs, dependency cache, old Android Studio versions, unused system images, old NDK / build tools, Kotlin/Native toolchains |
| **Android Emulators** | Quick Boot snapshots, wipe data, delete AVD |
| **Editors & IDEs** | VS Code, Cursor, Windsurf, VSCodium: caches, old versions, workspace data of deleted folders, replaced extensions. All JetBrains IDEs (IntelliJ, PyCharm, WebStorm, GoLand, Rider, CLion, …): old versions, logs, caches; Toolbox downloads and rollback copies. Zed, Sublime. **Data left behind by editors you uninstalled** |
| **Docker** | Build cache, unused and dangling images, stopped containers, unused volumes (via `docker … prune`); Docker Desktop / OrbStack |
| **Languages & packages** | npm (incl. `npx` packages), Yarn, pnpm, Corepack, Bun, Deno, Electron, Playwright, Cypress, Puppeteer · pip, uv, Poetry, Conda, pre-commit · Go build & module cache · Cargo, rustup downloads · Maven, Ivy, Coursier, sbt, SDKMAN · Dart/Flutter, NuGet, Bundler · ccache, sccache · Terraform, kubectl, Helm, Pulumi, minikube, gcloud · Hugging Face, PyTorch, Ollama, LM Studio |
| **Runtime versions** | Node, Python, Ruby, Java, Go, Rust, Terraform versions from nvm, fnm, Volta, pyenv, uv, rbenv, rvm, chruby, SDKMAN!, goenv, rustup, tfenv, mise, asdf; JDKs Gradle and IntelliJ / Android Studio downloaded. Versions your repos pin and your default version are kept (see below) |
| **Claude** | Claude Code MCP/debug logs, old CLI versions, old sessions; Claude app caches, VM image, simulator builds |
| **Repositories** | Build outputs and dependencies in your git repos: Gradle, Xcode, SwiftPM, Cargo `target/`, Flutter, Next/Nuxt/Turbo/Nx/Parcel/Angular caches, `node_modules/`, Python venvs and caches, .NET `bin/obj`, CMake, Zig, Haskell, Terraform and Terragrunt, Serverless and AWS SAM builds, `Pods/` |
| **App caches** | Browsers (Chrome, Edge, Brave, Arc, Vivaldi, Opera, Firefox) and every Chromium/Electron app: Slack, Teams, Figma, Notion, Discord, Postman, Bruno, Docker Desktop… Update downloads apps leave behind (`*.ShipIt`), Figma profiles of old versions, Adobe's media cache (Premiere Pro, After Effects), iPhone/iPad software updates (`.ipsw`) |
| **Other** | Homebrew, crash heap dumps (`.hprof`), Trash, and **your own cache folders** (Settings → Sources) |
| **Unused apps, Old files** | Apps you haven't opened for months with their data, data left by removed apps, big forgotten files (see below) |

## Your apps & files: Unused apps, Old files

Developer caches aren't the only thing that fills a disk. Two more sections list your own things you haven't used for a long time (default 90 days, Settings → General → "Unused after"):

| Section | What you see |
|---|---|
| **Unused apps** | Apps in /Applications and ~/Applications not used for that long, with their data in ~/Library (Application Support, Caches, Logs, preferences, saved state; an editor's ~/.cursor or ~/.vscode). "Last used" combines when it was last opened (Spotlight), updated, or saved settings or data, so apps that run in the background aren't called unused |
| **Left behind by removed apps** | Folders over 100 MB in ~/Library/Application Support that no installed app goes by, unchanged for a while; an editor's dot folder after the editor was deleted |
| **Old files** | Files over 100 MB anywhere in your home folder, and anything over 100 MB at the top of Downloads and Desktop (folders as a whole), grouped as installers, videos, archives, virtual machines… with their folder, when they were last opened, changed or added, and the website they were downloaded from. An installer of an app that's already installed (e.g. `Xcode_27.2.xip`) shows up after 14 days |

Safety:

- **Never part of Smart Clean**, never cleaned automatically. You select each one.
- **They go to the Trash**, not deleted, so you can put them back. The space is freed when you empty the Trash (Other → Empty Trash, or Finder).
- Not looked at: ~/Library (except the app data above), hidden folders, git repositories, `node_modules`/`build` folders, Photos and Music libraries, sandboxed apps' containers.
- A running app is never listed. Apps installed for all users, or protected by macOS App Management, are shown but locked: drag them to the Trash in Finder.
- iCloud Drive files are marked: moving one to the Trash removes it from your other devices too.
- macOS asks once for access to Desktop, Documents and Downloads. To skip it, turn off Old files in Settings → Sources.

**Crash heap dumps** (Other): when Android Studio, IntelliJ or Gradle runs out of memory, the JVM writes a `.hprof` of several GB into your home folder, the project or Gradle's daemon folder, and nothing removes it. They're in Smart Clean once they're older than "Treat as old after".

## App caches: browsers, chat, design and other apps

Apps built on Chromium or Electron (most chat, meeting, design and API tools) keep web, code and graphics caches that grow to hundreds of MB or several GB each. DevSpace recognises them by the folders Chromium itself makes, so it works for apps it has never heard of, and it only offers those folders:

- **Deleted**: `Cache`, `Code Cache`, `GPUCache`, shader caches, `Service Worker/CacheStorage`, crash reports, and the app's `~/Library/Caches/<app id>`.
- **Never touched**: cookies, Local Storage, IndexedDB, settings, history, passwords, downloads. You stay signed in and keep your data.
- **The app must be closed**: an open app's caches are skipped; the confirm sheet has a Quit button for each one.
- Apps' caches and update downloads (`~/Library/Caches/<app id>.ShipIt`, kept after an update is installed) are 🟢 and part of Smart Clean. A browser's web cache is 🟠 (sites load slower once) and part of Smart Clean only when you haven't used that browser for *N* days.
- Adobe's media cache (Premiere Pro, After Effects, Media Encoder) grows without limit; it's 🟠, and in Smart Clean when nothing wrote to it for *N* days. iPhone/iPad software updates Finder downloaded (`~/Library/iTunes/… Software Updates`) are 🟠 too.
- Not looked at: sandboxed apps (new Teams, Outlook, Safari, WhatsApp keep their caches in containers macOS protects), and folders macOS doesn't let DevSpace read (Chrome protects its profile; its web cache in `~/Library/Caches` is still offered). Editors, IDEs and Claude are under their own sources.

## Runtime versions: Node, Python, Ruby, Java…

Version managers keep every version you ever installed side by side, each 100 MB to 1 GB with its global packages, and never remove one by themselves. DevSpace reads which versions your repos pin and offers the rest:

- **Pins it reads** in every repo and its subfolders (so `iosApp/.ruby-version` in a KMP repo or `backend/.nvmrc` in a monorepo count): `.nvmrc`, `.node-version`, `.python-version`, `.ruby-version`, `.java-version`, `.go-version`, `.terraform-version`, `rust-toolchain(.toml)`, `.tool-versions`, `mise.toml`, `.sdkmanrc`, `"volta"` in `package.json`. A pin like `20` or `lts/iron` means the newest 20.x installed, the way nvm reads it.
- **Never offered**: your default version (nvm's `default` alias, `~/.rbenv/version`, SDKMAN!'s `current`, the rustup default…) and a version something is running from. A Python that a repo's `.venv` or a pipx / `uv tool` tool runs on counts as used, and a pyenv version with virtualenvs inside is 🔴.
- **Smart Clean** takes 🟠 versions no repo pins (or only repos untouched for *N* days), except the newest version of each language and versions installed in the last *N* days. Each item shows the command that installs it again (`rbenv install 3.4.5`). If a repo pins something DevSpace can't read (`miniconda3-latest`, a jenv JDK name), it suggests nothing for that language.
- Gradle keeps the archive of every JDK it downloads for `jvmToolchain(…)` after unpacking it: 🟢. The JDKs themselves (`~/.gradle/jdks`, `~/Library/Java/JavaVirtualMachines`) are listed, never in Smart Clean.

## Memory: Running tools

Besides disk space, DevSpace shows which developer tools are in memory right now and which of them are idle. It is not a "RAM cleaner": macOS uses free memory as cache on purpose, so DevSpace never purges anything. It only lists real processes and what stopping each one costs.

| Group | What you see | Suggested to stop when |
|---|---|---|
| **Gradle & Kotlin daemons** | Version, memory, max heap, who started it, time since its last build (read from the daemon's own busy/idle log markers) | No build for over an hour. Gradle itself waits 3 hours |
| **Dev servers & scripts** | node / python / ruby / bun / deno / java processes with their project folder and port | Its terminal was closed (parent is gone) over 2 hours ago and it's idle ("Forgotten") |
| **iOS Simulators, Android Emulators** | Booted devices and their memory | Never: you may be using them. "Shut Down" keeps their data |
| **Docker** | Docker Desktop / OrbStack incl. its VM, running containers | No containers are running |
| **Xcode helpers** | SourceKit, build service etc. still in memory after Xcode was closed | Over 200 MB, and no Xcode build is running |
| **Open IDEs & editors** | Android Studio, Xcode, IntelliJ, VS Code, Cursor… | Never: "Quit" is a normal quit that asks to save |
| **Claude Code sessions** | Each session with its MCP servers | Never: information only |

Safety:

- Stopping sends a polite SIGTERM (like quitting the tool yourself) and waits. DevSpace never uses `kill -9`; a process that doesn't stop is left running and reported.
- A process is identified by its pid **and** start time, so a reused pid can never be hit. Everything is checked again right before stopping.
- Never stopped: macOS processes, other users' processes, DevSpace itself or whatever started it, Claude Code, launchd services (`brew services`), process managers (pm2), and anything working right now (CPU) or during a Gradle/Xcode build.
- Opt-in (Settings → General → Memory): stop idle Gradle/Kotlin daemons automatically when memory pressure is high. At most every 15 minutes, with a notification.
- Every stop is written to the cleanup log.

## How it decides

Every item has one of three levels, shown as colour and shape (✓ ◷ ⚠):

- 🟢 **No side effects**: logs, leftovers of old tool versions and uninstalled apps, caches nothing uses anymore, caches apps make again by themselves.
- 🟠 **One-time slowdown**: recreated automatically, but the next build, sync or launch is slower once.
- 🔴 **Removes data**: simulator/emulator contents, archives (dSYMs), Docker volumes, settings of uninstalled apps, old Claude sessions, a Python version with virtualenvs. Never in Smart Clean, and you have to confirm with an extra checkbox.

**Smart Clean** = all 🟢 items, plus 🟠 items for things you haven't used in *N* days (default 14): DerivedData of projects you haven't opened, build outputs of repos with no git activity, Gradle and Node/Python/Ruby/Java versions used only by old repos or by none.

Right-click any item → **Never Include in Smart Clean** to keep it out (Settings → Exclusions to undo).

### Safety

- **Everything is checked again right before deleting.** The affected sources are rescanned; items that vanished, got locked, or were used again since the scan are skipped and listed.
- **Running simulators and emulators are shown with a `Running` badge and locked.** They can't be selected.
- **Running builds are never disturbed.** Xcode and Gradle builds are detected; items they use wait until the build finishes. Gradle/Kotlin daemons are only stopped when idle.
- Items that need an app to be closed (Android Studio, Cursor, IntelliJ, Claude, …) are skipped until you quit it. The confirm sheet has a "Quit" button for each.
- Repo folders are only offered if `git check-ignore` says they're ignored **and** `git ls-files` finds no tracked files inside.
- A hard guard refuses to delete: anything outside your home folder (except the simulator dyld cache), top-level folders like `~/Library/Caches`, any git repository itself, and anything under `~/.ssh`, `~/.gnupg`, `~/.aws`, Keychains, Mail, Photos, iCloud Drive and cloud storage folders.
- Your own cache folders can't contain a git repository; DevSpace refuses to add such a folder.
- An uninstalled app counts as "left over" only if Launch Services doesn't know it, it isn't running, there is no `.app` with its name, and its data hasn't been touched for *N* days.
- Expand any item to see the exact paths and commands. Every clean is written to `~/Library/Logs/DevSpace/cleanup.log`.
- Files are deleted right away (moving them to the Trash wouldn't free space).

## Use

- **Menu bar**: free space is always visible and turns red below your threshold. Click it for a breakdown and one-click Smart Clean.
- **Window**: Overview → Smart Clean card, totals per impact and the biggest items. The sidebar lists each source sorted by size (sources with nothing to clean are hidden). Filter by impact, select per item or per group, search across everything from the toolbar.
- **Right-click** an item: Show in Finder, Copy Path, exclude from Smart Clean.
- **Settings** (⌘,):
  - *General*: "treat as old after N days", "unused after N days" for apps and files, low-space threshold, notification, **opt-in automatic clean of 🟢 items when space is low** (at most once an hour), open at login, updates and About.
  - *Sources*: turn sources on/off, folders to search for git repos (default: your home folder, 4 levels deep), your own cache folders with an impact level.
  - *Exclusions*: items you keep out of Smart Clean.
- **Memory → Running tools**: memory pressure, what each dev tool uses, "Stop Idle Tools". The menu bar shows memory pressure too.
- The low-space notification has a "Review Smart Clean…" button.
- Shortcuts: ⌘R rescan, ⌘K Smart Clean, ⌘↩ clean selected.
- **Feedback**: Help → Send Feedback… (or the envelope in the menu bar, or Settings → General → About) opens a new email in your mail app with a few short questions and your DevSpace, macOS, Mac and disk details. You see everything before you send it.
- Sizes from the last scan appear instantly (marked ≈) while the new scan measures.

## Development

### Build from source

Requirements: Xcode command line tools (Swift 5.10+).

```bash
git clone https://github.com/JustinasKristopaitis/devspace.git && cd devspace
./build.sh --install     # builds, copies to /Applications and opens it
```

`./build.sh` alone builds `dist/DevSpace.app` and `dist/DevSpace.zip`. Without a Developer ID certificate it's signed ad-hoc: fine on your own Mac, but other Macs will warn about it.

### Command line

```bash
DS=dist/DevSpace.app/Contents/MacOS/DevSpace
$DS --dump [--repos] [--paths] [--stale-days 30] [--only editors,docker]   # read-only report
$DS --dump --only apps,files --old-days 30 --details                       # unused apps and old files with explanations
$DS --memory                                                               # read-only report of dev tools in memory
$DS --selftest                                                             # deletion guard, process guard and parser checks
$DS --snapshot ./shots                                                     # PNG of every screen
```

### Project layout

```
Sources/DevSpace/
  Model.swift            CleanItem, Impact, Category, Blocker
  System.swift           shell, fast folder sizes (getattrlistbulk), process snapshot, app lookup
  ScanEngine.swift       runs scanners in parallel, shared rules, size cache, history and log
  Scanners/              one file per source: what exists, impact, Smart Clean rule
  Memory/                process table (libproc), dev tool classification, safe stop, memory pressure
  Cleaner.swift          deletion, admin prompt, live running-state checks, safety guard
  Store.swift            app state: scan, measure, pre-flight check, clean, auto-clean
  Updates.swift          in-app updates (Sparkle)
  About.swift            About panel: author, repository, licenses
  Views/                 SwiftUI: main window, menu bar, confirm sheet, settings
build.sh                 release build → .app bundle (+ Sparkle), signed, + zip
release.sh               notarize and publish a version on GitHub Releases
Scripts/release.conf     repo, notary profile, update key (nothing secret)
Scripts/make-icon.swift  draws the app icon
```

### Adding a tool

Most caches are one line in the `entries` table in `Scanners/ToolchainScanner.swift`:

```swift
Entry(".cache/mytool", "MyTool cache", "MyTool", "Downloaded again on the next run.", .rebuild, false),
```

Repo build folders are one `Rule` in `Scanners/RepoScanner.swift` (folder names plus a file that must sit next to them, e.g. `Cargo.toml` for `target/`). Something that needs logic gets its own scanner returning `[CleanItem]`, plus a `Category` case and a line in `ScanEngine.scanner(for:)`. Run `--dump --paths` and `--selftest` before sharing.

### Publishing (maintainer)

Releases are signed with a Developer ID, notarized by Apple and published on GitHub Releases. The app checks `releases/latest/download/appcast.xml` once a day ([Sparkle](https://sparkle-project.org)).

One-time setup:

1. **Developer ID certificate** (needs an Apple Developer Program membership): Xcode → Settings → Accounts → your team → Manage Certificates → **+** → *Developer ID Application*.
2. **Notarization credentials**: create an app-specific password at account.apple.com → Sign-In and Security, then
   `xcrun notarytool store-credentials devspace-notary --apple-id <your Apple ID> --team-id <your team ID>`
3. **Update-signing key** (Sparkle): `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account devspace` puts it in your login keychain and prints the public key for `Scripts/release.conf`. Back it up once with `generate_keys --account devspace -x key.txt` into a password manager and delete the file: without the key, installed apps can't be updated.
4. Set `GITHUB_REPO` in `Scripts/release.conf` and log in with `gh auth login` (the release switches to the repo owner's account and back).

Each release:

```bash
./release.sh 1.1.0 "Unused apps and old files
Crash heap dumps in Other"
```

It builds, signs, notarizes, staples, signs the update, writes the appcast, tags, pushes and creates the GitHub release with `DevSpace.dmg` (first install) and `DevSpace.zip` (updates). Versions must go up.

Sparkle is the only third-party dependency. Dependabot opens a pull request when it has a new version or a security fix: merge it, then make a release so installed apps get it.

## License

[MIT](LICENSE) © 2026 Justinas Kristopaitis. Updates use [Sparkle](https://sparkle-project.org) ([MIT](https://github.com/sparkle-project/Sparkle/blob/2.x/LICENSE)).
