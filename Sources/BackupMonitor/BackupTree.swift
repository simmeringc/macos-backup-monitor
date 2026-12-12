import SwiftUI

/// The home folder as a tree, each item marked with how (or whether) it is backed up.
///
/// Truth comes from four places: the shared folder list (`~/.config/backup-monitor/backup-paths`,
/// also read by the backup script) says what *should* be backed up, the latest snapshot's
/// paths say what *is*, the excludes file says what the backup skips, and the config mirror
/// folder, when it is on, holds the hidden files that were copied. A folder in the list but not yet in
/// a snapshot is "waiting". A "." line in the list is the whole home folder: then every item is
/// included directly unless the excludes file skips it.
/// Every real folder can be expanded; its contents are read from disk when it is opened.
struct BackupTreeNode: Identifiable, Hashable, Sendable {
    enum Coverage: Sendable { case backedUp, waiting, partial, mirrored, notBackedUp, excluded, home }

    let id: String
    let name: String
    var detail: String?
    let coverage: Coverage
    /// A real folder whose contents load when expanded.
    var url: URL?
    /// Children known up front (virtual groupings like "Hidden files and folders").
    var fixedChildren: [BackupTreeNode]?
    var isFile = false
    /// True when this node's coverage differs from its parent's: only these rows get a text tag.
    var changesFromParent = true
    /// For a hidden item the config mirror copied: the same item inside the mirror. Its contents
    /// are compared with it when the folder opens.
    var mirrorURL: URL?
    /// A mixed group where every child's status is spelled out, not only where it changes.
    var tagsEveryChild = false
    /// For a folder that has exclusions because the excludes file skips some of its
    /// contents: the coverage its other contents get (backed up or waiting).
    var inherits: Coverage?
    /// ~/Library in a folder-list backup: only what the config mirror copies is covered.
    var mirrorOnlyLibrary = false

    var isExpandable: Bool { fixedChildren != nil || (url != nil && !isFile) }

    // MARK: Top level

    static func build(configured: [String], snapshotPaths: Set<String>?, home homeURL: URL = Paths.home,
                      mirror: URL? = mirrorHome, reserved: Set<String> = Paths.mirrorReserved,
                      rules: ExcludeRules? = nil) -> BackupTreeNode {
        var home = homeURL.path(percentEncoded: false)
        if home.hasSuffix("/") { home.removeLast() }
        let wholeHome = configured.contains(".")
        let rules = rules ?? ExcludeRules.load(home: homeURL)
        func status(of name: String) -> Coverage {
            guard wholeHome || configured.contains(name) else { return .notBackedUp }
            guard let snapshotPaths else { return .waiting }   // repository not read yet
            return snapshotPaths.contains { path in
                let root = ExcludeRules.highlightKey(path)
                return root == ExcludeRules.highlightKey(home) || root == ExcludeRules.highlightKey("\(home)/\(name)")
            } ? .backedUp : .waiting
        }
        /// An item of the whole-home backup: skipped, has exclusions inside, or backed up whole.
        func direct(_ entry: Entry, id: String) -> BackupTreeNode {
            let url = homeURL.appending(path: entry.name)
            if let reason = rules.reason(for: url, isDirectory: entry.isDirectory) {
                return BackupTreeNode(id: id, name: entry.name, detail: reason, coverage: .excluded, url: url, isFile: !entry.isDirectory)
            }
            let base = status(of: entry.name)
            guard entry.isDirectory, rules.skipsSomethingInside(url) else {
                return BackupTreeNode(id: id, name: entry.name, coverage: base, url: url, isFile: !entry.isDirectory)
            }
            var node = BackupTreeNode(id: id, name: entry.name, detail: partialDetail(base, rules.rulesInside(url)), coverage: .partial, url: url)
            node.inherits = base
            return node
        }

        var children: [BackupTreeNode] = entries(in: homeURL, includeHidden: false).map { entry in
            let url = homeURL.appending(path: entry.name)
            if entry.name == "Library", !wholeHome, mirror != nil {
                var library = BackupTreeNode(id: "home/Library", name: entry.name, detail: "Fonts and launch agents are copied via the config mirror",
                                             coverage: .partial, url: url)
                library.mirrorOnlyLibrary = true
                return library
            }
            return wholeHome ? direct(entry, id: "home/\(entry.name)")
                : BackupTreeNode(id: "home/\(entry.name)", name: entry.name, coverage: status(of: entry.name),
                                 url: url, isFile: !entry.isDirectory)
        }
        children.append(wholeHome ? directHiddenItems(in: homeURL, mirror: mirror, direct: direct)
                                  : hiddenItems(in: homeURL, mirror: mirror, reserved: reserved, configured: configured, status: status))

        var root = BackupTreeNode(id: "home", name: homeURL.lastPathComponent, detail: home, coverage: .home,
                                  fixedChildren: children)
        root.markChanges(parent: .home)
        return root
    }

    /// The mirror's copy of home, or nil when the config mirror is off. Top-level names there have
    /// no leading dot (see Paths.mirrorName).
    nonisolated static var mirrorHome: URL? { Paths.configMirror?.appending(path: "home") }

