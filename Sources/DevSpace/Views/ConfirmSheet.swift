import AppKit
import SwiftUI

struct ConfirmSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var dataConfirmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let progress = store.progress {
                progressView(progress)
            } else if let result = store.result {
                resultView(result)
            } else {
                confirmView
                    .task {
                        // Re-check running apps and builds every couple of seconds while the sheet is open.
                        while !Task.isCancelled {
                            await store.refreshActiveBlockers()
                            try? await Task.sleep(for: .seconds(2))
                        }
                    }
            }
        }
        .frame(width: 680, height: store.progress == nil && store.result == nil ? 660 : nil)
    }

    // MARK: Confirm

    private var confirmView: some View {
        let items = store.selectedItems
        let blocked = store.activeBlockers
        let skipped = items.filter { !$0.blockers.isDisjoint(with: blocked) }
        let runnable = items.filter { $0.blockers.isDisjoint(with: blocked) }
        let hasData = runnable.contains { $0.impact == .data && !$0.movesToTrash }
        let toTrash = runnable.filter(\.movesToTrash)
        let onlyTrash = !runnable.isEmpty && toTrash.count == runnable.count
        let items_ = runnable.count == 1 ? "item" : "items"

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(onlyTrash ? "Move \(runnable.count) \(items_) to the Trash" : "Clean \(runnable.count) \(items_)")
                    .font(.title2.weight(.semibold))
                Group {
                    if onlyTrash {
                        Text("\(store.total(toTrash).formattedBytes) goes to the Trash, where you can still put it back. The space is freed when you empty the Trash. Everything is checked again right before, and logged.")
                    } else {
                        Text("About \(store.total(runnable.filter { !$0.movesToTrash }).formattedBytes) will be freed. Files are deleted right away, not moved to the Trash. Everything is checked again right before deleting, and logged."
                             + (toTrash.isEmpty ? "" : " Your own apps and files (\(store.total(toTrash).formattedBytes)) go to the Trash instead."))
                    }
                }
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding([.horizontal, .top], 20)

            List {
                let trashGroup = items.filter(\.movesToTrash).sorted { $0.size > $1.size }
                if !trashGroup.isEmpty {
                    Section {
                        ForEach(trashGroup) { item in
                            ConfirmRow(item: item, skipped: skipped.contains(item))
                        }
                    } header: {
                        HStack {
                            Image(systemName: "trash").font(.caption)
                            Text("Moves to the Trash")
                            Spacer()
                            Text(store.total(trashGroup).formattedBytes)
                        }
                    }
                }
                ForEach(Impact.allCases, id: \.self) { impact in
                    let group = items.filter { $0.impact == impact && !$0.movesToTrash }.sorted { $0.size > $1.size }
                    if !group.isEmpty {
                        Section {
                            ForEach(group) { item in
                                ConfirmRow(item: item, skipped: skipped.contains(item))
                            }
                        } header: {
                            HStack {
                                ImpactIcon(impact: impact)
                                Text(impact.title)
                                Spacer()
                                Text(store.total(group).formattedBytes)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .frame(minHeight: 240, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(blocked.sorted { $0.title < $1.title }) { blocker in
                    let count = skipped.filter { $0.blockers.contains(blocker) }.count
                    HStack {
                        Label(message(blocker, count: count), systemImage: blocker.canQuit ? "app.badge" : "hourglass")
                            .foregroundStyle(.orange)
                        Spacer()
                        if blocker.canQuit {
                            Button("Quit \(blocker.title)") {
                                Running.quit(blocker)
                                Task {
                                    try? await Task.sleep(for: .seconds(2))
                                    await store.refreshActiveBlockers()
                                }
                            }
                        }
                    }
                }
                if store.gradleDaemonsIdle {
                    Label("Idle Gradle and Kotlin daemons will be stopped first; the next build starts new ones.", systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
                if hasData {
                    Toggle(isOn: $dataConfirmed) {
                        Text("I understand that the red items remove data that can't be restored.")
                            .foregroundStyle(.red)
                    }
                    .toggleStyle(.checkbox)
                }
            }
            .font(.callout)
            .padding(.horizontal, 20)

            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(onlyTrash ? "Move to Trash" : "Clean \(store.total(runnable).formattedBytes)") {
                    Task { await store.clean(runnable) }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(hasData ? .red : .accentColor)
                .disabled(runnable.isEmpty || (hasData && !dataConfirmed))
            }
            .controlSize(.large)
            .padding(20)
        }
    }

    private func message(_ blocker: Blocker, count: Int) -> String {
        let items = "\(count) \(count == 1 ? "item" : "items")"
        return blocker.canQuit
            ? "\(blocker.title) is open, so \(items) will be skipped. Quit it to include them."
            : "\(blocker.title) is running, so \(items) will be skipped. Wait for it to finish."
    }

    // MARK: Progress & result

    private func progressView(_ progress: CleanProgress) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cleaning…").font(.title2.weight(.semibold))
            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
            Text(progress.current).foregroundStyle(.secondary).lineLimit(1)
            Text("Large folders can take a minute to delete.").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(24)
    }

    private func resultView(_ result: CleanResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: result.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(result.failures.isEmpty ? .green : .orange)
                VStack(alignment: .leading) {
                    Text(result.trashed > result.freed ? "Moved \(result.trashed.formattedBytes) to the Trash" : "Freed \(result.freed.formattedBytes)")
                        .font(.title2.weight(.semibold))
                    Text("\(store.disk.free.formattedBytes) free now · \(result.cleaned) \(result.cleaned == 1 ? "item" : "items") cleaned")
                        .foregroundStyle(.secondary)
                }
            }
            if result.trashed > 0 {
                Label("Empty the Trash to free this space: Other → Empty Trash in DevSpace, or in Finder. Until then you can put everything back.",
                      systemImage: "trash")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if result.localSnapshots > 0 {
                Label("Time Machine keeps \(result.localSnapshots) local snapshots, so some deleted files still take space until macOS thins them (usually within a day, sooner when space is low).", systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if result.freed < 100_000_000 && result.cleaned > 0 && result.trashed == 0 {
                Text("macOS can take a moment to report freed space. Docker gives space back within a few minutes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !result.skipped.isEmpty {
                messages("Skipped", result.skipped, .orange)
            }
            if !result.failures.isEmpty {
                messages("Couldn't clean", result.failures, .red)
            }
            HStack {
                Button("Show Log") { NSWorkspace.shared.open(AppFiles.logFile) }
                Spacer()
                Button("Done") {
                    store.result = nil
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(24)
    }

    private func messages(_ title: String, _ lines: [String], _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).foregroundStyle(color)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(lines, id: \.self) { Text("• \($0)").font(.caption).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 120)
        }
    }
}

struct ConfirmRow: View {
    var item: CleanItem
    var skipped: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button {
                    expanded.toggle()
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").frame(width: 10)
                }
                .buttonStyle(.borderless)
                .help("Show exactly what will be deleted")
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).strikethrough(skipped)
                    Text([item.category.title, item.group, item.detail].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(item.size.formattedBytes).monospacedDigit().foregroundStyle(.secondary)
            }
            if expanded {
                PathList(action: item.action, limit: 30)
                    .padding(.leading, 18)
            }
        }
        .opacity(skipped ? 0.5 : 1)
    }
}
