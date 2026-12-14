import AppKit
import SwiftUI

struct ImpactIcon: View {
    var impact: Impact

    var body: some View {
        Image(systemName: impact.symbol)
            .foregroundStyle(impact.color)
            .font(.caption)
            .help(impact.title)
            .accessibilityLabel(impact.title)
    }
}

struct ItemRow: View {
    @EnvironmentObject var store: Store
    var item: CleanItem
    var showCategory = false
    @State private var expanded = false

    var body: some View {
        let selected = store.selection.contains(item.id)
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { selected }, set: { _ in store.toggle(item) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(item.isLocked)
                .padding(.top, 1)

            Group {
                if item.movesToTrash {
                    Image(systemName: "trash").foregroundStyle(.secondary).font(.caption)
                        .help("Moves to the Trash").accessibilityLabel("Moves to the Trash")
                } else {
                    ImpactIcon(impact: item.impact)
                }
            }
            .padding(.top, 3)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if showCategory {
                        Image(systemName: item.category.symbol).foregroundStyle(.secondary).font(.caption)
                    }
                    Text(item.title).fontWeight(.medium)
                    if let badge = item.badge { BadgeView(badge: badge) }
                    if item.excluded {
                        BadgeView(badge: Badge(text: "Excluded", kind: .info))
                    } else if item.isSmart {
                        BadgeView(badge: Badge(text: "Smart Clean", kind: .active), dot: false)
                    }
                }
                if showCategory, let group = item.group {
                    Text(group).font(.caption).foregroundStyle(.secondary)
                }
                if let detail = item.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if let locked = item.lockedReason {
                    Label(locked, systemImage: "lock.fill").font(.caption).foregroundStyle(.orange)
                } else {
                    Text(item.note).font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                }
                if item.action.paths.count > 1 || !item.action.commandLines.isEmpty {
                    Button(expanded ? "Hide details" : detailsLabel) { expanded.toggle() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
                if expanded {
                    PathList(action: item.action)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 12)
            SizeLabel(item: item)
                .frame(minWidth: 80, alignment: .trailing)
        }
        .padding(.vertical, 4)
        .opacity(item.isLocked ? 0.65 : 1)
        .contentShape(Rectangle())
        .onTapGesture { store.toggle(item) }
        .contextMenu { ItemMenu(item: item) }
    }

    private var detailsLabel: String {
        let count = item.action.paths.count
        return count > 1 ? "Show \(count) paths" : "Show command"
    }
}

struct SizeLabel: View {
    var item: CleanItem

    var body: some View {
        Group {
            if let bytes = item.bytes {
                Text((item.sizeIsEstimate ? "≈ " : "") + bytes.formattedBytes)
                    .foregroundStyle(item.isLocked || item.sizeIsEstimate ? .secondary : .primary)
                    .help(item.sizeIsEstimate ? "Size from the last scan. Measuring again…" : "")
            } else {
                ProgressView().controlSize(.mini)
            }
        }
        .font(.body.monospacedDigit().weight(.semibold))
    }
}

struct ItemMenu: View {
    @EnvironmentObject var store: Store
    var item: CleanItem

    var body: some View {
        if let url = item.revealURL ?? item.action.paths.first ?? item.sizeURLs.first {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
            Divider()
        }
        if item.excluded {
            Button("Include in Smart Clean Again") { store.setExcluded(item, false) }
        } else {
            Button("Never Include in Smart Clean") { store.setExcluded(item, true) }
        }
    }
}

/// The exact files and commands an item will delete or run, with sizes measured on demand.
struct PathList: View {
    var action: CleanAction
    var limit = 60
    @State private var sizes: [URL: Int64] = [:]