    /// Every hidden file and folder in the home folder, plus the Brewfile. The backup's folder list
    /// leaves them out; the config mirror copies some (shell and app settings, the scripts) each
    /// hour, and the mirror folder holds exactly what was copied.
    private static func hiddenItems(in home: URL, mirror: URL?, reserved: Set<String>, configured: [String],
                                    status: (String) -> Coverage) -> BackupTreeNode {
        var nodes = entries(in: home, includeHidden: true).filter { $0.name.hasPrefix(".") }.map { entry in
            let id = "home/.hidden/\(entry.name)", url = home.appending(path: entry.name)
            if configured.contains(entry.name) {
                return BackupTreeNode(id: id, name: entry.name, coverage: status(entry.name), url: url, isFile: !entry.isDirectory)
            }
            let copyName = Paths.mirrorName(entry.name)
            guard let mirror, !reserved.contains(copyName.lowercased()) else {   // no mirror, or that name belongs to something else
                return BackupTreeNode(id: id, name: entry.name, coverage: .notBackedUp, url: url, isFile: !entry.isDirectory)
            }
            return mirrorNode(entry, id: id, url: url, copy: mirror.appending(path: copyName))
        }
        let partly = nodes.filter { $0.coverage == .partial }.count
        let copied = nodes.filter { $0.coverage == .mirrored }.count + partly
        let skipped = nodes.filter { $0.coverage == .notBackedUp }.count
        let direct = nodes.count - copied - skipped   // in the backup's own folder list
        let brewfile = mirror.map { itemType($0.deletingLastPathComponent().appending(path: "Brewfile")) != nil } ?? true
        if mirror != nil {
            nodes.append(BackupTreeNode(id: "home/.hidden/Brewfile", name: "Brewfile",
                                        detail: brewfile ? "Every Homebrew app and tool, regenerated each hour"
                                                         : "Not written yet: the config mirror's brew bundle dump hasn't succeeded",
                                        coverage: brewfile ? .mirrored : .notBackedUp, isFile: true))
        }
        let gaps = skipped + partly + (brewfile ? 0 : 1)
        var group = BackupTreeNode(id: "home/.hidden", name: "Hidden files and folders",
                                   detail: "\(copied) copied by the config mirror each hour" + (partly > 0 ? " (\(partly) in part)" : "")
                                       + (direct > 0 ? ", \(direct) included directly" : "") + ", \(skipped) not backed up",
                                   coverage: copied + direct == 0 ? .notBackedUp : gaps > 0 ? .partial : copied > 0 ? .mirrored : nodes.contains { $0.coverage == .waiting } ? .waiting : .backedUp,
                                   fixedChildren: nodes)
        group.tagsEveryChild = true
        return group
    }

    /// Hidden files and folders when the backup covers the whole home folder: each is backed up
    /// directly unless the excludes file skips it. The config mirror, when on, still copies some
    /// of them; that copy is a second one, so only the Brewfile depends on it.
    private static func directHiddenItems(in home: URL, mirror: URL?,
                                          direct: (Entry, String) -> BackupTreeNode) -> BackupTreeNode {
        var nodes = entries(in: home, includeHidden: true).filter { $0.name.hasPrefix(".") }.map { entry in
            direct(entry, "home/.hidden/\(entry.name)")
        }
        let skipped = nodes.filter { $0.coverage == .excluded }.count
        let inPart = nodes.filter { $0.coverage == .partial }.count
        let backedUp = nodes.count - skipped
        let brewfile = mirror.map { itemType($0.deletingLastPathComponent().appending(path: "Brewfile")) != nil } ?? true
        if mirror != nil {
            nodes.append(BackupTreeNode(id: "home/.hidden/Brewfile", name: "Brewfile",
                                        detail: brewfile ? "Every Homebrew app and tool, regenerated each hour by the config mirror"
                                                         : "Not written yet: the config mirror's brew bundle dump hasn't succeeded",
                                        coverage: brewfile ? .mirrored : .notBackedUp, isFile: true))
        }
        // Before the first whole-home snapshot, everything not skipped is still waiting.
        let waiting = nodes.contains { $0.coverage == .waiting || $0.inherits == .waiting }
        var group = BackupTreeNode(id: "home/.hidden", name: "Hidden files and folders",
                                   detail: "\(backedUp) included directly" + (inPart > 0 ? " (\(inPart) in part)" : "")
                                       + ", \(skipped) skipped" + (brewfile ? "" : ", Brewfile missing"),
                                   coverage: backedUp == 0 ? .excluded : waiting ? .waiting
                                       : skipped + inPart > 0 || !brewfile ? .partial : .backedUp,
                                   fixedChildren: nodes)
        group.tagsEveryChild = true
        return group
    }

    private static func partialDetail(_ base: Coverage, _ excludes: [String] = []) -> String {
        let waiting = base == .waiting ? "; the rest joins the backup with the next run" : ""
        guard !excludes.isEmpty else { return "Some items inside are skipped" + waiting }
        return "Excludes: " + listExcludes(excludes) + waiting
    }

    /// At most three rules, then "+N more".
    static func listExcludes(_ excludes: [String], limit: Int = 3) -> String {
        let shown = excludes.prefix(limit).joined(separator: ", ")
        return excludes.count > limit ? "\(shown), +\(excludes.count - limit) more" : shown
    }

    /// A hidden item marked by how much of it the config mirror holds: all of it, part of it (a
    /// folder some of whose contents, at any depth, were not copied), or none.
    private static func mirrorNode(_ entry: Entry, id: String, url: URL, copy: URL) -> BackupTreeNode {
        guard let copyType = itemType(copy) else {
            let empty = entry.isDirectory && !hasFiles(url)
            return BackupTreeNode(id: id, name: entry.name, detail: empty ? "Empty: nothing to copy" : nil,
                                  coverage: .notBackedUp, url: url, isFile: !entry.isDirectory)
        }
        guard entry.isDirectory, copyType == S_IFDIR else {
            return BackupTreeNode(id: id, name: entry.name, coverage: .mirrored, url: url, isFile: !entry.isDirectory)
        }
        let copied = entries(in: copy, includeHidden: true)
        let copiedFolders = Dictionary(copied.map { ($0.name, $0.isDirectory) }, uniquingKeysWith: { first, _ in first })
        var missing = 0, inPart = 0
        for item in entries(in: url, includeHidden: true) {
            let source = url.appending(path: item.name)
            guard let copiedIsDirectory = copiedFolders[item.name] else {
                // The mirror leaves out folders with no files in them, so those are not missing.
                if !item.isDirectory || hasFiles(source) { missing += 1 }
                continue
            }
            if item.isDirectory, copiedIsDirectory, !fullyCopied(source, into: copy.appending(path: item.name)) { inPart += 1 }
        }
        var node = BackupTreeNode(id: id, name: entry.name, coverage: missing + inPart == 0 ? .mirrored : .partial, url: url)
        if missing + inPart > 0 {
            node.detail = "Copied: \(list(copied.map(\.name)))"
                + (missing > 0 ? "; \(missing) other item\(missing == 1 ? "" : "s") not backed up" : "")
                + (inPart > 0 ? "; \(inPart) folder\(inPart == 1 ? "" : "s") only in part" : "")
        }
        node.mirrorURL = copy
        return node
    }

