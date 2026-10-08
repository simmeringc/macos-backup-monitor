import Foundation
import Testing
@testable import BackupMonitor

/// Storage history: every upload counted once, grouped into the right bars.
@Suite struct StorageHistoryGrouping {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 1
        return calendar
    }

    /// 2026-10-07 00:00 UTC, a Wednesday.
    private let day = Date(timeIntervalSince1970: 1_791_331_200)

    @Test func unitFitsTheRange() {
        let now = day
        #expect(StorageHistory.unit(for: .month, firstUpload: nil, now: now) == .day)
        #expect(StorageHistory.unit(for: .quarter, firstUpload: nil, now: now) == .day)
        #expect(StorageHistory.unit(for: .year, firstUpload: nil, now: now) == .weekOfYear)
        #expect(StorageHistory.unit(for: .all, firstUpload: nil, now: now) == .day)
        #expect(StorageHistory.unit(for: .all, firstUpload: now.addingTimeInterval(-100 * 86_400), now: now) == .day)
        #expect(StorageHistory.unit(for: .all, firstUpload: now.addingTimeInterval(-300 * 86_400), now: now) == .weekOfYear)
        #expect(StorageHistory.unit(for: .all, firstUpload: now.addingTimeInterval(-800 * 86_400), now: now) == .month)
    }

    @Test func uploadsAreSummedPerDay() {
        let uploads = [
            Upload(time: day.addingTimeInterval(3_600), bytes: 10),
            Upload(time: day.addingTimeInterval(7_200), bytes: 20),
            Upload(time: day.addingTimeInterval(-3_600), bytes: 5),   // the day before
        ]
        let points = StorageHistory.points(uploads, unit: .day, since: nil, calendar: utc)
        #expect(points == [
            StorageHistory.Point(date: day.addingTimeInterval(-86_400), bytes: 5, count: 1),
            StorageHistory.Point(date: day, bytes: 30, count: 2),
        ])
    }

    @Test func rangeCutoffDropsOlderUploads() {
        let uploads = [Upload(time: day, bytes: 1), Upload(time: day.addingTimeInterval(-40 * 86_400), bytes: 2)]
        let points = StorageHistory.points(uploads, unit: .day, since: day.addingTimeInterval(-30 * 86_400), calendar: utc)
        #expect(points.map(\.bytes) == [1])
    }

    @Test func weeksAndMonthsStartOnTheirFirstDay() {
        // Mon Oct 5 and Sat Oct 10 share the week starting Sun Oct 4; Sep 30 is in the week before.
        let uploads = [Upload(time: day.addingTimeInterval(-2 * 86_400), bytes: 1), Upload(time: day.addingTimeInterval(3 * 86_400), bytes: 2),
                       Upload(time: day.addingTimeInterval(-7 * 86_400), bytes: 4)]
        let weeks = StorageHistory.points(uploads, unit: .weekOfYear, since: nil, calendar: utc)
        #expect(weeks.map(\.bytes) == [4, 3])
        #expect(weeks.last?.date == day.addingTimeInterval(-3 * 86_400))
        let months = StorageHistory.points(uploads, unit: .month, since: nil, calendar: utc)
        #expect(months.map(\.bytes) == [4, 3])
        #expect(months.last?.date == day.addingTimeInterval(-6 * 86_400))   // Oct 1
    }

    @Test func eachBackupCountsOnce() {
        let runs = RunRecord.parseLines("""
            2026-10-07 10:00 OK   snapshot aaaaaaaa  1 new, 0 changed  +10 bytes  5s
            2026-10-07 11:00 WARN snapshot bbbbbbbb  1 new, 0 changed  +20 bytes  5s  "1 file unreadable: x"
            2026-10-07 12:00 FAIL exit 1  no snapshot  "network"
            2026-10-07 13:00 OK   config mirror 504 files
            """)
        func snapshot(_ id: String, bytes: Int64?) -> Snapshot {
            let summary = bytes.map {
                Snapshot.Summary(backupStart: day, backupEnd: day, filesNew: 0, filesChanged: 0, filesUnmodified: 0,
                                 dataAdded: $0, dataAddedPacked: $0, totalFilesProcessed: 0, totalBytesProcessed: 0)
            }
            return Snapshot(id: id + "00", shortID: id, time: day, hostname: "test", paths: [], tags: nil, summary: summary)
        }
        // aaaaaaaa is in the log already; cccccccc predates it; dddddddd has no summary.
        let uploads = StorageHistory.uploads(runs: runs, snapshots: [snapshot("aaaaaaaa", bytes: 10), snapshot("cccccccc", bytes: 30),
                                                                     snapshot("dddddddd", bytes: nil)])
        #expect(uploads.map(\.bytes).sorted() == [10, 20, 30])
    }
}
