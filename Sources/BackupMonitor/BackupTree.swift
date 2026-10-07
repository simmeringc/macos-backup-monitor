import SwiftUI

/// The home folder as a tree, each item marked with how (or whether) it is backed up.
/// Built from the real folder contents, so a new top-level folder shows up as not backed up.
struct BackupTreeNode: Identifiable, Hashable {
    enum Coverage { case backedUp, mirrored, notBackedUp, container }
    let id: String
    let name: String
    let detail: String?
    let coverage: Coverage
    var children: [BackupTreeNode]?
    var isFile = false
    /// True when this node's coverage differs from its parent's, so the UI marks it.
    var marked = true

    static let homeName = Paths.home.lastPathComponent

    /// Folders restic backs up directly (must match PATHS in restic-data-backup).
    static let backedUpFolders = ["data", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures",
                                  "Public", "Applications", "Backblaze", "Calibre Library", "ntws", "thinkorswim"]

    static func build() -> BackupTreeNode {
        let fm = FileManager.default
        let home = Paths.home
        let visible = ((try? fm.contentsOfDirectory(atPath: home.path(percentEncoded: false))) ?? [])
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        var children: [BackupTreeNode] = visible.map { name in
            if name == "data" { return dataNode() }
            if backedUpFolders.contains(name) {
                return BackupTreeNode(id: "home/\(name)", name: name, detail: nil, coverage: .backedUp)
            }
            if name == "Library" {
                return BackupTreeNode(id: "home/Library", name: name,
                                      detail: "App caches and settings. Fonts and launch agents go via the config mirror.",
                                      coverage: .notBackedUp, children: [
                    BackupTreeNode(id: "home/Library/Fonts", name: "Fonts", detail: "Installed fonts", coverage: .mirrored,
                                   children: listing(mirrorRoot.appending(path: "home/Library/Fonts"), id: "lib/Fonts", depth: 1)),
                    BackupTreeNode(id: "home/Library/LaunchAgents", name: "LaunchAgents", detail: "Scheduled jobs", coverage: .mirrored,
                                   children: listing(mirrorRoot.appending(path: "home/Library/LaunchAgents"), id: "lib/LaunchAgents", depth: 1)),
                ])
            }
            return BackupTreeNode(id: "home/\(name)", name: name, detail: nil, coverage: .notBackedUp)
        }
        children.append(BackupTreeNode(id: "home/.dotfiles", name: "Hidden config files",
                                       detail: "Copied into ~/data every hour, then backed up with it",
                                       coverage: .mirrored, children: mirrorNodes()))
        var root = BackupTreeNode(id: "home", name: homeName,
                                  detail: "\(home.path(percentEncoded: false)) · backed up every hour, except where marked",
                                  coverage: .container, children: children)
        root.markChanges(parent: .container)
        return root
    }

    /// Counts for the summary line: top-level items by coverage.
    var topLevelCounts: (backedUp: Int, mirrored: Int, notBackedUp: Int) {
        let kids = children ?? []
        return (kids.filter { $0.coverage == .backedUp }.count,
                kids.filter { $0.coverage == .mirrored }.count,
                kids.filter { $0.coverage == .notBackedUp }.count)
    }

    private mutating func markChanges(parent: Coverage) {
        marked = coverage != parent
        guard var kids = children else { return }
        for index in kids.indices { kids[index].markChanges(parent: coverage) }
        children = kids
    }

    nonisolated static let mirrorRoot = Paths.home.appending(path: "data/config-mirror/devices/My Mac/live")

