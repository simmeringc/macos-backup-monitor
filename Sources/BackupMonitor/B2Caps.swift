import AppKit
import SwiftUI

/// B2's daily caps and an estimate of today's use. B2 offers no API for caps or usage, so the
/// caps are entered here, storage use is computed from the repository size, and download use
/// counts the downloads this Mac logs (restores, restore tests, the monthly check).
enum B2Caps {
    static let storageKey = "b2StorageCapDollars"
    static let downloadKey = "b2DownloadCapDollars"
    static let consoleURL = URL(string: "https://secure.backblaze.com/data_caps.htm")!

    /// B2 list prices (checked 2026-10-07): storage per TB-month, download per GB.
    static let storagePerTBMonth = 6.95
    static let downloadPerGB = 0.01

    static var storageCap: Double { UserDefaults.standard.object(forKey: storageKey) as? Double ?? 1 }
    static var downloadCap: Double { UserDefaults.standard.object(forKey: downloadKey) as? Double ?? 5 }

    /// Caps reset at midnight GMT.
    static func dayStart(_ now: Date = .now) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.startOfDay(for: now)
    }

    static var nextReset: Date { dayStart().addingTimeInterval(86_400) }

    static func storageDollarsPerDay(bytes: Int64) -> Double {
        Double(bytes) / 1e12 * storagePerTBMonth / 30
    }

    static func capBytes(dollars: Double, perByte: Double) -> Int64 { Int64(dollars / perByte) }

    static var downloadCapBytes: Int64 { capBytes(dollars: downloadCap, perByte: downloadPerGB / 1e9) }

    /// Downloads since midnight GMT that the logs record. A check downloads about 5% of the repository.
    static func downloadedToday(runs: [RunRecord], storedBytes: Int64?, now: Date = .now) -> Int64 {
        let start = dayStart(now)
        return runs.filter { $0.date >= start }.reduce(0) { total, run in
            switch run.kind {
            case .restore, .restoreTest: total + (run.repositoryBytes ?? 0)
            case .check: total + (storedBytes ?? 0) / 20
            default: total
            }
        }
    }

    static func remainingDownload(runs: [RunRecord], storedBytes: Int64?, capBytes: Int64 = downloadCapBytes,
                                  now: Date = .now) -> Int64 {
        max(capBytes - downloadedToday(runs: runs, storedBytes: storedBytes, now: now), 0)
    }
}

/// Storage's caps card: estimated use today against each cap, like the B2 console.
struct CapsCard: View {
    @Environment(BackupModel.self) private var model
    @AppStorage(B2Caps.storageKey) private var storageCap = 1.0
    @AppStorage(B2Caps.downloadKey) private var downloadCap = 5.0
    @State private var editing = false

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("B2 daily caps", systemImage: "gauge.with.dots.needle.33percent").font(.headline)
                    Spacer()
                    Button("Edit Caps…") { editing = true }
                    Button("Open B2 Caps Page") { NSWorkspace.shared.open(B2Caps.consoleURL) }
                }
                capRow(title: "Storage", symbol: "externaldrive",
                       usedDollars: model.stats.map { B2Caps.storageDollarsPerDay(bytes: $0.totalSize) },
                       usedText: model.stats.map { "\(Format.bytes($0.totalSize)) stored" },
                       cap: storageCap,
                       capText: Format.bytes(B2Caps.capBytes(dollars: storageCap, perByte: B2Caps.storagePerTBMonth / 30 / 1e12)))
                let downloaded = B2Caps.downloadedToday(runs: model.runs, storedBytes: model.stats?.totalSize)
                capRow(title: "Download", symbol: "icloud.and.arrow.down",
                       usedDollars: Double(downloaded) / 1e9 * B2Caps.downloadPerGB,
                       usedText: "about \(Format.bytes(downloaded)) today",
                       cap: downloadCap,
                       capText: Format.bytes(B2Caps.capBytes(dollars: downloadCap, perByte: B2Caps.downloadPerGB / 1e9)))
                Text("Estimates: B2 has no API for caps or usage. Storage is computed from the repository size; downloads count the restores, restore tests and checks this Mac logs. Caps reset at \(B2Caps.nextReset.formatted(date: .omitted, time: .shortened)) (midnight GMT). Reaching a cap blocks requests until then; it never bills more.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(6)
        }
        .popover(isPresented: $editing, arrowEdge: .bottom) {
            Form {
                Section {
                    TextField("Storage cap", value: $storageCap, format: .currency(code: "USD"))
                    TextField("Download cap", value: $downloadCap, format: .currency(code: "USD"))
                } footer: {
                    Text("Match the daily caps set in the B2 console.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .frame(width: 300)
        }
    }

    private func capRow(title: String, symbol: String, usedDollars: Double?, usedText: String?, cap: Double, capText: String) -> some View {
        let fraction = usedDollars.map { cap > 0 ? min($0 / cap, 1) : 0 } ?? 0
        let tint: Color = fraction >= 1 ? .red : fraction >= 0.75 ? .orange : .accentColor
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Label(title, systemImage: symbol).font(.callout.weight(.medium))
                Spacer()
                Text("\(usedDollars.map { $0.formatted(.currency(code: "USD")) } ?? "—") of \(cap.formatted(.currency(code: "USD"))) a day")
                    .font(.callout).monospacedDigit()
            }
            ProgressView(value: fraction).tint(tint)
            HStack {
                Text(usedText ?? " ")
                Spacer()
                Text("cap \(capText)")
            }
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}
