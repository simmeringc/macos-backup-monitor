import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Browse any snapshot like a folder and restore files or folders into a new folder.
struct RestoreView: View {
    /// Where the browser opens; the screenshot renderer sets it.
    struct Start { var directory: String; var selection: SnapshotNode.ID? }

    @Environment(BackupModel.self) private var model
    @Environment(\.restoreStart) private var start
    @State private var snapshotID: Snapshot.ID?
    @State private var directory = RestoreView.home
    @State private var nodes: [SnapshotNode] = []
    @State private var exists = true
    @State private var loading = false
    @State private var error: String?
    @State private var selection = Set<SnapshotNode.ID>()
    @State private var search = ""
    @State private var sortOrder = [KeyPathComparator(\SnapshotNode.name, comparator: .localizedStandard)]

    static let home = (Paths.home.path(percentEncoded: false) as NSString).standardizingPath

    private var snapshot: Snapshot? { model.snapshots.first { $0.id == snapshotID } ?? model.snapshots.first }

    /// Folders first, then the chosen sort; filtered by the search field.
    private var rows: [SnapshotNode] {
        let filtered = search.isEmpty ? nodes : nodes.filter { $0.name.localizedCaseInsensitiveContains(search) }
        let sorted = filtered.sorted(using: sortOrder)
        return sorted.filter(\.isDirectory) + sorted.filter { !$0.isDirectory }
    }

