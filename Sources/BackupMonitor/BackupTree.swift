import SwiftUI

/// The home folder as a tree, each item marked with how (or whether) it is backed up.
///
/// Truth comes from two places: the shared folder list (`~/.config/restic-data/backup-paths`,
/// also read by the backup script) says what *should* be backed up, and the latest snapshot's
/// paths say what *is*. A folder in the list but not yet in a snapshot is "waiting".
struct BackupTreeNode: Identifiable, Hashable {
    enum Coverage { case backedUp, waiting, mirrored, notBackedUp, home }

    let id: String
    let name: String
    let detail: String?
    let coverage: Coverage
    var children: [BackupTreeNode]?
    var isFile = false
    /// True when this node's coverage differs from its parent's: only these rows get a text tag.
    var changesFromParent = true

    // MARK: Building

    static func build(configured: [String], snapshotPaths: Set<String>?) -> BackupTreeNode {
        var home = Paths.home.path(percentEncoded: false)
        if home.hasSuffix("/") { home.removeLast() }
        func status(of name: String) -> Coverage {
            guard configured.contains(name) else { return .notBackedUp }
            guard let snapshotPaths else { return .backedUp }   // repository not read yet
            return snapshotPaths.contains("\(home)/\(name)") ? .backedUp : .waiting
        }

        var children: [BackupTreeNode] = visibleItems(in: Paths.home).map { name in
            let coverage = status(of: name)
            switch name {
            case "data":
                return BackupTreeNode(id: "home/data", name: name, detail: "Everything else in your data folder",
                                      coverage: coverage, children: dataChildren(coverage: coverage))
            case "Library":
                return BackupTreeNode(id: "home/Library", name: name, detail: "App caches and settings",
                                      coverage: .notBackedUp, children: [
                    BackupTreeNode(id: "home/Library/Fonts", name: "Fonts", detail: "Installed fonts", coverage: .mirrored,
                                   children: listing(mirrorHome.appending(path: "Library/Fonts"), id: "lib/Fonts", depth: 1)),
                    BackupTreeNode(id: "home/Library/LaunchAgents", name: "LaunchAgents", detail: "Scheduled jobs", coverage: .mirrored,
                                   children: listing(mirrorHome.appending(path: "Library/LaunchAgents"), id: "lib/LaunchAgents", depth: 1)),
                ])
            default:
                return BackupTreeNode(id: "home/\(name)", name: name, detail: nil, coverage: coverage)
            }
        }
        children.append(BackupTreeNode(id: "home/.config-files", name: "Hidden config files",
                                       detail: "Shell, app settings, Claude setup and scripts, copied into ~/data each hour",
                                       coverage: .mirrored, children: mirrorChildren()))

        var root = BackupTreeNode(id: "home", name: Paths.home.lastPathComponent, detail: home, coverage: .home, children: children)
        root.markChanges(parent: .home)
        return root
    }

    private static func dataChildren(coverage: Coverage) -> [BackupTreeNode] {
        visibleItems(in: Paths.home.appending(path: "data")).map { name in
            if name == "config-mirror" {
                return BackupTreeNode(id: "data/config-mirror", name: name, detail: nil, coverage: coverage, children: [
                    BackupTreeNode(id: "data/config-mirror/mirror", name: "devices/My Mac/live",
                                   detail: "The config mirror, refreshed before every backup", coverage: coverage)
                ])
            }
            return BackupTreeNode(id: "data/\(name)", name: name, detail: nil, coverage: coverage)
        }
    }

    nonisolated static let mirrorRoot = Paths.home.appending(path: "data/config-mirror/devices/My Mac/live")
    nonisolated static let mirrorHome = mirrorRoot.appending(path: "home")

    /// The mirror's hidden top-level items (three levels deep) plus the Brewfile.
    private static func mirrorChildren() -> [BackupTreeNode] {
        var nodes = listing(mirrorHome, id: "mirror", depth: 3).filter { $0.name.hasPrefix(".") }
        nodes.append(BackupTreeNode(id: "mirror/Brewfile", name: "Brewfile",
                                    detail: "Every Homebrew app and tool, regenerated each hour", coverage: .mirrored, isFile: true))
        return nodes
    }

    private static func visibleItems(in url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? [])
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func listing(_ url: URL, id: String, depth: Int) -> [BackupTreeNode] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? [])
            .filter { $0 != ".DS_Store" }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return names.map { name in
            let child = url.appending(path: name)
            var isDirectory: ObjCBool = false
            fm.fileExists(atPath: child.path(percentEncoded: false), isDirectory: &isDirectory)
            let kids = isDirectory.boolValue && depth > 1 ? listing(child, id: "\(id)/\(name)", depth: depth - 1) : nil
            return BackupTreeNode(id: "\(id)/\(name)", name: name, detail: nil, coverage: .mirrored,
                                  children: kids?.isEmpty == true ? nil : kids, isFile: !isDirectory.boolValue)
        }
    }

    private mutating func markChanges(parent: Coverage) {
        changesFromParent = coverage != parent
        guard var kids = children else { return }
        for index in kids.indices { kids[index].markChanges(parent: coverage) }
        children = kids
    }

    /// Top-level counts for the summary line.
    func count(_ coverage: Coverage) -> Int { (children ?? []).filter { $0.coverage == coverage }.count }
}

