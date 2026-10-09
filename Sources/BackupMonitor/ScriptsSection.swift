import AppKit
import SwiftUI

/// One file a job depends on: a script in ~/.local/bin or a launchd plist, described in plain words.
struct BackupScript: Identifiable, Sendable {
    let name: String
    /// Relative to home, e.g. ".local/bin/restic-data-backup".
    let relativePath: String
    let summary: String
    /// When it runs inside its job: launchd starts the job hourly; the backup script itself runs
    /// the daily and monthly tasks on the first run that finds them due.
    let cadence: String
    /// The status.log event this file's work records, used for "Last activity".
    let activity: @Sendable (RunRecord) -> Bool
    var id: String { relativePath }
    var url: URL { Paths.home.appending(path: relativePath) }
    /// The copy the config mirror keeps in ~/data, which the backup carries to B2.
    var mirrorURL: URL { Paths.mirrorURL(forHomeRelative: relativePath) }

    private static func script(_ name: String, _ cadence: String, _ summary: String,
                               activity: @escaping @Sendable (RunRecord) -> Bool = { _ in false }) -> BackupScript {
        BackupScript(name: name, relativePath: ".local/bin/\(name)", summary: summary, cadence: cadence, activity: activity)
    }

    private static func setting(_ name: String, _ summary: String) -> BackupScript {
        BackupScript(name: name, relativePath: ".config/restic-data/\(name)", summary: summary,
                     cadence: "Read every hour", activity: { _ in false })
    }

    private static func plist(_ label: String, _ cadence: String, _ summary: String) -> BackupScript {
        BackupScript(name: "\(label).plist", relativePath: "Library/LaunchAgents/\(label).plist", summary: summary,
                     cadence: cadence, activity: { _ in false })
    }

    static let wrapper = script("restic-data", "Every restic call",
        "Runs restic against the B2 repository. Reads the backup password and B2 key from Keychain, so nothing secret is in a file. Every script and this app go through it.")
    static let notify = script("restic-data-notify", "When something fails",
        "Records an alert in status.log and shows it as a Backup Monitor notification, or a plain macOS notification if the app is missing.",
        activity: { $0.kind == .alert })

    /// The hourly job, in the order it runs things.
    static let backupJob: [BackupScript] = [
        plist(Paths.backupJob, "Every hour", "Tells launchd to run restic-data-backup every hour and at login."),
        script("restic-data-backup", "Every hour",
               "Mirrors config files and backs up the folders in backup-paths (or the whole home folder), skipping what the excludes file lists. On the first run of the day it also removes old snapshots and records the repository size; on the first run of the month it runs the 5% check and the restore test. Writes every result to status.log.",
               activity: { $0.kind == .backup && $0.outcome != .start }),
        setting("backup-paths", "The folders the backup includes, one per line; \".\" is the whole home folder. Coverage reads it too."),
        setting("excludes", "What the backup skips: caches, logs, Trash, sockets and temporary files, rebuildable tool output (node_modules, .venv), system indexes, indexes and caches an app rebuilds (Mail's Envelope Index, the Photos search index and media analysis, Chrome's Safe Browsing lists), macOS prediction and usage data, system files no app may read, Claude desktop's VM disk image, app sandboxes (~/Library/Containers), and login files tied to this Mac. Folders marked with CACHEDIR.TAG by their build tool are skipped as well. Coverage shows both, with the reason."),
        script("restic-data-configs", "Every hour",
               "Before each backup: copies config files into ~/data so the backup carries them (shell settings and history, ~/.config, Claude settings, these scripts, LaunchAgents, fonts) and writes a Brewfile.",
               activity: { $0.kind == .configs }),
        script("restic-data-restore-test", "Monthly",
               "On the first run of the month, after the 5% check: restores 3 random unchanged files under ~/data and compares them byte for byte with the originals.",
               activity: { $0.kind == .restoreTest }),
        wrapper,
        notify,
    ]

    static let watchdogJob: [BackupScript] = [
        plist(Paths.watchdogJob, "Every hour", "Tells launchd to run restic-data-watchdog every hour."),
        script("restic-data-watchdog", "Every hour",
               "Alerts when no backup has succeeded for 3 hours. Stays quiet while a backup or check is still running, unless it has run for over 12 hours.",
               activity: { $0.kind == .watchdog }),
        notify,
    ]

