import Charts
import SwiftUI

/// What the backup occupies in B2, what it costs, and how it grows.
struct StorageView: View {
    @Environment(BackupModel.self) private var model

    static var pricePerTBMonth: Double { B2Caps.storagePerTBMonth }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                RepositoryBanner()
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 16) {
                    StatCard(title: "Repository size", value: Format.bytes(model.stats?.totalSize),
                             detail: compression, symbol: "externaldrive.badge.icloud")
                    if Paths.config.isBackblaze { StatCard(title: "Estimated cost", value: cost,
                             detail: "At $\(String(format: "%.2f", Self.pricePerTBMonth))/TB/month, plus deleted data B2 keeps 90 days",
                             symbol: "dollarsign.circle") }
                    StatCard(title: "Snapshots", value: model.stats.map { "\($0.snapshotsCount)" } ?? "—",
                             detail: Paths.config.retention.capitalizedFirst, symbol: "square.stack.3d.up")
                    StatCard(title: "Free on this Mac", value: Format.bytes(model.diskFree),
                             detail: "Startup disk", symbol: "internaldrive")
                }
                StorageSummary()
                StorageHistory()
                if Paths.config.isBackblaze { CapsCard() }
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
}