    private var selectedNodes: [SnapshotNode] { nodes.filter { selection.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            PathBar(directory: directory, home: Self.home) { directory = $0 }
            Divider()
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.name, comparator: .localizedStandard) { node in
                    Label {
                        Text(node.name)
                    } icon: {
                        Image(nsImage: icon(for: node)).resizable().frame(width: 16, height: 16)
                    }
                }
                .width(min: 200, ideal: 360)
                TableColumn("Size", value: \.sortSize) { node in
                    Text(node.isDirectory ? "—" : Format.bytes(node.size)).monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 70, ideal: 90)
                TableColumn("Modified", value: \.mtime) { node in
                    Text(node.mtime.formatted(date: .abbreviated, time: .shortened)).monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 130, ideal: 160)
            }
            .contextMenu(forSelectionType: SnapshotNode.ID.self) { ids in
                if !ids.isEmpty {
                    Button("Restore…") { beginRestore(ids) }
                }
            } primaryAction: { ids in
                if ids.count == 1, let node = nodes.first(where: { $0.id == ids.first }), node.isDirectory {
                    directory = node.path
                }
            }
            .overlay { overlay }
        }
        .inspector(isPresented: .constant(selectedNodes.count == 1)) {
            if let node = selectedNodes.first, let snapshot {
                RestoreInspector(node: node, snapshot: snapshot) { version in
                    // That version's size and date, not the one shown in the browser.
                    let item = SnapshotNode(name: node.name, type: node.type, path: node.path, size: version.size, mtime: version.modified)
                    model.restoreJob = RestoreJob(snapshot: version.newest, directory: directory, items: [item])
                } restore: {
                    beginRestore(selection)
                }
                .inspectorColumnWidth(min: 280, ideal: 320)
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Filter this folder")
        .toolbar {
            ToolbarItem { SnapshotMenu(selection: $snapshotID) }
            ToolbarItem {
                Button {
                    beginRestore(selection)
                } label: {
                    Label("Restore…", systemImage: "arrow.down.doc")
                }
                .disabled(selection.isEmpty)
                .help(selection.isEmpty ? "Select files or folders to restore" : "Restore the selected items")
            }
        }
        .sheet(item: Binding(get: { model.restoreJob }, set: { model.restoreJob = $0 })) { job in RestoreSheet(job: job) }
        .task(id: "\(snapshot?.id ?? "")|\(directory)") { await load() }
        .onAppear {
            if let start { directory = start.directory }
        }
        .navigationTitle("Restore")
        .navigationSubtitle(snapshot.map { "Snapshot \($0.shortID) · \($0.time.formatted(date: .abbreviated, time: .shortened))" } ?? "")
    }

    @ViewBuilder private var overlay: some View {
        if model.snapshots.isEmpty {
            RepositoryStatusOverlay(isEmpty: true)
        } else if loading && nodes.isEmpty {
            ProgressView("Reading the snapshot…")
        } else if let error {
            ContentUnavailableView("Couldn't read this folder", systemImage: "exclamationmark.icloud", description: Text(error))
        } else if !exists && !loading {
            ContentUnavailableView("Not in this snapshot", systemImage: "folder.badge.questionmark",
                                   description: Text("This snapshot has nothing at \((directory as NSString).abbreviatingWithTildeInPath). Pick another snapshot or go up a folder."))
        } else if nodes.isEmpty && !loading {
            ContentUnavailableView("Empty folder", systemImage: "folder",
                                   description: Text("This folder was empty when the snapshot was taken."))
        } else if rows.isEmpty {
            ContentUnavailableView.search(text: search)
        }
    }

    private func load() async {
        guard let snapshot else { return }
        loading = true
        error = nil
        selection = []
        do {
            let listing = try await Restic.list(snapshot.id, directory: directory)
            exists = listing.exists
            nodes = listing.children
            if let id = start?.selection, nodes.contains(where: { $0.id == id }) { selection = [id] }
        } catch is CancellationError {
            return
        } catch {
            nodes = []
            exists = true
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func beginRestore(_ ids: Set<SnapshotNode.ID>) {
        let items = nodes.filter { ids.contains($0.id) }
        guard let snapshot, !items.isEmpty else { return }
        model.restoreJob = RestoreJob(snapshot: snapshot, directory: directory, items: items)
    }

    private func icon(for node: SnapshotNode) -> NSImage {
        if node.isDirectory { return NSWorkspace.shared.icon(for: .folder) }
        let type = UTType(filenameExtension: (node.name as NSString).pathExtension) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }
}

extension EnvironmentValues {
    @Entry var restoreStart: RestoreView.Start?
}

/// Home › data › config-mirror, each part clickable. Deep paths keep Home and the last
/// three folders.
private struct PathBar: View {
    let directory: String
    let home: String
    let open: (String) -> Void

    private var parts: [(name: String, path: String)] {
        var result = [(name: "Home", path: home)]
        guard directory.hasPrefix(home + "/") else { return result }
        var path = home
        for component in directory.dropFirst(home.count + 1).split(separator: "/") {
            path += "/" + component
            result.append((String(component), path))
        }
        return result
    }

    /// nil marks the collapsed middle.
    private var shown: [(name: String, path: String)?] {
        parts.count <= 5 ? parts : [parts[0], nil] + parts.suffix(3)
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                open((directory as NSString).deletingLastPathComponent)
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(directory == home)
            .help("Enclosing folder")
            ForEach(Array(shown.enumerated()), id: \.offset) { index, part in
                if index > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                if let part {
                    Button(part.name) { open(part.path) }
                        .buttonStyle(.plain)
                        .lineLimit(1)
                        .foregroundStyle(part.path == directory ? .primary : .secondary)
                        .fontWeight(part.path == directory ? .semibold : .regular)
                        .help((part.path as NSString).abbreviatingWithTildeInPath)
                } else {
                    Text("…").foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// Picks the snapshot to browse. Today's snapshots are listed directly, the last week by day and
/// older ones by month, so the menu stays short with hundreds of snapshots.
private struct SnapshotMenu: View {
    @Environment(BackupModel.self) private var model
    @Binding var selection: Snapshot.ID?

    private var current: Snapshot? { model.snapshots.first { $0.id == selection } ?? model.snapshots.first }

    private struct Group: Identifiable { let title: String; let snapshots: [Snapshot]; var id: String { title } }

    private var groups: (today: [Snapshot], days: [Group], months: [Group]) {
        let calendar = Calendar.current
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: .now)) ?? .now
        let sorted = model.snapshots.sorted { $0.time > $1.time }
        let today = sorted.filter { calendar.isDateInToday($0.time) }
        let recent = sorted.filter { !calendar.isDateInToday($0.time) && $0.time >= weekAgo }
        let older = sorted.filter { $0.time < weekAgo }
        let days = Dictionary(grouping: recent) { calendar.startOfDay(for: $0.time) }
            .sorted { $0.key > $1.key }
            .map { Group(title: calendar.isDateInYesterday($0.key) ? "Yesterday" : $0.key.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()),
                         snapshots: $0.value) }
        let months = Dictionary(grouping: older) { calendar.dateInterval(of: .month, for: $0.time)?.start ?? $0.time }
            .sorted { $0.key > $1.key }
            .map { Group(title: $0.key.formatted(.dateTime.month(.wide).year()), snapshots: $0.value) }
        return (today, days, months)
    }

    var body: some View {
        let groups = groups
        Menu {
            if !groups.today.isEmpty {
                Section("Today") {
                    ForEach(groups.today) { item($0, label: $0.time.formatted(date: .omitted, time: .shortened)) }
                }
            }
            ForEach(groups.days) { day in
                Menu(day.title) {
                    ForEach(day.snapshots) { item($0, label: $0.time.formatted(date: .omitted, time: .shortened)) }
                }
            }
            ForEach(groups.months) { month in
                Menu(month.title) {
                    ForEach(month.snapshots) { item($0, label: $0.time.formatted(.dateTime.month(.abbreviated).day().hour().minute())) }
                }
            }
        } label: {
            Label(current.map { $0.time.formatted(.dateTime.month(.abbreviated).day().hour().minute()) } ?? "Snapshot",
                  systemImage: "clock.arrow.circlepath")
                .labelStyle(.titleAndIcon)
        }
        .help("Choose the snapshot to browse")
        .disabled(model.snapshots.isEmpty)
    }

    private func item(_ snapshot: Snapshot, label: String) -> some View {
        Button {
            selection = snapshot.id == model.snapshots.first?.id ? nil : snapshot.id
        } label: {
            if snapshot.id == current?.id { Label(label, systemImage: "checkmark") } else { Text(label) }
        }
    }
}

/// Details of the selected item and, for a file, its versions across every snapshot.
private struct RestoreInspector: View {
    @Environment(BackupModel.self) private var model
    let node: SnapshotNode
    let snapshot: Snapshot
    let restoreVersion: (FileVersion) -> Void
    let restore: () -> Void

    @State private var versions: [FileVersion] = []
    @State private var checked = 0
    @State private var searching = false
    @State private var searched = false
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        List {
            Section {
                LabeledContent("Kind", value: node.isDirectory ? "Folder" : "File")
                if !node.isDirectory { LabeledContent("Size", value: Format.bytes(node.size)) }
                LabeledContent("Modified", value: node.mtime.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Location") {
                    Text(((node.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(2).truncationMode(.head).textSelection(.enabled)
                }
                Button("Restore…", action: restore)
            } header: {
                Text(node.name).lineLimit(2)
            }
            if !node.isDirectory {
                Section {
                    if !searched && !searching {
                        Button("Find Versions") { searchTask = Task { await search() } }
                        Text("Checks all \(model.snapshots.count) snapshots for other versions of this file. Uses restic's local cache, so it downloads almost nothing.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if searching {
                        HStack {
                            ProgressView(value: Double(checked), total: Double(max(model.snapshots.count, 1)))
                            Text("\(checked) of \(model.snapshots.count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    ForEach(versions) { version in
                        VersionRow(version: version, isCurrent: version.snapshots.contains { $0.id == snapshot.id }) {
                            restoreVersion(version)
                        }
                    }
                    if searched && versions.count == 1 {
                        Text("This file is the same in every snapshot that has it.").font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text(versions.isEmpty ? "Versions" : "\(versions.count) version\(versions.count == 1 ? "" : "s")")
                }
            }
        }
        .task(id: node.id) {
            // A search for the previous file must not fill in this one.
            searchTask?.cancel()
            versions = []; checked = 0; searching = false; searched = false
        }
        .onDisappear { searchTask?.cancel() }
    }

    private func search() async {
        searching = true
        await VersionSearch.run(path: node.path, in: model.snapshots) { count, found in
            guard !Task.isCancelled else { return }
            checked = count
            versions = found
        }
        guard !Task.isCancelled else { return }
        searching = false
        searched = true
    }
}

private struct VersionRow: View {
    let version: FileVersion
    let isCurrent: Bool
    let restore: () -> Void

    private var span: String {
        let oldest = version.oldest.time, newest = version.newest.time
        let count = version.snapshots.count
        if count == 1 { return "In 1 snapshot, \(newest.formatted(date: .abbreviated, time: .shortened))" }
        return "In \(count) snapshots, \(oldest.formatted(.dateTime.month(.abbreviated).day())) to \(newest.formatted(.dateTime.month(.abbreviated).day()))"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(version.modified.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
                    if isCurrent { Text("shown").font(.caption2).foregroundStyle(.secondary) }
                }
                Text("\(Format.bytes(version.size)) · \(span)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Restore…", action: restore).controlSize(.small)
        }
    }
}

/// Confirms, runs and reports one restore.
struct RestoreSheet: View {
    @Environment(BackupModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let job: RestoreJob

    private var freeSpace: Int64? { job.freeSpace }
    private var tooBig: Bool { freeSpace.map { job.bytes > $0 } ?? false }
    private var remainingDownload: Int64 { B2Caps.remainingDownload(runs: model.runs, storedBytes: model.stats?.totalSize) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.doc").font(.largeTitle).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Restore \(job.title)").font(.headline).lineLimit(2)
                    Text("From snapshot \(job.snapshot.shortID), \(job.snapshot.time.formatted(date: .abbreviated, time: .shortened))")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if job.items.count > 1 {
                Text(job.items.prefix(4).map(\.name).joined(separator: ", ") + (job.items.count > 4 ? ", and \(job.items.count - 4) more" : ""))
                    .font(.callout).lineLimit(3)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Size").foregroundStyle(.secondary)
                    sizeText
                }
                GridRow {
                    Text("Restore to").foregroundStyle(.secondary)
                    HStack {
                        Text((job.destination.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        if job.phase == .measuring || job.phase == .ready {
                            Button("Change…", action: chooseFolder).controlSize(.small)
                        }
                    }
                }
            }
            .font(.callout)
            notices
            status
            Divider()
            buttons
        }
        .padding(20)
        .frame(width: 480)
        .task { if job.phase == .measuring { job.measure() } }
        .interactiveDismissDisabled(job.phase == .restoring)
    }

    @ViewBuilder private var sizeText: some View {
        let text = "\(Format.bytes(job.bytes)) in \(job.files.formatted()) file\(job.files == 1 ? "" : "s")"
        if job.phase == .measuring {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(job.files == 0 ? "Measuring…" : "Measuring… \(text) so far").monospacedDigit()
            }
        } else {
            Text(text).monospacedDigit()
        }
    }

    @ViewBuilder private var notices: some View {
        if job.phase == .ready || job.phase == .measuring {
            VStack(alignment: .leading, spacing: 6) {
                if tooBig, let freeSpace {
                    Label("Not enough free space: this needs \(Format.bytes(job.bytes)) and the destination has \(Format.bytes(freeSpace)) free.",
                          systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                } else if job.bytes > remainingDownload {
                    Label("This is more than the \(Format.bytes(remainingDownload)) left under today's B2 download cap (resets \(B2Caps.nextReset.formatted(date: .omitted, time: .shortened))). The restore will stop partway when the cap is reached. Raise the cap in the B2 console first.",
                          systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Text("Files go into a new folder, so nothing on this Mac is overwritten. Original dates and permissions are kept.")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var status: some View {
        switch job.phase {
        case .restoring:
            let progress = job.progress
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress?.percentDone ?? 0)
                Text("\(Int((progress?.percentDone ?? 0) * 100))% · \(Format.bytes(progress?.bytesRestored ?? 0)) of \(Format.bytes(progress?.totalBytes ?? job.bytes)) · \((progress?.filesRestored ?? 0).formatted()) of \((progress?.totalFiles ?? job.files).formatted()) files")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        case .finished:
            Label(job.errors.isEmpty ? "Restored \(Format.bytes(job.progress?.bytesRestored ?? job.bytes))."
                  : "Restored, but \(job.errors.count) file\(job.errors.count == 1 ? "" : "s") couldn't be restored.",
                  systemImage: job.errors.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(job.errors.isEmpty ? .green : .orange)
            errorList
        case .stopped:
            Label("Stopped. restic creates each file at full size before filling it in, so files in the folder above may be incomplete. Delete the folder, or restore again.",
                  systemImage: "stop.circle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let reason):
            Label(reason, systemImage: "xmark.octagon.fill").foregroundStyle(.red).textSelection(.enabled)
            errorList
            if FileManager.default.fileExists(atPath: job.destination.path(percentEncoded: false)) {
                Text("Files already in the restore folder may be incomplete.").font(.caption).foregroundStyle(.secondary)
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var errorList: some View {
        if !job.errors.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(job.errors.prefix(200).enumerated()), id: \.offset) { _, message in
                        Text(message).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 120)
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack {
            switch job.phase {
            case .measuring, .ready:
                Spacer()
                Button("Cancel") { job.stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Restore") { job.start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(job.phase != .ready || tooBig)
            case .restoring:
                Spacer()
                Button("Stop") { job.stop() }
            case .finished, .stopped:
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([job.destination])
                }
                .disabled(!FileManager.default.fileExists(atPath: job.destination.path(percentEncoded: false)))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            case .failed:
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([job.destination])
                }
                .disabled(!FileManager.default.fileExists(atPath: job.destination.path(percentEncoded: false)))
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Restore Here"
        panel.message = "A new folder for this restore is created inside the folder you choose."
        panel.directoryURL = job.destination.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url { job.chooseParent(url) }
    }
}
