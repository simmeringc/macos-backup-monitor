import AppKit
import ServiceManagement
import SwiftUI

/// The moving parts: launchd jobs, what gets backed up, retention, and the config mirror.
struct ScheduleView: View {
    @Environment(BackupModel.self) private var model
    @State private var mirror: MirrorInfo?
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    struct MirrorInfo { let files: Int; let updated: Date?; let brewEntries: Int }

    var body: some View {
        Form {
            Section("Backup Monitor") {
                Toggle("Open at login", isOn: Binding(
                    get: { openAtLogin },
                    set: { enabled in
                        do { enabled ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
                        catch { loginError = error.localizedDescription }
                        openAtLogin = SMAppService.mainApp.status == .enabled
                    }))
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }
            Section("Scheduled jobs") {
                JobRow(title: "Hourly backup", detail: "Mirrors configs, backs up, daily cleanup, monthly check and restore test",
                       label: Paths.backupJob, state: model.backupJob)
                JobRow(title: "Watchdog", detail: "Alerts when no backup has succeeded for 3 hours",
                       label: Paths.watchdogJob, state: model.watchdogJob)
            }
            Section("Retention") {
                LabeledContent("Every hour", value: "kept 7 days")
                LabeledContent("Every day", value: "kept 90 days")
                LabeledContent("After that", value: "hidden in B2 90 more days, then deleted")
                LabeledContent("Data check", value: "monthly, 5% re-downloaded")
                LabeledContent("Restore test", value: "monthly, 3 random files compared")
            }
            ScriptsSection()
            Section("Config mirror") {
                LabeledContent("Location") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Self.mirrorURL]) }
                        .buttonStyle(.link)
                }
                LabeledContent("Files", value: mirror.map { $0.files.formatted() } ?? "—")
                LabeledContent("Updated", value: Format.relative(mirror?.updated))
                LabeledContent("Brewfile entries", value: mirror.map { "\($0.brewEntries)" } ?? "—")
            }
            Section("Logs") {
                Button("Open log folder") { NSWorkspace.shared.open(Paths.logDir) }.buttonStyle(.link)
            }
        }
        .formStyle(.grouped)
        .task {
            mirror = await Self.readMirror()
        }
        .navigationTitle("Schedule")
    }

    nonisolated static let mirrorURL = Paths.home.appending(path: "data/config-mirror/devices/My Mac/live")

    private static func readMirror() async -> MirrorInfo {
        await Task.detached {
            let home = mirrorURL.appending(path: "home")
            var count = 0
            let walker = FileManager.default.enumerator(at: home, includingPropertiesForKeys: [.isRegularFileKey])
            while let url = walker?.nextObject() as? URL {
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { count += 1 }
            }
            let brewfile = mirrorURL.appending(path: "Brewfile")
            let updated = (try? brewfile.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let entries = ((try? String(contentsOf: brewfile, encoding: .utf8)) ?? "")
                .split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.isEmpty }.count
            return MirrorInfo(files: count, updated: updated, brewEntries: entries)
        }.value
    }
}

private struct JobRow: View {
    let title: String
    let detail: String
    let label: String
    let state: JobState

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if !state.loaded {
                    Label("Not loaded", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                } else if state.running {
                    Label("Running", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.blue)
                } else if let exit = state.lastExit, exit != 0 {
                    Label("Last run failed (\(exit))", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    Label("Scheduled", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Text("\(state.runs) runs since login").font(.caption).foregroundStyle(.secondary)
            }
        }
        .help(label)
    }
}