    var body: some View {
        let paths = Array(action.paths.prefix(limit))
        VStack(alignment: .leading, spacing: 2) {
            ForEach(action.commandLines, id: \.self) { line in
                Text("$ " + line).font(.caption.monospaced()).textSelection(.enabled)
            }
            ForEach(paths, id: \.self) { url in
                HStack(spacing: 6) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(.borderless)
                    .help("Show in Finder")
                    Text(url.tildePath).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer(minLength: 8)
                    Text(sizes[url].map(\.formattedBytes) ?? "…").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if action.paths.count > limit {
                Text("… and \(action.paths.count - limit) more").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
        .task {
            for url in paths where sizes[url] == nil {
                sizes[url] = await Sizer.shared.size(of: [url])
            }
        }
    }
}

struct BadgeView: View {
    var badge: Badge
    var dot = true

    var body: some View {
        let color: Color = switch badge.kind {
        case .active: .green
        case .recent: .blue
        case .info: .secondary
        case .warning: .orange
        }
        HStack(spacing: 3) {
            if badge.kind == .active && dot {
                Circle().fill(color).frame(width: 6, height: 6)
            }
            Text(badge.text)
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 6).padding(.vertical, 1)
        .background(Capsule().fill(color.opacity(0.15)))
        .foregroundStyle(color)
    }
}

/// Items of one category, grouped (e.g. per project or per emulator).
struct CategoryView: View {
    @EnvironmentObject var store: Store
    var category: Category
    @State private var filter: Impact?

    var body: some View {
        let all = store.items(in: category)
        let items = all.filter { filter == nil || $0.impact == filter }
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(category.title).font(.title2.weight(.semibold))
                        Text(store.total(all).formattedBytes).font(.title2).foregroundStyle(.secondary)
                    }
                    Text(category.subtitle + (category.isPersonal ? ". Never part of Smart Clean; what you select moves to the Trash." : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !category.isPersonal { ImpactFilter(filter: $filter) }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            if items.isEmpty {
                ContentUnavailableView(
                    store.scanning ? "Scanning…" : "Nothing here",
                    systemImage: store.scanning ? "magnifyingglass" : "checkmark.circle",
                    description: Text(store.scanning ? "Looking for \(category.title) data." : emptyText))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GroupedItemList(items: items, fallbackGroup: category.title)
            }
        }
    }
}

extension CategoryView {
    var emptyText: String {
        switch category {
        case .apps: "Every app was used in the last \(store.settings.oldDays) days, and no removed app left big data behind. You can change the days in Settings → General."
        case .files: "No files over 100 MB that you haven't opened for \(store.settings.oldDays) days. You can change the days in Settings → General."
        default: "No \(category.title) data found worth cleaning."
        }
    }
}

struct ImpactFilter: View {
    @Binding var filter: Impact?

    var body: some View {
        Picker("Show", selection: $filter) {
            Text("All").tag(Impact?.none)
            ForEach(Impact.allCases, id: \.self) { impact in
                Text(impact.title).tag(Impact?.some(impact))
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 430)
    }
}

struct GroupedItemList: View {
    @EnvironmentObject var store: Store
    var items: [CleanItem]
    var fallbackGroup: String
    var showCategory = false

    var body: some View {
        let groups = Dictionary(grouping: items) { $0.group ?? fallbackGroup }
            .map { (name: $0.key, items: $0.value.sorted { $0.size > $1.size }) }
            .sorted { a, b in
                // Groups with a sizeable Smart Clean win first (easy wins on top), then the biggest.
                let wa = store.total(a.items.filter(\.isSmart)) >= 100_000_000
                let wb = store.total(b.items.filter(\.isSmart)) >= 100_000_000
                return wa != wb ? wa : store.total(a.items) > store.total(b.items)
            }
        List {
            ForEach(groups, id: \.name) { group in
                Section {
                    ForEach(group.items) { ItemRow(item: $0, showCategory: showCategory) }
                } header: {
                    GroupHeader(name: group.name, detail: group.items.first?.groupDetail, items: group.items)
                }
            }
        }
        .listStyle(.inset)
    }
}

struct GroupHeader: View {
    @EnvironmentObject var store: Store
    var name: String
    var detail: String?
    var items: [CleanItem]

    var body: some View {
        let selectable = items.filter { !$0.isLocked }
        let allSelected = !selectable.isEmpty && selectable.allSatisfy { store.selection.contains($0.id) }
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.headline).foregroundStyle(.primary)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(store.total(items).formattedBytes).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            if selectable.count > 1 {
                Button(allSelected ? "Deselect all" : "Select all") {
                    store.setSelected(selectable, !allSelected)
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
        .padding(.vertical, 4)
    }
}

struct SearchResultsView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let results = store.searchResults
        VStack(spacing: 0) {
            HStack {
                Text("Results for “\(store.search)”").font(.title2.weight(.semibold))
                Text("\(results.count) items · \(store.total(results).formattedBytes)").foregroundStyle(.secondary)
                Spacer()
                if !results.isEmpty {
                    Button("Select all") { store.setSelected(results, true) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            if results.isEmpty {
                ContentUnavailableView.search(text: store.search)
            } else {
                GroupedItemList(items: results, fallbackGroup: "Other", showCategory: true)
            }
        }
    }
}

// MARK: - Overview

struct OverviewView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settings: AppSettings
    var openCategory: (Category) -> Void

    var body: some View {
        let recommended = store.recommendedItems.sorted { $0.size > $1.size }
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                smartCard(recommended)

                HStack(alignment: .top, spacing: 12) {
                    ForEach(Impact.allCases, id: \.self) { impact in
                        let items = store.visibleItems.filter { $0.impact == impact }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                ImpactIcon(impact: impact)
                                Text(impact.title).font(.headline)
                            }
                            Text(store.total(items).formattedBytes)
                                .font(.title2.weight(.semibold).monospacedDigit())
                            Text(impact.explanation).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Biggest items").font(.headline)
                    let biggest = store.visibleItems.filter(\.countsInTotal).sorted { $0.size > $1.size }.prefix(8)
                    ForEach(Array(biggest)) { item in
                        HStack(alignment: .top) {
                            ItemRow(item: item, showCategory: true)
                            Button {
                                openCategory(item.category)
                            } label: {
                                Image(systemName: "chevron.right")
                            }
                            .buttonStyle(.borderless)
                            .padding(.top, 6)
                            .help("Open \(item.category.title)")
                        }
                        Divider()
                    }
                }
            }
            .padding(20)
        }
    }

    @ViewBuilder
    private func smartCard(_ recommended: [CleanItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "sparkles").foregroundStyle(.green)
                Text("Smart Clean").font(.title2.weight(.semibold))
                Text(store.total(recommended).formattedBytes)
                    .font(.title2.monospacedDigit()).foregroundStyle(.green)
                Spacer()
                Button("Review & Clean…") { store.startSmartClean() }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .controlSize(.large)
                    .disabled(recommended.isEmpty || store.progress != nil)
            }
            Text("Frees space without slowing your next build: logs, caches apps make again by themselves, leftovers of old tool versions and uninstalled apps, unused simulator runtimes and system images, language versions none of your projects pin, and build caches of projects you haven't opened in \(settings.staleDays)+ days. Running simulators and emulators, active projects and anything you excluded are never included.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if store.scanning && !store.allSized {
                Label("Still measuring. Sizes marked ≈ are from the last scan.", systemImage: "hourglass").font(.caption).foregroundStyle(.secondary)
            }
            let byCategory = Dictionary(grouping: recommended, by: \.category)
            FlowRow(spacing: 8) {
                ForEach(Category.allCases.filter { byCategory[$0] != nil }) { category in
                    Button {
                        openCategory(category)
                    } label: {
                        Label("\(category.title) \(store.total(byCategory[category]!).formattedBytes)", systemImage: category.symbol)
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }
            }
            HistoryLine()
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.green.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.green.opacity(0.25)))
    }
}

struct HistoryLine: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        let parts = [
            store.history.last.map { "Last clean \($0.date.relative): \($0.freed.formattedBytes)" },
            store.totalFreed > 0 ? "\(store.totalFreed.formattedBytes) freed in total" : nil,
            settings.autoCleanSafe ? "Auto-clean of 🟢 items is on below \(settings.lowSpaceGB) GB" : nil,
        ].compactMap { $0 }
        if !parts.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                Text(parts.joined(separator: " · ")).foregroundStyle(.secondary)
                Button("Log") { NSWorkspace.shared.open(AppFiles.logFile) }
                    .buttonStyle(.link)
            }
            .font(.caption)
        }
    }
}

/// Simple wrapping horizontal layout.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0; y += rowHeight + spacing; rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX; y += rowHeight + spacing; rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