    /// Whether the mirror holds everything in a folder, at any depth. Stops at the first gap.
    static func fullyCopied(_ url: URL, into copy: URL) -> Bool {
        let copied = Dictionary(entries(in: copy, includeHidden: true).map { ($0.name, $0.isDirectory) },
                                uniquingKeysWith: { first, _ in first })
        for item in entries(in: url, includeHidden: true) {
            let source = url.appending(path: item.name)
            guard let copiedIsDirectory = copied[item.name] else {
                if !item.isDirectory || hasFiles(source) { return false }
                continue
            }
            if item.isDirectory, copiedIsDirectory, !fullyCopied(source, into: copy.appending(path: item.name)) { return false }
        }
        return true
    }

    /// "a, b, c, d and 3 more"
    private static func list(_ names: [String]) -> String {
        guard !names.isEmpty else { return "nothing yet" }
        let shown = names.prefix(4).joined(separator: ", ")
        return names.count > 4 ? "\(shown) and \(names.count - 4) more" : shown
    }

    /// Whether a folder holds any file, at any depth. Stops at the first one. A folder that can't
    /// be read counts as holding files.
    static func hasFiles(_ url: URL) -> Bool {
        var unreadable = false
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileResourceTypeKey],
                                                          options: [], errorHandler: { _, _ in unreadable = true; return false })
        else { return true }
        for case let item as URL in walker where !ignored(item.lastPathComponent) {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileResourceTypeKey])
            if values?.isDirectory != true && values?.fileResourceType != .socket { return true }
        }
        return unreadable
    }

    // MARK: Lazy children

    /// The contents of a real folder, inheriting the folder's coverage. With a folder list,
    /// inside ~/Library only the mirrored folders are covered; everything else there is not backed
    /// up. Inside backed-up folders, whatever the excludes file or a CACHEDIR.TAG skips is marked
    /// as such. Inside a hidden folder the config mirror copied, each item is compared with the
    /// mirror.
    static func loadChildren(of node: BackupTreeNode, rules: ExcludeRules? = nil) -> [BackupTreeNode] {
        guard let url = node.url else { return [] }
        if let mirror = node.mirrorURL {
            return entries(in: url, includeHidden: true).map { entry in
                var child = mirrorNode(entry, id: "\(node.id)/\(entry.name)", url: url.appending(path: entry.name),
                                       copy: mirror.appending(path: entry.name))   // below the top level, names keep their dots
                child.changesFromParent = node.coverage == .partial ? child.coverage != .notBackedUp : child.coverage != node.coverage
                return child
            }
        }
        let library = node.id == "home/Library"
        let insideListedLibrary = node.mirrorOnlyLibrary
        let rules = rules ?? ExcludeRules.load()
        let mirrored = ["Fonts", "LaunchAgents"]
        return entries(in: url, includeHidden: true).map { entry in
            var coverage = node.inherits ?? node.coverage
            var detail: String?
            var inherits: Coverage?
            let childURL = url.appending(path: entry.name)
            if insideListedLibrary { coverage = mirrored.contains(entry.name) ? .mirrored : .notBackedUp }
            if coverage == .backedUp || coverage == .waiting {
                if let reason = rules.reason(for: childURL, isDirectory: entry.isDirectory) {
                    (coverage, detail) = library && mirrored.contains(entry.name)
                        ? (.mirrored, "Skipped by the backup, copied via the config mirror") : (.excluded, reason)
                } else if entry.isDirectory, rules.skipsSomethingInside(childURL) {
                    (inherits, coverage, detail) = (coverage, .partial, partialDetail(coverage, rules.rulesInside(childURL)))
                }
            }
            var child = BackupTreeNode(id: "\(node.id)/\(entry.name)", name: entry.name, detail: detail, coverage: coverage,
                                       url: childURL, isFile: !entry.isDirectory)
            child.inherits = inherits
            // Inside a folder that has exclusions, only the exceptions need a tag; icons say the rest.
            if let base = node.inherits {
                child.changesFromParent = coverage != base
            } else {
                child.changesFromParent = node.coverage == .partial ? coverage != .notBackedUp : coverage != node.coverage
            }
            return child
        }
    }

    private struct Entry: Sendable { let name: String; let isDirectory: Bool }

    /// Finder's clutter, never backed up and not worth a row.
    private static func ignored(_ name: String) -> Bool { name == ".DS_Store" || name == ".localized" }

    /// Folders first, then files, each sorted the way Finder sorts names. Sockets (live
    /// connections, not files) are left out. A symbolic link counts as a file: restic and the
    /// config mirror both keep the link, not what it points to.
    private static func entries(in url: URL, includeHidden: Bool) -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
        return names
            .filter { !ignored($0) && (includeHidden || !$0.hasPrefix(".")) }
            .compactMap { name -> Entry? in
                guard let type = itemType(url.appending(path: name)), type != S_IFSOCK else { return nil }
                return Entry(name: name, isDirectory: type == S_IFDIR)
            }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    /// The item's type (S_IFDIR, S_IFREG, S_IFLNK, S_IFSOCK…) without following links, or nil
    /// when nothing is there.
    private static func itemType(_ url: URL) -> mode_t? {
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    private mutating func markChanges(parent: Coverage) {
        changesFromParent = coverage != parent
        guard var kids = fixedChildren else { return }
        for index in kids.indices {
            kids[index].markChanges(parent: coverage)
            if tagsEveryChild { kids[index].changesFromParent = true }
        }
        fixedChildren = kids
    }

    func count(_ coverage: Coverage) -> Int { (fixedChildren ?? []).filter { $0.coverage == coverage }.count }
}

