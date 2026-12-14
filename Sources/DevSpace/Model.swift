import Foundation
import SwiftUI

enum Impact: Int, CaseIterable, Comparable, Hashable, Codable {
    case safe
    case rebuild
    case data

    static func < (lhs: Impact, rhs: Impact) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .safe: "No side effects"
        case .rebuild: "One-time slowdown"
        case .data: "Removes data"
        }
    }

    var explanation: String {
        switch self {
        case .safe: "Logs, stale caches and leftovers. Your next build is just as fast."
        case .rebuild: "Recreated automatically, but the next build, sync or launch takes longer once."
        case .data: "Things you can't get back automatically: simulator/emulator data, archives, sessions."
        }
    }

    var color: Color {
        switch self {
        case .safe: .green
        case .rebuild: .orange
        case .data: .red
        }
    }

    /// Shape as well as colour, so the level is readable without colour vision.
    var symbol: String {
        switch self {
        case .safe: "checkmark.circle.fill"
        case .rebuild: "clock.arrow.circlepath"
        case .data: "exclamationmark.triangle.fill"
        }
    }
}

enum Category: String, CaseIterable, Identifiable, Hashable, Codable {
    case xcode, simulators, android, emulators, editors, docker, toolchains, runtimes, claude
    case appCaches = "appcaches"
    case repos, other, apps, files

    /// The user's own apps and files, not developer caches: never in Smart Clean, and they go to the Trash.
    var isPersonal: Bool { self == .apps || self == .files }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .xcode: "Xcode"
        case .simulators: "iOS Simulators"
        case .android: "Android & Gradle"
        case .emulators: "Android Emulators"
        case .editors: "Editors & IDEs"
        case .docker: "Docker"
        case .toolchains: "Languages & packages"
        case .runtimes: "Runtime versions"
        case .claude: "Claude"
        case .appCaches: "App caches"
        case .repos: "Repositories"
        case .other: "Other"
        case .apps: "Unused apps"
        case .files: "Old files"
        }
    }

    var subtitle: String {
        switch self {
        case .xcode: "DerivedData, DeviceSupport, archives, SwiftPM / CocoaPods"
        case .simulators: "Simulator caches, runtimes, erase devices"
        case .android: "Gradle, Kotlin/Native, Android Studio, SDK"
        case .emulators: "AVD snapshots, wipe, delete"
        case .editors: "VS Code, Cursor, Windsurf, Zed, IntelliJ and other JetBrains IDEs"
        case .docker: "Images, build cache, containers, volumes"
        case .toolchains: "npm, pnpm, Yarn, Bun, pip, uv, Go, Cargo, Maven, NuGet, AI models…"
        case .runtimes: "Node, Python, Ruby, Java, Go, Rust versions: nvm, pyenv, rbenv, SDKMAN!, mise…"
        case .claude: "Claude Code logs, versions, sessions; Claude app caches"
        case .appCaches: "Browsers, Slack, Teams, Figma, Postman…, app updates, Adobe media cache, iPhone updates"
        case .repos: "build/, node_modules/, target/, .venv/… in your git repos"
        case .other: "Homebrew, crash heap dumps, Trash, your own folders"
        case .apps: "Apps you haven't used for a long time, with their data, and data left by apps you removed"
        case .files: "Big files in your home folder that you haven't opened for a long time"
        }
    }

    var symbol: String {
        switch self {
        case .xcode: "hammer"
        case .simulators: "iphone"
        case .android: "shippingbox"
        case .emulators: "smartphone"
        case .editors: "chevron.left.forwardslash.chevron.right"
        case .docker: "cube.transparent"
        case .toolchains: "square.stack.3d.up"
        case .runtimes: "terminal"
        case .claude: "sparkles"
        case .appCaches: "macwindow.on.rectangle"
        case .repos: "folder"
        case .other: "wrench.and.screwdriver"
        case .apps: "app.dashed"
        case .files: "doc.on.doc"
        }
    }
}

/// Something that has to be closed (or finish) before an item can be cleaned.
struct Blocker: Hashable, Identifiable {
    enum Kind: Hashable {
        /// An app the user can quit from the confirm sheet.
        case app(bundleIDs: [String])
        /// A process to wait for, e.g. a running build. Never killed by DevSpace.
        case activity
        /// Android emulator (qemu); can be closed from the sheet.
        case emulator
        /// A process whose command line contains this text, e.g. an app's updater. Waited for, never stopped.
        case process(String)
    }

    let id: String
    let title: String
    let kind: Kind

    var canQuit: Bool {
        switch kind {
        case .activity, .process: false
        case .app, .emulator: true
        }
    }

    static func app(_ id: String, _ title: String, _ bundleIDs: [String]) -> Blocker {
        Blocker(id: id, title: title, kind: .app(bundleIDs: bundleIDs))
    }

