import Foundation
import Testing
@testable import BackupMonitor

/// Coverage must say honestly what is backed up: the folder list and latest snapshot for home
/// folders, and the config mirror (what it actually copied) for hidden files and folders.
@Suite struct CoverageTree {
    /// A fake home and config mirror under a short path (Unix socket paths are limited to 104 bytes).
    private struct Fixture {
        let base: URL, home: URL, mirror: URL

        init() throws {
            base = URL(filePath: "/tmp/bmt-\(UUID().uuidString.prefix(8))")
            home = base.appending(path: "h")
            mirror = base.appending(path: "m")
            do { try populate() } catch { remove(); throw error }
        }

        private func populate() throws {
            for folder in ["data", "Documents", "Library/Fonts", "Library/Caches", ".config/fish", ".config/btop/themes",
                           ".claude/sessions", ".claude/projects/p1/memory", ".claude/projects/p2", ".extra", ".empty/inner", ".notes"] {
                try FileManager.default.createDirectory(at: home.appending(path: folder), withIntermediateDirectories: true)
            }
            for file in [".zshrc", ".gitconfig-local", ".DS_Store", ".config/fish/config.fish", ".claude/CLAUDE.md",
                         ".claude/settings.json", ".claude/sessions/a.jsonl", ".claude/projects/p1/memory/m.md",
                         ".claude/projects/p1/t.jsonl", ".claude/projects/p2/t.jsonl", ".extra/x.json"] {
                try Data("x".utf8).write(to: home.appending(path: file))
            }
            try Self.makeSocket(at: home.appending(path: ".app.sock").path(percentEncoded: false))
            // What restic-data-configs copied: top-level names lose their dot, names below keep it.
            // A leftover dotted copy (the old layout) and a bot's folder must not count.
            for folder in ["config/fish", "claude/projects/p1/memory", ".extra", "example-bot/skills"] {
                try FileManager.default.createDirectory(at: mirror.appending(path: folder), withIntermediateDirectories: true)
            }
            for file in ["zshrc", "config/fish/config.fish", "claude/CLAUDE.md", "claude/settings.json", "claude/projects/p1/memory/m.md",
                         ".extra/x.json", "example-bot/skills/s.md"] {
                try Data("x".utf8).write(to: mirror.appending(path: file))
            }
            try Data("x".utf8).write(to: base.appending(path: "Brewfile"))
        }

        /// Library plus one MIRROR_KEEP name another tool writes into the mirror.
        static let reserved: Set<String> = ["library", "example-bot"]

        func remove() { try? FileManager.default.removeItem(at: base) }

        func tree(configured: [String] = ["data", ".notes"], snapshot: Set<String>? = nil) -> BackupTreeNode {
            BackupTreeNode.build(configured: configured, snapshotPaths: snapshot, home: home, mirror: mirror, reserved: Self.reserved)
        }

        static func makeSocket(at path: String) throws {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            try #require(fd >= 0)
            defer { close(fd) }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            try #require(bytes.count < MemoryLayout.size(ofValue: address.sun_path))
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            try #require(bound == 0)
        }
    }

    private func child(_ node: BackupTreeNode?, _ name: String) throws -> BackupTreeNode {
        try #require(node?.fixedChildren?.first { $0.name == name })
    }

