import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case activity = "Activity"
    case snapshots = "Snapshots"
    case restore = "Restore"
    case storage = "Storage"
    case coverage = "Coverage"
    case schedule = "Schedule"
    case security = "Security"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.67percent"
        case .activity: "list.bullet.rectangle"
        case .snapshots: "square.stack.3d.up"
        case .restore: "clock.arrow.circlepath"
        case .storage: "externaldrive.badge.icloud"
        case .coverage: "folder.badge.gearshape"
        case .schedule: "calendar.badge.clock"
        case .security: "lock.shield"
        }
    }
    /// File-name-safe name for snapshot images.
    var slug: String { rawValue.lowercased().replacingOccurrences(of: " & ", with: "-").replacingOccurrences(of: "'", with: "").replacingOccurrences(of: " ", with: "-") }
}

struct MainWindow: View {
    @Environment(BackupModel.self) private var model
    @State private var section: SidebarItem?

    private let initialSnapshot: Snapshot.ID?

    init(initialSection: SidebarItem = .overview, initialSnapshot: Snapshot.ID? = nil) {
        _section = State(initialValue: initialSection)
        self.initialSnapshot = initialSnapshot
    }

    var body: some View {
        if model.setupActive {
            SetupWizard {
                model.setupActive = false
                section = .overview
            }
        } else {
            sections
        }
    }

    private var sections: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $section) { item in
                Label(item.rawValue, systemImage: item.symbol).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            switch section ?? .overview {
            case .overview: OverviewView()
            case .activity: ActivityView()
            case .snapshots: SnapshotsView(initialSelection: initialSnapshot)
            case .restore: RestoreView()
            case .storage: StorageView()
            case .coverage: CoverageView()
            case .schedule: ScheduleView()
            case .security: SecurityView()
            }
        }
        .groupBoxStyle(CardGroupBoxStyle())
        .onChange(of: model.requestedSection, initial: true) { _, requested in
            if let requested { section = requested; model.requestedSection = nil }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await model.backUpNow() }
                } label: {
                    Label("Back Up Now", systemImage: "arrow.clockwise.circle")
                }
                .disabled(model.isBackingUp || model.startingBackup)
                .help(model.isBackingUp ? "A backup is already running" : "Start a backup now")
            }
        }
    }
}
