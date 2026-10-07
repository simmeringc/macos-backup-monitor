import Foundation

/// One line of status.log, e.g.
///   2026-10-07 12:57 OK   snapshot c9d69fd5  75 new, 181 changed  +6 MB  73s
///   2026-10-07 16:00 FAIL exit 1  no snapshot  "unable to open repository"
///   2026-10-07 17:00 SKIP previous run still going
///   2026-10-07 18:00 WARN no successful backup for 4h (last: Tue 10-07 14:00)
struct RunRecord: Identifiable, Hashable {
    enum Outcome: String { case ok = "OK", fail = "FAIL", skip = "SKIP", warn = "WARN" }
    enum Kind: String { case backup = "Backup", cleanup = "Cleanup", check = "Check", configs = "Config copy", watchdog = "Watchdog", other = "Other" }

    let id: Int
    let date: Date
    let outcome: Outcome
    let kind: Kind
    let detail: String
    var snapshot: String?
    var newFiles: Int?
    var changedFiles: Int?
    var addedMB: Int?
    var duration: TimeInterval?

    static func parse(_ text: String) -> [RunRecord] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        var records: [RunRecord] = []
        for (index, raw) in text.split(separator: "\n").enumerated() {
            let line = String(raw)
            guard line.count > 17, let date = formatter.date(from: String(line.prefix(16))) else { continue }
            let rest = line.dropFirst(17).trimmingCharacters(in: .whitespaces)
            let word = rest.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
            guard let outcome = Outcome(rawValue: word) else { continue }
            let detail = rest.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
            var record = RunRecord(id: index, date: date, outcome: outcome, kind: kind(of: detail, outcome: outcome), detail: detail)
            if record.kind == .backup { record.fillBackupNumbers() }
            records.append(record)
        }
        return records
    }

    private static func kind(of detail: String, outcome: Outcome) -> Kind {
        if outcome == .warn { return .watchdog }
        if detail.hasPrefix("forget+prune") { return .cleanup }
        if detail.hasPrefix("check") { return .check }
        if detail.hasPrefix("config mirror") { return .configs }
        if outcome == .skip { return .backup }
        if detail.hasPrefix("snapshot") || detail.hasPrefix("exit") { return .backup }
        return .other
    }

    private mutating func fillBackupNumbers() {
        func capture(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: detail, range: NSRange(detail.startIndex..., in: detail)),
                  let range = Range(match.range(at: 1), in: detail) else { return nil }
            return String(detail[range])
        }
        snapshot = capture(#"snapshot ([0-9a-f]{8})"#)
        newFiles = capture(#"(\d+) new"#).flatMap(Int.init)
        changedFiles = capture(#"(\d+) changed"#).flatMap(Int.init)
        addedMB = capture(#"\+(\d+) MB"#).flatMap(Int.init)
        duration = capture(#"(\d+)s\s*$"#).flatMap(Double.init)
    }

    /// A short human sentence for lists.
    var summary: String {
        switch (kind, outcome) {
        case (.backup, .ok):
            let added = addedMB.map { $0 == 0 ? "nothing new to upload" : "\($0) MB uploaded" } ?? ""
            return "\(newFiles ?? 0) new, \(changedFiles ?? 0) changed · \(added)"
        case (_, .skip): return "Skipped: the previous run was still going"
        case (.cleanup, .ok): return "Old snapshots removed"
        case (.check, .ok): return "Backup data verified"
        default: return detail
        }
    }
}
