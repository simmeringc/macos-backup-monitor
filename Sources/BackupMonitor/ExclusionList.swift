import Foundation

/// One block of the excludes file, as the Coverage "Exclusions" section shows it: the plain-words
/// reason from its "# Skipped: ..." line and the patterns under it.
struct ExclusionGroup: Identifiable, Sendable {
    let id: Int
    let reason: String
    /// Patterns as written, with the home folder back as ~.
    let patterns: [String]
    /// Indexes into `ExcludeRules.rules`.
    let ruleIndexes: [Int]
    /// How many folders or files in the backup this block skips; nil while counting.
    var matches: Int?
    /// Patterns restic cannot read (it refuses to run with them).
    var invalidPatterns: [String] = []
}

extension ExcludeRules {
    /// /var, /tmp and /etc are symlinks into /private, and the file enumerator reports the
    /// /private form. Compare both sides in that form.
    static func canonical(_ path: String) -> String {
        for prefix in ["/var/", "/tmp/", "/etc/"] where path.hasPrefix(prefix) { return "/private" + path }
        return path
    }

    /// A path as the highlight sets store it: in the /private form, with no trailing slash (the
    /// file enumerator adds one to folders).
    static func highlightKey(_ path: String) -> String {
        let canonical = canonical(path)
        return canonical.count > 1 && canonical.hasSuffix("/") ? String(canonical.dropLast()) : canonical
    }

    /// "logs, rebuilt automatically" -> "logs"; "Tool output (a cache ...)" -> "Tool output".
    static func shortReason(_ reason: String) -> String {
        let cut = reason.prefix { $0 != "," && $0 != "(" && $0 != ";" }
        return cut.trimmingCharacters(in: .whitespaces)
    }

    static func canonicalParts(_ parts: [String]) -> [String] {
        if parts.count > 1, parts[0] == "/", ["var", "tmp", "etc"].contains(parts[1]) { return ["/", "private"] + parts[1...] }
        return parts
    }

    /// The blocks of the excludes file, in order. Rules with the same "# Skipped:" reason, next to
    /// each other, are one block; rules without a reason are grouped by the blank lines around them,
    /// as written. A later "!" line that puts something back is left out: it is not a reason to skip.
    var groups: [ExclusionGroup] {
        var result: [ExclusionGroup] = []
        var lastRule: Rule?
        for (index, rule) in rules.enumerated() where !rule.negated {
            defer { lastRule = rule }
            if let last = result.indices.last, let previous = lastRule, result[last].reason == rule.reason,
               rule.labeled || previous.block == rule.block {
                result[last] = ExclusionGroup(id: result[last].id, reason: rule.reason,
                                              patterns: result[last].patterns + [rule.pattern],
                                              ruleIndexes: result[last].ruleIndexes + [index], matches: nil,
                                              invalidPatterns: result[last].invalidPatterns + (rule.invalid ? [rule.pattern] : []))
            } else {
                result.append(ExclusionGroup(id: result.count, reason: rule.reason, patterns: [rule.pattern],
                                             ruleIndexes: [index], matches: nil, invalidPatterns: rule.invalid ? [rule.pattern] : []))
            }
        }
        return result
    }

    /// The rule that decides whether this path is skipped (the last one that matches), or nil if
    /// none matches or a "!" line puts it back.
    func decidingRule(forPath path: String) -> Int? {
        let parts = Self.split(ExcludeRules.canonical(path))
        var decided: Int?
        for (index, rule) in rules.enumerated() where Self.match(ExcludeRules.canonicalParts(rule.parts), parts) {
            decided = rule.negated ? nil : index
        }
        return decided
    }
}

/// Counts, for each block of the excludes file, how many folders or files under the backed-up
/// folders it skips. It walks the disk (the skipped items are not in the snapshot), does not look
/// inside a folder that is itself skipped, and stops after `limit` entries so a huge home folder
/// cannot keep it busy.
enum ExclusionCounter {
    struct Result: Sendable {
        var counts: [Int: Int] = [:]
        var truncated = false
        /// For each block: the paths it skips, and the folders above them. Coverage highlights rows
        /// from these sets, so a redraw never reads the disk. Kept per block up to `pathLimit`.
        var skipped: [Int: Set<String>] = [:]
        var holders: [Int: Set<String>] = [:]
        /// Some block skipped more items than `pathLimit`, so its highlight is incomplete.
        var pathsTruncated = false
    }

