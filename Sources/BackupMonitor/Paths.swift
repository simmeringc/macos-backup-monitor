import Foundation

/// Every file and job the app reads. They are written by the scripts in ~/.local/bin
/// (restic-data-backup, restic-data-watchdog, restic-data-configs). The app only appends restore
/// results to status.log.
enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let logDir = home.appending(path: "Library/Logs/restic-data")
    static let statusLog = logDir.appending(path: "status.log")
    static let lastSuccess = logDir.appending(path: "last-success")
    static let lastStart = logDir.appending(path: "last-start")
    /// When the backup script last exited; launchd starts the next run an hour after that.
    static let lastFinish = logDir.appending(path: "last-finish")
    static let lastCheck = logDir.appending(path: "last-check")
    static let lastPrune = logDir.appending(path: "last-prune")
    static let currentRun = logDir.appending(path: "current-run.jsonl")
    static let runningLock = logDir.appending(path: ".running")

    static let resticWrapper = home.appending(path: ".local/bin/restic-data")
    /// Shared with restic-data-backup: the folders the backup includes ("." is the whole home folder).
    static let backupPathsFile = home.appending(path: ".config/restic-data/backup-paths")
    /// Shared with restic-data-backup: the restic patterns the backup skips.
    static let excludesFile = home.appending(path: ".config/restic-data/excludes")

    static let backupJob = "com.simmeringc.restic-data-backup"
    static let watchdogJob = "com.simmeringc.restic-data-watchdog"
    static let jobInterval: TimeInterval = 3600

    /// The config mirror restic-data-configs writes into ~/data, which the backup carries to B2.
    static let configMirror = home.appending(path: "data/config-mirror/devices/My Mac/live")

    /// The mirror's name for a top-level item of home: the leading dot is dropped so nothing in
    /// ~/data is hidden (~/.claude is home/claude). Names further down keep their dots.
    static func mirrorName(_ name: String) -> String {
        name.hasPrefix(".") ? String(name.dropFirst()) : name
    }

    /// Mirror names restic-data-configs never writes from a hidden item (its `reserved` list, keep
    /// the two in step): a bot's folder, and Library, which mirrors ~/Library. Compared lowercased.
    static let mirrorReserved: Set<String> = ["hermit-bot", "library"]

    /// Where the mirror keeps a path relative to home: ".local/bin/x" is "home/local/bin/x".
    static func mirrorURL(forHomeRelative path: String) -> URL {
        let parts = path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        return configMirror.appending(path: "home/" + ([mirrorName(parts[0])] + parts.dropFirst()).joined(separator: "/"))
    }

    static let bucket = "my-mac-backup"
    static let endpoint = "s3.us-west-001.backblazeb2.com"
}
