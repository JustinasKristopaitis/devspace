import SwiftUI

enum SidebarItem: Hashable {
    case overview
    case category(Category)
    case memory
}

struct MainView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var memory: MemoryMonitor
    @State private var sidebar: SidebarItem? = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $sidebar) {
                Section {
                    Label("Overview", systemImage: "gauge.with.dots.needle.33percent")
                        .tag(SidebarItem.overview)
                }
                Section("Where the space goes") {
                    ForEach(visibleCategories.filter { !$0.isPersonal }) { CategoryRow(category: $0) }
                }
                let personal = visibleCategories.filter(\.isPersonal)
                if !personal.isEmpty {
                    Section("Your apps & files") {
                        ForEach(personal) { CategoryRow(category: $0) }
                    }
                }
                Section("Memory") {
                    HStack {
                        Label("Running tools", systemImage: "memorychip")
                        Spacer()
                        Circle().fill(memory.stats.pressure.color).frame(width: 7, height: 7)
                            .help("Memory pressure: \(memory.stats.pressure.title)")
                        Text(memory.devTotal > 0 ? memory.devTotal.formattedMemory : "")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .tag(SidebarItem.memory)
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 240)
        } detail: {
            let searching = !store.search.trimmingCharacters(in: .whitespaces).isEmpty
            let showMemory = sidebar == .memory && !searching
            VStack(spacing: 0) {
                if showMemory { MemoryHeader() } else { DiskHeader() }
                Divider()
                Group {
                    if searching {
                        SearchResultsView()
                    } else {
                        switch sidebar ?? .overview {
                        case .overview: OverviewView(openCategory: { sidebar = .category($0) })
                        case .category(let category): CategoryView(category: category)
                        case .memory: MemoryView()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                if showMemory { MemoryActionBar() } else { ActionBar() }
            }
        }
        .toolbar {
            ToolbarItem(placement: .status) {
                if store.scanning {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(store.scanStatus).font(.caption).foregroundStyle(.secondary)
                    }
                } else if let last = store.lastScan {
                    Text("Scanned \(last.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ToolbarItem {
                Button {
                    Task { await store.scan() }
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .disabled(store.scanning)
                .help("Rescan (⌘R)")
            }
            ToolbarItem {
                SettingsLink {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        .searchable(text: $store.search, placement: .toolbar, prompt: "Search projects, paths, tools")
        .sheet(isPresented: $store.showConfirm) {
            ConfirmSheet()
        }
        .modifier(StopConfirmation(memory: memory))
        .onAppear { openRequestedPage() }
        .onChange(of: store.sidebarRequest) { openRequestedPage() }
        .task {
            await Snapshot.run(store: store) { sidebar = $0 }
        }
    }

    private func openRequestedPage() {
        guard let request = store.sidebarRequest else { return }
        sidebar = request
        store.search = ""
        store.sidebarRequest = nil
    }

    /// Enabled sources that have something to show, biggest first. Colleagues without Android or Docker don't see empty rows.
    private var visibleCategories: [Category] {
        let totals = Dictionary(uniqueKeysWithValues: Category.allCases.map { ($0, store.total(store.items(in: $0))) })
        return Category.allCases
            .filter { store.settings.enabledCategories.contains($0) && ($0.isPersonal || !store.items(in: $0).isEmpty || store.lastScan == nil) }
            .sorted { totals[$0]! > totals[$1]! }
    }
}

struct CategoryRow: View {
    @EnvironmentObject var store: Store
    var category: Category

    var body: some View {
        let items = store.items(in: category)
        HStack {
            Label(category.title, systemImage: category.symbol)
            Spacer()
            let total = store.total(items)
            Text(total > 0 ? total.formattedBytes : items.isEmpty ? "" : "—")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .tag(SidebarItem.category(category))
    }
}

// MARK: - Disk header

struct DiskHeader: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        let disk = store.disk
        let smart = store.total(store.recommendedItems)
        let reclaimable = store.total(store.visibleItems.filter { !$0.category.isPersonal })
        let personal = store.total(store.visibleItems.filter(\.category.isPersonal))
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Free space")
                    .font(.caption).foregroundStyle(.secondary)
                Text(disk.free.formattedBytes)
                    .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(store.isLowOnSpace ? .red : .primary)
                Text("of \(disk.total.formattedBytes)" + (disk.purgeable > 500_000_000 ? " · +\(disk.purgeable.formattedBytes) purgeable by macOS" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(minWidth: 180, alignment: .leading)

            VStack(alignment: .leading, spacing: 8) {
                DiskBar(disk: disk, smart: smart, other: max(0, reclaimable - smart), personal: personal)
                    .frame(height: 14)
                HStack(spacing: 14) {
                    LegendDot(color: .green, text: "Smart Clean \(smart.formattedBytes)")
                        .help("What Smart Clean can free without slowing your next build")
                    LegendDot(color: .orange.opacity(0.55), text: "Other dev data \(max(0, reclaimable - smart).formattedBytes)")
                    if personal > 0 {
                        LegendDot(color: .blue.opacity(0.55), text: "Unused apps & old files \(personal.formattedBytes)")
                            .help("Your own apps and files you haven't used for a long time. Never part of Smart Clean.")
                    }
                    LegendDot(color: .secondary.opacity(0.35), text: "Rest of disk")
                    Spacer()
                }
                .font(.caption)
                if store.isLowOnSpace {
                    Label("Below your \(settings.lowSpaceGB) GB threshold: Xcode and Gradle builds may fail.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.red)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

struct DiskBar: View {
    var disk: DiskInfo
    var smart: Int64
    var other: Int64
    var personal: Int64 = 0

    var body: some View {
        GeometryReader { geo in
            let total = max(Double(disk.total), 1)
            let width = geo.size.width
            let smartW = width * Double(smart) / total
            let otherW = width * Double(other) / total
            let personalW = width * Double(personal) / total
            let usedW = width * Double(disk.used) / total
            let restW = max(0, usedW - smartW - otherW - personalW)
            HStack(spacing: 0) {
                Rectangle().fill(.secondary.opacity(0.35)).frame(width: restW)
                Rectangle().fill(.blue.opacity(0.55)).frame(width: personalW)
                Rectangle().fill(.orange.opacity(0.55)).frame(width: otherW)
                Rectangle().fill(.green).frame(width: smartW)
                Spacer(minLength: 0)
            }
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }
}

struct LegendDot: View {
    var color: Color
    var text: String

    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(text).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Action bar

struct ActionBar: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let selected = store.selectedItems
        HStack(spacing: 12) {
            if selected.isEmpty {
                Text("Select items to clean, or use Smart Clean.")
                    .foregroundStyle(.secondary)
            } else {
                Text("\(selected.count) selected · \(store.total(selected).formattedBytes)")
                    .font(.body.monospacedDigit())
                if selected.contains(where: { $0.impact == .data && !$0.movesToTrash }) {
                    Label("includes data", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.red)
                }
                let trashed = selected.filter(\.movesToTrash).count
                if trashed > 0 {
                    Label("\(trashed) to the Trash", systemImage: "trash")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Clear") { store.selection.removeAll() }
                    .buttonStyle(.link)
            }
            Spacer()
            Button {
                store.startSmartClean()
            } label: {
                Label("Smart Clean · \(store.total(store.recommendedItems).formattedBytes)", systemImage: "sparkles")
            }
            .disabled(store.recommendedItems.isEmpty || store.progress != nil)
            .help("Selects everything that won't slow down your active projects (⌘K)")

            Button("Clean Selected…") {
                store.result = nil
                store.showConfirm = true
            }
            .keyboardShortcut(.return, modifiers: .command)
            .buttonStyle(.borderedProminent)
            .disabled(selected.isEmpty || store.progress != nil)
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}
