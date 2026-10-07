import Charts
import SwiftUI

/// What the backup occupies in B2, what it costs, and how it grows.
struct StorageView: View {
    @Environment(BackupModel.self) private var model
    @State private var hoveredDay: Date?

    /// Backblaze B2 list price, per decimal terabyte per month (checked 2026-10-07).
    static let pricePerTBMonth = 6.95

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                RepositoryBanner()
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 16) {
                    StatCard(title: "Stored in B2", value: Format.bytes(model.stats?.totalSize),
                             detail: compression, symbol: "externaldrive.badge.icloud")
                    StatCard(title: "Estimated cost", value: cost,
                             detail: "At $\(String(format: "%.2f", Self.pricePerTBMonth)) per TB per month; downloads free up to 3× storage",
                             symbol: "dollarsign.circle")
                    StatCard(title: "Snapshots", value: model.stats.map { "\($0.snapshotsCount)" } ?? "—",
                             detail: "Hourly for 7 days, daily for 90 days", symbol: "square.stack.3d.up")
                    StatCard(title: "Free on this Mac", value: Format.bytes(model.diskFree),
                             detail: "Startup disk", symbol: "internaldrive")
                }
                uploadsChart
                caps
            }
            .padding(24)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .toolbar { RepositoryRefreshButton() }
        .navigationTitle("Storage & Cost")
    }

    private var compression: String {
        guard let stats = model.stats else { return " " }
        return "\(Format.bytes(stats.totalUncompressedSize)) before compression (−\(String(format: "%.1f", stats.compressionSpaceSaving))%)"
    }

    private var cost: String {
        guard let stats = model.stats else { return "—" }
        let dollars = Double(stats.totalSize) / 1e12 * Self.pricePerTBMonth
        return dollars.formatted(.currency(code: "USD")) + " / month"
    }

    /// Bytes uploaded per day. One series, so one accent hue, no legend; the title names it.
    private struct DayTotal: Identifiable { let day: Date; let bytes: Int64; let backups: Int; var id: Date { day } }

    private var dailyTotals: [DayTotal] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: model.snapshots.filter { $0.summary != nil }) { calendar.startOfDay(for: $0.time) }
        return grouped.map { day, snapshots in
            DayTotal(day: day, bytes: snapshots.reduce(0) { $0 + ($1.summary?.dataAddedPacked ?? 0) }, backups: snapshots.count)
        }
        .sorted { $0.day < $1.day }
    }

    private var uploadsChart: some View {
        let days = dailyTotals
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Uploaded per day").font(.headline)
                    Spacer()
                    if let hoveredDay, let total = days.first(where: { $0.day == hoveredDay }) {
                        Text("\(total.day.formatted(.dateTime.month(.abbreviated).day())) · \(Format.bytes(total.bytes)) in \(total.backups) backup\(total.backups == 1 ? "" : "s")")
                            .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if days.isEmpty {
                    Text("The chart fills in as backups accumulate.")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    Chart(days) { total in
                        BarMark(x: .value("Day", total.day, unit: .day), y: .value("Uploaded", Double(max(total.bytes, 1))), width: .fixed(14))
                            .foregroundStyle(hoveredDay == nil || hoveredDay == total.day ? Color.accentColor : Color.accentColor.opacity(0.35))
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3))
                    }
                    .chartYScale(type: .symmetricLog)
                    .chartYAxis {
                        AxisMarks(values: [1e3, 1e6, 1e9, 1e12]) { value in
                            AxisGridLine().foregroundStyle(.quaternary)
                            AxisValueLabel { if let bytes = value.as(Double.self) { Text(Format.bytes(Int64(bytes))) } }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day)) { _ in
                            AxisValueLabel(format: .dateTime.month(.abbreviated).day(), centered: true)
                        }
                    }
                    .chartOverlay { proxy in
                        GeometryReader { geometry in
                            Rectangle().fill(.clear).contentShape(Rectangle())
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let location):
                                        guard let plot = proxy.plotFrame,
                                              let date: Date = proxy.value(atX: location.x - geometry[plot].origin.x) else { return }
                                        hoveredDay = Calendar.current.startOfDay(for: date)
                                    case .ended: hoveredDay = nil
                                    }
                                }
                        }
                    }
                    .frame(height: 180)
                    Text("Log scale: the first full backup is far larger than daily changes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(6)
        }
    }

    private var caps: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                Label("B2 daily caps: $1 storage, $1 download (100 GB a day)", systemImage: "gauge.with.dots.needle.33percent")
                    .font(.callout.weight(.medium))
                Text("Raise the download cap in the B2 console before a full restore. Caps block, they don't bill.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }
}