extension BackupTreeNode.Coverage {
    var tint: Color {
        switch self {
        case .backedUp: .green
        case .waiting: .orange
        case .partial: .secondary
        case .mirrored: .blue
        case .notBackedUp, .excluded: .secondary
        case .home: .primary
        }
    }

    var folderSymbol: String {
        switch self {
        case .home: "house.fill"
        case .notBackedUp: "folder"
        case .excluded: "folder.badge.minus"
        default: "folder.fill"
        }
    }

    /// Text shown only where coverage changes; plain "backed up" and "waiting" need no words
    /// per row (waiting is explained once, in the header).
    var tag: String? {
        switch self {
        case .partial: "Has exclusions"
        case .mirrored: "Via config mirror"
        case .notBackedUp: "Not backed up"
        case .excluded: "Skipped"
        case .backedUp, .waiting, .home: nil
        }
    }
}

// MARK: - View

/// Coverage: the home folder as an outline. Every row's icon shows its real status; text tags
/// appear only where status changes from the parent.
struct CoverageView: View {
    @Environment(BackupModel.self) private var model
    @State private var tree: BackupTreeNode?
    @State private var expanded: Set<String>

    init(initialExpanded: Set<String> = ["home"]) {
        let demo = SnapshotRunner.outputDirectory != nil && CommandLine.arguments.contains("--portfolio")
        _expanded = State(initialValue: demo ? initialExpanded.union(["home/Library"]) : initialExpanded)
    }
    @State private var loaded: [String: [BackupTreeNode]] = [:]
    @State private var loading: Set<String> = []
    @State private var rules = ExcludeRules(rules: [])
    @State private var exclusions: [ExclusionGroup] = []
    @State private var exclusionsCounted = false
    @State private var exclusionsTruncated = false
    /// The exclusion block whose rows are highlighted in the tree.
    @State private var selectedExclusion: Int?
    @State private var editingSettings = false
    @State private var exclusionsLoaded = false
    /// Per exclusion block: the paths it skips and the folders above them (from the counting walk).
    @State private var highlightSkipped: [Int: Set<String>] = [:]
    @State private var highlightHolders: [Int: Set<String>] = [:]
    @State private var highlightsIncomplete = false
    @State private var exclusionsTask: Task<Void, Never>?

    private struct Row: Identifiable { let node: BackupTreeNode; let depth: Int; var id: String { node.id } }

    @State private var query = ""
    @State private var mode = "All"

    private var rows: [Row] {
        guard let tree else { return [] }
        var result: [Row] = []
        func walk(_ node: BackupTreeNode, _ depth: Int) {
            result.append(Row(node: node, depth: depth))
            guard expanded.contains(node.id) else { return }
            (node.fixedChildren ?? loaded[node.id] ?? []).forEach { walk($0, depth + 1) }
        }
        walk(tree, 0)
        return result.filter { row in
            let node = row.node
            guard query.isEmpty || node.name.localizedCaseInsensitiveContains(query) else { return false }
            switch mode {
            case "Excluded": return node.coverage == .excluded || node.coverage == .notBackedUp
            case "Pending": return node.coverage == .waiting || node.inherits == .waiting
            default: return true
            }
        }
    }

    private var latest: Snapshot? { model.repoError == nil ? model.localSnapshot : nil }

