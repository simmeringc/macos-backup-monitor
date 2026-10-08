import SwiftUI

/// Every line of status.log as a sortable, filterable table.
struct ActivityView: View {
    @Environment(BackupModel.self) private var model
    @State private var filter: Filter = .all
    @State private var range: Range = .week

    enum Range: String, CaseIterable, Identifiable {
        case today = "Today", week = "Last 7 days", month = "Last 30 days", all = "All time"
        var id: String { rawValue }
        var start: Date? {
            switch self {
            case .today: Calendar.current.startOfDay(for: .now)
            case .week: Calendar.current.date(byAdding: .day, value: -7, to: .now)
            case .month: Calendar.current.date(byAdding: .day, value: -30, to: .now)
            case .all: nil
            }
        }
    }
    @State private var search = ""
    @State private var sortOrder = [KeyPathComparator(\RunRecord.date, order: .reverse)]

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", backups = "Backups", problems = "Problems", alerts = "Alerts"
        var id: String { rawValue }
    }

    private var rows: [RunRecord] {
        model.runs
            .filter { !$0.isBookkeeping }
            .filter { run in range.start.map { run.date >= $0 } ?? true }
            .filter { run in
                switch filter {
                case .all: true
                case .backups: run.kind == .backup
                case .problems: run.shownOutcome == .fail || run.shownOutcome == .warn
                case .alerts: run.kind == .alert
                }
            }
            .filter { run in
                search.isEmpty || [run.summary, run.detail, run.kind.rawValue, run.shownOutcome.label]
                    .contains { $0.localizedCaseInsensitiveContains(search) }
            }
            .sorted(using: sortOrder)
    }

    var body: some View {
        Table(rows, sortOrder: $sortOrder) {
            TableColumn("Time", value: \.date) { run in
                Text(run.date.formatted(.dateTime.month(.abbreviated).day().hour().minute())).monospacedDigit()
            }
            .width(min: 110, ideal: 130)
            TableColumn("Result", value: \.shownOutcome.rawValue) { run in
                Label(run.shownOutcome.label, systemImage: run.shownOutcome.symbol).foregroundStyle(run.shownOutcome.tint)
            }
            .width(min: 90, ideal: 100)
            TableColumn("Task", value: \.kind.rawValue)
                .width(min: 90, ideal: 110)
            TableColumn("Details") { run in
                Text(run.summary).help(run.detail)
            }
            .width(min: 200, ideal: 260)
            TableColumn("Duration") { run in
                Text(Format.duration(run.duration)).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 80)
        }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView(filter == .problems ? "No problems" : filter == .alerts ? "No alerts" : "No activity",
                                       systemImage: filter == .problems ? "checkmark.seal" : filter == .alerts ? "bell.slash" : "tray",
                                       description: Text(filter == .problems ? "Every recorded run succeeded."
                                                         : filter == .alerts ? "No alerts have been sent." : "Nothing matches."))
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.isBackingUp {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.runStartedAt.map { "Backup in progress since \(Format.clock($0))" } ?? "Backup in progress")
                    Spacer()
                    if let progress = model.progress {
                        Text("\(Int(progress.percentDone * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.bar)
            }
        }
        .searchable(text: $search, prompt: "Search activity")
        .toolbar {
            ToolbarItem {
                Picker("Range", selection: $range) {
                    ForEach(Range.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .help("How far back to show")
            }
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        .navigationTitle("Activity")
        .navigationSubtitle("\(rows.count.formatted()) event\(rows.count == 1 ? "" : "s") · \(range.rawValue.lowercased())")
    }
}