    @Test func homeFoldersFollowTheFolderListAndSnapshot() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let home = fixture.home.path(percentEncoded: false)
        #expect(try child(fixture.tree(), "data").coverage == .waiting)   // repository not read yet
        #expect(try child(fixture.tree(snapshot: ["\(home)/data"]), "data").coverage == .backedUp)
        #expect(try child(fixture.tree(snapshot: []), "data").coverage == .waiting)
        #expect(try child(fixture.tree(), "Documents").coverage == .notBackedUp)
        #expect(try child(fixture.tree(), "Library").coverage == .partial)
        // Hidden items never appear among the home folders themselves.
        #expect(fixture.tree().fixedChildren?.contains { $0.name.hasPrefix(".") } == false)
    }

    @Test func everyHiddenItemIsListedExceptClutterAndSockets() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let hidden = try child(fixture.tree(), "Hidden files and folders")
        #expect(hidden.fixedChildren?.map(\.name) == [".claude", ".config", ".empty", ".extra", ".notes", ".gitconfig-local", ".zshrc", "Brewfile"])
        #expect(hidden.coverage == .partial)
        #expect(hidden.detail == "3 copied by the config mirror each hour (1 in part), 1 included directly, 3 not backed up")
        #expect(hidden.fixedChildren?.allSatisfy(\.changesFromParent) == true)
    }

    @Test func hiddenStatusComesFromTheMirror() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let hidden = try child(fixture.tree(snapshot: []), "Hidden files and folders")
        #expect(try child(hidden, ".zshrc").coverage == .mirrored)
        #expect(try child(hidden, ".gitconfig-local").coverage == .notBackedUp)
        // .config/btop holds only an empty folder: the mirror skips it, and it is not missing.
        let config = try child(hidden, ".config")
        #expect(config.coverage == .mirrored && config.detail == nil)
        let claude = try child(hidden, ".claude")
        #expect(claude.coverage == .partial)
        #expect(claude.detail == "Copied: projects, CLAUDE.md, settings.json; 1 other item not backed up; 1 folder only in part")
        let extraFolder = try child(hidden, ".extra")
        #expect(extraFolder.coverage == .notBackedUp && extraFolder.detail == nil && extraFolder.mirrorURL == nil)
        #expect(try child(hidden, ".empty").detail == "Empty: nothing to copy")
        // A hidden folder in the backup's own folder list follows the snapshot instead.
        #expect(try child(hidden, ".notes").coverage == .waiting)
        #expect(try child(hidden, "Brewfile").coverage == .mirrored)
    }

    @Test func partlyCopiedFoldersCompareTheirContents() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let claude = try child(try child(fixture.tree(), "Hidden files and folders"), ".claude")
        let inside = BackupTreeNode.loadChildren(of: claude)
        #expect(inside.map(\.name) == ["projects", "sessions", "CLAUDE.md", "settings.json"])
        let byName = Dictionary(uniqueKeysWithValues: inside.map { ($0.name, $0) })
        #expect(byName["CLAUDE.md"]?.coverage == .mirrored && byName["CLAUDE.md"]?.changesFromParent == true)
        #expect(byName["sessions"]?.coverage == .notBackedUp && byName["sessions"]?.changesFromParent == false)
        let projects = try #require(byName["projects"])
        #expect(projects.coverage == .partial)
        let perProject = BackupTreeNode.loadChildren(of: projects)
        #expect(perProject.map(\.coverage) == [.partial, .notBackedUp])   // p1 keeps only memory; p2 nothing
        let memory = try #require(BackupTreeNode.loadChildren(of: perProject[0]).first { $0.name == "memory" })
        #expect(memory.coverage == .mirrored)
    }

    @Test func foldersCompareAtEveryDepth() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        // Every project now has memory, so every project folder is in the mirror, but no
        // transcript is: projects and .claude are still only partly copied.
        let memory = "/projects/p2/memory"
        try FileManager.default.createDirectory(at: fixture.home.appending(path: ".claude" + memory), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fixture.mirror.appending(path: "claude" + memory), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: fixture.home.appending(path: ".claude" + memory + "/m.md"))
        try Data("x".utf8).write(to: fixture.mirror.appending(path: "claude" + memory + "/m.md"))
        let claude = try child(try child(fixture.tree(), "Hidden files and folders"), ".claude")
        #expect(claude.coverage == .partial)
        let projects = try #require(BackupTreeNode.loadChildren(of: claude).first { $0.name == "projects" })
        #expect(projects.coverage == .partial)
        #expect(projects.detail == "Copied: p1, p2; 2 folders only in part")
        #expect(BackupTreeNode.fullyCopied(fixture.home.appending(path: ".config"), into: fixture.mirror.appending(path: "config")))
        #expect(!BackupTreeNode.fullyCopied(fixture.home.appending(path: ".claude/projects"),
                                            into: fixture.mirror.appending(path: "claude/projects")))
    }

    @Test func linksAreJudgedAsLinks() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let fm = FileManager.default
        // A dangling link the mirror copied, and a link to a folder it did not.
        try fm.createSymbolicLink(atPath: fixture.home.appending(path: ".gone").path(percentEncoded: false), withDestinationPath: "/nonexistent")
        try fm.createSymbolicLink(atPath: fixture.mirror.appending(path: "gone").path(percentEncoded: false), withDestinationPath: "/nonexistent")
        try fm.createSymbolicLink(atPath: fixture.home.appending(path: ".extra-link").path(percentEncoded: false),
                                  withDestinationPath: fixture.home.appending(path: ".extra").path(percentEncoded: false))
        let hidden = try child(fixture.tree(), "Hidden files and folders")
        let gone = try child(hidden, ".gone"), link = try child(hidden, ".extra-link")
        #expect(gone.coverage == .mirrored && gone.isFile)
        #expect(link.coverage == .notBackedUp && link.isFile && !link.isExpandable)
    }

    @Test func missingBrewfileIsNotClaimed() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.base.appending(path: "Brewfile"))
        #expect(try child(try child(fixture.tree(), "Hidden files and folders"), "Brewfile").coverage == .notBackedUp)
        // With nothing else missing, the gap alone keeps the group from claiming full coverage.
        let fm = FileManager.default
        try fm.removeItem(at: fixture.base)
        try fm.createDirectory(at: fixture.home, withIntermediateDirectories: true)
        try fm.createDirectory(at: fixture.mirror, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: fixture.home.appending(path: ".zshrc"))
        try Data("x".utf8).write(to: fixture.mirror.appending(path: "zshrc"))
        #expect(try child(fixture.tree(), "Hidden files and folders").coverage == .partial)
        try Data("x".utf8).write(to: fixture.base.appending(path: "Brewfile"))
        #expect(try child(fixture.tree(), "Hidden files and folders").coverage == .mirrored)
    }

    @Test func mirrorNamesDropOnlyTheTopLevelDot() {
        #expect(Paths.mirrorName(".claude") == "claude" && Paths.mirrorName("Library") == "Library")
        let live = URL(filePath: "/tmp/mirror/live", directoryHint: .isDirectory)
        #expect(Paths.mirrorURL(forHomeRelative: ".local/bin/restic-data", in: live).path(percentEncoded: false)
            == "/tmp/mirror/live/home/local/bin/restic-data")
        #expect(Paths.mirrorURL(forHomeRelative: ".config/fish/.hidden", in: live).path(percentEncoded: false)
            == "/tmp/mirror/live/home/config/fish/.hidden")
        #expect(Paths.mirrorURL(forHomeRelative: "Library/LaunchAgents/a.plist", in: live).path(percentEncoded: false)
            == "/tmp/mirror/live/home/Library/LaunchAgents/a.plist")
        #expect(Paths.mirrorURL(forHomeRelative: BackupScript.wrapper.relativePath, in: live).path(percentEncoded: false)
            == "/tmp/mirror/live/home/local/bin/restic-data")
    }

    @Test func reservedMirrorNamesAreNeverACopy() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.home.appending(path: ".example-bot/skills"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: fixture.home.appending(path: ".example-bot/skills/s.md"))
        let hidden = try child(fixture.tree(), "Hidden files and folders")
        let exampleBot = try child(hidden, ".example-bot")
        #expect(exampleBot.coverage == .notBackedUp && exampleBot.mirrorURL == nil)
    }

    @Test func foldersOutsideTheMirrorStayNotBackedUp() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let extraFolder = try child(try child(fixture.tree(), "Hidden files and folders"), ".extra")
        let inside = BackupTreeNode.loadChildren(of: extraFolder)
        #expect(inside.map(\.name) == ["x.json"])
        #expect(inside.allSatisfy { $0.coverage == .notBackedUp && !$0.changesFromParent })
    }

    @Test func libraryCoversOnlyMirroredFolders() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = BackupTreeNode.loadChildren(of: try child(fixture.tree(), "Library"))
        #expect(library.first { $0.name == "Fonts" }?.coverage == .mirrored)
        #expect(library.first { $0.name == "Caches" }?.coverage == .notBackedUp)
    }

    @Test func hasFilesLooksAtAnyDepth() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(!BackupTreeNode.hasFiles(fixture.home.appending(path: ".empty")))
        #expect(!BackupTreeNode.hasFiles(fixture.home.appending(path: ".config/btop")))
        #expect(BackupTreeNode.hasFiles(fixture.home.appending(path: ".claude/projects")))
        #expect(BackupTreeNode.hasFiles(fixture.base.appending(path: "missing")))   // unreadable counts as full
    }

    // MARK: Whole home folder ("." in the folder list)

    private static let wholeHomeExcludes = """
        # Skipped: tool output
        $HOME/**/node_modules
        !$HOME/Applications

        # Skipped: cache
        $HOME/Library/**/Caches

        # Skipped: logs
        $HOME/Library/Logs/*
        !$HOME/Library/Logs/restic-data

        # Skipped: downloads
        $HOME/.extra
        $HOME/.claude/sessions

        # Skipped: a desktop app's VM disk image, rebuilt by the app and churns every run
        $HOME/Library/Application Support/Claude/vm_bundles

        # Skipped: app sandbox folders, mostly temp files and caches; their folder attributes made restic re-upload ~300 MB every hour
        $HOME/Library/Containers
        """

    private func wholeHome(_ fixture: Fixture, snapshot: Set<String>? = nil) throws -> (BackupTreeNode, ExcludeRules) {
        for folder in ["Library/Logs/restic-data", "Library/Logs/Other", "Applications/A.app/node_modules", "data/web/node_modules"] {
            try FileManager.default.createDirectory(at: fixture.home.appending(path: folder), withIntermediateDirectories: true)
        }
        let rules = ExcludeRules(text: Self.wholeHomeExcludes, home: fixture.home.path(percentEncoded: false))
        return (BackupTreeNode.build(configured: ["."], snapshotPaths: snapshot ?? [fixture.home.path(percentEncoded: false)], home: fixture.home, mirror: fixture.mirror, rules: rules), rules)
    }

    @Test func wholeHomeBacksUpEveryFolderBeyondTheSkipList() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let home = fixture.home.path(percentEncoded: false)
        let (tree, _) = try wholeHome(fixture, snapshot: [home])
        #expect(try child(tree, "Documents").coverage == .backedUp)
        #expect(try child(tree, "Applications").coverage == .backedUp)
        let library = try child(tree, "Library")
        #expect(library.coverage == .partial && library.inherits == .backedUp)
        // An older snapshot of a folder list: what it held stays backed up, the rest is waiting.
        let (older, _) = try wholeHome(fixture, snapshot: ["\(home)/data"])
        #expect(try child(older, "data").coverage == .backedUp)
        #expect(try child(older, "Documents").coverage == .waiting)
    }

    @Test func wholeHomeLabelsSkippedItemsInsideFolders() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let (tree, rules) = try wholeHome(fixture)
        let library = BackupTreeNode.loadChildren(of: try child(tree, "Library"), rules: rules)
        let byName = Dictionary(uniqueKeysWithValues: library.map { ($0.name, $0) })
        #expect(byName["Caches"]?.coverage == .excluded && byName["Caches"]?.detail == "Cache")
        #expect(byName["Caches"]?.changesFromParent == true)
        #expect(byName["Fonts"]?.coverage == .backedUp && byName["Fonts"]?.changesFromParent == false)
        // Caches inside app containers are skipped too; app data and mail are not.
        let lib = fixture.home.appending(path: "Library")
        // Inside an app sandbox the later "app sandbox folders" block decides, as in the Exclusions section.
        #expect(rules.reason(for: lib.appending(path: "Containers/com.app/Data/Library/Caches"))?.hasPrefix("App sandbox folders") == true)
        #expect(rules.reason(for: lib.appending(path: "Messages/chat.db"), isDirectory: false) == nil)
        #expect(rules.reason(for: lib.appending(path: "Application Support/App/state.json"), isDirectory: false) == nil)
        // The desktop app's VM disk is skipped as junk; the rest of its app data is kept.
        let vmDisk = "A desktop app's VM disk image, rebuilt by the app and churns every run"
        #expect(rules.reason(for: lib.appending(path: "Application Support/Claude/vm_bundles")) == vmDisk)
        #expect(rules.reason(for: lib.appending(path: "Application Support/Claude/vm_bundles/claudevm.bundle/rootfs.img"), isDirectory: false) == vmDisk)
        #expect(rules.reason(for: lib.appending(path: "Application Support/Claude/config.json"), isDirectory: false) == nil)
        // App sandboxes are skipped as a whole; shared Group Containers are kept.
        #expect(rules.reason(for: lib.appending(path: "Containers"))?.hasPrefix("App sandbox folders") == true)
        #expect(rules.reason(for: lib.appending(path: "Containers/org.app/Data/Library/Application Support/db.sqlite"), isDirectory: false) != nil)
        #expect(rules.reason(for: lib.appending(path: "Group Containers/group.com.apple.notes/NoteStore.sqlite"), isDirectory: false) == nil)
        let logs = try #require(byName["Logs"])
        #expect(logs.coverage == .partial && logs.inherits == .backedUp)
        let inLogs = BackupTreeNode.loadChildren(of: logs, rules: rules)
        #expect(inLogs.map(\.coverage) == [.excluded, .backedUp])   // Other, restic-data
        #expect(inLogs.last?.changesFromParent == false)
        // Rebuildable names are skipped everywhere except inside app bundles.
        let app = BackupTreeNode.loadChildren(of: try #require(BackupTreeNode.loadChildren(of: try child(tree, "Applications"), rules: rules).first),
                                              rules: rules)
        #expect(app.first { $0.name == "node_modules" }?.coverage == .backedUp)
        let web = BackupTreeNode.loadChildren(of: try #require(BackupTreeNode.loadChildren(of: try child(tree, "data"), rules: rules).first),
                                              rules: rules)
        #expect(web.first { $0.name == "node_modules" }?.coverage == .excluded)
    }

    @Test func wholeHomeHiddenItemsAreBackedUpDirectly() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let (tree, rules) = try wholeHome(fixture)
        let hidden = try child(tree, "Hidden files and folders")
        #expect(hidden.coverage == .partial)
        #expect(hidden.detail == "6 included directly (1 in part), 1 skipped")
        #expect(try child(hidden, ".extra").coverage == .excluded && child(hidden, ".extra").detail == "Downloads")
        #expect(try child(hidden, ".zshrc").coverage == .backedUp && child(hidden, ".zshrc").mirrorURL == nil)
        #expect(try child(hidden, ".gitconfig-local").coverage == .backedUp)   // the mirror never copied it
        #expect(try child(hidden, "Brewfile").coverage == .mirrored)
        let claude = try child(hidden, ".claude")
        #expect(claude.coverage == .partial)
        let inside = BackupTreeNode.loadChildren(of: claude, rules: rules)
        #expect(inside.first { $0.name == "sessions" }?.coverage == .excluded)
        #expect(inside.first { $0.name == "projects" }?.coverage == .backedUp)
        #expect(hidden.fixedChildren?.contains { $0.name == ".app.sock" } == false)
    }

    @Test func wholeHomeLibraryNeverFallsBackToMirrorOnly() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        // No rule names anything inside Library: it is simply backed up, contents and all.
        let rules = ExcludeRules(text: "$HOME/**/node_modules", home: fixture.home.path(percentEncoded: false))
        let tree = BackupTreeNode.build(configured: ["."], snapshotPaths: [fixture.home.path(percentEncoded: false)], home: fixture.home, mirror: fixture.mirror, rules: rules)
        let library = try child(tree, "Library")
        #expect(library.coverage == .backedUp)
        #expect(BackupTreeNode.loadChildren(of: library, rules: rules).allSatisfy { $0.coverage == .backedUp })
    }

    @Test func unverifiedUntilACompatibleRootIsKnown() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let tree = BackupTreeNode.build(configured: ["."], snapshotPaths: nil, home: fixture.home, mirror: nil, rules: ExcludeRules(rules: []))
        #expect(try child(tree, "Documents").coverage == .waiting)
        #expect(try child(tree, "Hidden files and folders").coverage == .waiting)
    }

    @Test func wholeHomeHiddenGroupWaitsForTheFirstSnapshot() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let home = fixture.home.path(percentEncoded: false)
        let (before, _) = try wholeHome(fixture, snapshot: ["\(home)/data"])
        #expect(try child(before, "Hidden files and folders").coverage == .waiting)
        let (after, _) = try wholeHome(fixture, snapshot: [home])
        #expect(try child(after, "Hidden files and folders").coverage == .partial)
    }
}
