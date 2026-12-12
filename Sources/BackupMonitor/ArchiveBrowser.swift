import SwiftUI
import QuickLook

/// A second, local recovery source. Never repoint the scheduled backup or persist its credentials.
struct LocalArchive: Hashable, Sendable {
    let folder: URL
    let passwordFile: URL
    let binary: String
    var options: [String] { ["--repo", folder.path, "--password-file", passwordFile.path] }
}

struct ArchivePicker: View {
    @Environment(BackupModel.self) private var model
    @State private var error: String?
    @State private var opening = false

    var body: some View {
        Menu {
            Button("Scheduled repository") { model.usePrimary() }
            Button("Open Local Repository…") { open() }
        } label: {
            Label(opening ? "Opening…" : model.archive?.folder.lastPathComponent ?? "Repository",
                  systemImage: model.archive == nil ? "externaldrive" : "externaldrive.fill")
        }.disabled(opening || model.restoreJob != nil)
        .help(model.archive?.folder.path ?? "Browse a different repository")
        .alert("Cannot open repository", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func open() {
        let folder = NSOpenPanel()
        folder.canChooseDirectories = true
        folder.canChooseFiles = false
        folder.message = "Choose a local restic repository for recovery."
        guard folder.runModal() == .OK, let url = folder.url else { return }
        let password = NSOpenPanel()
        password.message = "Choose the repository password file. This choice lasts for this session."
        guard password.runModal() == .OK, let file = password.url else { return }
        let scope = Paths.config.scope
        let source = LocalArchive(folder: url, passwordFile: file, binary: Paths.config.resticBinary)
        opening = true
        Task {
            defer { opening = false }
            do {
                let list = try await Restic.snapshots(source: source)
                guard scope == Paths.config.scope else { return }
                guard let first = list.first else { error = "No snapshots found."; return }
                model.extraSnapshots = list
                model.archive = source
                model.hostOverride = list.contains { $0.hostname == Paths.config.host } ? nil : first.hostname
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct SnapshotSearch: View {
    @Environment(\.dismiss) private var dismiss
    let current: Snapshot
    let snapshots: [Snapshot]
    let reveal: (Snapshot, String) -> Void
    @State private var query = ""
    @State private var all = false
    @State private var results: [Hit] = []
    @State private var status = ""
    @State private var search: Task<Void, Never>?

    struct Hit: Identifiable {
        let snapshot: Snapshot
        let path: String
        var id: String { snapshot.id + path }
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                TextField("File or folder name", text: $query)
                Toggle("All snapshots", isOn: $all)
                Button("Search") { search = Task { await find() } }
                    .keyboardShortcut(.defaultAction).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
            }.disabled(search != nil)
            Text("Search older snapshots for deleted items. This can take several minutes.").foregroundStyle(.secondary)
            List(results) { item in
                Button {
                    reveal(item.snapshot, item.path)
                    dismiss()
                } label: {
                    VStack(alignment: .leading) {
                        Text(item.path).lineLimit(1).truncationMode(.middle)
                        Text(Format.clock(item.snapshot.time) + " · " + item.snapshot.shortID).font(.caption)
                    }
                }.buttonStyle(.plain)
            }
            HStack { Text(status); Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding().frame(width: 640, height: 430).onDisappear { search?.cancel() }
    }

    private func find() async {
        defer { search = nil }
        results = []
        let targets = all ? snapshots : [current]
        var failed = 0
        for (index, snapshot) in targets.enumerated() {
            guard !Task.isCancelled else { return }
            status = "Searching \(index + 1) of \(targets.count)…"
            do {
                let paths = try await Restic.find(query, in: snapshot)
                for path in paths {
                    if results.count >= 250 { status = "First 250 results. Narrow your search."; return }
                    results.append(Hit(snapshot: snapshot, path: path))
                }
            } catch { failed += 1 }
        }
        status = "\(results.count) matches · \(failed) unreadable snapshots"
    }
}

extension Restic {
    static func find(_ query: String, in snapshot: Snapshot) async throws -> [String] {
        struct Group: Decodable {
            struct Match: Decodable { let path: String }
            let matches: [Match]?
        }
        let data = try await run(["find", "--ignore-case", "--snapshot", snapshot.id, "*" + escapeGlob(query) + "*"], source: snapshot.source)
        return try decoder.decode([Group].self, from: data).flatMap { $0.matches ?? [] }.map(\.path)
    }
}

/// Quick Look and Compare need a full temporary copy before they can open the file.
enum TemporaryCopy {
    static func spaceProblem(bytes: Int64?, available: Int64?) -> String? {
        guard let bytes, bytes >= 0 else { return "Couldn’t verify the file size. Try Restore to another folder." }
        guard let available else { return "Couldn’t check temporary disk space. Try Restore to another folder." }
        guard bytes <= available else {
            return "A temporary copy needs \(Format.bytes(bytes)). Only \(Format.bytes(available)) is available. Try Restore to another disk."
        }
        return nil
    }
}

struct FileActions: View {
    let snapshot: Snapshot
    let node: SnapshotNode
    @State private var preview: URL?
    @State private var message = ""
    @State private var confirm = false
    @State private var busy = false
    @State private var work: Task<Void, Never>?
    @State private var temporary: URL?
    @State private var fraction: Double?
    @State private var stopping = false

    var body: some View {
        Section {
            Button("Quick Look") { fetch(compare: false) }.keyboardShortcut(.space, modifiers: [])
                .disabled(busy || (node.size ?? 0) > 50_000_000)
            Button("Compare with Local File…") { confirm = true }
                .disabled(busy)
                .confirmationDialog("Make a \(Format.bytes(node.size)) temporary copy to compare with \(node.path)?", isPresented: $confirm, titleVisibility: .visible) {
                    Button("Compare") { fetch(compare: true) }
                } message: {
                    Text(snapshot.source == nil && Paths.config.isBackblaze
                         ? "B2 downloads may incur charges. The temporary copy is removed afterward."
                         : "The temporary copy is removed afterward.")
                }
            Text("Quick Look makes a temporary copy up to 50 MB.").font(.caption).foregroundStyle(.secondary)
            if busy {
                HStack {
                    if let fraction { ProgressView(value: fraction) }
                    else { ProgressView().controlSize(.small); Spacer() }
                    Button(stopping ? "Stopping…" : "Stop") {
                        stopping = true
                        work?.cancel()
                    }.disabled(stopping)
                }
            }
            if !message.isEmpty { Text(message).textSelection(.enabled) }
        }.quickLookPreview($preview)
        .onChange(of: preview) { _, url in if url == nil { clean() } }
        .onDisappear { work?.cancel(); clean() }
    }

    private func clean() {
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
        temporary = nil
    }

    private func fetch(compare: Bool) {
        guard !busy, !node.name.contains("/"), !["", ".", ".."].contains(node.name) else { return }
        if compare && !FileManager.default.isReadableFile(atPath: node.path) {
            message = "The local file is missing or unreadable."
            return
        }
        let parentFolder = FileManager.default.temporaryDirectory
        let available = try? parentFolder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let problem = TemporaryCopy.spaceProblem(bytes: node.size, available: available) {
            message = problem
            return
        }
        let config = Paths.config
        busy = true
        stopping = false
        fraction = nil
        message = "Reading snapshot…"
        work = Task {
            defer { busy = false }
            do {
                let folder = parentFolder.appending(path: UUID().uuidString)
                try RestoreJob.reserve(folder)
                defer { if temporary != folder { try? FileManager.default.removeItem(at: folder) } }
                let parent = (node.path as NSString).deletingLastPathComponent
                let (result, output) = await Restic.restore(snapshot: snapshot, directory: parent, items: [node], destination: folder) { update in
                    let copied = update.bytesRestored ?? 0
                    if let size = node.size, size > 0 {
                        fraction = min(1, Double(copied) / Double(size))
                        message = "Temporary copy · \(Format.bytes(copied)) of \(Format.bytes(size))"
                    }
                }
                let success = result.status == 0 && output.errors.isEmpty
                if snapshot.source == nil, config.isBackblaze, config.scope == Paths.config.scope {
                    let bytes = output.progress?.bytesRestored ?? (success ? node.size ?? 0 : 0)
                    if bytes > 0 {
                        RestoreLog.write(success ? "OK  " : "WARN", "\(compare ? "compare" : "preview") from \(snapshot.shortID)  \(bytes) bytes")
                    }
                }
                try Task.checkCancellation()
                let file = folder.appending(path: node.name)
                guard success, try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    message = "Could not read this file."; return
                }
                if compare {
                    fraction = nil
                    message = "Comparing local files…"
                    let comparison = await Shell.stream("/usr/bin/cmp", ["-s", "--", file.path, node.path]) { _ in }
                    try Task.checkCancellation()
                    switch comparison.status {
                    case 0: message = "Identical, byte for byte."
                    case 1: message = "Contents differ."
                    default: message = "The local file is missing or unreadable."
                    }
                } else {
                    temporary = folder
                    preview = file
                    message = ""
                }
            } catch is CancellationError {
                message = "Stopped."
            } catch { message = error.localizedDescription }
        }
    }
}
