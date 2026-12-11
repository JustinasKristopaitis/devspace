import AppKit
import SwiftUI

/// Developer tools in memory right now, grouped, with what stopping each one costs.
struct MemoryView: View {
    @EnvironmentObject var memory: MemoryMonitor

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Running tools").font(.title2.weight(.semibold))
                        Text(memory.devTotal.formattedMemory).font(.title2).foregroundStyle(.secondary)
                    }
                    Text("Developer tools in memory right now. Updates every few seconds.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if memory.refreshing { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            if let result = memory.result {
                ResultBanner(result: result) { memory.result = nil }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }

            if memory.tools.isEmpty {
                ContentUnavailableView(
                    memory.lastUpdate == nil ? "Looking…" : "No developer tools running",
                    systemImage: "memorychip",
                    description: Text("Gradle daemons, dev servers, simulators, emulators, Docker and IDEs show up here while they run."))
            } else {
                List {
                    ForEach(groups, id: \.group) { entry in
                        Section {
                            ForEach(entry.items) { ToolRow(item: $0) }
                        } header: {
                            HStack {
                                Label(entry.group.title, systemImage: entry.group.symbol).font(.headline)
                                Spacer()
                                Text(memory.total(entry.items).formattedMemory)
                                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    Section {
                        Text("DevSpace only stops developer tools, the polite way (like quitting them yourself), and checks again right before. It never touches macOS, other apps, Claude Code, or anything working right now. Memory macOS uses as cache isn't listed: it gives that back by itself.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .listStyle(.inset)
            }
        }
        .task { await memory.watch() }
    }

    /// Groups with something suggested first, then the biggest. Claude Code sessions last: they're information only.
    private var groups: [(group: ToolGroup, items: [ToolProcess])] {
        Dictionary(grouping: memory.tools, by: \.group)
            .map { (group: $0.key, items: $0.value.sorted { $0.footprint > $1.footprint }) }
            .sorted { a, b in
                let ra = a.group == .claude ? 0 : a.items.contains(where: \.isSuggested) ? 2 : 1
                let rb = b.group == .claude ? 0 : b.items.contains(where: \.isSuggested) ? 2 : 1
                return ra != rb ? ra > rb : memory.total(a.items) > memory.total(b.items)
            }
    }
}

struct ToolRow: View {
    @EnvironmentObject var memory: MemoryMonitor
    var item: ToolProcess

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if item.action == .none {
                    Image(systemName: "info.circle").foregroundStyle(.secondary).font(.caption)
                } else {
                    ImpactIcon(impact: item.impact)
                }
            }
            .padding(.top, 3)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title).fontWeight(.medium)
                    if let badge = item.badge { BadgeView(badge: badge) }
                    if item.isSuggested { BadgeView(badge: Badge(text: "Suggested", kind: .active), dot: false) }
                }
                if let detail = item.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if let locked = item.lockedReason {
                    Label(locked, systemImage: "lock.fill").font(.caption).foregroundStyle(.orange)
                } else {
                    Text(item.note).font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 6) {
                Text(item.footprint.formattedMemory)
                    .font(.body.monospacedDigit().weight(.semibold))
                if item.action != .none {
                    if memory.stopping.contains(item.id) {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(item.actionTitle) { memory.confirm([item]) }
                            .controlSize(.small)
                            .disabled(item.lockedReason != nil)
                    }
                }
            }
            .frame(minWidth: 90, alignment: .trailing)
        }
        .padding(.vertical, 4)
        .contextMenu {
            if let folder = item.folder {
                Button("Show Folder in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)])
                }
            }
        }
    }
}

struct ResultBanner: View {
    var result: MemoryMonitor.StopResult
    var dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: result.notes.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(result.notes.isEmpty ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.stopped > 0
                    ? "Stopped \(result.stopped) \(result.stopped == 1 ? "tool" : "tools") · freed about \(result.freed.formattedMemory)"
                    : "Nothing was stopped")
                    .fontWeight(.medium)
                ForEach(result.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Button("Show Log") { NSWorkspace.shared.open(AppFiles.logFile) }
                .buttonStyle(.link).font(.caption)
            Button { dismiss() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }
}

// MARK: - Header and action bar

struct MemoryHeader: View {
    @EnvironmentObject var memory: MemoryMonitor

