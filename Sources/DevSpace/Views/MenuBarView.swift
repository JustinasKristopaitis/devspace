import AppKit
import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var memory: MemoryMonitor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let disk = store.disk
        let smart = store.total(store.recommendedItems)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(disk.free.formattedBytes)
                    .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(store.isLowOnSpace ? .red : .primary)
                Text("free").foregroundStyle(.secondary)
                Spacer()
                if store.scanning { ProgressView().controlSize(.small) }
            }
            DiskBar(disk: disk, smart: smart, other: max(0, store.total(store.visibleItems) - smart))
                .frame(height: 10)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(topCategories, id: \.0) { category, bytes in
                    HStack {
                        Image(systemName: category.symbol).frame(width: 16).foregroundStyle(.secondary)
                        Text(category.title)
                        Spacer()
                        Text(bytes.formattedBytes).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }

            Button {
                store.startSmartClean()
                open()
            } label: {
                Label("Smart Clean · \(smart.formattedBytes)", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .controlSize(.large)
            .disabled(smart == 0)

            Text("Won't slow down your active projects.")
                .font(.caption).foregroundStyle(.secondary)
            if let last = store.history.last {
                Text("Last clean \(last.date.relative): \(last.freed.formattedBytes)\(last.automatic ? " (automatic)" : "")")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Divider()
            MemoryMenuSection { suggested in
                memory.pendingConfirm = suggested
                store.sidebarRequest = .memory
                open()
            }
            Divider()
            HStack {
                Button("Open DevSpace") { open() }
                Spacer()
                Button {
                    Feedback.send()
                } label: { Image(systemName: "envelope") }
                    .help("Send Feedback")
                Button {
                    Task { await store.scan() }
                } label: { Image(systemName: "arrow.clockwise") }
                    .help("Rescan")
                    .disabled(store.scanning)
                Button {
                    NSApp.terminate(nil)
                } label: { Image(systemName: "power") }
                    .help("Quit DevSpace")
            }
            .buttonStyle(.borderless)
        }
        .padding(16)
        .frame(width: 300)
        .onAppear {
            store.refreshDisk()
            Task { await memory.refresh() }
        }
    }

    private var topCategories: [(Category, Int64)] {
        Category.allCases
            .map { ($0, store.total(store.items(in: $0))) }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
            .prefix(5)
            .map { $0 }
    }

    private func open() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct MemoryMenuSection: View {
    @EnvironmentObject var memory: MemoryMonitor
    var review: ([ToolProcess]) -> Void

    var body: some View {
        let suggested = memory.suggested
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "memorychip").frame(width: 16).foregroundStyle(.secondary)
                Text("Memory")
                Text(memory.stats.pressure.title).foregroundStyle(memory.stats.pressure.color)
                Spacer()
                Text("dev tools \(memory.devTotal.formattedMemory)").monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.callout)
            if !suggested.isEmpty {
                Button("Stop idle tools · \(memory.total(suggested).formattedMemory)…") { review(suggested) }
                    .buttonStyle(.link)
                    .font(.callout)
                    .help(suggested.map(\.title).joined(separator: ", "))
            }
        }
    }
}