    static let xcode = app("xcode", "Xcode", ["com.apple.dt.Xcode"])
    static let simulator = app("simulator", "Simulator", ["com.apple.iphonesimulator"])
    static let androidStudio = app("android-studio", "Android Studio", ["com.google.android.studio", "com.google.android.studio-EAP"])
    static let claude = app("claude", "Claude", ["com.anthropic.claudefordesktop"])
    static let emulator = Blocker(id: "emulator", title: "Android Emulator", kind: .emulator)
    static let xcodeBuild = Blocker(id: "xcode-build", title: "An Xcode build", kind: .activity)
    static let gradleBuild = Blocker(id: "gradle-build", title: "A Gradle build", kind: .activity)

    /// Squirrel's ShipIt (the updater of most Electron apps) installing this app's update from its download folder.
    static func appUpdate(_ bundleID: String, _ name: String) -> Blocker {
        Blocker(id: "app-update-\(bundleID)", title: "The \(name) update", kind: .process("\(bundleID).ShipIt"))
    }
}

enum CleanAction: Hashable {
    /// Delete these files or folders.
    case remove([URL])
    /// Delete root-owned files; asks for an admin password once per clean.
    case adminRemove([URL])
    /// Move the user's own files or apps to the Trash, so they can still be put back.
    case trash([URL])
    /// Run a tool with an absolute path, e.g. `/usr/bin/xcrun simctl delete unavailable`.
    case command(String, [String])
    case sequence([CleanAction])

    /// Every file or folder this action deletes (for previews and the cleanup log).
    var paths: [URL] {
        switch self {
        case .remove(let urls), .adminRemove(let urls), .trash(let urls): urls
        case .command: []
        case .sequence(let actions): actions.flatMap(\.paths)
        }
    }

    var commandLines: [String] {
        switch self {
        case .remove, .adminRemove, .trash: []
        case .command(let tool, let args): [([URL(fileURLWithPath: tool).lastPathComponent] + args).joined(separator: " ")]
        case .sequence(let actions): actions.flatMap(\.commandLines)
        }
    }
}

struct CleanItem: Identifiable, Hashable {
    var id: String
    var category: Category
    var group: String?
    var groupDetail: String?
    var title: String
    var detail: String?
    var note: String
    var impact: Impact
    var recommended: Bool
    var action: CleanAction
    var sizeURLs: [URL] = []
    var bytes: Int64?
    var lastUsed: Date?
    var revealURL: URL?
    var blockers: Set<Blocker> = []
    var stopsGradle = false
    /// Short badge shown next to the title, e.g. "Running" or "Used today".
    var badge: Badge?
    /// When set, the item can't be selected (e.g. the simulator is running right now).
    var lockedReason: String?
    /// False for items that are part of another item (e.g. "Wipe data" is inside "Delete emulator"), so totals don't double count.
    var countsInTotal = true
    var parentID: String?
    /// The user excluded it from Smart Clean.
    var excluded = false
    /// Size is from the previous run and is being measured again.
    var sizeIsEstimate = false

    var isSized: Bool { bytes != nil }
    var isLocked: Bool { lockedReason != nil }
    var size: Int64 { bytes ?? 0 }
    var isSmart: Bool { recommended && !isLocked && !excluded }

    var movesToTrash: Bool {
        if case .trash = action { return true }
        return false
    }

    /// Every word of the query must appear in the name, project, details or paths ("gradle 8", "ios runtime").
    func matches(_ query: String) -> Bool {
        let haystack = ([title, group ?? "", groupDetail ?? "", detail ?? "", badge?.text ?? ""]
            + (action.paths.prefix(50).map(\.path) + action.commandLines)).joined(separator: "\n").lowercased()
        return query.lowercased().split(separator: " ").allSatisfy { haystack.contains($0) }
    }
}

struct Badge: Hashable {
    enum Kind: Hashable { case active, recent, info, warning }
    var text: String
    var kind: Kind

    static let running = Badge(text: "Running", kind: .active)

    /// "Used today" / "Used yesterday" for things touched in the last 2 days.
    static func recency(_ date: Date?) -> Badge? {
        guard let date else { return nil }
        if Calendar.current.isDateInToday(date) { return Badge(text: "Used today", kind: .recent) }
        if Calendar.current.isDateInYesterday(date) { return Badge(text: "Used yesterday", kind: .recent) }
        return nil
    }
}

extension Int64 {
    /// Memory in binary units, like Activity Monitor (36 GB of RAM shows as 36 GB).
    var formattedMemory: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .memory)
    }

    var formattedBytes: String {
        self == 0 ? "0 MB" : ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}

extension Date {
    var relative: String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: self, relativeTo: Date())
    }
}

extension URL {
    var tildePath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
