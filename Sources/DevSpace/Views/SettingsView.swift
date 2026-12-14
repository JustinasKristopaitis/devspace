import AppKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settings: AppSettings
    @State private var rescan: Task<Void, Never>?

    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            SourcesSettings()
                .tabItem { Label("Sources", systemImage: "square.stack.3d.up") }
            ExclusionsSettings()
                .tabItem { Label("Exclusions", systemImage: "nosign") }
        }
        .frame(width: 560, height: 600)
        // Settings that change what is found: rescan shortly after the user stops clicking.
        .onChange(of: settings.staleDays) { scheduleRescan() }
        .onChange(of: settings.oldDays) { scheduleRescan() }
        .onChange(of: settings.disabledCategories) { scheduleRescan() }
        .onChange(of: settings.repoRoots) { scheduleRescan() }
        .onChange(of: settings.customFolders) { scheduleRescan() }
    }

    /// Each tab on its own, for `--snapshot`.
    static var pages: [(String, AnyView)] {
        [("general", AnyView(GeneralSettings())), ("sources", AnyView(SourcesSettings())), ("exclusions", AnyView(ExclusionsSettings()))]
    }

    private func scheduleRescan() {
        rescan?.cancel()
        rescan = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await store.scan()
        }
    }
}

private struct GeneralSettings: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Stepper(value: $settings.staleDays, in: 3...120) {
                    LabeledContent("Treat as old after", value: "\(settings.staleDays) days")
                }
                Text("DerivedData, repos, simulator builds and Gradle versions not used for this long go into Smart Clean.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Smart Clean")
            }

            Section {
                Stepper(value: $settings.oldDays, in: 30...720, step: 30) {
                    LabeledContent("Unused after", value: "\(settings.oldDays) days")
                }
                Text("Unused apps and Old files list apps and files over 100 MB you haven't opened for this long. They're never part of Smart Clean; what you select moves to the Trash.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Your apps & files")
            }

            Section {
                Stepper(value: $settings.lowSpaceGB, in: 5...200, step: 5) {
                    LabeledContent("Low space below", value: "\(settings.lowSpaceGB) GB")
                }
                Toggle("Send a notification when space is low", isOn: $settings.notifyLowSpace)
                Toggle(isOn: $settings.autoCleanSafe) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Clean 🟢 items automatically when space is low")
                        Text("Only “No side effects” Smart Clean items: logs, leftovers, old versions. Never anything that slows a build or removes data. At most once an hour; you get a notification and it's in the log.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Low space")
            }

            Section {
                Toggle(isOn: $settings.autoStopDaemons) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Stop idle Gradle and Kotlin daemons when memory runs low")
                        Text("Only daemons without a build for over an hour, never during a build. At most every 15 minutes; you get a notification and it's in the log.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Memory")
            }

            Section {
                Toggle("Open at login (menu bar)", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { settings.launchAtLogin = $0 }))
                LabeledContent("Cleanup log") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([AppFiles.logFile]) }
                }
            }

            UpdatesSection()
        }
        .formStyle(.grouped)
    }
}

private struct UpdatesSection: View {
    @ObservedObject var updates = Updates.shared

    var body: some View {
        Section {
            if updates.isAvailable {
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { updates.checksAutomatically },
                    set: { updates.checksAutomatically = $0 }))
                LabeledContent("Version \(updates.version)") { CheckForUpdatesButton() }
            } else {
                LabeledContent("Version", value: updates.version)
            }
            LabeledContent("Made by \(About.author)") {
                Link("GitHub", destination: About.repository)
            }
            LabeledContent("Ideas, problems, questions") {
                Button("Send Feedback…") { Feedback.send() }
            }
            Text("Free and open source under the MIT License. Nothing leaves your Mac except the daily update check.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("About")
        }
    }
}

private struct SourcesSettings: View {
    @EnvironmentObject var settings: AppSettings
    @State private var rejected: String?

    var body: some View {
        Form {
            Section {
                ForEach(Category.allCases) { category in
                    Toggle(isOn: Binding(
                        get: { !settings.disabledCategories.contains(category) },
                        set: { on in
                            if on { settings.disabledCategories.remove(category) } else { settings.disabledCategories.insert(category) }
                        })) {
                        HStack(spacing: 10) {
                            Image(systemName: category.symbol)
                                .frame(width: 22)
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(category.title)
                                Text(category.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("What to look for")
            } footer: {
                Text("Turn off tools you don't use: they're not scanned at all, so scans are faster.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                ForEach(settings.repoRoots, id: \.self) { root in
                    HStack {
                        Image(systemName: "folder")
                        Text(URL(fileURLWithPath: root).tildePath)
                        Spacer()
                        Button {
                            settings.repoRoots.removeAll { $0 == root }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                Button("Add Folder…") {
                    for url in pickFolders() where !settings.repoRoots.contains(url.path) {
                        settings.repoRoots.append(url.path)
                    }
                }
            } header: {
                Text("Where your repositories are")
            } footer: {
                Text("Git repos up to 4 levels deep. Only folders that git ignores and that contain no tracked files are offered.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                ForEach($settings.customFolders) { $folder in
                    HStack {
                        Image(systemName: "folder.badge.gearshape")
                        Text(URL(fileURLWithPath: folder.path).tildePath).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Picker("", selection: $folder.impact) {
                            ForEach(Impact.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                        Button {
                            settings.customFolders.removeAll { $0.id == folder.id }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                Button("Add Cache Folder…") {
                    for url in pickFolders() where !settings.customFolders.contains(where: { $0.path == url.path }) {
                        if let problem = CustomFolder.problem(url, repoRoots: settings.repoRoots) {
                            rejected = "\(url.tildePath) can't be added. \(problem)"
                        } else {
                            settings.customFolders.append(CustomFolder(path: url.path, impact: .rebuild))
                        }
                    }
                }
                .alert("Not a cache folder", isPresented: Binding(get: { rejected != nil }, set: { if !$0 { rejected = nil } })) {
                    Button("OK") { rejected = nil }
                } message: {
                    Text(rejected ?? "")
                }
            } header: {
                Text("Your own cache folders")
            } footer: {
                Text("For tools DevSpace doesn't know yet. Their contents are deleted, the folder stays. Must be inside your home folder, at least two levels deep. “No side effects” folders are included in Smart Clean.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func pickFolders() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        return panel.runModal() == .OK ? panel.urls : []
    }
}

private struct ExclusionsSettings: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                if settings.excluded.isEmpty {
                    Text("Nothing excluded. Right-click an item and choose “Never Include in Smart Clean” to keep it out.")
                        .foregroundStyle(.secondary)
                }
                ForEach(settings.excluded.sorted { $0.value < $1.value }, id: \.key) { id, label in
                    HStack {
                        Text(label).lineLimit(2)
                        Spacer()
                        Button("Include again") {
                            settings.excluded.removeValue(forKey: id)
                            for index in store.items.indices where store.items[index].id == id { store.items[index].excluded = false }
                        }
                        .buttonStyle(.link)
                    }
                }
            } header: {
                Text("Never in Smart Clean")
            } footer: {
                Text("Excluded items are still listed and you can clean them by hand.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
