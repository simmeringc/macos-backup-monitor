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
}

extension ExcludeRules {
    /// /var, /tmp and /etc are symlinks into /private, and the file enumerator reports the
    /// /private form. Compare both sides in that form.
    static func canonical(_ path: String) -> String {
        for prefix in ["/var/", "/tmp/", "/etc/"] where path.hasPrefix(prefix) { return "/private" + path }
        return path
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

    /// The blocks of the excludes file, in order. A later "!" line that puts something back is
    /// left out: it is not a reason to skip.
    var groups: [ExclusionGroup] {
        var result: [ExclusionGroup] = []
        for (index, rule) in rules.enumerated() where !rule.negated {
            if let last = result.indices.last, result[last].reason == rule.reason {
                result[last] = ExclusionGroup(id: result[last].id, reason: rule.reason,
                                              patterns: result[last].patterns + [rule.pattern],
                                              ruleIndexes: result[last].ruleIndexes + [index], matches: nil)
            } else {
                result.append(ExclusionGroup(id: result.count, reason: rule.reason, patterns: [rule.pattern],
                                             ruleIndexes: [index], matches: nil))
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
    }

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
