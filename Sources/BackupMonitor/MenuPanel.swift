import SwiftUI

/// The panel that drops down from the menu bar icon.
struct MenuPanel: View {
    @Environment(BackupModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if Paths.config.found { status } else { setUp }
    }

    /// Before setup there is nothing to report, only the way in.
    private var setUp: some View {
        SetupPrompt {
            model.setupActive = true
            openWindow(id: "main")
            NSApp.activate()
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if model.isBackingUp { RunningProgress() }
            if let job = model.restoreJob, job.phase == .restoring { RestoreProgressRow(job: job) }
            Divider()
            facts
            if let message = model.attention ?? model.issues.first?.summary {
                Button {
                    model.requestedSection = model.attentionSection
                    openWindow(id: "main")
                    NSApp.activate()
                } label: { Label(message, systemImage: "exclamationmark.triangle").multilineTextAlignment(.leading) }
                .buttonStyle(.link)
            }
            Divider()
            actions
        }
        .padding(16)
        .frame(width: 320)
        .background(.ultraThickMaterial)
    }

    private var header: some View {
        HStack(spacing: 10) {
            StatusCloud(health: model.health, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.health.title).font(.headline)
                Text("Last backup \(Format.relative(model.lastSuccess).lowercased())")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private var facts: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            FactRow(label: "Last backup", value: Format.clock(model.lastSuccess))
            FactRow(label: "Next backup", value: model.isBackingUp ? "After this one" : Format.relative(model.nextRun))
            FactRow(label: "Restore test", value: model.lastTest.map { $0.shownOutcome.label + " · " + Format.relative($0.date) } ?? "Not yet")
            if let run = model.lastBackupRun, run.outcome != .fail {
                FactRow(label: "Last upload", value: run.uploadedBytes.map { $0 == 0 ? "Nothing new" : Format.bytes($0) } ?? "—")
            }
            FactRow(label: "Destination", value: Paths.config.destination)
        }
        .font(.callout)
    }

    private var actions: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    Task { await model.backUpNow() }
                } label: {
                    Label(model.startingBackup ? "Starting…" : "Back Up Now", systemImage: "arrow.clockwise.circle").frame(maxWidth: .infinity)
                }
                .disabled(model.isBackingUp || model.startingBackup || model.recoveryRunning)
                Button {
                    model.requestedSection = .restore
                    openWindow(id: "main")
                    NSApp.activate()
                } label: {
                    Label("Restore Files…", systemImage: "clock.arrow.circlepath").frame(maxWidth: .infinity)
                }
                .help("Browse a snapshot and restore files from it")
            }
            Button {
                openWindow(id: "main")
                NSApp.activate()
            } label: {
                Text("Open Backup Monitor").frame(maxWidth: .infinity)
            }
            .keyboardShortcut("o")
            .buttonStyle(.borderedProminent)
        }
    }
}

/// A restore running in the window, shown here so it is visible from the menu bar.
private struct RestoreProgressRow: View {
    let job: RestoreJob
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Restoring \(job.title)", systemImage: "clock.arrow.circlepath").font(.callout.weight(.semibold))
            ProgressView(value: job.progress?.percentDone ?? 0)
            Text("\(Int((job.progress?.percentDone ?? 0) * 100))% · \(Format.bytes(job.progress?.bytesRestored ?? 0)) of \(Format.bytes(job.progress?.totalBytes ?? job.bytes))")
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

private struct FactRow: View {
    let label: String
    let value: String
    var body: some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }
}

/// Shown while a backup runs: live progress when the backup script reports it, otherwise an
/// indeterminate bar (runs started before progress reporting existed write no progress file).
struct RunningProgress: View {
    @Environment(BackupModel.self) private var model

    private var startedText: String {
        guard let start = model.runStartedAt else { return "In progress." }
        return "Started \(Format.clock(start)), running \(Format.duration(Date.now.timeIntervalSince(start)))."
    }

    /// The backup script records last-start just before restic begins; a run that started
    /// earlier than that file predates progress reporting.
    private var reportsProgress: Bool {
        guard let start = model.runStartedAt, let scripted = model.lastStart else { return false }
        return abs(start.timeIntervalSince(scripted)) < 600
    }
    var body: some View {
        if let progress = model.progress {
            ProgressSummary(progress: progress)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView().progressViewStyle(.linear)
                Text(startedText + (reportsProgress ? " Waiting for the first progress update…" : " Detailed progress starts with the next run."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Upload progress, shared by the menu panel and the Overview.
struct ProgressSummary: View {
    let progress: LiveProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: progress.percentDone)
            HStack {
                Text("\(Int(progress.percentDone * 100))% · \(Format.bytes(progress.bytesDone)) of \(Format.bytes(progress.totalBytes))")
                Spacer()
                if let remaining = progress.secondsRemaining, remaining > 0 {
                    Text("\(Format.duration(TimeInterval(remaining))) left")
                }
            }
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            if let file = progress.currentFiles?.first {
                Text(URL(filePath: file).lastPathComponent)
                    .font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
            }
        }
    }
}

/// The menu bar panel before setup.
struct SetupPrompt: View {
    var start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                StatusCloud(health: .unknown, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Backup Monitor is not set up").font(.headline)
                    Text("Nothing is being backed up yet.").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Text("Setup connects to your storage, picks what to back up and starts the first backup. It takes about five minutes.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(action: start) {
                Text("Set Up Backup Monitor…").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(16)
        .frame(width: 320)
        .background(.ultraThickMaterial)
    }
}
