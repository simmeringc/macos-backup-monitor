import Foundation
import Testing
@testable import BackupMonitor

@Suite struct ExclusionLists {
    private let text = """
    # note
    # Skipped: caches
    $HOME/Library/Caches
    $HOME/**/node_modules

    # Skipped: logs
    $HOME/Library/Logs
    *.log
    !$HOME/keep.log
    """

    @Test func blocksGroupPatternsByReason() {
        let rules = ExcludeRules(text: text, home: "/Users/alex")
        let groups = rules.groups
        #expect(groups.map(\.reason) == ["Caches", "Logs"])
        #expect(groups[0].patterns == ["~/Library/Caches", "~/**/node_modules"])
        #expect(groups[1].patterns == ["~/Library/Logs", "*.log"])
        #expect(rules.rules[0].pattern == "~/Library/Caches")
    }

    @Test func decidingRuleFollowsLaterNegations() {
        let rules = ExcludeRules(text: text, home: "/Users/alex")
        #expect(rules.decidingRule(forPath: "/Users/alex/Library/Logs") != nil)
        #expect(rules.decidingRule(forPath: "/Users/alex/keep.log") == nil)
        #expect(rules.decidingRule(forPath: "/Users/alex/Documents") == nil)
    }

    @Test func excludesListShowsAtMostThreeThenMore() {
        #expect(BackupTreeNode.listExcludes(["a", "b"]) == "a, b")
        #expect(BackupTreeNode.listExcludes(["a", "b", "c", "d", "e"]) == "a, b, c, +2 more")
    }

    @Test func partialLabelIsHasExclusions() {
        #expect(BackupTreeNode.Coverage.partial.tag == "Has exclusions")
    }

    @Test func countsItemsEachBlockSkips() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "bm-exclusions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        for dir in ["Library/Caches/a", "Library/Logs", "Documents"] { try fm.createDirectory(at: root.appending(path: dir), withIntermediateDirectories: true) }
        try Data("x".utf8).write(to: root.appending(path: "Documents/app.log"))
        try Data("x".utf8).write(to: root.appending(path: "keep.log"))
        let rules = ExcludeRules(text: text.replacingOccurrences(of: "$HOME", with: root.path), home: root.path)
        let result = ExclusionCounter.count(rules: rules, roots: [root])
        #expect(result.counts[0] == 1)   // Library/Caches, counted once and not entered
        #expect(result.counts[1] == 2)   // Library/Logs and Documents/app.log; keep.log is put back
        #expect(!result.truncated)
    }
}

@Suite struct ShortLabels {
    @Test func rowDetailUsesShortLabels() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "bm-short-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "Library/Logs"), withIntermediateDirectories: true)
        let rules = ExcludeRules(text: "# Skipped: logs\n$HOME/Library/Logs/*\n$HOME/Library/Metadata/CoreSpotlight\n", home: root.path)
        // Nothing on disk matches yet: a rule whose target is missing is not listed.
        #expect(rules.rulesInside(root.appending(path: "Library")).isEmpty)
        try Data("x".utf8).write(to: root.appending(path: "Library/Logs/app.log"))
        #expect(rules.rulesInside(root.appending(path: "Library")) == ["Logs"])
        // A literal target that exists is listed; one that does not is not.
        try FileManager.default.createDirectory(at: root.appending(path: "Library/Metadata/CoreSpotlight"), withIntermediateDirectories: true)
        let both = ExcludeRules(text: "# Skipped: logs\n$HOME/Library/Logs/*\n\n# Skipped: system index\n$HOME/Library/Metadata/CoreSpotlight\n", home: root.path)
        #expect(both.rulesInside(root.appending(path: "Library")) == ["Logs", "System index"])
    }
}

@Suite struct MidPathWildcards {
    @Test func listsRulesWithAWildcardBeforeTheLastPart() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "bm-mid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "Library/Mail/V10/MailData"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appending(path: "Library/Mail/V10/MailData/Envelope Index"))
        try fm.createDirectory(at: root.appending(path: "b"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appending(path: "b/x"))
        try fm.createDirectory(at: root.appending(path: "a"), withIntermediateDirectories: true)
        let rules = ExcludeRules(text: "# Skipped: Mail index\n$HOME/Library/Mail/V*/MailData/Envelope Index*\n\n# Skipped: sibling\n$HOME/*/x\n", home: root.path)
        #expect(rules.rulesInside(root.appending(path: "Library/Mail")) == ["Mail index"])
        #expect(rules.skipsSomethingInside(root.appending(path: "Library/Mail")))
        // ~/b/x exists, so ~/b has exclusions; ~/a does not, even though the pattern ~/ */x matches there.
        #expect(rules.rulesInside(root.appending(path: "b")) == ["Sibling"])
        #expect(rules.rulesInside(root.appending(path: "a")).isEmpty)
    }
}
