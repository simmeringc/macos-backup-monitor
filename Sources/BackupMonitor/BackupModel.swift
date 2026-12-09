import Foundation
import Observation

/// Everything the app shows, refreshed every 10 seconds from the log files and launchd.
@MainActor @Observable
final class BackupModel {
    enum Health { case healthy, running, warning, late, failing, unknown }

    private(set) var runs: [RunRecord] = []
    private var parsedLines: [RunRecord] = []
    private var statusSignature: String?
    private(set) var lastSuccess: Date?
    private(set) var lastStart: Date?
    private(set) var lastFinish: Date?
    private(set) var lastCheckMonth: String?
    private(set) var lastPruneDay: String?
    private(set) var backupJob = JobState()
    private(set) var watchdogJob = JobState()
    private(set) var progress: LiveProgress?
    private(set) var refreshedAt: Date?
    private(set) var startingBackup = false
    /// Set by the menu panel to open the window on a section.
    var requestedSection: SidebarItem?
    /// The window shows setup instead of the sections: on a Mac with no settings yet, or when
    /// setup is run again from Schedule.
    var setupActive = !Paths.config.found
    /// The restore shown in the Restore sheet. Kept here so it survives leaving the section.
    var restoreJob: RestoreJob?

    // Repository data from restic (slower; refreshed every 10 minutes and after each backup).
    private(set) var snapshots: [Snapshot] = []
    private(set) var stats: RepoStats?
    private(set) var repoError: String?
    private(set) var loadingRepository = false
    private(set) var repositoryLoadedAt: Date?
    private var repositoryAttemptAt: Date?

    // Security audit (talks to B2; run when the section opens).
    private(set) var auditItems: [AuditItem] = []
    private(set) var auditing = false
    private(set) var auditedAt: Date?

    private(set) var diskFree: Int64?
    /// When the running restic backup process started (from the process itself, so it is known
    /// even for runs that write no progress file).
    private(set) var runStartedAt: Date?

    init() {
        Task { await self.refreshLoop() }
    }