    static let byHand: [BackupScript] = [
        script("restic-data-status", "By hand",
               "Prints a one-screen status in a terminal: last success, whether a run is going, recent log lines and snapshots."),
    ]

    static var all: [BackupScript] {
        var seen = Set<String>()
        return (backupJob + watchdogJob + byHand).filter { seen.insert($0.id).inserted }
    }
}

/// What the app knows about each file on disk, read off the main thread.
struct ScriptFile: Sendable {
    let modified: Date?
    let lines: Int
    let source: String
    let executable: Bool
    let mirrored: Bool

    static func readAll() async -> [String: ScriptFile] {
        await Task.detached {
            var result: [String: ScriptFile] = [:]
            for script in BackupScript.all {
                let path = script.url.path(percentEncoded: false)
                guard let data = FileManager.default.contents(atPath: path) else { continue }
                let source = String(decoding: data, as: UTF8.self)
                let modified = (try? script.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                result[script.id] = ScriptFile(
                    modified: modified,
                    lines: source.split(separator: "\n", omittingEmptySubsequences: false).count,
                    source: source,
                    executable: !script.relativePath.hasPrefix(".local/bin/") || FileManager.default.isExecutableFile(atPath: path),
                    mirrored: FileManager.default.contents(atPath: script.mirrorURL.path(percentEncoded: false)) == data)
            }
            return result
        }.value
    }
}

/// The files behind one job, shown when its row is expanded.
struct JobFiles: View {
    @Environment(BackupModel.self) private var model
    let scripts: [BackupScript]
    let files: [String: ScriptFile]

    var body: some View {
        ForEach(scripts) { script in
            ScriptRow(script: script, file: files[script.id], lastActivity: model.runs.first(where: script.activity))
        }
    }
}

/// A job's summary line; a short count of its files sits beside the status.
struct FilesBadge: View {
    let scripts: [BackupScript]
    let files: [String: ScriptFile]

    /// Missing or not executable: the job will fail.
    private var broken: Int { scripts.filter { files[$0.id].map { !$0.executable } ?? true }.count }
    /// Edited since the config mirror last ran: fine, backed up with the next run.
    private var pending: Int { scripts.filter { files[$0.id].map { $0.executable && !$0.mirrored } ?? false }.count }
    private var count: String { "\(scripts.count) file\(scripts.count == 1 ? "" : "s")" }

    var body: some View {
        if broken > 0 {
            Text("\(count) · \(broken) missing or not executable").foregroundStyle(.orange)
        } else if pending > 0 {
            Text("\(count) · \(pending) changed since the last backup").foregroundStyle(.secondary)
        } else {
            Text("\(count), all backed up").foregroundStyle(.secondary)
        }
    }
}

private struct ScriptRow: View {
    let script: BackupScript
    let file: ScriptFile?
    let lastActivity: RunRecord?
    @State private var showSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: script.relativePath.hasSuffix(".plist") ? "clock"
                      : script.relativePath.hasPrefix(".config/") ? "doc.text" : "terminal")
                    .foregroundStyle(.secondary).frame(width: 16)
                Text(script.name).font(.callout.monospaced().weight(.medium))
                Text(script.cadence)
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary.opacity(0.7), in: .capsule)
                Spacer()
                status
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(script.summary).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(details).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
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
                    .frame(height: 300)
                    .background(.background.secondary, in: .rect(cornerRadius: 6))
                }
            }
            .padding(.leading, 24)
        }
        .padding(.vertical, 3)
    }

    private var details: String {
        var parts: [String] = []
        if let lastActivity { parts.append("Last activity \(Format.relative(lastActivity.date).lowercased()): \(lastActivity.summary)") }
        if let file { parts.append("changed \(Format.relative(file.modified).lowercased()), \(file.lines) lines") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var status: some View {
        Group {
            if file == nil {
                Label("Missing", systemImage: "xmark.circle.fill").foregroundStyle(.red)
            } else if file?.executable == false {
                Label("Not executable", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else if file?.mirrored == false {
                Label("Changed since the last backup", systemImage: "clock.arrow.circlepath").foregroundStyle(.secondary)
                    .help("The config mirror copies it into ~/data before the next hourly backup.")
            } else {
                Label("Backed up", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
        }
        .font(.caption)
    }
}
