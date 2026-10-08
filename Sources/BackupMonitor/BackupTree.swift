import SwiftUI

/// The home folder as a tree, each item marked with how (or whether) it is backed up.
///
/// Truth comes from three places: the shared folder list (`~/.config/restic-data/backup-paths`,
/// also read by the backup script) says what *should* be backed up, the latest snapshot's
/// paths say what *is*, and the config mirror folder in ~/data holds the hidden files that were
/// copied. A folder in the list but not yet in a snapshot is "waiting".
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

    var isExpandable: Bool { fixedChildren != nil || (url != nil && !isFile) }

    // MARK: Top level

    static func build(configured: [String], snapshotPaths: Set<String>?,
                      home homeURL: URL = Paths.home, mirror: URL = mirrorHome) -> BackupTreeNode {
        var home = homeURL.path(percentEncoded: false)
        if home.hasSuffix("/") { home.removeLast() }
        func status(of name: String) -> Coverage {
            guard configured.contains(name) else { return .notBackedUp }
            guard let snapshotPaths else { return .backedUp }   // repository not read yet
            return snapshotPaths.contains("\(home)/\(name)") ? .backedUp : .waiting
        }

        var children: [BackupTreeNode] = entries(in: homeURL, includeHidden: false).map { entry in
            let url = homeURL.appending(path: entry.name)
            if entry.name == "Library" {
                return BackupTreeNode(id: "home/Library", name: entry.name, detail: "Fonts and launch agents are copied via the config mirror",
                                      coverage: .partial, url: url)
            }
            var node = BackupTreeNode(id: "home/\(entry.name)", name: entry.name, coverage: status(of: entry.name),
                                      url: url, isFile: !entry.isDirectory)
            if entry.name == "data" { node.detail = "Everything else in your data folder" }
            return node
        }
        children.append(hiddenItems(in: homeURL, mirror: mirror, configured: configured, status: status))

        var root = BackupTreeNode(id: "home", name: homeURL.lastPathComponent, detail: home, coverage: .home,
                                  fixedChildren: children)
        root.markChanges(parent: .home)
        return root
    }

    /// The mirror's copy of home. Top-level names there have no leading dot (see Paths.mirrorName).
    nonisolated static let mirrorHome = Paths.configMirror.appending(path: "home")

    /// Every hidden file and folder in the home folder, plus the Brewfile. The backup's folder list
    /// leaves them out; the config mirror copies some (shell, app settings, Claude setup, scripts)
    /// into ~/data each hour, and the mirror folder holds exactly what was copied.
    private static func hiddenItems(in home: URL, mirror: URL, configured: [String],
                                    status: (String) -> Coverage) -> BackupTreeNode {
        var nodes = entries(in: home, includeHidden: true).filter { $0.name.hasPrefix(".") }.map { entry in
            let id = "home/.hidden/\(entry.name)", url = home.appending(path: entry.name)
            if configured.contains(entry.name) {
                return BackupTreeNode(id: id, name: entry.name, coverage: status(entry.name), url: url, isFile: !entry.isDirectory)
            }
            let copyName = Paths.mirrorName(entry.name)
            guard !Paths.mirrorReserved.contains(copyName.lowercased()) else {   // that name belongs to something else
                return BackupTreeNode(id: id, name: entry.name, coverage: .notBackedUp, url: url, isFile: !entry.isDirectory)
            }
            return mirrorNode(entry, id: id, url: url, copy: mirror.appending(path: copyName))
        }
        let partly = nodes.filter { $0.coverage == .partial }.count
        let copied = nodes.filter { $0.coverage == .mirrored }.count + partly
        let skipped = nodes.filter { $0.coverage == .notBackedUp }.count
        let direct = nodes.count - copied - skipped   // in the backup's own folder list
        let brewfile = itemType(mirror.deletingLastPathComponent().appending(path: "Brewfile")) != nil
        nodes.append(BackupTreeNode(id: "home/.hidden/Brewfile", name: "Brewfile",
                                    detail: brewfile ? "Every Homebrew app and tool, regenerated each hour"
                                                     : "Not written yet: the config mirror's brew bundle dump hasn't succeeded",
                                    coverage: brewfile ? .mirrored : .notBackedUp, isFile: true))
        let gaps = skipped + partly + (brewfile ? 0 : 1)
        var group = BackupTreeNode(id: "home/.hidden", name: "Hidden files and folders",
                                   detail: "\(copied) copied into ~/data each hour" + (partly > 0 ? " (\(partly) in part)" : "")
                                       + (direct > 0 ? ", \(direct) backed up directly" : "") + ", \(skipped) not backed up",
                                   coverage: copied + direct == 0 ? .notBackedUp : gaps > 0 ? .partial : copied > 0 ? .mirrored : .backedUp,
                                   fixedChildren: nodes)
        group.tagsEveryChild = true
        return group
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

    /// The contents of a real folder, inheriting the folder's coverage. Inside ~/Library only the
    /// mirrored folders are covered; everything else there is not backed up. Inside backed-up
    /// folders, rebuildable folders the backup skips are marked as such. Inside a hidden folder
    /// the config mirror copied, each item is compared with the mirror.
    static func loadChildren(of node: BackupTreeNode) -> [BackupTreeNode] {
        guard let url = node.url else { return [] }
        if let mirror = node.mirrorURL {
            return entries(in: url, includeHidden: true).map { entry in
                var child = mirrorNode(entry, id: "\(node.id)/\(entry.name)", url: url.appending(path: entry.name),
                                       copy: mirror.appending(path: entry.name))   // below the top level, names keep their dots
                child.changesFromParent = node.coverage == .partial ? child.coverage != .notBackedUp : child.coverage != node.coverage
                return child
            }
        }
        let insideLibrary = node.id == "home/Library"
        let rules = ExcludeRules.load()
        return entries(in: url, includeHidden: true).map { entry in
            var coverage = node.coverage
            var detail: String?
            let childURL = url.appending(path: entry.name)
            if insideLibrary { coverage = ["Fonts", "LaunchAgents"].contains(entry.name) ? .mirrored : .notBackedUp }
            if entry.isDirectory, coverage == .backedUp || coverage == .waiting,
               let reason = rules.reason(for: childURL) {
                coverage = .excluded
                detail = reason
            }
            var child = BackupTreeNode(id: "\(node.id)/\(entry.name)", name: entry.name, detail: detail, coverage: coverage,
                                       url: childURL, isFile: !entry.isDirectory)
            // Inside a partly backed-up folder, only the covered items need a tag; gray icons say the rest.
            child.changesFromParent = node.coverage == .partial ? coverage != .notBackedUp : coverage != node.coverage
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
        case .partial: .purple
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
        case .partial: "Partly backed up"
        case .mirrored: "Via config mirror"
        case .notBackedUp: "Not backed up"
        case .excluded: "Skipped: rebuildable"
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
        _expanded = State(initialValue: initialExpanded)
    }
    @State private var loaded: [String: [BackupTreeNode]] = [:]
    @State private var loading: Set<String> = []

    private struct Row: Identifiable { let node: BackupTreeNode; let depth: Int; var id: String { node.id } }

    private var rows: [Row] {
        guard let tree else { return [] }
        var result: [Row] = []
        func walk(_ node: BackupTreeNode, _ depth: Int) {
            result.append(Row(node: node, depth: depth))
            guard expanded.contains(node.id) else { return }
            (node.fixedChildren ?? loaded[node.id] ?? []).forEach { walk($0, depth + 1) }
        }
        walk(tree, 0)
        return result
    }

    private var latest: Snapshot? { model.snapshots.first }

    var body: some View {
        List {
            Section {
                ForEach(rows) { row in
                    CoverageRow(node: row.node, depth: row.depth,
                                isExpanded: expanded.contains(row.node.id),
                                isLoading: loading.contains(row.node.id),
                                isEmpty: loaded[row.node.id]?.isEmpty == true) { toggle(row.node) }
                }
            } header: {
                CoverageHeader(tree: tree, latest: latest, runningSince: model.isBackingUp ? model.runStartedAt : nil)
                    .textCase(nil)
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
        .task(id: latest?.id) { await rebuild() }
        .navigationTitle("Coverage")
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
        tree = await Task.detached { BackupTreeNode.build(configured: configured, snapshotPaths: snapshotPaths) }.value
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

    /// The shared folder list the backup script reads.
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
                    chip(.backedUp, tree.count(.backedUp), "backed up")
                    chip(.waiting, tree.count(.waiting), "waiting for first backup")
                    chip(.partial, tree.count(.partial), "partly backed up")
                    chip(.mirrored, tree.count(.mirrored), "config mirror")
                    chip(.notBackedUp, tree.count(.notBackedUp), "not backed up")
                }
            }
            if let latest {
                Label("Latest snapshot \(latest.shortID) · \(Format.clock(latest.time)) (\(Format.relative(latest.time).lowercased()))",
                      systemImage: "camera.aperture")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let tree, tree.count(.waiting) > 0 {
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
        return "\(folders) join the backup with the next hourly run."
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
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            if node.changesFromParent, let tag = node.coverage.tag {
                Text(tag).font(.caption).foregroundStyle(node.coverage == .partial ? .purple : .secondary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { if node.isExpandable { toggle() } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(node.isExpandable ? .isButton : [])
    }
}

/// The backup's skip rules, as restic-data-backup applies them: folders a build tool marked with
/// CACHEDIR.TAG (--exclude-caches), and `$HOME/<folder>/**/<name>` lines in the excludes file.
struct ExcludeRules: Sendable {
    let named: [(root: String, name: String)]

    static func load() -> ExcludeRules {
        let home = (Paths.home.path(percentEncoded: false) as NSString).standardizingPath
        let lines = ((try? String(contentsOf: Paths.excludesFile, encoding: .utf8)) ?? "").split(separator: "\n")
        let named = lines.compactMap { raw -> (String, String)? in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let split = line.range(of: "/**/") else { return nil }
            let root = String(line[..<split.lowerBound]).replacingOccurrences(of: "$HOME", with: home)
            return (root, String(line[split.upperBound...]))
        }
        return ExcludeRules(named: named)
    }

    /// Why the backup skips this folder, or nil if it does not.
    func reason(for url: URL) -> String? {
        let path = (url.path(percentEncoded: false) as NSString).standardizingPath
        if FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent("CACHEDIR.TAG")) {
            return "Marked by its build tool (CACHEDIR.TAG); rebuilt from the project's files"
        }
        let name = (path as NSString).lastPathComponent
        if named.contains(where: { $0.name == name && path.hasPrefix($0.root + "/") }) {
            return "Tool output, rebuilt from the project's files (excludes file)"
        }
        return nil
    }
}
