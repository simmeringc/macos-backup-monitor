import Foundation
import Testing
@testable import BackupMonitor

/// No installed wrapper, repository, app preferences or remote data.
@Suite struct RecoveryTests {
    private func snapshot(in folder: URL, script: String) throws -> Snapshot {
        let binary = folder.appending(path: "fake-restic")
        try ("#!/bin/sh\n" + script + "\n").write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        let source = LocalArchive(folder: folder, passwordFile: folder.appending(path: "unused"), binary: binary.path)
        return Snapshot(source: source, id: "c3b67e1c00", shortID: "c3b67e1c", time: .now,
                        hostname: "fixture", paths: ["/home"], tags: nil, summary: nil)
    }

    @Test func reservesExactlyOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try RestoreJob.reserve(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "existing.txt")
        try Data("original".utf8).write(to: file)
        #expect(throws: CocoaError.self) { try RestoreJob.reserve(folder) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "original")
    }

    @Test func temporaryCopiesRequireEnoughSpace() {
        #expect(TemporaryCopy.spaceProblem(bytes: 6_200_000_000_000, available: 100_000_000_000) != nil)
        #expect(TemporaryCopy.spaceProblem(bytes: 10, available: nil) != nil)
        #expect(TemporaryCopy.spaceProblem(bytes: nil, available: 10) != nil)
        #expect(TemporaryCopy.spaceProblem(bytes: 10, available: 100) == nil)
    }

    @Test func stopTerminatesTheRunningReader() async {
        let ready = AsyncStream.makeStream(of: String.self)
        let reader = Task {
            defer { ready.continuation.finish() }
            return await Shell.stream("/bin/sh", ["-c", "echo ready; exec /bin/sleep 3"]) { line in
                ready.continuation.yield(line)
            }
        }
        var iterator = ready.stream.makeAsyncIterator()
        #expect(await iterator.next() == "ready")
        reader.cancel()
        #expect(await reader.value.status != 0)
    }

    @Test @MainActor func streamsProgressAndKeepsAllErrors() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try RestoreJob.reserve(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try snapshot(in: folder, script: #"""
        case " $* " in *" --overwrite never "*) ;; *) exit 9 ;; esac
        echo '{"message_type":"status","bytes_restored":32}'
        i=0
        while [ "$i" -lt 100 ]; do
          echo '{"message_type":"error","item":"a","error":{"message":"missing"}}' >&2
          i=$((i+1))
        done
        echo '{"message_type":"summary","files_restored":1,"files_skipped":2,"bytes_restored":64}'
        echo '{"message_type":"exit_error","message":"some files failed"}' >&2
        exit 1
        """#)
        let node = SnapshotNode(name: "doc", type: "file", path: "/home/doc", size: 64, mtime: .now)
        var updates: [Int64] = []
        let (result, output) = await Restic.restore(snapshot: source, directory: "/home", items: [node], destination: folder) {
            updates.append($0.bytesRestored ?? 0)
        }
        #expect(result.status == 1)
        #expect(updates == [32, 64])
        #expect(output.errors.filter { $0 == "a: missing" }.count == 100)
        #expect(output.errors.contains { $0.contains("2 existing files") })
        #expect(output.exitMessage == "some files failed")
    }

    @Test @MainActor func summaryOnErrorStreamTakesPrecedence() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try RestoreJob.reserve(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try snapshot(in: folder, script: #"""
        echo '{"message_type":"status","bytes_restored":12}'
        echo '{"message_type":"summary","bytes_restored":24,"files_restored":1}' >&2
        echo '{"message_type":"status","bytes_restored":10}' >&2
        exit 1
        """#)
        var updates: [Int64] = []
        let (_, output) = await Restic.restore(snapshot: source, directory: "/home", items: [], destination: folder) {
            updates.append($0.bytesRestored ?? 0)
        }
        #expect(updates == [12, 24])
        #expect(output.progress?.filesRestored == 1)
    }

    @Test func snapshotDiffIsBoundedAndHonorsCancellation() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try RestoreJob.reserve(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try snapshot(in: folder, script: #"""
        echo '{"message_type":"change","path":"/home/a","modifier":"M"}'
        echo '{"message_type":"change","path":"/home/b","modifier":"+"}'
        echo '{"message_type":"statistics"}'
        """#)
        let result = try await Restic.diff(from: source, to: source, limit: 1)
        #expect(result.changes.map(\.path) == ["/home/a"])
        #expect(result.total == 2)
        let stale = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Restic.diff(from: source, to: source)
        }
        await #expect(throws: CancellationError.self) { _ = try await stale.value }
    }

    @Test func localArchivesDoNotSpendTheB2Estimate() throws {
        let records = RunRecord.parseLines("""
        2026-09-10 12:01 OK   restore local 1 item from c3b67e1c to ~/Downloads/test  500000000000 bytes  1s
        2026-09-10 12:01 OK   restore 1 item from c3b67e1c to ~/Downloads/test-2  100 bytes  1s
        2026-09-10 12:01 OK   compare from c3b67e1c  120 bytes
        2026-09-10 12:01 WARN preview from c3b67e1c  50 bytes
        """)
        let local = try #require(records.first)
        #expect(local.isLocalRestore)
        #expect(local.count == 1)
        #expect(local.repositoryBytes == 500_000_000_000)
        #expect(B2Caps.downloadedToday(runs: records, storedBytes: nil, now: local.date) == 270)
    }
}