    var body: some View {
        List {
            CoverageCheck(snapshot: latest, rules: rules).id(latest?.id)
            Section {
                ForEach(rows) { row in
                    CoverageRow(node: row.node, depth: row.depth,
                                isExpanded: expanded.contains(row.node.id),
                                isLoading: loading.contains(row.node.id),
                                isEmpty: loaded[row.node.id]?.isEmpty == true,
                                highlight: highlight(of: row.node)) { toggle(row.node) }
                }
            } header: {
                CoverageHeader(tree: tree, latest: latest, runningSince: model.isBackingUp ? model.runStartedAt : nil)
                    .textCase(nil)
            }
            ExclusionsSection(groups: exclusions, counted: exclusionsCounted, loaded: exclusionsLoaded,
                              truncated: exclusionsTruncated, highlightsIncomplete: highlightsIncomplete,
                              unreadable: rules.unreadablePatterns,
                              selected: $selectedExclusion, edit: { editingSettings = true })
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
        .task(id: latest?.id) { await rebuild() }
        .task { await loadExclusions() }
        .onDisappear { exclusionsTask?.cancel() }
        .sheet(isPresented: $editingSettings, onDismiss: { Task { await rebuild(); await loadExclusions() } }) {
            SettingsEditor(expandSkipRules: true).environment(model)
        }
        .navigationTitle("Coverage")
        .searchable(text: $query, prompt: "Filter expanded folders")
        .toolbar {
            Picker("Show", selection: $mode) {
                ForEach(["All", "Excluded", "Pending"], id: \.self) { Text($0) }
            }
        }
    }

    /// Rows the selected exclusion block skips (or that sit inside a folder it skips), and the
    /// folders above something it skips. Read from the sets the counting walk collected, so drawing
    /// never touches the disk. A folder marked with CACHEDIR.TAG, and everything inside it, is not
    /// in the sets.
    private func highlight(of node: BackupTreeNode) -> RowHighlight? {
        guard let selected = selectedExclusion else { return nil }
        if let children = node.fixedChildren, node.url == nil {
            // A virtual group (hidden files and folders) holds its children's highlights.
            return children.contains { highlight(of: $0) != nil } ? .contains : nil
        }
        guard let url = node.url else { return nil }
        return RowHighlight.of(key: ExcludeRules.highlightKey(url.path(percentEncoded: false)),
                               skipped: highlightSkipped[selected], holders: highlightHolders[selected])
    }

    private func loadExclusions() async {
        // One walk at a time: a newer call cancels the older one, and a cancelled walk writes nothing.
        exclusionsTask?.cancel()
        let task = Task { await runExclusionLoad() }
        exclusionsTask = task
        await task.value
    }

    private func runExclusionLoad() async {
        let loadedRules = ExcludeRules.load()
        rules = loadedRules
        let loadedGroups = loadedRules.groups
        // The blocks are known as soon as the file is read: show them at once with "counting…".
        if exclusionsLoaded, loadedGroups.map({ [$0.reason] + $0.patterns }) != exclusions.map({ [$0.reason] + $0.patterns }) {
            // The blocks changed, so the old selection and the sets collected for them no longer fit.
            selectedExclusion = nil
            highlightSkipped = [:]
            highlightHolders = [:]
            highlightsIncomplete = false
        }
        exclusions = loadedGroups
        exclusionsLoaded = true
        exclusionsCounted = false
        let configured = Self.configuredFolders()
        let roots = configured.contains(".") ? [Paths.home] : configured.map { Paths.home.appending(path: $0) }
        // The walk is synchronous and can take seconds on a large home folder: keep it off the main thread,
        // but let cancelling this task stop it.
        let worker = Task.detached(priority: .utility) { ExclusionCounter.count(rules: loadedRules, roots: roots) }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled else { return }
        for index in exclusions.indices { exclusions[index].matches = result.counts[exclusions[index].id] ?? 0 }
        exclusionsTruncated = result.truncated
        highlightSkipped = result.skipped
        highlightHolders = result.holders
        highlightsIncomplete = result.pathsTruncated
        exclusionsCounted = true
        if SnapshotRunner.outputDirectory != nil && CommandLine.arguments.contains("--portfolio") {
            selectedExclusion = exclusions.first { ($0.matches ?? 0) > 0 }?.id
        }
    }

    private func toggle(_ node: BackupTreeNode) {
        if expanded.contains(node.id) {
            withAnimation(.snappy(duration: 0.2)) { _ = expanded.remove(node.id) }
            return
        }
        withAnimation(.snappy(duration: 0.2)) { _ = expanded.insert(node.id) }
        guard node.fixedChildren == nil, loaded[node.id] == nil, node.url != nil else { return }
        loading.insert(node.id)
        Task {
            let children = await Task.detached { BackupTreeNode.loadChildren(of: node) }.value
            loaded[node.id] = children
            loading.remove(node.id)
        }
    }

    private func rebuild() async {
        let configured = Self.configuredFolders()
        let snapshotPaths = latest.map { Set($0.paths) }
        let rebuilt = await Task.detached { BackupTreeNode.build(configured: configured, snapshotPaths: snapshotPaths) }.value
        guard !Task.isCancelled else { return }
        tree = rebuilt
        loaded = [:]   // coverage may have changed: reload whatever is open, top down
        guard let tree else { return }
        var queue = tree.fixedChildren ?? []
        while !queue.isEmpty {
            let node = queue.removeFirst()
            guard expanded.contains(node.id) else { continue }
            let children: [BackupTreeNode]
            if let fixed = node.fixedChildren {
                children = fixed
            } else {
                children = await Task.detached { BackupTreeNode.loadChildren(of: node) }.value
                loaded[node.id] = children
            }
            queue.append(contentsOf: children)
        }
    }

    /// The shared folder list the backup script reads ("." is the whole home folder).
    static func configuredFolders() -> [String] {
        ((try? String(contentsOf: Paths.backupPathsFile, encoding: .utf8)) ?? "")
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }
}

/// Summary chips (count + icon, doubling as the legend), the latest snapshot, and a note only
/// when folders are waiting.
private struct CoverageHeader: View {
    let tree: BackupTreeNode?
    let latest: Snapshot?
    let runningSince: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let tree {
                HStack(spacing: 8) {
                    chip(.backedUp, tree.count(.backedUp), "included")
                    chip(.waiting, tree.count(.waiting), latest == nil ? "unverified" : "pending")
                    chip(.partial, tree.count(.partial), "with exclusions")
                    chip(.mirrored, tree.count(.mirrored), "config mirror")
                    chip(.excluded, tree.count(.excluded), "skipped")
                    chip(.notBackedUp, tree.count(.notBackedUp), "not backed up")
                }
            }
            if let latest {
                Label("Latest snapshot \(latest.shortID) · \(Format.clock(latest.time)) (\(Format.relative(latest.time).lowercased()))",
                      systemImage: "camera.aperture")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if latest == nil { Text("No confirmed snapshot for this Mac. Coverage is unverified.").foregroundStyle(.secondary) }
            if latest != nil, let tree, tree.count(.waiting) > 0 {
                Label(waitingText(tree.count(.waiting)), systemImage: "clock")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private func chip(_ coverage: BackupTreeNode.Coverage, _ count: Int, _ label: String) -> some View {
        if count > 0 {
            HStack(spacing: 5) {
                Image(systemName: coverage.folderSymbol).foregroundStyle(coverage.tint)
                Text("\(count)").font(.callout.weight(.semibold)).monospacedDigit()
                Text(label).font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(.quaternary.opacity(0.5), in: .capsule)
        }
    }

    private func waitingText(_ count: Int) -> String {
        let folders = "\(count) folder\(count == 1 ? "" : "s")"
        if let runningSince { return "\(folders) join the backup when the run that started at \(Format.clock(runningSince)) finishes." }
        return "\(folders) join the backup with the next run."
    }
}

/// One outline row: fixed indent, a fixed-width chevron column centered on the row, status icon,
/// name, optional detail, and a trailing tag only where status changes.
private struct CoverageRow: View {
    let node: BackupTreeNode
    let depth: Int
    let isExpanded: Bool
    let isLoading: Bool
    let isEmpty: Bool
    var highlight: RowHighlight?
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: CGFloat(depth) * 18, height: 1)
            Group {
                if isLoading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .opacity(node.isExpandable && !(isExpanded && isEmpty) ? 1 : 0)
                }
            }
            .frame(width: 14, height: 14)
            Image(systemName: node.isFile ? "doc" : node.coverage.folderSymbol)
                .foregroundStyle(node.coverage.tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name).foregroundStyle(node.coverage == .notBackedUp || node.coverage == .excluded ? .secondary : .primary)
                if let detail = node.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(detail)
                }
            }
            Spacer(minLength: 12)
            if node.changesFromParent, let tag = node.coverage.tag {
                Text(tag).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .background(highlight == .skipped ? Color.accentColor.opacity(0.22) : (highlight == .contains ? Color.accentColor.opacity(0.12) : Color.clear),
                    in: .rect(cornerRadius: 4))
        .contentShape(Rectangle())
        .onTapGesture { if node.isExpandable { toggle() } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(node.isExpandable ? .isButton : [])
        .accessibilityAddTraits(highlight == .skipped ? .isSelected : [])
        .accessibilityValue(highlight == .skipped ? "skipped by the selected block"
                            : (highlight == .contains ? "contains items the selected block skips" : ""))
    }
}

/// The backup's skip rules, as restic-data-backup applies them: folders a build tool marked with
/// CACHEDIR.TAG (--exclude-caches), and the patterns in the excludes file, matched the way
/// restic's filter package matches them. `$HOME` is expanded. A pattern matches a path and
/// everything inside it. `**` spans any number of folders. A pattern without a leading `/` can
/// start at any depth. A later `!pattern` puts back what an earlier one skipped.
struct ExcludeRules: Sendable {
    struct Rule: Sendable {
        /// Path components; "/" first when anchored at the root, "**" kept as is.
        let parts: [String]
        let negated: Bool
        /// Shown in Coverage for what this rule skips.
        let reason: String
        /// The pattern as written, with the home folder back as ~ (for the Exclusions list).
        var pattern = ""
        /// Which run of lines (between blank lines) the rule was written in, and whether it had a
        /// "# Skipped:" reason. The Exclusions list groups unlabeled rules by this run.
        var block = 0
        var labeled = false
        /// restic checks every pattern before it starts and refuses to run with a malformed one.
        var invalid = false
    }