    private func refreshLoop() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(10))
        }
    }

    func refresh() async {
        ConfigStore.shared.reload()
        lastSuccess = Self.readEpoch(Paths.lastSuccess)
        lastStart = Self.readEpoch(Paths.lastStart)
        lastFinish = Self.readEpoch(Paths.lastFinish)
        lastCheckMonth = Self.readText(Paths.lastCheck)
        lastPruneDay = Self.readText(Paths.lastPrune)
        watchdogJob = await JobState.read(label: Paths.watchdogJob)
        let wasBackingUp = isBackingUp
        backupJob = await JobState.read(label: Paths.backupJob)
        // status.log only changes a few times an hour; parse it only then.
        let attributes = try? FileManager.default.attributesOfItem(atPath: Paths.statusLog.path(percentEncoded: false))
        let signature = "\((attributes?[.size] as? Int) ?? -1)-\((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        if signature != statusSignature && statusSignature != "synthetic" {
            // Lossy decode: one malformed byte must not hide every run.
            let text = (try? Data(contentsOf: Paths.statusLog)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            parsedLines = await Task.detached { RunRecord.parseLines(text) }.value
            statusSignature = signature
        }
        // Reassign only on change: every view showing runs redraws when it is set.
        let latest = Array(RunRecord.markInterrupted(parsedLines, backupRunning: isBackingUp).reversed())
        if latest != runs { runs = latest }
        progress = isBackingUp ? LiveProgress.read(from: Paths.currentRun) : nil
        runStartedAt = isBackingUp ? await Self.resticStartTime() : nil
        diskFree = (try? Paths.home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        refreshedAt = .now
        // A backup just finished: the snapshot list and sizes changed.
        let stale = repositoryAttemptAt.map { Date.now.timeIntervalSince($0) > 600 } ?? true
        if (wasBackingUp && !isBackingUp) || stale { Task { await loadRepository() } }
    }

    func loadRepository() async {
        guard !loadingRepository else { return }
        loadingRepository = true
        repositoryAttemptAt = .now
        defer { loadingRepository = false }
        do {
            async let list = Restic.snapshots()
            async let size = Restic.stats()
            snapshots = try await list
            stats = try await size
            repoError = nil
            repositoryLoadedAt = .now
        } catch {
            repoError = error.localizedDescription
        }
    }

    func runAudit() async {
        guard !auditing else { return }
        auditing = true
        auditItems = await Audit.run(lastBackup: lastBackupRun, latestSnapshot: snapshots.first)
        auditedAt = .now
        auditing = false
    }

    /// A backup is running when launchd says the job is running (the lock alone can be stale).
    var isBackingUp: Bool { backupJob.running }

    /// The latest finished backup (succeeded, partial, failed or interrupted).
    var lastBackupRun: RunRecord? { runs.first { $0.kind == .backup && [.ok, .warn, .fail].contains($0.outcome) } }

    var lastCleanup: RunRecord? { runs.first { $0.kind == .cleanup } }
    var lastCheck: RunRecord? { runs.first { $0.kind == .check } }

    var health: Health {
        Self.health(isBackingUp: isBackingUp, lastBackupRun: lastBackupRun, lastSuccess: lastSuccess, hasRuns: !runs.isEmpty,
                    interval: Paths.jobInterval, watchdog: TimeInterval(Paths.config.watchdogHours) * 3600)
    }

    /// Age of the last success past which the icon turns late (yellow) and failing (red).
    nonisolated static func lateAfter(interval: TimeInterval) -> TimeInterval { 1.5 * interval }
    nonisolated static func failingAfter(interval: TimeInterval, watchdog: TimeInterval) -> TimeInterval { max(watchdog, 2 * interval) }

    /// "90 minutes", "3 hours": whole hours as hours, anything else in minutes.
    nonisolated static func span(_ seconds: TimeInterval) -> String {
        let hours = Int((seconds / 3600).rounded())
        if seconds.truncatingRemainder(dividingBy: 3600) == 0 { return "\(hours) hour\(hours == 1 ? "" : "s")" }
        return "\(Int((seconds / 60).rounded())) minutes"
    }

    /// Failing (red) once the watchdog would alert (3 hours by default) or when the last run
    /// failed; late (yellow) after one and a half intervals between backups, even if the last run
    /// also had warnings, so an overdue backup is never hidden; otherwise warning (orange) when the
    /// last run was saved but couldn't read some files or lost files that vanished mid-backup.
    nonisolated static func health(isBackingUp: Bool, lastBackupRun: RunRecord?, lastSuccess: Date?, hasRuns: Bool,
                                   interval: TimeInterval = 3600, watchdog: TimeInterval = 3 * 3600,
                                   now: Date = .now) -> Health {
        if isBackingUp { return lastBackupRun?.outcome == .fail ? .failing : .running }
        guard let lastSuccess else { return hasRuns ? .failing : .unknown }
        if lastBackupRun?.outcome == .fail { return .failing }
        let age = now.timeIntervalSince(lastSuccess)
        if age > Self.failingAfter(interval: interval, watchdog: watchdog) { return .failing }
        if age > Self.lateAfter(interval: interval) { return .late }
        if lastBackupRun?.shownOutcome == .warn { return .warning }   // saved, but files unreadable or vanished
        return .healthy
    }

    /// launchd (StartInterval) starts the job an hour after the previous run exits, so a long run
    /// pushes the schedule back. Without a recorded exit, the last event the job logged stands in.
    /// If that hour has passed (the Mac was asleep), launchd runs the job as soon as it can.
    var nextRun: Date? {
        guard !isBackingUp else { return nil }
        let jobKinds: Set<RunRecord.Kind> = [.backup, .configs, .cleanup, .check, .size, .restoreTest]
        guard let finished = lastFinish ?? runs.first(where: { jobKinds.contains($0.kind) })?.date else { return nil }
        return max(finished.addingTimeInterval(Paths.jobInterval), .now)
    }

    var recentFailures: [RunRecord] {
        let dayAgo = Date.now.addingTimeInterval(-86_400)
        return runs.filter { [.fail, .warn].contains($0.shownOutcome) && $0.kind != .restore && $0.date > dayAgo }
    }

    func backUpNow() async {
        guard !isBackingUp else { return }
        startingBackup = true
        _ = await Shell.run("/bin/launchctl", ["kickstart", "gui/\(getuid())/\(Paths.backupJob)"])
        try? await Task.sleep(for: .seconds(2))
        await refresh()
        startingBackup = false
    }

    /// Developer scale test (`--snapshot <dir> --scale-test`): replaces the log with two years of
    /// synthetic hourly history so charts and tables can be checked at the size they will reach.
    func loadSyntheticHistory() -> TimeInterval {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        var lines: [String] = []
        var generator = SystemRandomNumberGenerator()
        let hours = 2 * 365 * 24
        let start = Date.now.addingTimeInterval(-Double(hours) * 3600)
        for hour in 0..<hours {
            let date = start.addingTimeInterval(Double(hour) * 3600)
            let stamp = formatter.string(from: date)
            lines.append("\(stamp) START backup 13 folders")
            if hour % 997 == 0 {
                lines.append("\(stamp) FAIL exit 1  no snapshot  \"unable to open repository\"")
                lines.append("\(stamp) ALERT Backup failed: unable to open repository.")
                continue
            }
            let bytes = Int64(pow(10, Double.random(in: 4...9, using: &generator)))
            lines.append("\(stamp) OK   snapshot \(String(format: "%08x", hour))  \(hour % 40) new, \(hour % 90) changed  +\(bytes) bytes  \(60 + hour % 120)s")
            if hour % 24 == 3 {
                let size = Int64(1.5e12 + Double(hour) / Double(hours) * 1.1e12)
                lines.append("\(stamp) OK   forget+prune  removed \(hour % 5) snapshots  40s")
                lines.append("\(stamp) OK   repository size \(size) bytes")
            }
        }
        let clock = ContinuousClock.now
        parsedLines = RunRecord.parseLines(lines.joined(separator: "\n"))
        runs = RunRecord.markInterrupted(parsedLines, backupRunning: false).reversed()
        statusSignature = "synthetic"
        let elapsed = ContinuousClock.now - clock
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    private static func resticStartTime() async -> Date? {
        let pid = await Shell.run("/usr/bin/pgrep", ["-f", "^\(Paths.config.resticBinary) backup"]).output
            .split(separator: "\n").first.map(String.init)
        guard let pid else { return nil }
        let started = await Shell.run("/bin/ps", ["-o", "lstart=", "-p", pid]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter.date(from: started.replacingOccurrences(of: "  ", with: " "))
    }

    private static func readText(_ url: URL) -> String? {
        (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func readEpoch(_ url: URL) -> Date? {
        readText(url).flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
    }
}
