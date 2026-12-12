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

    private func links(_ items: [SidebarItem]) -> some View {
        ForEach(items) { item in
            Label { Text(item.rawValue) } icon: {
                Image(systemName: item.symbol).foregroundStyle(section == item ? Color.primary : Color.accentColor)
            }.tag(item)
        }
    }

    private var sections: some View {
        NavigationSplitView {
            List(selection: $section) {
                Section("Monitor") { links([.overview, .activity, .storage]) }
                Section("Recovery") { links([.snapshots, .restore, .coverage]) }
                Section("System") { links([.schedule, .security]); SettingsLink {
                    Label { Text("Settings") } icon: { Image(systemName: "gear").foregroundStyle(Color.accentColor) }
                }.buttonStyle(.plain) }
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
        .safeAreaInset(edge: .bottom) {
            if let message = model.startError {
                HStack {
                    Text(message)
                    Button("Schedule") { section = .schedule }
                    Button("Dismiss") { model.startError = nil }
                }.padding(8).frame(maxWidth: .infinity).background(.bar)
            }
        }
        .onChange(of: model.requestedSection, initial: true) { _, requested in
            if let requested { section = requested; model.requestedSection = nil }
        }
        .toolbar {
            if section != .overview && section != .restore && section != .activity {
                ToolbarItem {
                    Button {
                        Task { await model.backUpNow() }
                    } label: {
                        Label(model.startingBackup ? "Starting…" : "Back Up Now", systemImage: "arrow.clockwise.circle")
                    }
                    .disabled(model.isBackingUp || model.startingBackup || model.recoveryRunning)
                    .help(model.isBackingUp ? "A backup is already running" : "Start a backup now")
                }
            }
        }
    }
}
