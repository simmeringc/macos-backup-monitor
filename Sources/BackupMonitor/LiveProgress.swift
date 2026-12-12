import Foundation

/// The last restic status line from current-run.jsonl while a backup is running.
struct LiveProgress: Decodable {
    let percentDone: Double
    let totalFiles: Int?
    let filesDone: Int?
    let totalBytes: Int64?
    let bytesDone: Int64?
    let secondsElapsed: Int?
    let secondsRemaining: Int?
    let currentFiles: [String]?

    // The scanner can still be discovering files while the backup is running.
    var fraction: Double? {
        guard let totalBytes, totalBytes > 0, bytesDone != nil else { return nil }
        return min(max(percentDone, 0), 1)
    }

    var processedPercent: String? {
        fraction.map { $0 > 0 && $0 < 0.01 ? "<1%" : "\(Int($0 * 100))%" }
    }

    var processedSize: String {
        guard let bytesDone else { return "Counting files…" }
        guard let totalBytes, totalBytes >= bytesDone, totalBytes > 0 else {
            return "\(Format.bytes(bytesDone)) processed"
        }
        return "\(Format.bytes(bytesDone)) of \(Format.bytes(totalBytes))"
    }

    enum CodingKeys: String, CodingKey {
        case percentDone = "percent_done", totalFiles = "total_files", filesDone = "files_done"
        case totalBytes = "total_bytes", bytesDone = "bytes_done", secondsElapsed = "seconds_elapsed"
        case secondsRemaining = "seconds_remaining", currentFiles = "current_files"
    }

    /// Reads the tail of current-run.jsonl and decodes the last status line, if any.
    static func read(from url: URL, startedAt: Date? = nil) -> LiveProgress? {
        // A new job can spend minutes preparing files before it replaces the previous log.
        if let startedAt, let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           modified < startedAt { return nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 16_384 ? size - 16_384 : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        struct Event: Decodable { let messageType: String }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        for line in data.split(separator: 10).reversed() {
            guard let event = try? decoder.decode(Event.self, from: line) else { continue }
            if event.messageType == "summary" || event.messageType == "exit_error" { return nil }
            if event.messageType == "status" {
                return try? JSONDecoder().decode(LiveProgress.self, from: line)
            }
        }
        return nil
    }
}