    let rules: [Rule]

    static let defaultReason = "Listed in the excludes file"
    static let cacheReason = "Marked by its build tool (CACHEDIR.TAG); rebuilt from the project's files"

    init(rules: [Rule]) { self.rules = rules }

    /// Parses an excludes file. A "# Skipped: <reason>" comment line gives the reason for the
    /// patterns below it, up to the next blank line.
    init(text: String, home: String) {
        var home = home
        if home.count > 1, home.hasSuffix("/") { home.removeLast() }
        var reason: String?
        var block = 0
        var rules: [Rule] = []
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { reason = nil; block += 1; continue }
            if line.hasPrefix("#") {
                let comment = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                if comment.hasPrefix("Skipped:") {
                    reason = String(comment.dropFirst("Skipped:".count)).trimmingCharacters(in: .whitespaces)
                }
                continue
            }
            let negated = line.hasPrefix("!")
            let written = String(negated ? line.dropFirst() : line[...])
            let pattern = (written
                .replacingOccurrences(of: "${HOME}", with: home)
                .replacingOccurrences(of: "$HOME", with: home))
            let parts = Self.split(pattern)
            guard !parts.isEmpty else { continue }
            rules.append(Rule(parts: parts, negated: negated, reason: reason.map(Self.sentence) ?? Self.defaultReason,
                              pattern: written.hasPrefix("$HOME/") ? "~" + written.dropFirst(5) : (written.hasPrefix("${HOME}/") ? "~" + written.dropFirst(7) : written),
                              block: block, labeled: reason != nil,
                              invalid: parts.contains { $0 != "/" && GoPathMatch.match(Array($0.utf8)[...], Array($0.utf8)[...]) == nil }))
        }
        self.rules = rules
    }

    static func load(home: URL = Paths.home) -> ExcludeRules {
        ExcludeRules(text: (try? String(contentsOf: Paths.excludesFile, encoding: .utf8)) ?? "",
                     home: home.path(percentEncoded: false))
    }

    /// Why the backup skips this item, or nil if it does not.
    func reason(for url: URL, isDirectory: Bool = true) -> String? {
        let path = url.path(percentEncoded: false)
        if isDirectory, Self.hasCacheTag(path) { return Self.cacheReason }
        // The last rule that matches decides, the same rule the Exclusions section counts and
        // highlights by (see decidingRule).
        guard let index = decidingRule(forPath: path) else { return nil }
        return rules[index].reason
    }

