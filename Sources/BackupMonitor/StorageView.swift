import Charts
import SwiftUI

/// What the backup occupies in B2, what it costs, and how it grows.
struct StorageView: View {
    @Environment(BackupModel.self) private var model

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
                             detail: "At $\(String(format: "%.2f", Self.pricePerTBMonth))/TB/month, plus deleted data B2 keeps 90 days",
                             symbol: "dollarsign.circle")
                    StatCard(title: "Snapshots", value: model.stats.map { "\($0.snapshotsCount)" } ?? "—",
                             detail: "Hourly for 7 days, daily for 90 days", symbol: "square.stack.3d.up")
                    StatCard(title: "Free on this Mac", value: Format.bytes(model.diskFree),
                             detail: "Startup disk", symbol: "internaldrive")
                }
                StorageHistory()
                caps
            }
            .padding(24)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .toolbar { RepositoryRefreshButton() }
        .navigationTitle("Storage")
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
