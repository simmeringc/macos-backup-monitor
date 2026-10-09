# Backup Monitor

A native macOS menu bar app for the restic backup of this Mac to Backblaze B2. It shows the
backup's health at a glance, explains every run, and audits the protections around it. It
reads what the backup scripts write and asks restic and B2 directly. It changes nothing on
its own: Back Up Now starts the backup job, and Restore writes into a new folder you confirm.

## What it shows

| Section | Contents |
|---|---|
| Menu bar | Backblaze flame; a dot when attention is needed (blue running, orange warning or late, red failing). Files that vanished mid-backup (logged OK by the script) count as a warning everywhere, with the note kept |
| Overview | Health, live upload progress, last and next backup, cleanup and integrity check |
| Activity | Every event from `status.log`: runs, interrupted runs, config mirror, cleanup, checks, alerts sent, restores; filter by today, 7 days, 30 days or all time |
| Snapshots | Every snapshot, and the files that changed versus the one before |
| Restore | Browse any snapshot like a folder, find every version of a file, and restore files or folders into a new dated folder (default `~/Downloads/<date>_restore-<snapshot>`), with size check, progress and stop |
| Storage | Size in B2, monthly cost estimate, upload and stored-size history (30 days to all time, grouped by day, week or month), and today's estimated use against the B2 daily caps (caps entered in the app: B2 has no API for them) |
| Coverage | The home folder as a tree: backed up, waiting for first backup, partly backed up, via config mirror, skipped (with the reason), not backed up (judged against the latest snapshot and the excludes file). When the backup covers the whole home folder, every item is backed up directly unless the excludes file skips it, and folders with skipped contents show as partly backed up. With a folder list, every hidden file and folder is instead marked by what the config mirror copied of it: all, part (with what was copied) or none |
| Schedule | The two launchd jobs, retention, every backup script (what it does, what runs it, last activity, whether the backed-up copy is current, source), the config mirror, open at login |
| Security | Live checks: key cannot delete, one bucket, 90-day lifecycle, Full Disk Access, restic pinned, optional deny rules for command-line tools (so they cannot prune the repository or read its keys), Keychain, notifications allowed, and a standing warning that there are no off-Mac alerts (if the Mac is off or asleep, or the app has quit, nobody is told backups stopped; fix: an external heartbeat such as Healthchecks.io); the monthly data checks and restore tests |

It also shows the backup alerts: the scripts call `restic-data-notify`, which opens
`backup-monitor://notify?subtitle=…&message=…`. Clicking an alert opens the window.

## How it fits together

