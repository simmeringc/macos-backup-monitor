import Foundation
import Testing
@testable import BackupMonitor

@Suite struct LiveProgressTests {
    private func progress(_ json: String) throws -> LiveProgress {
        try JSONDecoder().decode(LiveProgress.self, from: Data(json.utf8))
    }

    @Test func processedSizeAndLastUploadHaveDifferentSources() throws {
        let live = try progress(#"{"percent_done":0.38,"bytes_done":456000000000,"total_bytes":1200000000000}"#)
        #expect(live.processedPercent == "38%")
        #expect(live.processedSize == "\(Format.bytes(456000000000)) of \(Format.bytes(1200000000000))")
        let run = try #require(RunRecord.parseLines("2026-10-07 12:00 OK   snapshot 1234abcd  +524300000 bytes").first)
        #expect(run.menuUpload == Format.bytes(524300000))
    }

    @Test func missingTotalsNeverShowZeroOfZero() throws {
        let waiting = try progress(#"{"percent_done":0}"#)
        #expect(waiting.fraction == nil)
        #expect(waiting.processedSize == "Counting files…")
        let unknown = try progress(#"{"percent_done":0,"bytes_done":42,"total_bytes":0}"#)
        #expect(unknown.processedPercent == nil)
        #expect(unknown.processedSize == "\(Format.bytes(42)) processed")
    }

    @Test func earlyAndExcessProgress() throws {
        let early = try progress(#"{"percent_done":0.002,"bytes_done":1,"total_bytes":500}"#)
        #expect(early.processedPercent == "<1%")
        let excess = try progress(#"{"percent_done":1.1,"bytes_done":110,"total_bytes":100}"#)
        #expect(excess.fraction == 1)
        #expect(!excess.processedSize.contains(" of "))
    }

    @Test func previousRunAndCompletedStatusAreHidden() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let status = #"{"message_type":"status","percent_done":0.5,"bytes_done":5,"total_bytes":10}"#
        try Data((status + "\n{\"message_typ").utf8).write(to: file)
        #expect(LiveProgress.read(from: file)?.processedPercent == "50%")
        #expect(LiveProgress.read(from: file, startedAt: Date.now.addingTimeInterval(60)) == nil)
        for end in ["summary", "exit_error"] {
            try Data((status + "\n{\"message_type\": \"\(end)\"}").utf8).write(to: file)
            #expect(LiveProgress.read(from: file) == nil)
        }
    }

    @Test func unknownAndRoundedSizesDifferFromNoNewData() throws {
        func label(_ size: String) throws -> String {
            try #require(RunRecord.parseLines("2026-10-07 12:00 OK   snapshot 1234abcd  \(size)").first).menuUpload
        }
        #expect(try label("+0 bytes") == "Nothing new")
        #expect(try label("+0 MB") == "Under 1 MB")
        #expect(try label("") == "Unknown")
    }
}
