import AppKit
import SwiftUI
import UserNotifications

@main
struct DevSpaceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store: Store
    @StateObject private var memory: MemoryMonitor

    init() {
        let args = CommandLine.arguments
        if args.contains("--dump") { DumpCommand.run() }
        if args.contains("--selftest") { SelfTest.run() }
        if args.contains("--memory") { MemoryDump.run() }
        _store = StateObject(wrappedValue: Store.shared)
        _memory = StateObject(wrappedValue: MemoryMonitor.shared)
        _ = Updates.shared
    }

    var body: some Scene {
        Window("DevSpace", id: "main") {
            MainView()
                .environmentObject(store)
                .environmentObject(store.settings)
                .environmentObject(memory)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1120, height: 760)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About DevSpace") { About.show() }
                if Updates.shared.isAvailable { CheckForUpdatesButton() }
            }
            CommandGroup(after: .newItem) {
                Button("Rescan") { Task { await store.scan() } }
                    .keyboardShortcut("r")
                Button("Smart Clean…") { store.startSmartClean() }
                    .keyboardShortcut("k")
            }
            CommandGroup(after: .help) {
                Button("Send Feedback…") { Feedback.send() }
                Button("Show Cleanup Log") { NSWorkspace.shared.open(AppFiles.logFile) }
            }
        }

        MenuBarExtra {
            MenuBarView()
                .environmentObject(store)
                .environmentObject(store.settings)
                .environmentObject(memory)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(store)
                .environmentObject(store.settings)
                .environmentObject(memory)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Running via `swift run` has no bundle: make it a regular app with a Dock icon.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
            Notifier.registerCategories()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon with no window open brings the main window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Task { @MainActor in Store.shared.requestOpenMain() } }
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run {
            let store = Store.shared
            if response.actionIdentifier == Notifier.smartCleanAction {
                store.startSmartClean()
            }
            store.requestOpenMain()
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

struct MenuBarLabel: View {
    @ObservedObject var store: Store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let gb = Double(store.disk.free) / 1_000_000_000
        HStack(spacing: 3) {
            Image(systemName: store.isLowOnSpace ? "externaldrive.fill.badge.exclamationmark" : "externaldrive")
            Text(gb < 10 ? String(format: "%.1f GB", gb) : String(format: "%.0f GB", gb))
        }
        .onChange(of: store.openMainWindowRequest) {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
