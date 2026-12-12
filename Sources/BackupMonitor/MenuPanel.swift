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
            HStack(spacing: 12) {
                StatusCloud(health: model.health, height: 29).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.health.title).font(.title3.weight(.semibold))
                    Text(Paths.config.destination)
                        .font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(Paths.config.destination)
                }
            }
            if model.isBackingUp {
                RunningProgress()
                    .padding(12)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            }
            if let job = model.restoreJob, job.phase == .restoring { RestoreProgressRow(job: job) }
            if let message = model.attention ?? model.issues.first?.summary {
                Button {
                    model.requestedSection = model.attentionSection
                    openWindow(id: "main")
                    NSApp.activate()
                } label: {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.link)
            }
            Divider()
            facts
            Divider()
            actions
        }
        .padding(16)
        .frame(width: 368)
        .background(.ultraThickMaterial)
    }

    private var nextBackup: String {
        if model.isBackingUp {
            let interval = BackupConfig.intervalLength(Paths.config.backupIntervalMinutes)
            return "\(interval.capitalizedFirst) after this run"
        }
        guard let next = model.nextRun else { return model.backupJob.loaded ? "Pending" : "Unavailable" }
        return next <= .now ? "Due now" : Format.relative(next)
    }

    private var facts: some View {
        VStack(spacing: 10) {
            FactRow(icon: "clock", label: "Last backup", value: model.lastSuccess.map {
                "\(Format.clock($0)) · \(Format.relative($0).lowercased())"
            } ?? "Never")
            if let saved = model.runs.first(where: { $0.kind == .backup && $0.snapshot != nil }) {
                FactRow(icon: "arrow.up.circle", label: "Last upload", value: saved.menuUpload)
                    .help("Compressed data added to the repository by the last saved backup.")
            }
            FactRow(icon: "calendar", label: "Next backup", value: nextBackup)
            FactRow(icon: "checkmark.shield", label: "Restore test", value: model.lastTest.map {
                "\($0.shownOutcome.label) · \(Format.relative($0.date).lowercased())"
            } ?? "Not yet")
        }
    }

    private var actions: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if model.isBackingUp {
                    Button {
                        model.activityDay = nil
                        model.requestedSection = .activity
                        openWindow(id: "main")
                        NSApp.activate()
                    } label: {
                        Label("View Activity", systemImage: "waveform.path.ecg").frame(maxWidth: .infinity)
                    }
                } else {
                    Button {
                        Task { await model.backUpNow() }
                    } label: {
                        Label(model.startingBackup ? "Starting…" : "Back Up Now", systemImage: "arrow.clockwise.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(model.startingBackup || model.recoveryRunning)
                }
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
                Label("Open Restic Pilot", systemImage: "macwindow").frame(maxWidth: .infinity)
            }
            .keyboardShortcut("o")
            .controlSize(.large)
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
    let icon: String
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).frame(width: 16).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(label).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 0)
            Text(value).monospacedDigit().multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

/// Shown while a backup runs: live progress when the backup script reports it, otherwise an
/// indeterminate bar (runs started before progress reporting existed write no progress file).
struct RunningProgress: View {
    @Environment(BackupModel.self) private var model

    private var waitingText: String {
        if let start = model.lastStart, let saved = model.lastSuccess, saved >= start {
            return "Snapshot saved. Finishing backup…"
        }
        if let start = model.runStartedAt {
            return "Started \(Format.clock(start)). Waiting for progress…"
        }
        return "Preparing backup…"
    }

    var body: some View {
        if let progress = model.progress {
            ProgressSummary(progress: progress)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView().progressViewStyle(.linear)
                Text(waitingText)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Restic measures logical file sizes here, including unchanged and sparse files.
struct ProgressSummary: View {
    let progress: LiveProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("File data processed").fontWeight(.semibold)
                Spacer()
                if let percent = progress.processedPercent {
                    Text(percent).fontWeight(.semibold).foregroundStyle(.tint)
                }
            }
            .accessibilityElement(children: .combine)
            if let fraction = progress.fraction {
                ProgressView(value: fraction).accessibilityLabel("Backup processing")
            } else {
                ProgressView().progressViewStyle(.linear).accessibilityLabel("Counting files")
            }
            HStack {
                Text(progress.processedSize)
                Spacer()
                if let elapsed = progress.secondsElapsed, elapsed > 0 {
                    Text("\(Format.duration(TimeInterval(elapsed))) elapsed").foregroundStyle(.secondary)
                }
            }
            Text("Includes unchanged files. Upload size is reported when the backup finishes.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let file = progress.currentFiles?.first, !file.isEmpty {
                Label(URL(filePath: file).lastPathComponent, systemImage: "doc")
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .font(.callout).monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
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
                    Text("Restic Pilot is not set up").font(.headline)
                    Text("Nothing is being backed up yet.").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Text("Setup connects to your storage, picks what to back up and starts the first backup. It takes about five minutes.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(action: start) {
                Text("Set Up Restic Pilot…").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(16)
        .frame(width: 368)
        .background(.ultraThickMaterial)
    }
}