extension BackupTreeNode.Coverage {
    var tint: Color {
        switch self {
        case .backedUp: .green
        case .waiting: .orange
        case .mirrored: .blue
        case .notBackedUp: .secondary
        case .home: .primary
        }
    }

    var folderSymbol: String {
        switch self {
        case .home: "house.fill"
        case .notBackedUp: "folder"
        default: "folder.fill"
        }
    }

    var legend: String {
        switch self {
        case .backedUp: "Backed up hourly"
        case .waiting: "Waiting for first backup"
        case .mirrored: "Copied via config mirror"
        case .notBackedUp: "Not backed up"
        case .home: ""
        }
    }

    /// Text shown only where coverage changes; plain "backed up" never needs words.
    var tag: String? {
        switch self {
        case .mirrored: "Via config mirror"
        case .notBackedUp: "Not backed up"
        case .backedUp, .waiting, .home: nil   // waiting is explained once, in the header
        }
    }
}

// MARK: - View

/// Coverage: the home folder as an outline. Every row's icon shows its real status; text tags
/// appear only where status changes from the parent.
struct CoverageView: View {
    @Environment(BackupModel.self) private var model
    @State private var tree: BackupTreeNode?
    @State private var expanded: Set<String> = ["home"]

    private struct Row: Identifiable { let node: BackupTreeNode; let depth: Int; var id: String { node.id } }

    private var rows: [Row] {
        guard let tree else { return [] }
        var result: [Row] = []
        func walk(_ node: BackupTreeNode, _ depth: Int) {
            result.append(Row(node: node, depth: depth))
            if expanded.contains(node.id) { node.children?.forEach { walk($0, depth + 1) } }
        }
        walk(tree, 0)
        return result
    }

    private var latest: Snapshot? { model.snapshots.first }

    var body: some View {
        List {
            Section {
                ForEach(rows) { row in
                    CoverageRow(node: row.node, depth: row.depth, isExpanded: expanded.contains(row.node.id)) {
                        withAnimation(.snappy(duration: 0.2)) {
                            if expanded.contains(row.node.id) { expanded.remove(row.node.id) } else { expanded.insert(row.node.id) }
                        }
                    }
                }
            } header: {
                header.textCase(nil).padding(.bottom, 6)
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
        .task(id: latest?.id) { await rebuild() }
        .navigationTitle("Coverage")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let tree {
                Text(summary(tree)).font(.callout).foregroundStyle(.primary)
            }
            if let latest {
                Text("Latest snapshot \(latest.shortID), taken \(Format.relative(latest.time).lowercased()) (\(Format.clock(latest.time))).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let waitingNote {
                Text(waitingNote).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 16) {
                ForEach([BackupTreeNode.Coverage.backedUp, .waiting, .mirrored, .notBackedUp], id: \.self) { coverage in
                    Label {
                        Text(coverage.legend).foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: coverage.folderSymbol).foregroundStyle(coverage.tint)
                    }
                }
            }
            .font(.caption)
        }
    }

    private func summary(_ tree: BackupTreeNode) -> String {
        func folders(_ n: Int) -> String { "\(n) folder\(n == 1 ? "" : "s")" }
        var parts = ["\(folders(tree.count(.backedUp))) backed up hourly"]
        if tree.count(.waiting) > 0 { parts.append("\(folders(tree.count(.waiting))) waiting for their first backup") }
        parts.append("config files via the mirror")
        if tree.count(.notBackedUp) > 0 { parts.append("\(tree.count(.notBackedUp)) not backed up") }
        return parts.joined(separator: " · ")
    }

    /// Why folders are waiting, said once instead of on every row.
    private var waitingNote: String? {
        guard let tree, tree.count(.waiting) > 0 else { return nil }
        if model.isBackingUp, let start = model.runStartedAt {
            return "Orange folders are added to the backup but not in a finished snapshot yet. The backup running since \(Format.clock(start)) will include them."
        }
        return "Orange folders are added to the backup but not in a finished snapshot yet. The next hourly backup will include them."
    }

    private func rebuild() async {
        let configured = Self.configuredFolders()
        let snapshotPaths = latest.map { Set($0.paths) }
        tree = await Task.detached { BackupTreeNode.build(configured: configured, snapshotPaths: snapshotPaths) }.value
    }

    /// The shared folder list the backup script reads.
    static func configuredFolders() -> [String] {
        ((try? String(contentsOf: Paths.backupPathsFile, encoding: .utf8)) ?? "")
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }
}

/// One outline row: fixed indent, a fixed-width chevron column centered on the row, status icon,
/// name, optional detail, and a trailing tag only where status changes.
private struct CoverageRow: View {
    let node: BackupTreeNode
    let depth: Int
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: CGFloat(depth) * 18, height: 1)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 14, height: 14)
                .opacity(node.children == nil ? 0 : 1)
            Image(systemName: node.isFile ? "doc.fill" : node.coverage.folderSymbol)
                .foregroundStyle(node.coverage.tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name).foregroundStyle(node.coverage == .notBackedUp ? .secondary : .primary)
                if let detail = node.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            if node.changesFromParent, let tag = node.coverage.tag {
                Text(tag).font(.caption).foregroundStyle(node.coverage == .waiting ? .orange : .secondary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { if node.children != nil { toggle() } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(node.children == nil ? [] : .isButton)
    }
}
