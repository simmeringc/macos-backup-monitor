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
        case open = "Unresolved", all = "All", backups = "Backups", problems = "Problems", alerts = "Alerts"
        var id: String { rawValue }
    }

    @State private var selected: String?
    private var rows: [RunRecord] {
        let since = range.start
        let day = model.activityDay
        return (filter == .open ? model.issues : model.runs)
            .filter { !$0.isBookkeeping }
            .filter { run in day.map { Calendar.current.isDate(run.date, inSameDayAs: $0) } ?? (filter == .open || since.map { run.date >= $0 } ?? true) }
            .filter { run in
                switch filter {
                case .all, .open: true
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
        let rows = self.rows
        Table(rows, selection: $selected, sortOrder: $sortOrder) {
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
                ContentUnavailableView("No matching events", systemImage: "line.3.horizontal.decrease.circle",
                                       description: Text("Try another date or clear the filters."))
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let run = rows.first(where: { $0.id == selected }) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(run.kind.rawValue + " · " + run.shownOutcome.label).bold()
                    Text(run.detail).textSelection(.enabled)
                    HStack {
                        Button("Copy details") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(run.detail, forType: .string)
                        }
                        if [.warn, .fail].contains(run.shownOutcome) {
                            if model.issues.contains(run) {
                                Button("Review") { model.requestedSection = [.check, .restoreTest].contains(run.kind) ? .security : .schedule }
                            } else if [.backup, .cleanup, .configs, .check, .restoreTest].contains(run.kind) {
                                Text("Superseded by a later run")
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding().background(.bar)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.isBackingUp {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.runStartedAt.map { "Backup in progress since \(Format.clock($0))" } ?? "Backup in progress")
                    Spacer()
                    if let percent = model.progress?.filePercent {
                        Text("\(percent) of files checked").monospacedDigit().foregroundStyle(.secondary)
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
                Button("Reset") { search = ""; range = .week; filter = .all; model.activityDay = nil; selected = nil }
                Picker("Range", selection: $range) {
                    ForEach(Range.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .disabled(filter == .open && model.activityDay == nil)
                .onChange(of: range) { model.activityDay = nil }
            }
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        .navigationTitle("Activity")
        .navigationSubtitle("\(rows.count.formatted()) event\(rows.count == 1 ? "" : "s") · \(model.activityDay?.formatted(date: .abbreviated, time: .omitted) ?? (filter == .open ? "all time" : range.rawValue.lowercased()))")
    }
}
