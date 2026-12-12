import Foundation

/// One restic snapshot as reported by `restic snapshots --json`.
struct Snapshot: Identifiable, Hashable, Decodable {
    var source: LocalArchive? = nil
    let id: String
    let shortID: String
    let time: Date
    let hostname: String
    let paths: [String]
    let tags: [String]?
    let summary: Summary?

    /// Follow the path spelling stored by restic, including /private aliases and older user names.
    func browserRoot(home: String) -> String {
        for root in paths {
            if ExcludeRules.highlightKey(root) == ExcludeRules.highlightKey(home) { return root }
            if root.hasPrefix(home + "/") { return home }
            if root.hasPrefix("/Users/") {
                let parts = root.split(separator: "/")
                if parts.count >= 2 { return "/Users/" + parts[1] }
            }
        }
        return "/"
    }

    struct Summary: Hashable, Decodable {
        let backupStart: Date
        let backupEnd: Date
        let filesNew: Int
        let filesChanged: Int
        let filesUnmodified: Int
        let dataAdded: Int64
        let dataAddedPacked: Int64
        let totalFilesProcessed: Int
        let totalBytesProcessed: Int64
        var duration: TimeInterval { backupEnd.timeIntervalSince(backupStart) }
    }

    // The decoder converts snake_case first, so "short_id" arrives as "shortId".
    enum CodingKeys: String, CodingKey { case id, shortID = "shortId", time, hostname, paths, tags, summary }
}

/// `restic stats --mode raw-data --json`: what is actually stored in B2.
struct RepoStats: Decodable {
    let totalSize: Int64
    let totalUncompressedSize: Int64
    let compressionSpaceSaving: Double
    let totalBlobCount: Int
    let snapshotsCount: Int
}

/// One line of `restic diff --json`.
struct DiffChange: Identifiable, Hashable, Decodable {
    let path: String
    let modifier: String
    var id: String { path }

    var kind: String {
        switch modifier {
        case "+": "Added"
        case "-": "Removed"
        case "M": "Modified"
        case "T": "Type changed"
        default: "Metadata"
        }
    }
}

/// Read-only queries against the backup repository. Every call goes through the
/// `restic-data` wrapper (which reads the secrets from Keychain) with `--no-lock`, so the app
/// never blocks a running backup or check.
enum Restic {
    enum Failure: LocalizedError {
        case command(String)
        var errorDescription: String? {
            if case .command(let message) = self { return message }
            return nil
        }
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = parseDate(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "date \(text)"))
        }
        return decoder
    }()

    /// restic writes RFC 3339 with up to nanosecond fractions.
    static func parseDate(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        // Trim nanoseconds to milliseconds, which ISO8601DateFormatter accepts.
        if let dot = text.firstIndex(of: "."),
           let zone = text[dot...].firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "Z" }) {
            let digits = text[text.index(after: dot)..<zone].prefix(3)
            if let date = fractional.date(from: String(text[..<dot]) + "." + digits + String(text[zone...])) { return date }
        }
        return ISO8601DateFormatter().date(from: text)
    }

    static func run(_ arguments: [String], source: LocalArchive? = nil) async throws -> Data {
        let result = await Shell.run(source?.binary ?? Paths.resticWrapper.path(percentEncoded: false), (source?.options ?? []) + arguments + ["--json", "--no-lock"])
        guard result.status == 0 else {
            let message = (result.errorOutput + result.output).split(separator: "\n").last.map(String.init) ?? "restic exited \(result.status)"
            throw Failure.command(message)
        }
        return Data(result.output.utf8)
    }

    static func snapshots(source: LocalArchive? = nil) async throws -> [Snapshot] {
        let data = try await run(["snapshots"], source: source)
        var snapshots = try decoder.decode([Snapshot].self, from: data).sorted { $0.time > $1.time }
        for index in snapshots.indices { snapshots[index].source = source }
        return snapshots
    }

    static func stats() async throws -> RepoStats {
        try decoder.decode(RepoStats.self, from: try await run(["stats", "--mode", "raw-data"]))
    }

    /// Changes between two snapshots, capped so a huge first backup cannot flood the UI.
    static func diff(from old: Snapshot, to new: Snapshot, limit: Int = 2000) async throws -> (changes: [DiffChange], total: Int) {
        let buffer = DiffBuffer()
        let args = (new.source?.options ?? []) + ["diff", old.id, new.id, "--json", "--no-lock"]
        let result = await Shell.stream(new.source?.binary ?? Paths.resticWrapper.path, args) { line in
            await buffer.append(line, limit: limit)
        }
        try Task.checkCancellation()
        guard result.status == 0 else {
            throw Failure.command(lastLine(result.errorOutput) ?? "restic exited \(result.status)")
        }
        return await buffer.result
    }

    private actor DiffBuffer {
        var result = (changes: [DiffChange](), total: 0)

        func append(_ line: String, limit: Int) {
            guard line.contains("\"message_type\":\"change\"") else { return }
            result.total += 1
            if result.changes.count < limit, let change = try? decoder.decode(DiffChange.self, from: Data(line.utf8)) {
                result.changes.append(change)
            }
        }
    }

    static func version() async -> String {
        let result = await Shell.run(Paths.config.resticBinary, ["version"])
        return result.output.split(separator: " ").dropFirst().first.map(String.init) ?? "unknown"
    }
}
