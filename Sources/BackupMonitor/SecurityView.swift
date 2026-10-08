import SwiftUI

/// Live audit of the protections around the backup, plus the integrity-check history.
struct SecurityView: View {
    @Environment(BackupModel.self) private var model

    /// The last year of monthly checks: the 5% data check and the restore test.
    private var checks: [RunRecord] { Array(model.runs.filter { $0.kind == .check || $0.kind == .restoreTest }.prefix(24)) }

    var body: some View {
        Form {
            Section {
                KeyRow(name: "Backup password", technical: "restic repository password",
                       purpose: "Encrypts your backups and unlocks them for a restore.",
                       places: [.keychain, .passwordManager])
                KeyRow(name: "Backup key", technical: "B2 key my-mac-backup-key-2",
                       purpose: "Lets this Mac upload to the my-mac-backup bucket. It cannot delete anything.",
                       places: [.keychain])
                KeyRow(name: "Master key", technical: "B2 master application key",
                       purpose: "Manages your Backblaze account and makes new keys. Never stored on this Mac.",
                       places: [.passwordManager])
            } header: {
                Text("Keys")
            } footer: {
                Text("The hourly backup reads the backup password and backup key from Keychain, so it runs without asking you. If this Mac is lost, your password manager has what a restore needs: the backup password, and the master key to make a new backup key.")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                if model.auditItems.isEmpty {
                    HStack { ProgressView().controlSize(.small); Text("Checking…").foregroundStyle(.secondary) }
                }
                ForEach(model.auditItems) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: symbol(item.status)).foregroundStyle(tint(item.status)).font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                            Text(item.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Protections")
            } footer: {
                if let date = model.auditedAt {
                    Text("Checked \(Format.relative(date).lowercased()) against B2 and this Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Section("Encryption") {
                LabeledContent("Backup data", value: "Encrypted by restic before upload (AES-256)")
                LabeledContent("This Mac", value: "FileVault")
                LabeledContent("Repository password", value: "Keychain and your password manager")
            }
            Section {
                if checks.isEmpty {
                    Text("Both run with the first backup of each month.").foregroundStyle(.secondary)
                }
                ForEach(checks) { run in
                    LabeledContent {
                        Label(run.outcome == .ok ? (run.kind == .check ? "Verified" : "Identical") : "Failed",
                              systemImage: run.outcome.symbol).foregroundStyle(run.outcome.tint)
                    } label: {
                        Text(run.kind == .check ? "Data check" : "Restore test")
                        Text(run.date.formatted(date: .abbreviated, time: .shortened) + (run.outcome == .ok ? "" : " · \(run.summary)"))
                    }
                }
            } header: {
                Text("Monthly checks")
            } footer: {
                Text("Data check: restic downloads 5% of the backup and verifies every checksum. Restore test: 3 random files are restored and compared byte for byte with the originals.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await model.runAudit() }
                } label: {
                    Label("Check Again", systemImage: "arrow.clockwise")
                }
                .disabled(model.auditing)
            }
        }
        .task { if model.auditItems.isEmpty { await model.runAudit() } }
        .navigationTitle("Security")
    }

    private func symbol(_ status: AuditItem.Status) -> String {
        switch status {
        case .pass: "checkmark.shield.fill"
        case .warn: "exclamationmark.triangle.fill"
        case .fail: "xmark.shield.fill"
        }
    }

    private func tint(_ status: AuditItem.Status) -> Color {
        switch status {
        case .pass: .green
        case .warn: .orange
        case .fail: .red
        }
    }
}

/// One secret: plain name, what it is technically, what it does, and where it is stored.
private struct KeyRow: View {
    enum Place {
        case keychain, passwordManager
        var label: String { self == .keychain ? "Keychain on this Mac" : "your password manager" }
        var symbol: String { self == .keychain ? "laptopcomputer" : "lock.shield" }
    }

    let name: String
    let technical: String
    let purpose: String
    let places: [Place]

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "key.fill").foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name).font(.body.weight(.medium))
                    Text(technical).font(.caption).foregroundStyle(.tertiary)
                }
                Text(purpose).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 4) {
                ForEach(places, id: \.self) { place in
                    Label(place.label, systemImage: place.symbol)
                        .font(.caption)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.quaternary.opacity(0.6), in: .capsule)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
