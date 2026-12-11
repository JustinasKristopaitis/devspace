import CoreServices
import Foundation
import UniformTypeIdentifiers

/// Big files in the user's own folders that haven't been opened for a long time.
/// Only listed: never part of Smart Clean, and removing one moves it to the Trash.
enum FilesScanner {
    struct Options {
        var home: URL
        var now = Date()
        var oldDays = 90
        /// An installer whose app is already installed counts as old after this many days.
        var installerDays = 14
        var minBytes: Int64 = 100_000_000
        /// Folders that other sources cover (custom cache folders, the Android SDK).
        var skip: Set<String> = []
        /// Installed apps, as `normalized` names.
        var installedApps: Set<String> = []

        var oldDate: Date { now.addingTimeInterval(-Double(oldDays) * 86400) }
        var installerDate: Date { now.addingTimeInterval(-Double(installerDays) * 86400) }
    }

    enum Kind: String {
        case installer = "Installers & disk images"
        case video = "Videos"
        case archive = "Archives"
        case vm = "Virtual machines"
        case audio = "Audio"
        case image = "Images"
        case folder = "Folders"
        case other = "Other files"
    }

    static func scan(_ ctx: ScanContext) -> [CleanItem] {
        var options = Options(home: ctx.home, oldDays: ctx.oldDays, installerDays: ctx.staleDays)
        options.skip = Set(ctx.customFolders.map(\.path) + [ctx.androidSDK?.path].compactMap { $0 })
        options.installedApps = Set(AppsScanner.installedApps().flatMap(\.names).map(normalized))
        return scan(options)
    }

    static func scan(_ o: Options) -> [CleanItem] {
        var items: [CleanItem] = []
        // Downloads and Desktop are dumping grounds: everything at their top level, a folder as a whole.
        for name in ["Downloads", "Desktop"] {
            for child in FS.children(o.home.appendingPathComponent(name)) {
                if let item = entry(child, o) { items.append(item) }
            }
        }
        // Everywhere else in the home folder: single big files, wherever they are.
        let notHere: Set<String> = ["Library", "Applications", "Downloads", "Desktop", "Public"]
        for child in FS.children(o.home) where !notHere.contains(child.lastPathComponent) {
            if isPlainFolder(child) {
                walk(child, o, into: &items)
            } else if let item = entry(child, o) {
                items.append(item)
            }
        }
        return items
    }

