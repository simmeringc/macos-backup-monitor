import Charts
import SwiftUI

struct HostPicker: View {
    @Environment(BackupModel.self) private var model
    var body: some View {
        let hosts = Set(model.browsing.map(\.hostname) + [model.host]).sorted()
        ArchivePicker()
        if hosts.count > 1 {
            Picker("Mac", selection: Binding(get: { model.host }, set: { model.hostOverride = $0 })) {
                ForEach(hosts, id: \.self) { Text($0).tag($0) }
            }.fixedSize()
        }
    }
}

struct HealthCalendar: View {
    @Environment(BackupModel.self) private var model
    @State private var days = 30

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let records = Dictionary(grouping: model.runs.filter { $0.kind == .backup && [.ok, .fail, .warn].contains($0.outcome) }) {
            calendar.startOfDay(for: $0.date)
        }
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Backup history").font(.headline)
                    Spacer()
                    Picker("Days", selection: $days) {
                        Text("30 days").tag(30)
                        Text("90 days").tag(90)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 30), spacing: 4) {
                    ForEach((0..<days).reversed(), id: \.self) { offset in
                        if let day = calendar.date(byAdding: .day, value: -offset, to: today) {
                            let results = records[day]?.map(\.shownOutcome) ?? []
                            let worst: RunRecord.Outcome? = results.contains(.fail) ? .fail : results.contains(.warn) ? .warn : results.first
                            let title = day.formatted(date: .abbreviated, time: .omitted) + " · " + (worst?.label ?? "No recorded backup")
                            Button {
                                model.activityDay = day
                                model.requestedSection = .activity
                            } label: {
                                RoundedRectangle(cornerRadius: 3).fill(worst?.tint ?? Color.secondary.opacity(0.17)).frame(height: 18)
                                    .overlay { if worst == .fail || worst == .warn { Text(worst == .fail ? "×" : "!").bold().foregroundStyle(.primary) } }
                            }.buttonStyle(.plain).help(title).accessibilityLabel(title)
                        }
                    }
                }
                Text("Oldest to newest · × failure · ! warning · gray means no recorded backup").font(.caption).foregroundStyle(.secondary)
            }.padding(4)
        }
    }
}

struct StorageSummary: View {
    @Environment(BackupModel.self) private var model
    var body: some View {
        let samples = model.runs.filter { $0.kind == .size && $0.repositoryBytes != nil && $0.date > Date.now.addingTimeInterval(-30 * 86400) }.reversed()
        GroupBox {
            HStack {
                VStack(alignment: .leading) {
                    Text("Repository storage").font(.headline)
                    Text(Format.bytes(model.stats?.totalSize)).monospacedDigit()
                    if let first = samples.first, let start = first.repositoryBytes, let current = model.stats?.totalSize,
                       let estimate = Self.forecast(start: start, current: current, seconds: Date.now.timeIntervalSince(first.date)) {
                        Text("In 30 days at this rate ≈ " + Format.bytes(estimate) + (Paths.config.isBackblaze ? " · " + (Double(estimate) / 1e12 * B2Caps.storagePerTBMonth).formatted(.currency(code: "USD")) + "/month" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    } else { Text("Forecast needs a week of size history").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if samples.count > 1 {
                    Chart(Array(samples)) { run in
                        LineMark(x: .value("Day", run.date), y: .value("Bytes", run.repositoryBytes ?? 0))
                    }.chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 130, height: 40)
                }
                Button("Details") { model.requestedSection = .storage }.buttonStyle(.link)
            }.padding(4)
        }
    }

    nonisolated static func forecast(start: Int64, current: Int64, seconds: Double) -> Int64? {
        guard seconds >= 7 * 86400 else { return nil }
        let value = Double(current) + (Double(current) - Double(start)) * 30 * 86400 / seconds
        return Int64(exactly: max(0, value.rounded()))
    }
}
