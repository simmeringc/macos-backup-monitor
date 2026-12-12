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
    /// The immediate children of `directory` in a snapshot. `exists` is false when the snapshot
    /// does not contain the folder, which restic reports as an empty listing.
    static func list(_ snapshot: Snapshot, directory: String) async throws -> (exists: Bool, children: [SnapshotNode]) {
        let data = try await run(["ls", snapshot.id, directory], source: snapshot.source)
        var exists = false
        var children: [SnapshotNode] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.contains("\"message_type\":\"node\"") {
            let node = try decoder.decode(SnapshotNode.self, from: Data(line.utf8))
            if node.path == directory { exists = true }
            if (node.path as NSString).deletingLastPathComponent == directory { children.append(node) }
        }
        return (exists, children)
    }

    /// Files and bytes under a folder in a snapshot (`ls --recursive`), reported while counting.
    /// Folder listings come from restic's local cache; B2 is only asked for the file list.
    static func measure(_ snapshot: Snapshot, path: String,
                        progress: @escaping @Sendable (Int, Int64) -> Void) async throws -> (files: Int, bytes: Int64) {
        struct Entry: Decodable { let type: String?; let size: Int64? }
        final class Tally: @unchecked Sendable { var files = 0; var bytes: Int64 = 0 }
        let tally = Tally()
        let result = await Shell.stream(snapshot.source?.binary ?? Paths.resticWrapper.path(percentEncoded: false),
                                        (snapshot.source?.options ?? []) + ["ls", "--recursive", snapshot.id, path, "--json", "--no-lock"]) { line in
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
    /// Lists the file's folder in every snapshot, four at a time, newest first. Folder listings come
    /// from restic's local cache; B2 is only asked for the file list.
    static func run(path: String, in snapshots: [Snapshot],
                    progress: @escaping @MainActor (Int, Int, [FileVersion]) -> Void) async {
        let directory = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        var versions: [String: FileVersion] = [:]
        var checked = 0, failed = 0
        await withTaskGroup(of: (Snapshot, SnapshotNode?, Bool).self) { group in
            var pending = snapshots.sorted { $0.time > $1.time }[...]
            func addNext() {
                guard let snapshot = pending.popFirst() else { return }
                group.addTask {
                    guard let nodes = try? await Restic.list(snapshot, directory: directory).children else { return (snapshot, nil, true) }
                    return (snapshot, nodes.first { $0.name == name && !$0.isDirectory }, false)
                }
            }
            for _ in 0..<4 { addNext() }
            while let (snapshot, node, unreadable) = await group.next() {
                if Task.isCancelled { group.cancelAll(); return }
                checked += 1
                if unreadable { failed += 1 }
                if let node {
                    let key = "\(node.mtime.timeIntervalSince1970)-\(node.size ?? 0)"
                    versions[key, default: FileVersion(modified: node.mtime, size: node.size ?? 0, snapshots: [])]
                        .snapshots.append(snapshot)
                }
                let sorted = versions.values.sorted { $0.modified > $1.modified }
                await progress(checked, failed, sorted)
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
    private let origin = Paths.config.scope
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

    /// `measured` skips measuring again when the size is already known.
    init(snapshot: Snapshot, directory: String, items: [SnapshotNode], measured: (files: Int, bytes: Int64)? = nil) {
        self.snapshot = snapshot
        self.directory = directory
        self.items = items
        destination = Self.defaultDestination(for: snapshot, in: Paths.home.appending(path: "Downloads"))
        if let measured {
            files = measured.files
            bytes = measured.bytes
            phase = .ready
        }
    }

    var title: String {
        items.count == 1 ? items[0].name : "\(items.count) items"
    }

    /// A new folder named for the snapshot, so a restore never overwrites anything:
    /// `~/Downloads/2026-10-07_restore-c3b67e1c`, then `-2`, `-3`.
    static func defaultDestination(for snapshot: Snapshot, in parent: URL) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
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

    /// Free space on the volume the restore writes to, which may not be the startup disk.
    var freeSpace: Int64? {
        (try? destination.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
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
                        let result = try await Restic.measure(snapshot, path: item.path) { count, size in
                            // Late updates must not overwrite the final count.
                            Task { @MainActor in
                                guard self.phase == .measuring, base.0 + count > self.files else { return }
                                self.files = base.0 + count; self.bytes = base.1 + size
                            }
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
        guard origin == Paths.config.scope else { phase = .failed("Destination changed. Reopen Restore."); return }
        guard phase == .ready, !items.isEmpty, items.allSatisfy({ !$0.name.isEmpty && !$0.name.contains("/") }) else { return }
        phase = .restoring
        startedAt = .now
        progress = RestoreProgress(percentDone: 0, totalFiles: files, filesRestored: 0, totalBytes: bytes, bytesRestored: 0)
        // --retry-lock waits out the daily cleanup (under a minute) instead of failing at once.
        let arguments = ["restore", "\(snapshot.id):\(directory)", "--target", destination.path(percentEncoded: false),
                         "--json", "--retry-lock", "2m"]
            + items.flatMap { ["--include", "/" + Restic.escapeGlob($0.name)] }
        /// Written by the reader thread, read on the main actor after the process exits.
        final class Collected: @unchecked Sendable {
            var progress: RestoreProgress?
            var errors: [String] = []
            var exitMessage: String?
        }
        let collected = Collected()
        Self.current = self
        task = Task {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let result = await Shell.stream(snapshot.source?.binary ?? Paths.resticWrapper.path(percentEncoded: false), (snapshot.source?.options ?? []) + arguments) { line in
                guard let data = line.data(using: .utf8) else { return }
                // Live updates are dropped once the run has finished, so the final values stand.
                if line.contains("\"message_type\":\"status\"") || line.contains("\"message_type\":\"summary\"") {
                    if let update = try? decoder.decode(RestoreProgress.self, from: data) {
                        collected.progress = update
                        Task { @MainActor in if self.phase == .restoring { self.progress = update } }
                    }
                } else if line.contains("\"message_type\":\"exit_error\"") {
                    collected.exitMessage = Self.errorMessage(data) ?? line
                } else if line.contains("\"message_type\":\"error\"") {
                    let message = Self.errorMessage(data) ?? line
                    collected.errors.append(message)
                    Task { @MainActor in if self.phase == .restoring { self.errors = collected.errors } }
                }
            }
            if let last = collected.progress { progress = last }
            errors = collected.errors
            finish(status: result.status, exitMessage: collected.exitMessage, stderr: result.errorOutput)
        }
    }

    /// The restore running now, so quitting the app can stop it instead of orphaning restic.
    static weak var current: RestoreJob?

    func stop() {
        task?.cancel()
        if phase == .measuring { phase = .stopped }
    }

    /// Called as the app quits: stops restic and records it, since `finish` will not run.
    func stopForQuit() {
        guard phase == .restoring else { return }
        task?.cancel()
        RestoreLog.write("WARN", "\(logSummary)  \(progress?.bytesRestored ?? 0) bytes  \(elapsed)s  \"stopped because Backup Monitor quit\"")
    }

    private var logSummary: String {
        "restore \(items.count) item\(items.count == 1 ? "" : "s") from \(snapshot.shortID) to \((destination.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)"
    }

    private var elapsed: Int { Int(Date.now.timeIntervalSince(startedAt)) }

    /// restic restore exits 1 both when nothing could be done and when some files failed; the
    /// per-file error lines and the restored count tell the two apart.
    private func finish(status: Int32, exitMessage: String?, stderr: String) {
        finishedAt = .now
        let restored = progress?.bytesRestored ?? 0
        let partial = !errors.isEmpty && (progress?.filesRestored ?? 0) > 0
        if task?.isCancelled == true {
            phase = .stopped
            RestoreLog.write("WARN", "\(logSummary)  \(restored) bytes  \(elapsed)s  \"stopped before finishing\"")
        } else if status == 0 && errors.isEmpty {
            phase = .finished
            RestoreLog.write("OK  ", "\(logSummary)  \(restored) bytes  \(elapsed)s")
        } else if status == 0 || (status == 1 && partial) {
            phase = .finished
            RestoreLog.write("WARN", "\(logSummary)  \(restored) bytes  \(elapsed)s  \"\(errors.count) file\(errors.count == 1 ? "" : "s") couldn't be restored\"")
        } else {
            let reason = status == 11 ? "The repository is locked by the integrity check, which can take 15 minutes. Try again when it finishes."
                : exitMessage ?? errors.last ?? Restic.lastLine(stderr) ?? "restic exited \(status)"
            phase = .failed(reason)
            RestoreLog.write("FAIL", "\(logSummary)  \(elapsed)s  \"\(reason.replacingOccurrences(of: "\"", with: "'"))\"")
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
