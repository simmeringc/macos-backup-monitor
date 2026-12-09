<p align="center">
  <img src="docs/images/logo.png" alt="Backup Monitor logo" width="96">
</p>

<h1 align="center">Backup Monitor</h1>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/Swift-6-F05138.svg" alt="Swift 6">
  <img src="https://img.shields.io/badge/macOS-15%2B-000000.svg" alt="macOS 15+">
  <img src="https://img.shields.io/badge/restic-0.19%2B-2F6EB5.svg" alt="restic 0.19+">
</p>

A native macOS menu bar app, and a set of backup scripts, for backing up your Mac with
[restic](https://restic.net) to Backblaze B2 or any other restic repository. The app shows the
backup's health at a glance, explains every run, and audits the protections around it. It reads
what the backup scripts write and asks restic and the storage provider directly. It changes
nothing on its own: Back Up Now starts the backup job, and Restore writes into a new folder you
confirm.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/menubar-states-dark.png">
    <img alt="The menu bar icon: healthy, running, warning, late, failing and unknown" src="docs/images/menubar-states-light.png" width="560">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/overview-dark.png">
    <img alt="The Overview window: backups are up to date, last and next backup, recent activity" src="docs/images/overview-light.png" width="780">
  </picture>
</p>

<table>
  <tr>
    <td width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-panel-dark.png">
        <img alt="The menu bar panel" src="docs/images/menu-panel-light.png">
      </picture>
    </td>
    <td width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/images/coverage-dark.png">
        <img alt="Coverage: the home folder as a tree, with what is backed up and what is skipped" src="docs/images/coverage-light.png">
      </picture>
    </td>
  </tr>
  <tr>
    <td>
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/images/restore-dark.png">
        <img alt="Restore: browse any snapshot like a folder" src="docs/images/restore-light.png">
      </picture>
    </td>
    <td>
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/images/setup-storage-dark.png">
        <img alt="First-run setup: where should backups go" src="docs/images/setup-storage-light.png">
      </picture>
    </td>
  </tr>
</table>

The screenshots use a throwaway demo repository with made-up files.

## What it shows

| Section | Contents |
|---|---|
| Menu bar | Cloud with an upward arrow; a dot when attention is needed (blue running, orange warning or late, red failing). Files that vanished mid-backup (logged OK by the script) count as a warning everywhere, with the note kept |
| Overview | Health, live upload progress, last and next backup, cleanup and integrity check |
| Activity | Every event from `status.log`: runs, interrupted runs, config mirror, cleanup, checks, alerts sent, restores; filter by today, 7 days, 30 days or all time |
| Snapshots | Every snapshot, and the files that changed versus the one before |
| Restore | Browse any snapshot like a folder, find every version of a file, and restore files or folders into a new dated folder (default `~/Downloads/<date>_restore-<snapshot>`), with size check, progress and stop |
| Storage | Size in B2, monthly cost estimate, upload and stored-size history (30 days to all time, grouped by day, week or month), and today's estimated use against the B2 daily caps (caps entered in the app: B2 has no API for them) |
| Coverage | The home folder as a tree: backed up, waiting for first backup, partly backed up, via config mirror, skipped (with the reason), not backed up (judged against the latest snapshot and the excludes file). When the backup covers the whole home folder, every item is backed up directly unless the excludes file skips it, and folders with skipped contents show as partly backed up. With a folder list, every hidden file and folder is instead marked by what the config mirror copied of it: all, part (with what was copied) or none |
| Schedule | Setup (whether the installed scripts and jobs match this version of the app, with Install, Update and Repair; Edit Settings; Run Setup Again), the two launchd jobs, retention, every backup script and settings file (what it does, what runs it, last activity, whether the backed-up copy is current, source), the config mirror, open at login |
| Security | Live checks: key cannot delete, one bucket, 90-day lifecycle, Full Disk Access, restic pinned, tool access rules (shown only when `~/.claude/settings.json` exists: it checks that deny rules keep coding tools from pruning the backups or reading the backup credentials), Keychain, notifications allowed, and a standing warning that there are no off-Mac alerts (if the Mac is off or asleep, or the app has quit, nobody is told backups stopped; fix: an external heartbeat such as Healthchecks.io); the monthly data checks and restore tests |

It also shows the backup alerts: the scripts call `restic-data-notify`, which opens
`backup-monitor://notify?subtitle=…&message=…`. Clicking an alert opens the window.

## Install

Open Backup Monitor. With no settings yet, it opens a setup window that walks through:

1. **Storage:** a Backblaze B2 bucket (endpoint, bucket, optional folder) and an application
   key, or any other restic repository (a local folder, `sftp:` or `rest:`).
2. **Password:** create a new repository, or connect to an existing one (moving to a new Mac).
   Suggest Password makes a strong one.
3. **This Mac:** the host name restic records, defaulting to the Mac's name.
4. **Folders:** the whole home folder, or chosen folders, and the skip rules.
5. **Schedule:** how often to back up, how much history to keep, and when the watchdog alerts.
6. **Full Disk Access:** how to give it to restic.
7. **Finish:** Set Up tests the connection (or creates the repository), saves the password and
   key in the login keychain, writes the settings, installs the scripts and jobs, and starts
   the first backup with its progress shown. If you turn off **Run the first backup now** on the
   review page, the jobs load without starting one and the first backup runs one interval later.
   If a step fails, it says why and changes nothing after it.

Later, Schedule > Setup > **Edit Settings** changes the folders, skip rules, schedule, history,
host name and monthly checks, and **Run Setup Again** moves to other storage or a new password.

### From a terminal

The backup itself is a set of zsh scripts and two launchd jobs. They live in this repository
under `backup/` and ship inside the app; the installer copies them into place:

```sh
make install                    # or: backup/install.sh
```

The first run creates `~/.config/backup-monitor/` from the examples in `backup/examples/` and
stops. Fill in `config` (at least `RESTIC_REPOSITORY` and `RESTIC_HOST`), store the secrets in
Keychain, and run it again:

```sh
security add-generic-password -s restic-data-repo -a "$USER" -w     # repository password
security add-generic-password -s restic-data-b2-id -a "$USER" -w    # B2 key ID
security add-generic-password -s restic-data-b2-key -a "$USER" -w   # B2 application key
make install
```

Only `s3:` and `b2:` repositories need the two key items. The installer checks the settings
before it installs anything and names the key that is wrong.

The installer puts the scripts in `~/.local/bin` and the jobs in `~/Library/LaunchAgents`, then
loads the jobs. It changes only what differs, so the same command updates and repairs, and it
never overwrites the settings. Scripts are replaced atomically, so a backup that is running
finishes with the copy it started with; a job whose plist changed is reloaded only when no
backup is running. Any file it replaces that it did not install, or that was edited by hand,
is kept in `~/Library/Application Support/Backup Monitor/replaced/`.

```sh
backup/install.sh status        # what is installed and whether it matches this copy
backup/install.sh --dry-run     # what an install would change, changing nothing
backup/install.sh --no-first-run   # load the jobs without starting a backup now (the next one is one interval away)
backup/install.sh uninstall     # unload the jobs, remove scripts and plists (--purge: settings and logs too)
```

Schedule shows the same status and runs the bundled installer with one click. The repository
password and storage key are kept in Keychain (or `RESTIC_PASSWORD_FILE`, if you set it), and the
settings file holds no secrets. `restic-data` hands them to restic as environment variables for
each run, and Security reads the B2 key to ask Backblaze what it may do.

## How it fits together

| Piece | Location |
|---|---|
| Backup scripts | `backup/bin/restic-data*` in this repository, installed to `~/.local/bin` (described in Schedule) |
| Settings | `~/.config/backup-monitor/config`, read by every script (through `restic-data-config`) and by the app: repository, host name, restic path, Keychain item names, schedule (`BACKUP_INTERVAL_MINUTES`, rendered into the backup job's plist), retention, the monthly checks, the watchdog limit and the config mirror. `backup/examples/config` documents every key. Setup and Edit Settings change only the lines they own and keep the rest of the file, comments included |
| Config mirror | Optional (`MIRROR_DIR`): `restic-data-configs` copies the hidden files `~/.config/backup-monitor/mirror-rules` lists into `MIRROR_DIR/home`, dropping the leading dot of each top-level name (`~/.zshrc` is `home/zshrc`); it never touches the names in `MIRROR_KEEP` |
| Restore test | `restic-data-restore-test`, monthly: restores a few random unchanged files under `RESTORE_TEST_DIR` and compares them byte for byte |
| Folders backed up | `~/.config/backup-monitor/backup-paths`, read by the backup script and by Coverage: folders relative to home, or `.` for the whole home folder. Backups use `--group-by host`, so a changed list still finds the previous snapshot and skips unchanged files |
| What is skipped | Only caches (including rebuildable tool output such as node_modules), logs (including crash dumps), Trash, sockets and temporary files, system indexes (Spotlight, Biome), indexes and caches an app rebuilds (Mail's Envelope Index and remote-content cache, Shortcuts' ToolKit, Chrome's Safe Browsing lists and segmentation_platform metrics, the Photos library's search index and media analysis, the iMessage lookup cache, the System Settings cache), macOS prediction and usage data (DuetExpertCenter, Knowledge, PersonalizationPortrait, the MicroLocation daemon's database, Daemon Containers ActionTranscript, every Saved Application State window-restore folder), two macOS system files no app may read (they fail every run), a desktop app's VM disk image (rebuilt by the app and rewritten every run), all app sandboxes in `~/Library/Containers` (mostly temp files and caches; a macOS attribute on each sandbox folder made restic re-upload about 300 MB every hour, so app data that lives only there, such as a clipboard manager's history, is not backed up; shared `Group Containers` still are), online-only iCloud files (`--exclude-cloud-files`, so they are never downloaded) and login files tied to this Mac; all of `~/Library` (Mail, Messages, app data, Preferences) is otherwise backed up. Folders marked with `CACHEDIR.TAG` (`--exclude-caches`) plus the restic patterns in `~/.config/backup-monitor/excludes` (`backup/examples/excludes` is a starting point). Coverage matches them the way restic does (`$HOME`, `**`, later `!` lines put things back) and shows the `# Skipped: <reason>` comment above each block. Rebuildable names (node_modules, .venv and similar) never apply inside `~/Applications` or `~/.vscode/extensions`, where apps and extensions carry them as part of the install |
| Scheduled jobs | `~/Library/LaunchAgents/com.simmeringc.restic-data-{backup,watchdog}.plist` |
| Logs the app reads | `~/Library/Logs/restic-data/` (`status.log`, `last-*`, `current-run.jsonl`) |
| Repository queries | `restic-data <command> --json --no-lock` (never blocks a running backup); restores take restic's shared lock |
| Secrets | Login Keychain (item names set in the settings); the app reads the B2 key only to ask B2 what the key may do |

## Operations

Day-to-day use, upkeep and troubleshooting. Everything the app shows comes from the files in
[Where things live](#where-things-live), so the terminal commands below always agree with it.

### Reading the menu bar icon

| Icon | Meaning |
|---|---|
| Cloud, no dot | Healthy: the last backup succeeded and the next one is not overdue |
| Blue dot | A backup is running now |
| Orange dot | Warning (the last backup was saved but some files could not be read, or vanished while being read), or late (no backup has finished in one and a half intervals, 90 minutes with the default schedule) |
| Red dot | Failing: the last backup failed, or none has succeeded in the longer of the watchdog limit and two intervals |
| Gray dot | No backups recorded yet |

Click the icon for the last and next backup, the last upload and the destination, then **Back
Up Now** (starts the backup job at once, as the schedule would) or **Restore Files…**. The
Overview window explains the same state in words.

### Alerts

The scripts raise an alert (a notification, also written to `status.log` as an `ALERT` line that
Activity shows) when:

- a backup fails (`Backup failed`), or is saved with unreadable files (`Backup incomplete`)
- the config mirror fails (`Config copy failed`)
- the daily cleanup fails (`Cleanup failed`), the monthly integrity check fails (`Backup check failed`) or
  the monthly restore test finds a difference (`Restore test failed`)
- the watchdog finds no successful backup for `WATCHDOG_HOURS` (`No backup in N hours`), which
  also catches a backup job that stopped running

Files that vanish while being read (a download finishing, an app saving) are normal: the backup
counts as a success and shows as a warning, with no alert. Clicking an alert opens the window.

Alerts are local. If the Mac is off, asleep or the app has quit, nothing tells you the backups
stopped; Security keeps a standing warning about it. For a stronger guarantee, have a service
outside the Mac expect a ping after each backup.

### What runs on its own

| When | What |
|---|---|
| Every `BACKUP_INTERVAL_MINUTES` (60 by default), counted from when the last run finished, and at login | Mirror the config files (if `MIRROR_DIR` is set), then back up the folders in `backup-paths` |
| After the first successful backup each day | `forget --prune`: keep every backup for `KEEP_HOURLY`, one a day for `KEEP_DAILY`; then record the repository size for Storage |
| After the first successful backup each month | `restic check` of `CHECK_SUBSET` of the data, then the restore test: a few random unchanged files are restored and compared byte for byte |
| Every hour | The watchdog, a separate job, so a stopped backup job is still noticed |

A run that outlasts its interval makes the next one skip (`SKIP previous run still going`). A
failed check or restore test is retried the next day, not every hour. Full restic output goes
to `~/Library/Logs/restic-data/restic-YYYY-MM.log`; logs older than about six months are
deleted.

### Where things live

| What | Where |
|---|---|
| Settings, folder list, skip rules | `~/.config/backup-monitor/` (`config`, `backup-paths`, `excludes`, `mirror-rules`) |
| Scripts | `~/.local/bin/restic-data*` |
| Jobs | `~/Library/LaunchAgents/com.simmeringc.restic-data-{backup,watchdog}.plist` |
| Logs and state | `~/Library/Logs/restic-data/` (`status.log`, `restic-YYYY-MM.log`, `last-success`, `current-run.jsonl`) |
| Secrets | Login keychain, under the item names in `config` |
| Files the installer replaced | `~/Library/Application Support/Backup Monitor/replaced/` |

### Useful commands

`restic-data` is restic pointed at your repository with the secrets supplied, so any restic
command works through it. Put `~/.local/bin` on your `PATH`, or give the full path.

```sh
restic-data-status                  # last success, recent runs, latest snapshots
restic-data snapshots               # every snapshot
restic-data check --read-data-subset=1%   # verify part of the repository now
restic-data-config show             # the settings in effect
launchctl kickstart "gui/$(id -u)/com.simmeringc.restic-data-backup"   # run a backup now
launchctl print "gui/$(id -u)/com.simmeringc.restic-data-backup" | grep -E 'state|runs|last exit'
```

### Changing settings

Use **Schedule > Setup > Edit Settings** for the folders, skip rules, schedule, history, host
name and monthly checks. Edit Settings writes only the lines it owns, keeps the rest of the
file, and reinstalls the jobs. To edit by hand, change `~/.config/backup-monitor/config` and
run `backup/install.sh`: a new `BACKUP_INTERVAL_MINUTES` rewrites the job's plist, and the job
is reloaded when no backup is running. Changing the repository or the password is a different
repository: use **Run Setup Again**, and keep `RESTIC_HOST` the same for the life of a
repository so cleanup and the restore test see the same history.

### Updating

Pull the new version, then:

```sh
make install                    # scripts and jobs: only what changed
scripts/build-app.sh            # the app
```

Schedule > Setup shows **Older version** when the installed scripts differ from the ones in the
app, and **Update** fixes it. A backup that is running finishes with the script it started with.

### Uninstalling

```sh
backup/install.sh uninstall            # unload both jobs, remove the scripts and plists
backup/install.sh uninstall --purge    # also remove the settings and the logs
```

Then delete the app. Neither step touches the repository or your files. The Keychain items stay
until you remove them (`security delete-generic-password -s restic-data-repo`, and the same for
the two key items). To delete the backup itself, remove the repository from the storage side.

### Troubleshooting

| Symptom | Likely cause and fix |
|---|---|
| `FAIL exit 1 ... Fatal: unable to open repository` or a key error | The repository, the storage key or the password is wrong or expired. Check `restic-data-config show`, then `restic-data snapshots` for the exact error. Make a new key and update the Keychain item |
| `WARN ... operation not permitted` or `Backup incomplete` | restic lacks Full Disk Access. Add the path the installer printed (`/opt/homebrew/Cellar/restic/<version>/bin/restic`) in System Settings > Privacy & Security > Full Disk Access. A Homebrew upgrade installs a new path, which is why the app checks that restic is pinned (`brew pin restic`) |
| `SKIP previous run still going` for many hours | A run is stuck or a lock is held. Look for a restic process; if none, `restic-data unlock` and kick the job |
| `repository is already locked` | Another restic run, often the monthly check, holds the lock. It clears when that run ends. The monthly check waits for it; a backup or cleanup that meets the lock fails at once with an alert, and the next run goes through |
| The icon is orange: late | The Mac was asleep or off. The next run catches up. If it stays late, check that both jobs are loaded (Schedule) |
| Schedule says **Older version**, **Missing** or **Not loaded** | Click Update or Repair, or run `backup/install.sh` |
| No alerts arrive | Notifications for Backup Monitor are off in System Settings, or the app is not running. Security checks the permission |
| A backup fails with a quota or cap message | The storage provider's daily cap is lower than the run needs. Raise it, or wait for the next day |
| Restore fails or stops partway | Check the free space on the destination and the provider's download cap, then run the restore again. A retry goes to a new folder and downloads the files again |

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
make test                       # swift test, then the installer and script tests (temporary folders only)
make dmg                        # release app and drag-to-Applications disk image in dist/
```

`make test` includes a full setup run against a throwaway local restic repository in a
temporary home folder: it installs the scripts there, runs a real backup and restore test,
and checks the results. The tests use temporary folders and a stand-in for launchd, so they
write no real settings and load no real job. A few read-only Keychain lookups (whether an item
exists, never its value) still run against your login keychain.

`make dmg` signs the app ad hoc. [docs/releasing.md](docs/releasing.md) covers opening it on
another Mac and how to sign with a Developer ID and notarize it.

## Rendering the screens

The app can render every screen itself, in light and dark, without Screen Recording permission. It reads the live repository, so point it at a demo home folder (`CFFIXED_USER_HOME`) before publishing the images:

```sh
"$HOME/Applications/Backup Monitor.app/Contents/MacOS/BackupMonitor" --snapshot <folder>
```

Add `--setup` to render every setup step instead (with sample answers; nothing is saved), or
`--scale-test` to render Storage, Activity and every history range from two years of
synthetic hourly history instead of the real log, and to time parsing it (`scale-test.txt`).

## Recovering after losing this Mac

Everything needed is in B2 and in your offline copy of the secrets (a password manager);
nothing in this repository is secret. The steps restore the backup first, then reinstall the
scripts and jobs with the installer.

From the offline copy you need the **restic repository password** and the **B2 master
application key** (key ID and key), plus the Backblaze account login.

1. **Install restic:** Install Homebrew, then run `brew install restic`. Any restic from 0.19 on
   reads this repository.
2. **Allow the download:** In the B2 console, under Caps & Alerts, set the daily download cap
   above what you will restore. A cap stops a restore partway.
3. **Connect to the repository:** In a terminal, using the master key for now:

   ```sh
   export RESTIC_REPOSITORY="s3:s3.<region>.backblazeb2.com/<bucket>"
   export AWS_ACCESS_KEY_ID="<master key ID>"
   read -s AWS_SECRET_ACCESS_KEY && export AWS_SECRET_ACCESS_KEY
   read -s RESTIC_PASSWORD && export RESTIC_PASSWORD
   restic snapshots
   ```

4. **Restore the home folder:** Snapshots store full paths (`/Users/<name>/...`), so restore
   each folder into place. It resumes if interrupted; run it again with the same command.

   ```sh
   restic restore latest:/Users/<name>/Documents --target ~/Documents
   ```

   Restore `~/.config/backup-monitor` the same way first: it holds the settings. Restore the
   rest now or later from Backup Monitor. restic does not keep macOS created dates; modified
   dates are kept. With the config mirror on, `<mirror>/Brewfile` reinstalls the apps
   (`brew bundle --file <mirror>/Brewfile`, then `brew pin restic`), and top-level names in
   `<mirror>/home` have no leading dot: put it back when restoring (`home/zshrc` is
   `~/.zshrc`, `home/config` is `~/.config`; `home/Library` is `~/Library`).
5. **Make a new backup key:** One that cannot delete. Store it with the password in Keychain
   (each `security` command asks for the value):

   ```sh
   b2 account authorize                      # master key ID and key
   b2 key create --bucket <bucket> <new key name> listBuckets,listFiles,readFiles,writeFiles
   security add-generic-password -s restic-data-repo -a "$USER" -w
   security add-generic-password -s restic-data-b2-id -a "$USER" -w
   security add-generic-password -s restic-data-b2-key -a "$USER" -w
   ```

   Then `unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY RESTIC_PASSWORD` so the master key
   leaves the shell, save the new key with your offline copy, and put its name in
   `B2_KEY_NAME`.
6. **Start the backup:** Clone this repository and run `make install`: it installs the scripts
   and loads the jobs with the restored settings. Then give restic (the path the installer
   prints) Full Disk Access in System Settings. The first backup finds the restored files
   already in B2 and uploads almost nothing.
7. **Reinstall Backup Monitor:** From the same clone, run `make app`.

Steps 6 and 7 can also be done in the app instead of the terminal: install it (`make app`, or
from the disk image), and in setup choose **Connect to an existing repository**, enter the key
from step 5 and the repository password, and give the Mac the old host name so cleanup and the
restore test carry on with the same history. Setup saves both in Keychain, so the `security`
commands in step 5 can be skipped.

## License and trademarks

Backup Monitor is released under the [MIT License](LICENSE).

Backblaze and B2 are trademarks of Backblaze, Inc. restic is an independent open source
project. Apple, Mac, macOS, iCloud and Keychain are trademarks of Apple Inc. Backup Monitor is
an independent project: it is not affiliated with, sponsored by or endorsed by Backblaze, the
restic project or Apple, and it uses those names only to say what it works with.