    /// Whether a rule for a specific place (no `**`) skips something inside this folder, which then
    /// has exclusions. Names skipped at any depth (node_modules and the like) do not
    /// count, or every folder would have exclusions.
    func skipsSomethingInside(_ url: URL) -> Bool {
        // Same rules as the row's "Excludes:" sub-line, so a folder is "Has exclusions" only when
        // one of them is listed, and only when the rule's target exists on disk.
        !ruleIndexesInside(url).isEmpty
    }

    /// The plain-words reasons of the blocks that skip something inside this folder: the same rules
    /// `skipsSomethingInside` looks at, in file order and without repeats.
    /// Patterns restic refuses to run with, as written ("!" lines keep their "!").
    var unreadablePatterns: [String] {
        rules.filter(\.invalid).map { ($0.negated ? "!" : "") + $0.pattern }
    }

    func rulesInside(_ url: URL) -> [String] {
        var seen = Set<String>()
        return ruleIndexesInside(url).compactMap {
            // The block's plain-words reason, cut at its first comma or parenthesis.
            let label = ExcludeRules.shortReason(rules[$0].reason)
            return seen.insert(label).inserted ? label : nil
        }
    }

    /// Indexes of the rules that skip something inside this folder (see `skipsSomethingInside`).
    func ruleIndexesInside(_ url: URL) -> [Int] {
        let parts = ExcludeRules.canonicalParts(Self.split(url.path(percentEncoded: false)))
        return rules.indices.filter { index in
            let rule = rules[index]
            let pattern = ExcludeRules.canonicalParts(rule.parts)
            return !rule.negated && pattern.first == "/" && !pattern.contains("**") && pattern.count > parts.count
                && Self.match(Array(pattern.prefix(parts.count)), parts)
                && hitsSomething(index, below: parts)
        }
    }

    /// Whether the rule skips something on disk strictly inside `folder` (a later "!" line may put
    /// it back). Walks down from the folder, one pattern part at a time, so wildcards anywhere in
    /// the pattern are expanded, and nothing outside the folder is considered.
    private func hitsSomething(_ index: Int, below folder: [String]) -> Bool {
        let pattern = ExcludeRules.canonicalParts(rules[index].parts)
        let remaining = Array(pattern[folder.count...])
        let start = "/" + folder.dropFirst().joined(separator: "/")
        return reaches(start, remaining, rule: index)
    }

    private func reaches(_ path: String, _ remaining: [String], rule index: Int) -> Bool {
        guard let part = remaining.first else {
            guard let decided = decidingRule(forPath: path) else { return false }
            return decided == index
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return false }
        let rest = Array(remaining.dropFirst())
        return names.contains { name in
            let child = (path == "/" ? "" : path) + "/" + name
            guard Self.part(part, matches: name) else { return false }
            // restic does not follow a symlink inside the backup, so neither does this check.
            if !rest.isEmpty {
                if (try? FileManager.default.destinationOfSymbolicLink(atPath: child)) != nil { return false }
                // The counter never enters a folder that is skipped whole, so a rule below it hits nothing.
                if Self.hasCacheTag(child) || decidingRule(forPath: child) != nil { return false }
            }
            return reaches(child, rest, rule: index)
        }
    }

