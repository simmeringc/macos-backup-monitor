import SwiftUI

/// The home folder as a tree, each item marked with how (or whether) it is backed up.
///
/// Truth comes from two places: the shared folder list (`~/.config/restic-data/backup-paths`,
/// also read by the backup script) says what *should* be backed up, and the latest snapshot's
/// paths say what *is*. A folder in the list but not yet in a snapshot is "waiting".
/// Every real folder can be expanded; its contents are read from disk when it is opened.
struct BackupTreeNode: Identifiable, Hashable, Sendable {
    enum Coverage: Sendable { case backedUp, waiting, partial, mirrored, notBackedUp, excluded, home }

    let id: String
    let name: String
    var detail: String?
    let coverage: Coverage
    /// A real folder whose contents load when expanded.
    var url: URL?
    /// Children known up front (virtual groupings like "Hidden config files").
    var fixedChildren: [BackupTreeNode]?
    var isFile = false
    /// True when this node's coverage differs from its parent's: only these rows get a text tag.
    var changesFromParent = true

    var isExpandable: Bool { fixedChildren != nil || (url != nil && !isFile) }

    // MARK: Top level

    static func build(configured: [String], snapshotPaths: Set<String>?) -> BackupTreeNode {
        var home = Paths.home.path(percentEncoded: false)
        if home.hasSuffix("/") { home.removeLast() }
        func status(of name: String) -> Coverage {
            guard configured.contains(name) else { return .notBackedUp }
            guard let snapshotPaths else { return .backedUp }   // repository not read yet
            return snapshotPaths.contains("\(home)/\(name)") ? .backedUp : .waiting
        }

        var children: [BackupTreeNode] = entries(in: Paths.home, includeHidden: false).map { entry in
            let url = Paths.home.appending(path: entry.name)
            if entry.name == "Library" {
                return BackupTreeNode(id: "home/Library", name: entry.name, detail: "Fonts and launch agents are copied via the config mirror",
                                      coverage: .partial, url: url)
            }
            var node = BackupTreeNode(id: "home/\(entry.name)", name: entry.name, coverage: status(of: entry.name),
                                      url: url, isFile: !entry.isDirectory)
            if entry.name == "data" { node.detail = "Everything else in your data folder" }
            return node
        }
        children.append(BackupTreeNode(id: "home/.config-files", name: "Hidden config files",
                                       detail: "Shell, app settings, Claude setup and scripts, copied into ~/data each hour",
                                       coverage: .mirrored, fixedChildren: mirrorChildren()))

        var root = BackupTreeNode(id: "home", name: Paths.home.lastPathComponent, detail: home, coverage: .home,
                                  fixedChildren: children)
        root.markChanges(parent: .home)
        return root
    }

    nonisolated static let mirrorHome = Paths.home.appending(path: "data/config-mirror/devices/My Mac/live/home")

    /// The mirror's hidden items (what was actually copied) plus the Brewfile.
    private static func mirrorChildren() -> [BackupTreeNode] {
        var nodes = entries(in: mirrorHome, includeHidden: true).filter { $0.name.hasPrefix(".") }.map { entry in
            BackupTreeNode(id: "mirror/\(entry.name)", name: entry.name, coverage: .mirrored,
                           url: mirrorHome.appending(path: entry.name), isFile: !entry.isDirectory)
        }
        nodes.append(BackupTreeNode(id: "mirror/Brewfile", name: "Brewfile",
                                    detail: "Every Homebrew app and tool, regenerated each hour", coverage: .mirrored, isFile: true))
        return nodes
    }

    // MARK: Lazy children

    /// The contents of a real folder, inheriting the folder's coverage. Inside ~/Library only the
    /// mirrored folders are covered; everything else there is not backed up. Inside backed-up
    /// folders, rebuildable folders the backup skips are marked as such.
    static func loadChildren(of node: BackupTreeNode) -> [BackupTreeNode] {
        guard let url = node.url else { return [] }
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

    /// Folders first, then files, each sorted the way Finder sorts names.
    private static func entries(in url: URL, includeHidden: Bool) -> [Entry] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
        return names
            .filter { $0 != ".DS_Store" && $0 != ".localized" && (includeHidden || !$0.hasPrefix(".")) }
            .map { name -> Entry in
                var isDirectory: ObjCBool = false
                fm.fileExists(atPath: url.appending(path: name).path(percentEncoded: false), isDirectory: &isDirectory)
                return Entry(name: name, isDirectory: isDirectory.boolValue)
            }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    private mutating func markChanges(parent: Coverage) {
        changesFromParent = coverage != parent
        guard var kids = fixedChildren else { return }
        for index in kids.indices { kids[index].markChanges(parent: coverage) }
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
