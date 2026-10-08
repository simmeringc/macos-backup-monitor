import Foundation
import Testing
@testable import BackupMonitor

/// The menu bar dot: a backup that only lost files deleted mid-read is healthy; any other
/// unreadable file turns it orange.
@Suite struct HealthRules {
    private let now = Date(timeIntervalSince1970: 1_791_403_065)

    private func run(_ line: String) throws -> RunRecord {
        try #require(RunRecord.parseLines(line).first)
    }

    private func health(_ last: RunRecord?, successAgo: TimeInterval? = 600, backingUp: Bool = false) -> BackupModel.Health {
        BackupModel.health(isBackingUp: backingUp, lastBackupRun: last,
                           lastSuccess: successAgo.map { now.addingTimeInterval(-$0) }, hasRuns: last != nil, now: now)
    }

    @Test func vanishedNoteOnAWarnLineIsHealthy() throws {
        let last = try run(#"2026-10-07 20:33 WARN snapshot 9f42da6a  24 new, 603 changed  +513826237 bytes  253s  "2 files vanished while being read""#)
        #expect(last.onlyVanishedFiles)
        #expect(health(last) == .healthy)
        #expect(last.summary == "24 new, 603 changed · 513.8 MB uploaded · 2 files vanished while being read")
        #expect(last.shownOutcome == .ok)   // Activity and Overview agree with the menu bar
    }

    @Test func oneUnreadableFileThatVanishedIsHealthy() throws {
        let last = try run(#"2026-10-07 21:02 WARN snapshot 1a2b3c4d  0 new, 5 changed  +10 bytes  60s  "1 file unreadable: lstat ~/Downloads/a.part: no such file or directory""#)
        #expect(last.onlyVanishedFiles)
        #expect(health(last) == .healthy)
    }

    @Test func vanishedOKLineIsHealthy() throws {
        let last = try run(#"2026-10-07 20:33 OK   snapshot 9f42da6a  24 new, 603 changed  +513826237 bytes  253s  "1 file vanished while being read""#)
        #expect(!last.onlyVanishedFiles)   // not a warning at all
        #expect(health(last) == .healthy)
    }

    @Test func otherUnreadableFilesStayLate() throws {
        let io = try run(#"2026-10-07 21:02 WARN snapshot 1a2b3c4d  0 new, 5 changed  +10 bytes  60s  "1 file unreadable: read ~/disk.img: input/output error""#)
        let denied = try run(#"2026-10-07 21:02 WARN snapshot 1a2b3c4d  0 new, 5 changed  +10 bytes  60s  "3 files unreadable: open ~/Library/Mail: operation not permitted""#)
        let unknown = try run(#"2026-10-07 15:02 WARN snapshot 9f1e2a3b  3 new, 4 changed  +1024 bytes  80s  "2 files unreadable""#)
        let bare = try run("2026-10-07 15:02 WARN snapshot 9f1e2a3b  3 new, 4 changed  +1024 bytes  80s")
        for last in [io, denied, unknown, bare] {
            #expect(!last.onlyVanishedFiles && last.shownOutcome == .warn)
            #expect(health(last) == .late)
        }
    }

    @Test func severalUnreadableFilesNeverCountAsVanished() throws {
        // Only the first reason is logged, so the others could be anything.
        let last = try run(#"2026-10-07 21:02 WARN snapshot 1a2b3c4d  0 new, 5 changed  +10 bytes  60s  "2 files unreadable: lstat ~/a: no such file or directory""#)
        #expect(!last.onlyVanishedFiles)
        #expect(health(last) == .late)
    }

    @Test func ageStillApplies() throws {
        let vanished = try run(#"2026-10-07 20:33 WARN snapshot 9f42da6a  1 new, 0 changed  +1 bytes  5s  "1 file vanished while being read""#)
        #expect(health(vanished, successAgo: 2 * 3600) == .late)
        #expect(health(vanished, successAgo: 4 * 3600) == .failing)
    }

    @Test func failuresAndRunningAndUnknown() throws {
        let failed = try run(#"2026-10-07 15:02 FAIL exit 1  no snapshot  "unable to open repository""#)
        #expect(health(failed) == .failing)
        #expect(health(failed, backingUp: true) == .failing)
        let ok = try run("2026-10-07 15:02 OK   snapshot c3b67e1c  0 new, 18 changed  +72522 bytes  112s")
        #expect(health(ok, backingUp: true) == .running)
        #expect(health(nil, successAgo: nil) == .unknown)
        #expect(health(ok, successAgo: nil) == .failing)
    }

    @Test func otherWarningsAreNotVanished() throws {
        let watchdog = try run("2026-10-07 18:00 WARN no successful backup for 4h (last: Tue 10-07 14:00)")
        let restore = try run(#"2026-10-07 18:31 WARN restore 1 item from c3b67e1c to ~/Downloads/x  110005081 bytes  4s  "stopped before finishing""#)
        #expect(!watchdog.onlyVanishedFiles && !restore.onlyVanishedFiles)
    }
}