    /// restic --exclude-caches: a CACHEDIR.TAG file that starts with the standard signature.
    static func hasCacheTag(_ folder: String) -> Bool {
        let signature = Data("Signature: 8a477f597d28d172789f06886806bc55".utf8)
        guard let handle = FileHandle(forReadingAtPath: (folder as NSString).appendingPathComponent("CACHEDIR.TAG")) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: signature.count)) == signature
    }

    // MARK: restic's matcher (internal/filter/filter.go, v0.19)

    /// Path components, cleaned the way Go's `filepath.Clean` does before restic splits a pattern:
    /// empty and "." components go, and ".." removes the component before it.
    static func split(_ path: String) -> [String] {
        let rooted = path.hasPrefix("/")
        var parts: [String] = []
        for part in path.split(separator: "/").map(String.init) where part != "." {
            if part == "..", let last = parts.last, last != ".." { parts.removeLast(); continue }
            if part == "..", rooted { continue }
            parts.append(part)
        }
        return rooted ? ["/"] + parts : parts
    }

    /// restic's `match`: an anchored pattern compares from the root, an unanchored one at any
    /// offset; either matches when it covers a leading run of the path's components. `**` stands
    /// for any number of components. Works on slices, so no arrays are built along the way.
    static func match(_ pattern: [String], _ path: [String]) -> Bool {
        match(pattern[...], path[...])
    }

    static func match(_ pattern: ArraySlice<String>, _ path: ArraySlice<String>) -> Bool {
        var doubleStars = 0
        for part in pattern where part == "**" { doubleStars += 1 }
        if doubleStars > 1 {
            // restic expands the first ** to at most len(path) - len(pattern) + 1 components (the
            // length still counts the other **). Keep that bound so rare shapes agree with restic.
            let wildcard = pattern.firstIndex(of: "**")!
            let prefix = Array(pattern[..<wildcard]), suffix = Array(pattern[pattern.index(after: wildcard)...])
            var stars = 0
            while stars <= path.count - pattern.count + 1 {
                if match((prefix + Array(repeating: "*", count: stars) + suffix)[...], path) { return true }
                stars += 1
            }
            return false
        }
        if pattern.contains("**") {
            var minOffset = 0
            if pattern.first != "/", path.first == "/" { minOffset = 1 }
            for offset in minOffset...path.count where matchesFrom(pattern, pattern.startIndex, path, offset) {
                return true
            }
            return false
        }
        if pattern.isEmpty { return path.isEmpty }
        guard pattern.count <= path.count else { return false }
        var minOffset = 0, maxOffset = path.count - pattern.count
        if pattern.first == "/" { maxOffset = 0 } else if path.first == "/" { minOffset = 1 }
        guard maxOffset >= minOffset else { return false }
        for offset in stride(from: maxOffset, through: minOffset, by: -1)
        where pattern.indices.allSatisfy({ part(pattern[$0], matches: path[offset + $0]) }) {
            return true
        }
        return false
    }

    /// Whether the rest of `pattern` (which may hold `**`) matches a leading run of `path` starting
    /// at `j`. `**` stands for any number of components, including none.
    private static func matchesFrom(_ pattern: ArraySlice<String>, _ i: Int, _ path: ArraySlice<String>, _ j: Int) -> Bool {
        if i == pattern.endIndex { return true }
        // The common shape "…/**/name": the name only has to appear somewhere from here on.
        if pattern[i] == "**", i + 2 == pattern.endIndex {
            let last = pattern[i + 1]
            var k = j
            while k < path.endIndex {
                if part(last, matches: path[k]) { return true }
                k += 1
            }
            return false
        }
        if pattern[i] == "**" {
            var k = j
            while true {
                if matchesFrom(pattern, i + 1, path, k) { return true }
                if k == path.endIndex { return false }
                k += 1
            }
        }
        guard j < path.endIndex, part(pattern[i], matches: path[j]) else { return false }
        return matchesFrom(pattern, i + 1, path, j + 1)
    }

    /// One path component against one pattern component, the way restic compares them: a name with
    /// no wildcard character is compared byte for byte, anything else goes through Go's
    /// `filepath.Match` (see GoPathMatch).
    @inline(__always) static func part(_ pattern: String, matches name: String) -> Bool {
        if !pattern.utf8.contains(where: { $0 == 42 || $0 == 63 || $0 == 91 || $0 == 92 || $0 == 93 }) {
            return pattern.utf8.elementsEqual(name.utf8)
        }
        return GoPathMatch.matches(pattern, name)
    }

    /// "cache, rebuilt automatically" -> "Cache, rebuilt automatically"; "macOS data" stays as is.
    static func sentence(_ text: String) -> String {
        let firstWord = text.prefix { $0 != " " }
        guard !firstWord.dropFirst().contains(where: \.isUppercase) else { return text }
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// The "Exclusions" section under the Coverage tree: every block of the excludes file in plain
/// words, with how many folders or files it skips. The button at the right of a block highlights the matching rows.
private struct ExclusionsSection: View {
    @Environment(BackupModel.self) private var model
    @State private var showUnused = false
    let groups: [ExclusionGroup]
    let counted: Bool
    let loaded: Bool
    let truncated: Bool
    let highlightsIncomplete: Bool
    /// Every pattern restic cannot read, "!" lines included (those have no row of their own).
    let unreadable: [String]
    @Binding var selected: Int?
    let edit: () -> Void

    var body: some View {
        Section {
            if !loaded {
                Text("Reading the excludes file…").foregroundStyle(.secondary)
            } else if groups.isEmpty {
                Text("No skip rules in the excludes file. Folders a build tool marked as a cache (CACHEDIR.TAG) are still skipped.")
                    .foregroundStyle(.secondary)
            } else {
                if counted && !truncated && groups.contains(where: { $0.matches == 0 }) {
                    Toggle("Show rules with no matches", isOn: $showUnused)
                }
                ForEach(groups.filter { showUnused || !counted || truncated || $0.matches != 0 || !$0.invalidPatterns.isEmpty }) { group in
                    DisclosureGroup {
                        ForEach(group.patterns, id: \.self) { pattern in
                            if group.invalidPatterns.contains(pattern) {
                                Label { Text(pattern).font(.callout.monospaced()).textSelection(.enabled) } icon: {
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                }
                                .help("restic cannot read this pattern and stops with an error")
                                .accessibilityLabel("\(pattern), a pattern restic cannot read")
                            } else {
                                Text(pattern).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    } label: {
                        HStack {
                            HStack {
                                Text(group.reason)
                                Spacer(minLength: 12)
                                Text(countText(group)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                            }
                            Spacer(minLength: 8)
                            Button {
                                selected = selected == group.id ? nil : group.id
                            } label: {
                                Image(systemName: selected == group.id ? "scope" : "smallcircle.filled.circle")
                                    .foregroundStyle(selected == group.id ? Color.accentColor : Color.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(selected == group.id ? "Stop highlighting the rows this block skips" : "Highlight the rows this block skips")
                            .accessibilityLabel(selected == group.id ? "Stop highlighting" : "Highlight matching rows")
                        }
                    }
                    .listRowBackground(selected == group.id ? Color.accentColor.opacity(0.18) : nil)
                    .accessibilityAddTraits(selected == group.id ? .isSelected : [])
                }
            }
        } header: {
            HStack {
                Text("Exclusions")
                Spacer()
                if selected != nil {
                    Button("Clear highlight") { selected = nil }.buttonStyle(.link)
                }
                Button("Edit…", action: edit).buttonStyle(.link)
                    .disabled(model.settingsBusy)
                    .help(model.settingsBusy ? "Wait for the current job to finish before editing." : "Edit skip rules")
                    .help("Open Edit Settings at the skip rules")
            }
            .textCase(nil)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if !unreadable.isEmpty {
                    Label("restic stops on a pattern it cannot read, so a backup fails until it is fixed. Use Edit… to correct: \(unreadable.joined(separator: ", "))",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
                if truncated {
                    Text("The home folder is very large, so the counts stopped early and are lower than the real numbers.")
                }
                if highlightsIncomplete {
                    Text("Some blocks skip very many items, so their highlight does not show every one.")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func countText(_ group: ExclusionGroup) -> String {
        guard counted, let matches = group.matches else { return "counting…" }
        return "\(matches) item\(matches == 1 ? "" : "s")"
    }
}
