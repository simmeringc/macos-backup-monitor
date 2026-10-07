import SwiftUI

/// Every line of status.log as a sortable, filterable table.
struct ActivityView: View {
    @Environment(BackupModel.self) private var model
    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var sortOrder = [KeyPathComparator(\RunRecord.date, order: .reverse)]

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", problems = "Problems", backups = "Backups"
        var id: String { rawValue }
    }

    private var rows: [RunRecord] {
        model.runs
            .filter { run in
                switch filter {
                case .all: true
                case .problems: run.outcome == .fail || run.outcome == .warn
                case .backups: run.kind == .backup
                }
            }
            .filter { search.isEmpty || $0.detail.localizedCaseInsensitiveContains(search) }
            .sorted(using: sortOrder)
    }

    var body: some View {
        Table(rows, sortOrder: $sortOrder) {
            TableColumn("Time", value: \.date) { run in
                Text(run.date.formatted(.dateTime.month(.abbreviated).day().hour().minute())).monospacedDigit()
            }
            .width(min: 110, ideal: 120)
            TableColumn("Result", value: \.outcome.rawValue) { run in
                Label(run.outcome.label, systemImage: run.outcome.symbol).foregroundStyle(run.outcome.tint)
            }
            .width(min: 90, ideal: 100)
            TableColumn("Task", value: \.kind.rawValue)
                .width(min: 70, ideal: 90)
            TableColumn("Details") { run in
                Text(run.summary).help(run.detail)
            }
            .width(min: 240, ideal: 380)
            TableColumn("Duration") { run in
                Text(Format.duration(run.duration)).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 80)
        }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView(filter == .problems ? "No problems" : "No runs",
                                       systemImage: filter == .problems ? "checkmark.seal" : "tray",
                                       description: Text(filter == .problems ? "Every recorded run succeeded." : "Nothing matches."))
            }
        }
        .searchable(text: $search, prompt: "Search details")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        .navigationTitle("Activity")
    }
}