| Piece | Location |
|---|---|
| Backup scripts | `~/.local/bin/restic-data*` (not in this repo; mirrored hourly into `~/data`, described in Schedule) |
| Config mirror | `restic-data-configs` copies selected hidden files into `~/data/config-mirror/devices/<this Mac>/live/home`, dropping the leading dot of each top-level name (`~/.claude` is `home/claude`); it never deletes `home/hermit-bot` |
| Restore test | `restic-data-restore-test`, monthly: restores 3 random unchanged files under `~/data` and compares them byte for byte |
| Folders backed up | `~/.config/restic-data/backup-paths`, read by the backup script and by Coverage: folders relative to home, or `.` for the whole home folder. Backups use `--group-by host`, so a changed list still finds the previous snapshot and skips unchanged files |
| What is skipped | Only caches (including rebuildable tool output such as node_modules), logs (including crash dumps), Trash, sockets and temporary files, system indexes (Spotlight, Biome), indexes and caches an app rebuilds (Mail's Envelope Index and remote-content cache, Shortcuts' ToolKit, Chrome's Safe Browsing lists and segmentation_platform metrics, the Photos library's search index and media analysis, the iMessage lookup cache, the System Settings cache), macOS prediction and usage data (DuetExpertCenter, Knowledge, PersonalizationPortrait, the MicroLocation daemon's database, Daemon Containers ActionTranscript, every Saved Application State window-restore folder), two macOS system files no app may read (they fail every run), a desktop app's VM disk image (rebuilt by the app and rewritten every run), all app sandboxes in `~/Library/Containers` (mostly temp files and caches; a macOS attribute on each sandbox folder made restic re-upload about 300 MB every hour, so app data that lives only there, such as a clipboard manager's history, is not backed up; shared `Group Containers` still are), online-only iCloud files (`--exclude-cloud-files`, so they are never downloaded) and login files tied to this Mac; all of `~/Library` (Mail, Messages, app data, Preferences) is otherwise backed up. Folders marked with `CACHEDIR.TAG` (`--exclude-caches`) plus the restic patterns in `~/.config/restic-data/excludes`. Coverage matches them the way restic does (`$HOME`, `**`, later `!` lines put things back) and shows the `# Skipped: <reason>` comment above each block. Rebuildable names (node_modules, .venv and similar) never apply inside `~/Applications` or `~/.vscode/extensions`, where apps and extensions carry them as part of the install |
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

The build signs with a self-signed "Backup Monitor Local Signing" code-signing certificate from
the login keychain when it exists (Keychain Access > Certificate Assistant > Create a
Certificate, type Code Signing), so macOS keeps the app's permissions across rebuilds.
Without it the app is signed ad hoc.

```sh
swift test                      # status.log parsing, health, coverage, cap math, storage history, alerts check
```

## Screenshots for review

The app can render every screen itself, in light and dark, without Screen Recording permission:

```sh
"$HOME/Applications/Backup Monitor.app/Contents/MacOS/BackupMonitor" --snapshot <folder>
```

Add `--scale-test` to render Storage, Activity and every history range from two years of
synthetic hourly history instead of the real log, and to time parsing it (`scale-test.txt`).

## Recovering after losing this Mac

Everything needed is in B2 and your password manager; nothing here is secret. The steps restore `~/data`
first, because it carries the backup scripts, launchd jobs and settings (the config mirror),
then rebuild the backup on the new Mac.

From your password manager you need the **restic repository password** and the **B2 master application
key** (key ID and key), plus the Backblaze account login.

1. **Install restic.** Install Homebrew, then `brew install restic`. Any restic from 0.19 on
   reads this repository.
2. **Allow the download.** In the B2 console, under Caps & Alerts, set the daily download cap
   above what you will restore (a full restore can be large). A cap stops a restore partway.
3. **Connect to the repository** in a terminal, using the master key for now:

   ```sh
   export RESTIC_REPOSITORY="s3:s3.us-west-001.backblazeb2.com/my-mac-backup"
   export AWS_ACCESS_KEY_ID="<master key ID>"
   read -s AWS_SECRET_ACCESS_KEY && export AWS_SECRET_ACCESS_KEY
   read -s RESTIC_PASSWORD && export RESTIC_PASSWORD
   restic snapshots
   ```

4. **Restore `~/data`.** Snapshots store full paths (`/Users/<name>/data`), so restore that
   folder into place. It resumes if interrupted; run it again with the same command.

   ```sh
   restic restore latest:/Users/<name>/data --target ~/data
   ```

   Restore the other home folders (Desktop, Documents and the rest) the same way, or later
   from Backup Monitor. restic does not keep macOS created dates; modified dates are kept.
5. **Bring back the setup** from the config mirror,
   `~/data/config-mirror/devices/<this Mac>/live`:
   - `brew bundle --file <mirror>/Brewfile` reinstalls the apps, then `brew pin restic`.
   - Copy `<mirror>/home/local/bin/restic-data*` to `~/.local/bin`, `<mirror>/home/config/restic-data`
     to `~/.config`, and the two `com.simmeringc.restic-data-*.plist` files from
     `<mirror>/home/Library/LaunchAgents` to `~/Library/LaunchAgents`.
   - Top-level names in `<mirror>/home` have no leading dot, so nothing in `~/data` is hidden: put
     the dot back when restoring (`home/zshrc` is `~/.zshrc`, `home/claude` is `~/.claude`,
     `home/config` is `~/.config`). Names inside those folders keep their dots. `home/Library`
     is `~/Library`. `home/hermit-bot` holds a bot's skills and is not a home folder.
     Snapshots from before 2026-10-08 still use the dotted names (`home/.claude`).
6. **Make a new backup key** that cannot delete, and store it with the password in Keychain
   (each `security` command asks for the value):

   ```sh
   b2 account authorize                      # master key ID and key
   b2 key create --bucket my-mac-backup my-mac-backup-key-3 listBuckets,listFiles,readFiles,writeFiles
   security add-generic-password -s restic-data-repo -a "$USER" -w
   security add-generic-password -s restic-data-b2-id -a "$USER" -w
   security add-generic-password -s restic-data-b2-key -a "$USER" -w
   ```

   Then `unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY RESTIC_PASSWORD` so the master key
   leaves the shell, and save the new key in your password manager.
7. **Start the backup.** Give `/opt/homebrew/Cellar/restic/<version>/bin/restic` Full Disk
   Access in System Settings, then load the jobs:

   ```sh
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.simmeringc.restic-data-backup.plist
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.simmeringc.restic-data-watchdog.plist
   ```

   The first backup finds the restored files already in B2 and uploads almost nothing.
8. **Reinstall Backup Monitor**: clone this repository and run `scripts/build-app.sh`.