    var body: some View {
        let stats = memory.stats
        let suggested = memory.total(memory.suggested)
        let dev = memory.devTotal
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Memory pressure").font(.caption).foregroundStyle(.secondary)
                Text(stats.pressure.title)
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundStyle(stats.pressure.color)
                Text("\(stats.used.formattedMemory) of \(stats.total.formattedMemory) used"
                    + (stats.swapUsed > 0 ? " · \(stats.swapUsed.formattedMemory) swap" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(minWidth: 180, alignment: .leading)

            VStack(alignment: .leading, spacing: 8) {
                MemoryBar(total: stats.total, used: stats.used, dev: dev, suggested: suggested)
                    .frame(height: 14)
                HStack(spacing: 14) {
                    LegendDot(color: .green, text: "Idle, can stop \(suggested.formattedMemory)")
                    LegendDot(color: .orange.opacity(0.55), text: "Other dev tools \(max(0, dev - suggested).formattedMemory)")
                    LegendDot(color: .secondary.opacity(0.35), text: "Apps & macOS")
                    Spacer()
                }
                .font(.caption)
                if stats.pressure != .normal {
                    Label("macOS is compressing memory\(stats.swapUsed > 0 ? " and swapping to disk" : ""): builds, indexing and emulators get slower.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(stats.pressure.color)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

struct MemoryBar: View {
    var total: Int64
    var used: Int64
    var dev: Int64
    var suggested: Int64

    var body: some View {
        GeometryReader { geo in
            let scale = geo.size.width / max(Double(total), 1)
            let usedW = Double(min(used, total)) * scale
            let devW = min(Double(dev) * scale, usedW)
            let suggestedW = min(Double(suggested) * scale, devW)
            HStack(spacing: 0) {
                Rectangle().fill(.secondary.opacity(0.35)).frame(width: max(0, usedW - devW))
                Rectangle().fill(.orange.opacity(0.55)).frame(width: max(0, devW - suggestedW))
                Rectangle().fill(.green).frame(width: suggestedW)
                Spacer(minLength: 0)
            }
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }
}

struct MemoryActionBar: View {
    @EnvironmentObject var memory: MemoryMonitor

    var body: some View {
        let suggested = memory.suggested
        HStack(spacing: 12) {
            if suggested.isEmpty {
                Text("Nothing idle to stop right now.").foregroundStyle(.secondary)
            } else {
                Text("\(suggested.count) idle \(suggested.count == 1 ? "tool uses" : "tools use") \(memory.total(suggested).formattedMemory)")
                    .font(.body.monospacedDigit())
            }
            Spacer()
            Button {
                memory.confirm(suggested)
            } label: {
                Label("Stop Idle Tools · \(memory.total(suggested).formattedMemory)", systemImage: "stop.circle")
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(suggested.isEmpty || !memory.stopping.isEmpty)
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

/// Asks before stopping several tools, or one that may be in use.
struct StopConfirmation: ViewModifier {
    @ObservedObject var memory: MemoryMonitor

    func body(content: Content) -> some View {
        let items = memory.pendingConfirm ?? []
        let title = items.count == 1 ? "\(items[0].actionTitle) \(items[0].title)?" : "Stop \(items.count) tools?"
        content.confirmationDialog(
            title,
            isPresented: Binding(get: { memory.pendingConfirm != nil }, set: { if !$0 { memory.pendingConfirm = nil } }),
            titleVisibility: .visible
        ) {
            Button(items.count == 1 ? items[0].actionTitle : "Stop All") {
                Task { await memory.stop(items) }
                memory.pendingConfirm = nil
            }
            Button("Cancel", role: .cancel) { memory.pendingConfirm = nil }
        } message: {
            Text(items.count == 1
                ? items[0].note
                : items.map { "• \($0.title) (\($0.footprint.formattedMemory))" }.joined(separator: "\n")
                    + "\n\nEach one is checked again right before it's stopped.")
        }
    }
}
