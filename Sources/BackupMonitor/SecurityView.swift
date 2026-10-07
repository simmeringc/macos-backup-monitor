import SwiftUI

/// Live audit of the protections around the backup, plus the integrity-check history.
struct SecurityView: View {
    @Environment(BackupModel.self) private var model

    private var checks: [RunRecord] { model.runs.filter { $0.kind == .check } }

    var body: some View {
        Form {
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
                if let date = model.auditedAt { Text("Checked \(Format.relative(date).lowercased()) against B2 and this Mac.") }
            }
            Section("Encryption") {
                LabeledContent("Backup data", value: "Encrypted by restic before upload (AES-256)")
                LabeledContent("This Mac", value: "FileVault")
                LabeledContent("Repository password", value: "Keychain and your password manager")
            }
            Section("Integrity checks") {
                if checks.isEmpty {
                    Text("The first monthly check runs with the first backup of each month.").foregroundStyle(.secondary)
                }
                ForEach(checks) { run in
                    LabeledContent(run.date.formatted(date: .abbreviated, time: .shortened)) {
                        Label(run.outcome == .ok ? "Verified" : "Failed",
                              systemImage: run.outcome.symbol).foregroundStyle(run.outcome.tint)
                    }
                }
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
