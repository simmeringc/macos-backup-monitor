import Foundation

/// One file or folder inside a snapshot, from `restic ls --json`.
struct SnapshotNode: Identifiable, Hashable, Decodable {
    let name: String
    let type: String
    let path: String
    let size: Int64?
    let mtime: Date
    var id: String { path }
    var isDirectory: Bool { type == "dir" }
    /// Sort key that puts folders (no size) before every file.
    var sortSize: Int64 { size ?? -1 }
}

/// `restic restore --json` progress and summary lines.
struct RestoreProgress: Decodable, Sendable {
    var percentDone: Double?
    var totalFiles: Int?
    var filesRestored: Int?
    var totalBytes: Int64?
    var bytesRestored: Int64?
}

extension Restic {
    /// The immediate children of `directory` in a snapshot. Empty when the snapshot does not
    /// contain the folder.
    static func list(_ snapshot: String, directory: String) async throws -> [SnapshotNode] {
        let data = try await run(["ls", snapshot, directory])
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            guard line.contains("\"message_type\":\"node\""),
                  let node = try? decoder.decode(SnapshotNode.self, from: Data(line.utf8)),
                  (node.path as NSString).deletingLastPathComponent == directory else { return nil }
            return node
        }
    }

    /// Files and bytes under a folder in a snapshot (`ls --recursive`), reported while counting.
    /// Reads only the local tree cache, so it downloads nothing from B2.
    static func measure(_ snapshot: String, path: String,
                        progress: @escaping @Sendable (Int, Int64) -> Void) async throws -> (files: Int, bytes: Int64) {
        struct Entry: Decodable { let type: String?; let size: Int64? }
        final class Tally: @unchecked Sendable { var files = 0; var bytes: Int64 = 0 }
        let tally = Tally()
        let result = await Shell.stream(Paths.resticWrapper.path(percentEncoded: false),
                                        ["ls", "--recursive", snapshot, path, "--json", "--no-lock"]) { line in
            guard line.contains("\"type\":\"file\""),
                  let entry = try? JSONDecoder().decode(Entry.self, from: Data(line.utf8)) else { return }
            tally.files += 1
            tally.bytes += entry.size ?? 0
            if tally.files % 2000 == 0 { progress(tally.files, tally.bytes) }
        }
        try Task.checkCancellation()
        guard result.status == 0 else { throw Failure.command(lastLine(result.errorOutput) ?? "restic exited \(result.status)") }
        return (tally.files, tally.bytes)
    }

    /// restic include patterns are globs: escape the characters that would match other names.
    static func escapeGlob(_ name: String) -> String {
        var escaped = ""
        for character in name {
            if "\\*?[]".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    static func lastLine(_ text: String) -> String? {
        text.split(separator: "\n").last.map(String.init)
    }
}

/// The versions of one file across snapshots: each distinct (modified time, size) once, with the
/// snapshots that hold it.
struct FileVersion: Identifiable, Hashable {
    let modified: Date
    let size: Int64
    var snapshots: [Snapshot]
    var id: String { "\(modified.timeIntervalSince1970)-\(size)" }
    var newest: Snapshot { snapshots.max { $0.time < $1.time }! }
    var oldest: Snapshot { snapshots.min { $0.time < $1.time }! }
}

enum VersionSearch {
    /// Lists the file's folder in every snapshot, four at a time, newest first. Tree data comes
    /// from the local cache, so this downloads nothing from B2.
    static func run(path: String, in snapshots: [Snapshot],
                    progress: @escaping @MainActor (Int, [FileVersion]) -> Void) async {
        let directory = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        var versions: [String: FileVersion] = [:]
        var checked = 0
        await withTaskGroup(of: (Snapshot, SnapshotNode?).self) { group in
            var pending = snapshots.sorted { $0.time > $1.time }[...]
            func addNext() {
                guard let snapshot = pending.popFirst() else { return }
                group.addTask {
                    let nodes = (try? await Restic.list(snapshot.id, directory: directory)) ?? []
                    return (snapshot, nodes.first { $0.name == name && !$0.isDirectory })
                }
            }
            for _ in 0..<4 { addNext() }
            while let (snapshot, node) = await group.next() {
                if Task.isCancelled { group.cancelAll(); return }
                checked += 1
                if let node {
                    let key = "\(node.mtime.timeIntervalSince1970)-\(node.size ?? 0)"
                    versions[key, default: FileVersion(modified: node.mtime, size: node.size ?? 0, snapshots: [])]
                        .snapshots.append(snapshot)
                }
                let sorted = versions.values.sorted { $0.modified > $1.modified }
                await progress(checked, sorted)
                addNext()
            }
        }
    }
}

/// One restore: what to restore, where to, and how it is going.
@Observable @MainActor
final class RestoreJob: Identifiable {
    enum Phase: Equatable { case measuring, ready, restoring, finished, stopped, failed(String) }

    let id = UUID()
    let snapshot: Snapshot
    let directory: String
    let items: [SnapshotNode]
    var phase: Phase = .measuring
    var files = 0
    var bytes: Int64 = 0
    var destination: URL
    var progress: RestoreProgress?
    var errors: [String] = []
    var finishedAt: Date?
    private var startedAt = Date.now
    private var task: Task<Void, Never>?

    init(snapshot: Snapshot, directory: String, items: [SnapshotNode]) {
        self.snapshot = snapshot
        self.directory = directory
        self.items = items
        destination = Self.defaultDestination(for: snapshot, in: Paths.home.appending(path: "Downloads"))
    }

    var title: String {
        items.count == 1 ? items[0].name : "\(items.count) items"
    }

    /// A new folder named for the snapshot, so a restore never overwrites anything:
    /// `~/Downloads/2026-10-07_restore-c3b67e1c`, then `-2`, `-3`.
    static func defaultDestination(for snapshot: Snapshot, in parent: URL) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let base = "\(formatter.string(from: snapshot.time))_restore-\(snapshot.shortID)"
        var candidate = parent.appending(path: base)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
            candidate = parent.appending(path: "\(base)-\(number)")
            number += 1
        }
        return candidate
    }

    func chooseParent(_ parent: URL) {
        destination = Self.defaultDestination(for: snapshot, in: parent)
    }

    func measure() {
        task?.cancel()
        phase = .measuring
        task = Task {
            var files = 0
            var bytes: Int64 = 0
            for item in items {
                if item.isDirectory {
                    let base = (files, bytes)
                    do {
                        let result = try await Restic.measure(snapshot.id, path: item.path) { count, size in
                            Task { @MainActor in self.files = base.0 + count; self.bytes = base.1 + size }
                        }
                        files += result.files
                        bytes += result.bytes
                    } catch is CancellationError {
                        return
                    } catch {
                        phase = .failed("Couldn't measure \(item.name): \(error.localizedDescription)")
                        return
                    }
                } else {
                    files += 1
                    bytes += item.size ?? 0
                }
                self.files = files
                self.bytes = bytes
            }
            phase = .ready
        }
    }

    func start() {
        guard phase == .ready, !items.isEmpty, items.allSatisfy({ !$0.name.isEmpty && !$0.name.contains("/") }) else { return }
        phase = .restoring
        startedAt = .now
        progress = RestoreProgress(percentDone: 0, totalFiles: files, filesRestored: 0, totalBytes: bytes, bytesRestored: 0)
        let arguments = ["restore", "\(snapshot.id):\(directory)", "--target", destination.path(percentEncoded: false), "--json"]
            + items.flatMap { ["--include", "/" + Restic.escapeGlob($0.name)] }
        /// Written by the reader thread, read on the main actor after the process exits.
        final class Collected: @unchecked Sendable { var progress: RestoreProgress?; var errors: [String] = [] }
        let collected = Collected()
        task = Task {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let result = await Shell.stream(Paths.resticWrapper.path(percentEncoded: false), arguments) { line in
                guard let data = line.data(using: .utf8) else { return }
                if line.contains("\"message_type\":\"status\"") || line.contains("\"message_type\":\"summary\"") {
                    if let update = try? decoder.decode(RestoreProgress.self, from: data) {
                        collected.progress = update
                        Task { @MainActor in self.progress = update }
                    }
                } else if line.contains("\"message_type\":\"error\"") || line.contains("\"message_type\":\"exit_error\"") {
                    let message = Self.errorMessage(data) ?? line
                    collected.errors.append(message)
                    Task { @MainActor in self.errors.append(message) }
                }
            }
            if let last = collected.progress { progress = last }
            errors = collected.errors
            finish(status: result.status, stderr: result.errorOutput)
        }
    }

    func stop() {
        task?.cancel()
        if phase == .measuring { phase = .stopped }
    }

    private func finish(status: Int32, stderr: String) {
        finishedAt = .now
        let seconds = Int(Date.now.timeIntervalSince(startedAt))
        let restored = progress?.bytesRestored ?? 0
        let summary = "restore \(items.count) item\(items.count == 1 ? "" : "s") from \(snapshot.shortID) to \((destination.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)"
        if task?.isCancelled == true {
            phase = .stopped
            RestoreLog.write("WARN", "\(summary)  \(restored) bytes  \(seconds)s  \"stopped before finishing\"")
        } else if status == 0 && errors.isEmpty {
            phase = .finished
            RestoreLog.write("OK  ", "\(summary)  \(restored) bytes  \(seconds)s")
        } else if status == 0 || status == 3 {
            phase = .finished
            RestoreLog.write("WARN", "\(summary)  \(restored) bytes  \(seconds)s  \"\(errors.count) files couldn't be restored\"")
        } else {
            let reason = status == 11 ? "The repository is locked by the monthly integrity check. Try again when it finishes."
                : errors.last ?? Restic.lastLine(stderr) ?? "restic exited \(status)"
            phase = .failed(reason)
            RestoreLog.write("FAIL", "\(summary)  \(seconds)s  \"\(reason.replacingOccurrences(of: "\"", with: "'"))\"")
        }
    }

    nonisolated private static func errorMessage(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let message = (object["error"] as? [String: Any])?["message"] as? String ?? object["message"] as? String
        if let item = object["item"] as? String, let message { return "\(item): \(message)" }
        return message
    }
}

/// Restores are recorded in status.log beside the backup events, so Activity shows them.
enum RestoreLog {
    static func write(_ outcome: String, _ detail: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let line = "\(formatter.string(from: .now)) \(outcome) \(detail)\n"
        // Append mode, so a line from the backup script written at the same moment is never overwritten.
        guard let file = fopen(Paths.statusLog.path(percentEncoded: false), "a") else { return }
        fputs(line, file)
        fclose(file)
    }
}
