import Foundation
import Testing
@testable import BackupMonitor

/// status.log is the contract between the backup scripts and the app: every line format the
/// scripts and the app write must parse into the right kind, outcome and numbers.
@Suite struct RunRecordParsing {
    private func parse(_ line: String) throws -> RunRecord {
        try #require(RunRecord.parseLines(line).first)
    }

    @Test func backupSucceeded() throws {
        let run = try parse("2026-10-07 15:02 OK   snapshot c3b67e1c  0 new, 18 changed  +72522 bytes  112s")
        #expect(run.kind == .backup && run.outcome == .ok)
        #expect(run.snapshot == "c3b67e1c")
        #expect(run.newFiles == 0 && run.changedFiles == 18)
        #expect(run.uploadedBytes == 72522 && !run.roundedToMB)
        #expect(run.duration == 112)
    }

    @Test func legacyMegabytes() throws {
        let run = try parse("2026-10-07 12:57 OK   snapshot c9d69fd5  75 new, 181 changed  +6 MB  73s")
        #expect(run.uploadedBytes == 6_000_000 && run.roundedToMB)
    }

    @Test func backupPartial() throws {
        let run = try parse(#"2026-10-07 15:02 WARN snapshot 9f1e2a3b  3 new, 4 changed  +1024 bytes  80s  "2 files unreadable""#)
        #expect(run.kind == .backup && run.outcome == .warn)
        #expect(run.count == 2)
        #expect(run.summary.hasPrefix("Saved, but 2 files couldn't be read"))
    }

    @Test func vanishedFilesAreASuccess() throws {
        let run = try parse(#"2026-10-07 20:33 OK   snapshot 9f42da6a  24 new, 603 changed  +513826237 bytes  253s  "1 file vanished while being read""#)
        #expect(run.kind == .backup && run.outcome == .ok)
        #expect(run.summary.hasSuffix(" · 1 file vanished while being read"))
    }

    @Test func oneUnreadableFileWithReason() throws {
        let run = try parse(#"2026-10-07 21:02 WARN snapshot 1a2b3c4d  0 new, 5 changed  +10 bytes  60s  "1 file unreadable: read ~/disk.img: input/output error""#)
        #expect(run.count == 1)
        #expect(run.summary == "Saved, but 1 file couldn't be read · 10 bytes uploaded · read ~/disk.img: input/output error")
    }

    @Test func backupFailed() throws {
        let run = try parse(#"2026-10-07 15:02 FAIL exit 1  no snapshot  "unable to open repository""#)
        #expect(run.kind == .backup && run.outcome == .fail)
        #expect(run.summary == "Failed: unable to open repository (exit 1)")
    }

    @Test func housekeeping() throws {
        let mirror = try parse("2026-10-07 15:00 OK   config mirror 504 files")
        #expect(mirror.kind == .configs && mirror.count == 504)
        let cleanup = try parse("2026-10-07 15:02 OK   forget+prune  removed 3 snapshots  41s")
        #expect(cleanup.kind == .cleanup && cleanup.count == 3 && cleanup.duration == 41)
        let size = try parse("2026-10-07 15:03 OK   repository size 1000000000000 bytes")
        #expect(size.kind == .size && size.repositoryBytes == 1_000_000_000_000 && size.isBookkeeping)
        let check = try parse("2026-10-07 15:03 OK   check 5%  790s")
        #expect(check.kind == .check && check.duration == 790)
        let skip = try parse("2026-10-07 16:00 SKIP previous run still going")
        #expect(skip.kind == .backup && skip.outcome == .skip)
    }

    @Test func watchdogAndAlert() throws {
        let watchdog = try parse("2026-10-07 18:00 WARN no successful backup for 4h (last: Tue 10-07 14:00)")
        #expect(watchdog.kind == .watchdog)
        #expect(watchdog.summary == "No successful backup for 4 hours · last Tue 10-07 14:00")
        let alert = try parse("2026-10-07 18:00 ALERT No backup in 4 hours: Last good backup: Tue 10/7 14:00.")
        #expect(alert.kind == .alert && alert.outcome == .alert)
    }

    @Test func restoreTest() throws {
        let ok = try parse("2026-10-07 18:12 OK   restore test  3 files matched  1821732 bytes  15s")
        #expect(ok.kind == .restoreTest && ok.count == 3 && ok.repositoryBytes == 1_821_732 && ok.duration == 15)
        let failed = try parse(#"2026-10-07 18:12 FAIL restore test  "~/data/a.txt restored with different contents""#)
        #expect(failed.kind == .restoreTest && failed.outcome == .fail)
        #expect(failed.summary == "Failed: ~/data/a.txt restored with different contents")
    }

    @Test func appRestores() throws {
        let ok = try parse("2026-10-07 18:30 OK   restore 2 items from c3b67e1c to ~/Downloads/2026-10-07_restore-c3b67e1c  2408827 bytes  3s")
        #expect(ok.kind == .restore && ok.count == 2 && ok.repositoryBytes == 2_408_827)
        #expect(ok.summary == "Restored 2 items (2.4 MB) from c3b67e1c to ~/Downloads/2026-10-07_restore-c3b67e1c")
        let stopped = try parse(#"2026-10-07 18:31 WARN restore 1 item from c3b67e1c to ~/Downloads/x  110005081 bytes  4s  "stopped before finishing""#)
        #expect(stopped.kind == .restore && stopped.count == 1 && stopped.outcome == .warn)
    }

    @Test func ignoresMalformedLines() {
        let records = RunRecord.parseLines("""
            FAIL restore test  "line without a timestamp"
            ===== 2026-10-07 15:00:00 backup
            2026-10-07 15:00 NOPE something
            2026-10-07 15:00 START backup 13 folders
            """)
        #expect(records.count == 1)
        #expect(records.first?.outcome == .start)
    }
}

@Suite struct InterruptedRuns {
    private let log = """
        2026-10-02 09:00 START backup 1 folders
        2026-10-02 10:00 START backup 1 folders
        2026-10-02 10:02 OK   snapshot aaaaaaaa  1 new, 0 changed  +10 bytes  90s
        2026-10-02 11:00 START backup 1 folders
        """

    @Test func startWithoutResultIsInterrupted() {
        let runs = RunRecord.parse(log, backupRunning: false)
        let interrupted = runs.filter(\.interrupted)
        #expect(interrupted.count == 2)
        #expect(interrupted.allSatisfy { $0.outcome == .fail && $0.kind == .backup })
    }

    @Test func runningBackupIsNotInterrupted() {
        let runs = RunRecord.parse(log, backupRunning: true)
        #expect(runs.filter(\.interrupted).count == 1)
    }

    @Test func failTakesDurationFromStart() throws {
        let runs = RunRecord.parse("""
            2026-10-02 09:00 START backup 1 folders
            2026-10-02 09:03 FAIL exit 1  no snapshot  "network"
            """, backupRunning: false)
        let failure = try #require(runs.last)
        #expect(failure.duration == 180)
    }
}

@Suite struct RestoreHelpers {
    @Test func globCharactersAreEscaped() {
        #expect(Restic.escapeGlob("Photos [2024] *final?.jpg") == #"Photos \[2024\] \*final\?.jpg"#)
        #expect(Restic.escapeGlob(#"back\slash"#) == #"back\\slash"#)
        #expect(Restic.escapeGlob("plain name.txt") == "plain name.txt")
    }

    @Test func resticDatesWithNanoseconds() throws {
        let date = try #require(Restic.parseDate("2026-10-07T13:57:45.323089123-06:00"))
        #expect(abs(date.timeIntervalSince1970 - 1_791_403_065.323) < 0.001)
        #expect(Restic.parseDate("2026-09-08T03:40:13-06:00") != nil)
    }

    @Test @MainActor func destinationNeverOverwrites() throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: "restore-dest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let snapshot = Snapshot(id: "c3b67e1c00", shortID: "c3b67e1c", time: Date(timeIntervalSince1970: 1_791_403_065),
                                hostname: "test", paths: [], tags: nil, summary: nil)
        let first = RestoreJob.defaultDestination(for: snapshot, in: parent)
        #expect(first.lastPathComponent == "2026-10-07_restore-c3b67e1c")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: false)
        #expect(RestoreJob.defaultDestination(for: snapshot, in: parent).lastPathComponent == "2026-10-07_restore-c3b67e1c-2")
    }
}

@Suite struct CapEstimates {
    @Test func storageCostPerDay() {
        // 1 TB at $6.95 per TB-month is about $0.23 a day.
        #expect(abs(B2Caps.storageDollarsPerDay(bytes: 1_000_000_000_000) - 0.2317) < 0.001)
    }

    @Test func downloadsCountOnlySinceMidnightGMT() {
        let today = B2Caps.dayStart().addingTimeInterval(60)
        let yesterday = B2Caps.dayStart().addingTimeInterval(-60)
        var restore = RunRecord(id: "a", date: today, outcome: .ok, kind: .restore, detail: "")
        restore.repositoryBytes = 1_000
        var old = RunRecord(id: "b", date: yesterday, outcome: .ok, kind: .restore, detail: "")
        old.repositoryBytes = 5_000
        let check = RunRecord(id: "c", date: today, outcome: .ok, kind: .check, detail: "")
        #expect(B2Caps.downloadedToday(runs: [restore, old, check], storedBytes: 2_000_000) == 1_000 + 100_000)
    }
}

/// Coverage must show exactly what restic-data-backup skips.
@Suite struct SkipRules {
    private let rules = ExcludeRules(named: [(root: "/Users/me/data", name: "node_modules"),
                                             (root: "/Users/me/data", name: ".venv")])

    @Test func namedFoldersInsideTheirRoot() {
        #expect(rules.reason(for: URL(filePath: "/Users/me/data/web/app/node_modules")) != nil)
        #expect(rules.reason(for: URL(filePath: "/Users/me/data/py/.venv")) != nil)
    }

    @Test func sameNameElsewhereIsKept() {
        #expect(rules.reason(for: URL(filePath: "/Users/me/Applications/Some.app/Contents/Resources/node_modules")) == nil)
        #expect(rules.reason(for: URL(filePath: "/Users/me/database/node_modules")) == nil)
        #expect(rules.reason(for: URL(filePath: "/Users/me/data/web/build")) == nil)
    }

    @Test func cacheMarkerIsSkipped() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "skip-rules-\(UUID().uuidString)")
        let marked = folder.appending(path: "target"), plain = folder.appending(path: "notes")
        try FileManager.default.createDirectory(at: marked, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("Signature: 8a477f597d28d172789f06886806bc55".utf8).write(to: marked.appending(path: "CACHEDIR.TAG"))
        #expect(ExcludeRules(named: []).reason(for: marked) != nil)
        #expect(ExcludeRules(named: []).reason(for: plain) == nil)
    }
}
