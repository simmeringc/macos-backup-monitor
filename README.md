# Backup Monitor

A native macOS menu bar app for the restic backup of this Mac to Backblaze B2. It shows the
backup's health at a glance, explains every run, and audits the protections around it. It
reads what the backup scripts write and asks restic and B2 directly. It changes nothing on
its own: Back Up Now starts the backup job, and Restore writes into a new folder you confirm.

## What it shows

| Section | Contents |
|---|---|
| Menu bar | Backblaze flame; a dot when attention is needed (blue running, orange late, red failing) |
| Overview | Health, live upload progress, last and next backup, cleanup and integrity check |
| Activity | Every event from `status.log`: runs, interrupted runs, config mirror, cleanup, checks, alerts sent, restores; filter by today, 7 days, 30 days or all time |
| Snapshots | Every snapshot, and the files that changed versus the one before |
| Restore | Browse any snapshot like a folder, find every version of a file, and restore files or folders into a new dated folder (default `~/Downloads/<date>_restore-<snapshot>`), with size check, progress and stop |
| Storage | Size in B2, monthly cost estimate, upload and stored-size history (30 days to all time, grouped by day, week or month), B2 caps |
| Coverage | The home folder as a tree: backed up, waiting for first backup, via config mirror, not backed up (judged against the latest snapshot) |
| Schedule | The two launchd jobs, retention, the config mirror, open at login |
| Security | Live checks: key cannot delete, one bucket, 90-day lifecycle, Full Disk Access, restic pinned, optional deny rules for command-line tools (so they cannot prune the repository or read its keys), Keychain |

It also shows the backup alerts: the scripts call `restic-data-notify`, which opens
`backup-monitor://notify?subtitle=…&message=…`. Clicking an alert opens the window.

## How it fits together

| Piece | Location |
|---|---|
| Backup scripts | `~/.local/bin/restic-data*` (not in this repo; mirrored hourly into `~/data`) |
| Folders backed up | `~/.config/restic-data/backup-paths`, read by the backup script and by Coverage |
| Scheduled jobs | `~/Library/LaunchAgents/com.simmeringc.restic-data-{backup,watchdog}.plist` |
| Logs the app reads | `~/Library/Logs/restic-data/` (`status.log`, `last-*`, `current-run.jsonl`) |
| Repository queries | `restic-data <command> --json --no-lock` (never blocks a running backup); restores take restic's shared lock |
| Secrets | Login Keychain; the app reads the B2 key only to ask B2 what the key may do |

## Build

```sh
scripts/build-app.sh            # build, install to ~/Applications/Backup Monitor.app, launch
scripts/build-app.sh --no-run   # build and install only
```

Requires Xcode (Swift 6) and macOS 15 or later.

## Screenshots for review

The app can render every screen itself, in light and dark, without Screen Recording permission:

```sh
"$HOME/Applications/Backup Monitor.app/Contents/MacOS/BackupMonitor" --snapshot <folder>
```

Add `--scale-test` to render Storage, Activity and every history range from two years of
synthetic hourly history instead of the real log, and to time parsing it (`scale-test.txt`).
