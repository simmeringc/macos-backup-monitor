import AppKit
import SwiftUI

/// One backup script in ~/.local/bin, described in plain words.
struct BackupScript: Identifiable, Sendable {
    let name: String
    let summary: String
    let runBy: String
    /// The status.log event this script records, used for "Last activity".
    let activity: @Sendable (RunRecord) -> Bool
    var id: String { name }
    var url: URL { Paths.home.appending(path: ".local/bin/\(name)") }
    /// The copy the config mirror keeps in ~/data, which the backup carries to B2.
    var mirrorURL: URL { ScheduleView.mirrorURL.appending(path: "home/.local/bin/\(name)") }

    static let all: [BackupScript] = [
        BackupScript(name: "restic-data-backup",
                     summary: "The hourly job. Mirrors config files, backs up the folders in backup-paths, then once a day removes old snapshots and records the repository size, and once a month runs the 5% check and the restore test. Writes every result to status.log.",
                     runBy: "launchd, every hour and at login",
                     activity: { $0.kind == .backup && $0.outcome != .start }),
        BackupScript(name: "restic-data",
                     summary: "Runs restic against the B2 repository. Reads the backup password and B2 key from Keychain, so nothing secret is in a file. Every other script and this app go through it.",
                     runBy: "the other scripts and Backup Monitor",
                     activity: { _ in false }),
        BackupScript(name: "restic-data-configs",
                     summary: "Copies config files into ~/data so the backup carries them: shell settings, ~/.config, Claude settings, these scripts, LaunchAgents and fonts. Also writes a Brewfile of everything installed with Homebrew.",
                     runBy: "restic-data-backup, before each backup",
                     activity: { $0.kind == .configs }),
        BackupScript(name: "restic-data-restore-test",
                     summary: "Restores 3 random unchanged files under ~/data from the latest snapshot and compares them byte for byte with the originals. Proves a restore works end to end.",
                     runBy: "restic-data-backup, monthly after the check",
                     activity: { $0.kind == .restoreTest }),
        BackupScript(name: "restic-data-watchdog",
                     summary: "Alerts when no backup has succeeded for 3 hours. Stays quiet while a backup or check is still running, unless it has run for over 12 hours.",
                     runBy: "launchd, every hour",
                     activity: { $0.kind == .watchdog }),
        BackupScript(name: "restic-data-notify",
                     summary: "Records an alert in status.log and shows it as a Backup Monitor notification. Falls back to a plain macOS notification if the app is missing.",
                     runBy: "the other scripts, when something needs attention",
                     activity: { $0.kind == .alert }),
        BackupScript(name: "restic-data-status",
                     summary: "Prints a one-screen status in the terminal: last success, whether a run is going, recent log lines and snapshots.",
                     runBy: "you, in a terminal",
                     activity: { _ in false }),
    ]
}

/// Schedule's Scripts section: every script, what it does, what runs it, when it last did
/// something, whether the backed-up copy is current, and its source.
struct ScriptsSection: View {
    @Environment(BackupModel.self) private var model
    @State private var files: [String: ScriptFile] = [:]

    struct ScriptFile {
        let modified: Date?
        let lines: Int
        let source: String
        let executable: Bool
        let mirrored: Bool
    }

    var body: some View {
        Section {
            ForEach(BackupScript.all) { script in
                ScriptRow(script: script, file: files[script.name],
                          lastActivity: model.runs.first(where: script.activity))
            }
        } header: {
            Text("Scripts")
        } footer: {
            Text("In ~/.local/bin. \"Backed up\" means the config mirror in ~/data holds the same file, so it is in B2 after the next backup.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: model.refreshedAt) { files = await Self.read() }
    }

    private static func read() async -> [String: ScriptFile] {
        await Task.detached {
            var result: [String: ScriptFile] = [:]
            for script in BackupScript.all {
                let path = script.url.path(percentEncoded: false)
                guard let data = FileManager.default.contents(atPath: path) else { continue }
                let source = String(decoding: data, as: UTF8.self)
                let modified = (try? script.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                let mirrored = FileManager.default.contents(atPath: script.mirrorURL.path(percentEncoded: false)) == data
                result[script.name] = ScriptFile(modified: modified, lines: source.split(separator: "\n", omittingEmptySubsequences: false).count,
                                                 source: source, executable: FileManager.default.isExecutableFile(atPath: path),
                                                 mirrored: mirrored)
            }
            return result
        }.value
    }
}

private struct ScriptRow: View {
    let script: BackupScript
    let file: ScriptsSection.ScriptFile?
    let lastActivity: RunRecord?
    @State private var showSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(script.name).font(.body.monospaced().weight(.medium))
                Spacer()
                status
            }
            Text(script.summary).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                GridRow {
                    Text("Run by").foregroundStyle(.tertiary)
                    Text(script.runBy)
                }
                if let lastActivity {
                    GridRow {
                        Text("Last activity").foregroundStyle(.tertiary)
                        Text("\(Format.relative(lastActivity.date)) · \(lastActivity.summary)").lineLimit(1)
                    }
                }
                if let file {
                    GridRow {
                        Text("Changed").foregroundStyle(.tertiary)
                        Text("\(Format.relative(file.modified)) · \(file.lines) lines")
                    }
                }
            }
            .font(.caption)
            HStack(spacing: 14) {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([script.url]) }
                Button(showSource ? "Hide Source" : "View Source") { showSource.toggle() }
                    .disabled(file == nil)
            }
            .buttonStyle(.link)
            .font(.caption)
            if showSource, let file {
                ScrollView([.vertical, .horizontal]) {
                    Text(file.source)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 320)
                .background(.background.secondary, in: .rect(cornerRadius: 6))
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var status: some View {
        if file == nil {
            Label("Missing", systemImage: "xmark.circle.fill").foregroundStyle(.red).font(.caption)
        } else if file?.executable == false {
            Label("Not executable", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
        } else if file?.mirrored == false {
            Label("Backup copy out of date", systemImage: "clock.badge.exclamationmark").foregroundStyle(.orange).font(.caption)
                .help("The config mirror refreshes before each hourly backup.")
        } else {
            Label("Backed up", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
        }
    }
}