    /// What the config mirror actually holds: its hidden top-level items, three levels deep, plus
    /// the Brewfile. Library items are shown under Library instead.
    private static func mirrorNodes() -> [BackupTreeNode] {
        var nodes = listing(mirrorRoot.appending(path: "home"), id: "mirror", depth: 3)
            .filter { $0.name.hasPrefix(".") }
        nodes.append(BackupTreeNode(id: "mirror/Brewfile", name: "Brewfile",
                                    detail: "Every Homebrew app and tool, regenerated each hour", coverage: .mirrored))
        return nodes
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
            let children = isDirectory.boolValue && depth > 1 ? listing(child, id: "\(id)/\(name)", depth: depth - 1) : nil
            return BackupTreeNode(id: "\(id)/\(name)", name: name, detail: nil, coverage: .mirrored,
                                  children: children?.isEmpty == true ? nil : children,
                                  isFile: !isDirectory.boolValue)
        }
    }

    private static func dataNode() -> BackupTreeNode {
        let data = Paths.home.appending(path: "data")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: data.path(percentEncoded: false))) ?? [])
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let children = names.map { name -> BackupTreeNode in
            if name == "config-mirror" {
                return BackupTreeNode(id: "data/config-mirror", name: name, detail: nil, coverage: .backedUp, children: [
                    BackupTreeNode(id: "data/config-mirror/live", name: "devices/My Mac/live",
                                   detail: "The config mirror, refreshed every hour before each backup", coverage: .mirrored)
                ])
            }
            return BackupTreeNode(id: "data/\(name)", name: name, detail: nil, coverage: .backedUp)
        }
        return BackupTreeNode(id: "home/data", name: "data", detail: "Everything else in your data folder",
                              coverage: .backedUp, children: children)
    }
}

/// One row of the tree. Status is shown by the icon color, and only on rows whose status
/// differs from their parent's; "backed up" is the normal case and never spelled out per row.
struct BackupTreeRow: View {
    let node: BackupTreeNode

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(node.marked ? node.coverage.tint : Color.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name).foregroundStyle(node.coverage == .notBackedUp ? .secondary : .primary)
                if let detail = node.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if node.marked, let tag = node.coverage.tag {
                Text(tag).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var symbol: String {
        if node.coverage == .container { return "house.fill" }
        if node.isFile { return "doc" }
        return node.marked && node.coverage != .notBackedUp ? "folder.fill" : "folder"
    }
}

extension BackupTreeNode.Coverage {
    var tint: Color {
        switch self {
        case .backedUp: .green
        case .mirrored: .blue
        case .notBackedUp: .secondary
        case .container: .primary
        }
    }

    /// Only the exceptions get words.
    var tag: String? {
        switch self {
        case .mirrored: "Via config mirror"
        case .notBackedUp: "Not backed up"
        case .backedUp, .container: nil
        }
    }
}

/// The whole tree as a native, scrollable outline, with a one-time legend above it.
struct CoverageView: View {
    @State private var tree: BackupTreeNode?

    var body: some View {
        List {
            Section {
                if let tree {
                    TreeBranch(node: tree, expanded: true)
                }
            } header: {
                VStack(alignment: .leading, spacing: 8) {
                    if let counts = tree?.topLevelCounts {
                        Text("\(counts.backedUp) folders backed up every hour · config files via the mirror · \(counts.notBackedUp) not backed up")
                            .font(.callout).foregroundStyle(.primary)
                    }
                    HStack(spacing: 16) {
                        legend(.backedUp, "Backed up hourly")
                        legend(.mirrored, "Copied via config mirror")
                        legend(.notBackedUp, "Not backed up")
                    }
                    .font(.caption)
                    Text("Everything inside a backed-up folder is included. New top-level folders appear here as not backed up.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .textCase(nil)
                .padding(.bottom, 4)
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
        .task { tree = await Task.detached { BackupTreeNode.build() }.value }
        .navigationTitle("Coverage")
    }

    private func legend(_ coverage: BackupTreeNode.Coverage, _ text: String) -> some View {
        Label {
            Text(text).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: coverage == .notBackedUp ? "folder" : "folder.fill").foregroundStyle(coverage.tint)
        }
    }
}

/// A tree node that can expand; the home folder starts open so its folders show immediately.
private struct TreeBranch: View {
    let node: BackupTreeNode
    @State private var expanded: Bool

    init(node: BackupTreeNode, expanded: Bool = false) {
        self.node = node
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        if let children = node.children {
            DisclosureGroup(isExpanded: $expanded) {
                ForEach(children) { TreeBranch(node: $0) }
            } label: {
                BackupTreeRow(node: node)
            }
        } else {
            BackupTreeRow(node: node)
        }
    }
}
