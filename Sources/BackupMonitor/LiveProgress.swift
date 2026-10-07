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

    enum CodingKeys: String, CodingKey {
        case percentDone = "percent_done", totalFiles = "total_files", filesDone = "files_done"
        case totalBytes = "total_bytes", bytesDone = "bytes_done", secondsElapsed = "seconds_elapsed"
        case secondsRemaining = "seconds_remaining", currentFiles = "current_files"
    }

    /// Reads the tail of current-run.jsonl and decodes the last status line, if any.
    static func read(from url: URL) -> LiveProgress? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 16_384 ? size - 16_384 : 0)
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n").reversed() where line.contains("\"message_type\":\"status\"") {
            if let progress = try? JSONDecoder().decode(LiveProgress.self, from: Data(line.utf8)) { return progress }
        }
        return nil
    }
}
