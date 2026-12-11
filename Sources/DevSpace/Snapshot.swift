import AppKit
import SwiftUI

/// `DevSpace --snapshot <dir>`: after the scan, saves PNGs of every screen and quits. Used for README screenshots and UI checks.
enum Snapshot {
    static var directory: URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }

    @MainActor
    static func run(store: Store, select: @escaping (SidebarItem) -> Void) async {
        guard let dir = directory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        while store.scanning || store.lastScan == nil { try? await Task.sleep(for: .milliseconds(500)) }
        try? await Task.sleep(for: .seconds(1))

        let pages: [(String, SidebarItem)] = [("overview", .overview)] + Category.allCases.map { ($0.rawValue, .category($0)) }
            + [("memory", .memory)]
        for (name, page) in pages {
            select(page)
            try? await Task.sleep(for: .milliseconds(800))
            save(window: mainWindow, to: dir.appendingPathComponent("\(name).png"))
        }
        store.search = "gradle"
        try? await Task.sleep(for: .milliseconds(800))
        save(window: mainWindow, to: dir.appendingPathComponent("search.png"))
        store.search = ""
        for (name, view) in SettingsView.pages {
            // Taller than the real window, so every section is in the picture.
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 1100), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: view.environmentObject(store).environmentObject(store.settings)
                .environmentObject(MemoryMonitor.shared).frame(width: 560, height: 1100))
            window.orderFront(nil)
            try? await Task.sleep(for: .milliseconds(600))
            save(window: window, to: dir.appendingPathComponent("settings-\(name).png"))
            window.orderOut(nil)
        }
        About.show()
        try? await Task.sleep(for: .seconds(1))
        if let panel = NSApp.windows.first(where: { $0.isVisible && $0 is NSPanel }) {
            save(window: panel, to: dir.appendingPathComponent("about.png"))
            panel.close()
        }
        select(.overview)
        store.startSmartClean()
        try? await Task.sleep(for: .seconds(2))
        if let sheet = mainWindow?.attachedSheet {
            save(window: sheet, to: dir.appendingPathComponent("confirm.png"))
        }
        // The same sheet with the user's own files, which go to the Trash. Only shown, never confirmed.
        let personal = store.visibleItems.filter { $0.category.isPersonal && !$0.isLocked }
        if !personal.isEmpty {
            store.showConfirm = false
            try? await Task.sleep(for: .seconds(1))
            store.selection = Set(personal.map(\.id))
            store.showConfirm = true
            try? await Task.sleep(for: .seconds(2))
            if let sheet = mainWindow?.attachedSheet {
                save(window: sheet, to: dir.appendingPathComponent("confirm-trash.png"))
            }
        }
        exit(0)
    }

    @MainActor
    private static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.frame.width > 600 }
    }

    @MainActor
    private static func save(window: NSWindow?, to url: URL) {
        guard let view = window?.contentView?.superview ?? window?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