    private static func isPlainFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isPackage != true && values?.isSymbolicLink != true
    }

    private static func walk(_ root: URL, _ o: Options, into items: inout [CleanItem]) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey]
        guard !skipFolder(root, o),
              let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles],
                                                          errorHandler: { _, _ in true }) else { return }
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else { continue }
            if values.isDirectory == true {
                if values.isPackage == true {
                    walker.skipDescendants()
                    if let item = entry(url, o) { items.append(item) }
                } else if skipFolder(url, o) {
                    walker.skipDescendants()
                }
            } else if Int64(values.totalFileAllocatedSize ?? 0) >= o.minBytes, let item = entry(url, o) {
                items.append(item)
            }
        }
    }

    /// Git repos, build output and dependency folders have their own sources and rules.
    private static func skipFolder(_ url: URL, _ o: Options) -> Bool {
        let names: Set<String> = ["node_modules", "Pods", "DerivedData", "build", ".build"]
        return names.contains(url.lastPathComponent) || o.skip.contains(url.path) || FS.exists(url.appendingPathComponent(".git"))
    }

    /// One file, package or (in Downloads and Desktop) folder, if it's big and unused.
    static func entry(_ url: URL, _ o: Options) -> CleanItem? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey, .contentModificationDateKey,
                                         .addedToDirectoryDateKey, .totalFileAllocatedSizeKey, .isUbiquitousItemKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true, values.isHidden != true else { return nil }
        let ext = url.pathExtension.lowercased()
        // Heap dumps are listed under Other; Photos and Music libraries belong to their apps.
        guard ext != "hprof", !Cleaner.managedLibraries.contains(ext) else { return nil }
        let isFolder = values.isDirectory == true
        var bytes = Int64(values.totalFileAllocatedSize ?? 0)
        var changed = values.contentModificationDate
        if isFolder {
            if skipFolder(url, o) || RepoScanner.firstRepo(under: url, maxDepth: 3) != nil { return nil }
            let stats = folderStats(url)
            bytes = stats.bytes
            changed = [changed, stats.newest].compactMap { $0 }.max()
        }
        guard bytes >= o.minBytes else { return nil }

        let opened = lastOpened(url)
        let added = values.addedToDirectoryDate
        let kind = kind(of: url, isFolder: isFolder, isPackage: values.isPackage == true)
        let appInstalled = kind == .installer && appIsInstalled(url, o)
        // The most recent sign of use, and what it was.
        guard let (label, date) = [("opened", opened), ("changed", changed), ("added", added)]
            .compactMap({ label, date in date.map { (label, $0) } })
            .max(by: { $0.1 < $1.1 }),
            date < (appInstalled ? o.installerDate : o.oldDate) else { return nil }

        var detail = [url.deletingLastPathComponent().tildePath, "\(label) \(date.relative)"]
        if let source = downloadedFrom(url) { detail.append("from \(source)") }
        var note = appInstalled
            ? "Its app is already installed, so you don't need the installer anymore."
            : "You haven't opened or changed it for a long time."
        note += " Never part of Smart Clean. Selected, it moves to the Trash, so you can still put it back."
        var badge: Badge?
        if values.isUbiquitousItem == true {
            note += " It's in iCloud Drive: moving it to the Trash removes it from your other devices too."
            badge = Badge(text: "iCloud", kind: .warning)
        } else if appInstalled {
            badge = Badge(text: "App installed", kind: .info)
        }
        return CleanItem(
            id: "file-\(url.path)", category: .files, group: kind.rawValue, title: url.lastPathComponent,
            detail: detail.joined(separator: " · "), note: note, impact: .data, recommended: false,
            action: .trash([url]), sizeURLs: [url], bytes: bytes, lastUsed: date, revealURL: url, badge: badge)
    }

    /// Size of everything inside, and when anything inside last changed.
    static func folderStats(_ url: URL) -> (bytes: Int64, newest: Date?) {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { _, _ in true }) else { return (0, nil) }
        var bytes: Int64 = 0
        var newest: Date?
        for case let child as URL in walker {
            guard let values = try? child.resourceValues(forKeys: Set(keys)) else { continue }
            bytes += Int64(values.totalFileAllocatedSize ?? 0)
            if let date = values.contentModificationDate, newest.map({ date > $0 }) ?? true { newest = date }
        }
        return (bytes, newest)
    }

    static func kind(of url: URL, isFolder: Bool, isPackage: Bool) -> Kind {
        let ext = url.pathExtension.lowercased()
        if ["dmg", "pkg", "mpkg", "xip", "iso", "img", "app"].contains(ext) { return .installer }
        if ["vmdk", "vdi", "qcow2", "vhd", "vhdx", "utm", "pvm", "vmwarevm", "ova", "ovf"].contains(ext) { return .vm }
        if isFolder && !isPackage { return .folder }
        if ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst"].contains(ext) { return .archive }
        guard let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .archive) { return .archive }
        if type.conforms(to: .image) { return .image }
        return .other
    }

    /// Lowercase letters only, so "Android Studio", "android-studio" and "AndroidStudio" are the same.
    static func normalized(_ name: String) -> String {
        String(name.lowercased().filter(\.isLetter))
    }

    /// "Xcode_27.2.xip", "android-studio-2026.2-mac.dmg" or "Docker.dmg" while that app is installed.
    static func appIsInstalled(_ url: URL, _ o: Options) -> Bool {
        let name = normalized(String(url.deletingPathExtension().lastPathComponent.prefix { !$0.isNumber }))
        return name.count >= 3 && o.installedApps.contains(name)
    }

    /// When Finder, Quick Look's "Open with" or an app last opened it (Spotlight's record).
    static func lastOpened(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// The website a download came from, e.g. "developer.apple.com".
    static func downloadedFrom(_ url: URL) -> String? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL),
              let sources = MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String] else { return nil }
        for source in sources {
            if let host = URL(string: source)?.host, !host.isEmpty {
                return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            }
        }
        return nil
    }
}