    static let pathLimit = 20_000

    static func count(rules: ExcludeRules, roots: [URL], limit: Int = 400_000) -> Result {
        var result = Result()
        let prepared = rules.preparedRules()
        var seen = 0
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        for root in roots {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                              options: [], errorHandler: { _, _ in true }) else { continue }
            for case let url as URL in walker {
                seen += 1
                if seen > limit { result.truncated = true; return result }
                let values = try? url.resourceValues(forKeys: Set(keys))
                let isDirectory = values?.isDirectory == true && values?.isSymbolicLink != true
                let path = url.path(percentEncoded: false)
                // restic's --exclude-caches keeps only the folder and its CACHEDIR.TAG and skips the
                // rest, so nothing inside is counted, and the folder is not counted under a rule.
                if isDirectory, ExcludeRules.hasCacheTag(path) {
                    walker.skipDescendants()
                    continue
                }
                let pathParts = ExcludeRules.split(ExcludeRules.canonical(path))
                if seen % 512 == 0, Task.isCancelled { return result }
                if let rule = rules.decidingRule(prepared: prepared, pathParts: pathParts), let group = prepared[rule].group {
                    result.counts[group, default: 0] += 1
                    if result.skipped[group, default: []].count >= pathLimit { result.pathsTruncated = true }
                    if result.skipped[group, default: []].count < pathLimit {
                        let canonicalPath = ExcludeRules.highlightKey(path)
                        result.skipped[group, default: []].insert(canonicalPath)
                        var parent = (canonicalPath as NSString).deletingLastPathComponent
                        while parent.count > 1, result.holders[group, default: []].insert(parent).inserted {
                            parent = (parent as NSString).deletingLastPathComponent
                        }
                    }
                    if isDirectory { walker.skipDescendants() }
                }
            }
        }
        return result
    }
}

/// A rule prepared once for fast matching while walking the disk.
struct PreparedRule: Sendable {
    let parts: [String]
    let negated: Bool
    let group: Int?

    init(rule: ExcludeRules.Rule, group: Int?) {
        parts = ExcludeRules.canonicalParts(rule.parts)
        negated = rule.negated
        self.group = group
    }
}

extension ExcludeRules {
    /// The rule that decides whether this path is skipped, using prepared rules. Same result as
    /// `decidingRule(forPath:)`, without rebuilding arrays for each entry.
    func decidingRule(prepared: [PreparedRule], pathParts: [String]) -> Int? {
        var decided: Int?
        for (index, rule) in prepared.enumerated() where Self.match(rule.parts, pathParts) {
            decided = rule.negated ? nil : index
        }
        return decided
    }

    func preparedRules() -> [PreparedRule] {
        var groupOfRule: [Int: Int] = [:]
        for group in groups { for index in group.ruleIndexes { groupOfRule[index] = group.id } }
        return rules.enumerated().map { PreparedRule(rule: $1, group: groupOfRule[$0]) }
    }
}

/// How a Coverage row relates to the selected exclusion block.
enum RowHighlight: Sendable {
    /// The block skips this row, or the row sits inside a folder the block skips.
    case skipped
    /// The row is a folder above something the block skips.
    case contains

    /// Looks a row up in the sets the counting walk collected (keys from `ExcludeRules.highlightKey`).
    static func of(key: String, skipped: Set<String>?, holders: Set<String>?) -> RowHighlight? {
        if let skipped {
            var path = key
            while true {
                if skipped.contains(path) { return .skipped }
                let parent = (path as NSString).deletingLastPathComponent
                if parent == path || parent.count <= 1 { break }
                path = parent
            }
        }
        return holders?.contains(key) == true ? .contains : nil
    }
}
