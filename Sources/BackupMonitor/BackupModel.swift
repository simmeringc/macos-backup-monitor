import Foundation
import Observation

/// Everything the app shows, refreshed every 10 seconds from the log files and launchd.
@MainActor @Observable
final class BackupModel {
    enum Health { case healthy, running, late, failing, unknown }

    private(set) var runs: [RunRecord] = []
    private(set) var lastSuccess: Date?
    private(set) var lastStart: Date?
    private(set) var lastCheckMonth: String?
    private(set) var lastPruneDay: String?
    private(set) var backupJob = JobState()
    private(set) var watchdogJob = JobState()
    private(set) var progress: LiveProgress?
    private(set) var refreshedAt: Date?
    private(set) var startingBackup = false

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
        let statusText = (try? String(contentsOf: Paths.statusLog, encoding: .utf8)) ?? ""
        lastSuccess = Self.readEpoch(Paths.lastSuccess)
        lastStart = Self.readEpoch(Paths.lastStart)
        lastCheckMonth = Self.readText(Paths.lastCheck)
        lastPruneDay = Self.readText(Paths.lastPrune)
        watchdogJob = await JobState.read(label: Paths.watchdogJob)
        let wasBackingUp = isBackingUp
        backupJob = await JobState.read(label: Paths.backupJob)
        runs = RunRecord.parse(statusText, backupRunning: isBackingUp).reversed()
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
        if isBackingUp { return lastBackupRun?.outcome == .fail ? .failing : .running }
        guard let lastSuccess else { return runs.isEmpty ? .unknown : .failing }
        if lastBackupRun?.outcome == .fail { return .failing }
        if lastBackupRun?.outcome == .warn { return .late }
        let age = Date.now.timeIntervalSince(lastSuccess)
        if age > 3 * 3600 { return .failing }
        if age > 1.5 * 3600 { return .late }
        return .healthy
    }

    /// launchd fires the job every hour counted from when it last started.
    var nextRun: Date? {
        guard let lastStart, !isBackingUp else { return nil }
        var next = lastStart.addingTimeInterval(Paths.jobInterval)
        while next < .now { next = next.addingTimeInterval(Paths.jobInterval) }
        return next
    }

    var recentFailures: [RunRecord] {
        let dayAgo = Date.now.addingTimeInterval(-86_400)
        return runs.filter { [.fail, .warn].contains($0.outcome) && $0.date > dayAgo }
    }

    func backUpNow() async {
        guard !isBackingUp else { return }
        startingBackup = true
        _ = await Shell.run("/bin/launchctl", ["kickstart", "gui/\(getuid())/\(Paths.backupJob)"])
        try? await Task.sleep(for: .seconds(2))
        await refresh()
        startingBackup = false
    }

    private static func resticStartTime() async -> Date? {
        let pid = await Shell.run("/usr/bin/pgrep", ["-f", "^/opt/homebrew/bin/restic backup"]).output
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
