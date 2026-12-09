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

Backup Monitor is a menu bar app and a set of backup scripts for macOS. It backs up your Mac
with [restic](https://restic.net) to Backblaze B2 or any other restic repository, and shows at
a glance whether the backups are healthy.

The scripts do the backing up. The app explains every run, audits the protections around the
backup, and browses and restores files. It reads what the scripts write and asks restic and the
storage provider directly. It changes nothing on its own: **Back Up Now** starts the backup job,
and Restore writes into a new folder you confirm.

<p align="center">
  <a href="docs/images/menubar-states-light.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/images/menubar-states-dark.png">
      <img alt="The menu bar icon in each state: healthy, running, warning, late, failing and unknown, labeled" src="docs/images/menubar-states-light.png" width="560">
    </picture>
  </a>
</p>

<p align="center">
  <a href="docs/images/overview-light.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/images/overview-dark.png">
      <img alt="The Overview window: backups are up to date, last and next backup, recent activity" src="docs/images/overview-light.png" width="780">
    </picture>
  </a>
</p>

<table>
  <tr>
    <td width="50%">
      <a href="docs/images/menu-panel-light.png">
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-panel-dark.png">
          <img alt="The menu bar panel" src="docs/images/menu-panel-light.png">
        </picture>
      </a>
    </td>
    <td width="50%">
      <a href="docs/images/coverage-light.png">
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="docs/images/coverage-dark.png">
          <img alt="Coverage: the home folder as a tree, with what is backed up and what is skipped" src="docs/images/coverage-light.png">
        </picture>
      </a>
    </td>
  </tr>
  <tr>
    <td>
      <a href="docs/images/restore-light.png">
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="docs/images/restore-dark.png">
          <img alt="Restore: browse any snapshot like a folder" src="docs/images/restore-light.png">
        </picture>
      </a>
    </td>
    <td>
      <a href="docs/images/setup-storage-light.png">
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="docs/images/setup-storage-dark.png">
          <img alt="First-run setup: where should backups go" src="docs/images/setup-storage-light.png">
        </picture>
      </a>
    </td>
  </tr>
</table>

## Contents

1. [Features](#features)
2. [Getting started](#getting-started)
3. [Architecture](#architecture)
4. [Usage](#usage)
5. [Development](#development)
6. [Disaster recovery](#disaster-recovery)
7. [Trademarks](#trademarks)

## Features

- **Menu bar:** A cloud with an upward arrow. A mark means attention: a blue dot is running, an orange triangle is warning, a yellow dot with clock hands is late, a red dot is failing. The shapes differ so the states do not depend on color alone. Files that vanish mid-backup count as a warning, with a note
- **Overview:** Health, live upload progress, last and next backup, cleanup and integrity check
- **Activity:** Every event from `status.log`: runs, interrupted runs, config mirror, cleanup, checks, alerts, restores. Filter by today, 7 days, 30 days or all time
- **Snapshots:** Every snapshot, and the files that changed since the one before
- **Restore:** Browse any snapshot like a folder, find every version of a file, and restore files or folders into a new dated folder (default `~/Downloads/<date>_restore-<snapshot>`), with a size check, progress and a stop button
- **Storage:** Size in B2, monthly cost estimate, and upload and stored-size history (30 days to all time, by day, week or month). Also today's estimated use against your B2 daily caps, which you enter in the app because B2 has no API for them
- **Coverage:** The home folder as a tree: backed up, waiting for first backup, has exclusions, via config mirror, skipped (with the reason) or not backed up. It judges against the latest snapshot and the excludes file. When the backup covers the whole home folder, everything counts as backed up unless the excludes file skips it, and folders where a rule skips something at a fixed place inside show as "Has exclusions", with the reasons of those rules. Rules that match a name at any depth, such as `node_modules`, do not mark every folder; they show on the rows they skip. An Exclusions section under the tree lists every block of the excludes file in plain words, with how many folders or files each one skips. A pattern that restic cannot read is marked, because restic refuses to run with one. Use the button at the right of a block to highlight the rows it skips, and more lightly the folders above them, or Edit… to open the skip rules in Edit Settings. With a folder list, each hidden file and folder is marked by what the config mirror copied: all, part (with what was copied) or none
- **Schedule:** Whether the installed scripts and jobs match this version of the app, with Install, Update and Repair. Also Edit Settings, Run Setup Again, the two launchd jobs, retention, every backup script and settings file (what it does, what runs it, last activity, whether the backed-up copy is current, source), the config mirror and open at login
- **Security:** Live checks: key cannot delete, one bucket and 90-day lifecycle (Backblaze repositories only), Full Disk Access, restic pinned, Keychain and notifications allowed. Tool access rules appear when `~/.claude/settings.json` exists: they check that deny rules keep coding tools from pruning the backups or reading the backup credentials. A standing warning notes that nothing alerts you off the Mac. The monthly data checks and restore tests are listed here too

Backup alerts are notifications. The scripts call `restic-data-notify`, which opens
`backup-monitor://notify?subtitle=…&message=…`. Clicking an alert opens the window.

## Getting started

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
host name and monthly checks. **Run Setup Again** moves to other storage or a new password.

### Command-line install

The app bundles the backup scripts and the two launchd jobs. The source is under `backup/` in
this repository. The installer puts them in place. From a clone, run:

```sh
make install
```

`make install` calls `backup/install.sh`, which you can also run directly.

The first run creates `~/.config/backup-monitor/` from the examples in `backup/examples/` and
stops. Fill in `config` (at least `RESTIC_REPOSITORY` and `RESTIC_HOST`), store the secrets in
Keychain, and run the installer again. Each `security` command asks for its value:

```sh
# Repository password
security add-generic-password -s restic-data-repo -a "$USER" -w

# B2 key ID
security add-generic-password -s restic-data-b2-id -a "$USER" -w

# B2 application key
security add-generic-password -s restic-data-b2-key -a "$USER" -w
```

Then run `make install` again.

Only `s3:` and `b2:` repositories need the two key items. The installer checks the settings
first and names any key that is wrong.

It puts the scripts in `~/.local/bin` and the jobs in `~/Library/LaunchAgents`, then loads the
jobs. It changes only what differs, so the same command installs, updates and repairs. It never
overwrites your settings. Scripts are replaced atomically, so a running backup finishes with the
copy it started with. A job whose plist changed is reloaded only when no backup is running. A
file it replaces that it did not install, or that you edited by hand, is kept in
`~/Library/Application Support/Backup Monitor/replaced/`.

```sh
# what is installed and whether it matches this copy
backup/install.sh status

# what an install would change, changing nothing
backup/install.sh --dry-run

# load the jobs without starting a backup now (the next one is one interval away)
backup/install.sh --no-first-run

# unload the jobs, remove scripts and plists (--purge: settings and logs too)
backup/install.sh uninstall
```

Schedule shows the same status and runs the bundled installer with one click. The repository
password and storage key stay in Keychain (or `RESTIC_PASSWORD_FILE`, if you set it), and the
settings file holds no secrets. `restic-data` hands them to restic as environment variables for
each run, and Security reads the B2 key to ask Backblaze what it may do.

## Architecture

- **Backup scripts:** `backup/bin/restic-data*` in this repository, installed to `~/.local/bin` (described in Schedule)
- **Settings:** `~/.config/backup-monitor/config`, read by every script (through `restic-data-config`) and by the app. It holds the repository, host name, restic path, Keychain item names, schedule (`BACKUP_INTERVAL_MINUTES`, rendered into the backup job's plist), retention, monthly checks, watchdog limit and config mirror. `backup/examples/config` documents every key. Setup and Edit Settings change only the lines they own and keep the rest, comments included
- **Config mirror:** Optional (`MIRROR_DIR`). `restic-data-configs` copies the hidden files listed in `~/.config/backup-monitor/mirror-rules` into `MIRROR_DIR/home`, dropping the leading dot of each top-level name (`~/.zshrc` is `home/zshrc`). It never touches the names in `MIRROR_KEEP`
- **Restore test:** `restic-data-restore-test`, monthly. It restores a few random unchanged files under `RESTORE_TEST_DIR` and compares them byte for byte
- **Folders backed up:** `~/.config/backup-monitor/backup-paths`, read by the backup script and by Coverage: folders relative to home, or `.` for the whole home folder. Backups use `--group-by host`, so a changed list still finds the previous snapshot and skips unchanged files
- **What is skipped:** See [What is skipped](#what-is-skipped) below
- **Scheduled jobs:** `~/Library/LaunchAgents/com.simmeringc.restic-data-{backup,watchdog}.plist`
- **Logs the app reads:** `~/Library/Logs/restic-data/` (`status.log`, `last-*`, `current-run.jsonl`)
- **Repository queries:** `restic-data <command> --json --no-lock`, which never blocks a running backup. Restores take restic's shared lock
- **Secrets:** Login Keychain, under the item names set in the settings. The app reads the B2 key only to ask B2 what the key may do

### What is skipped

The backup skips only what is safe to lose or rebuild. All of `~/Library` (Mail, Messages, app
data, Preferences) is otherwise backed up.

- **Caches and noise:** caches (including rebuildable tool output such as `node_modules`), logs
  (including crash dumps), Trash, sockets, temporary files and system indexes (Spotlight, Biome).
- **Indexes an app rebuilds:** Mail's Envelope Index and remote-content cache, Shortcuts' ToolKit,
  Chrome's Safe Browsing lists and segmentation_platform metrics, the Photos library's search
  index and media analysis, the iMessage lookup cache and the System Settings cache.
- **macOS prediction and usage data:** DuetExpertCenter, Knowledge, PersonalizationPortrait, the
  MicroLocation daemon's database, Daemon Containers ActionTranscript and every Saved
  Application State window-restore folder.
- **Files that fail every run:** two macOS system files no app may read, and a desktop app's VM
  disk image, which the app rebuilds and rewrites every run.
- **App sandboxes:** all of `~/Library/Containers`. It is mostly temp files and caches, and a macOS
  attribute on each sandbox folder made restic re-upload about 300 MB every hour. App data that
  lives only there, such as a clipboard manager's history, is not backed up. Shared
  `Group Containers` still are.
- **Online-only iCloud files:** skipped with `--exclude-cloud-files`, so they are never downloaded.
- **Login files:** files tied to this Mac.

Folders marked with `CACHEDIR.TAG` are skipped too (`--exclude-caches`), along with the restic
patterns in `~/.config/backup-monitor/excludes` (`backup/examples/excludes` is a starting
point). Coverage reads them the way restic does (`$HOME`, `**`, later `!` lines put things
back) and shows the `# Skipped: <reason>` comment above each block. Rebuildable names such as
`node_modules` and `.venv` never apply inside `~/Applications` or `~/.vscode/extensions`, where
apps and extensions carry them as part of the install.

## Usage

Day-to-day use, upkeep and troubleshooting. Everything the app shows comes from the files in
[File locations](#file-locations), so the terminal commands below always agree with it.

### Menu bar status

| Icon | Meaning |
|---|---|
| No dot | Healthy: last backup succeeded |
| Blue dot | Backup running |
| Orange triangle | Warning |
| Yellow clock | Late |
| Red dot | Failing |
| Gray dot | No backups yet |

Every state shows the cloud. A warning (orange triangle) means the last backup was saved but some files could not
be read, or vanished while being read. Late (yellow clock) means no backup has finished in one and a half
intervals, 90 minutes by default. Failing means the last backup failed, or none has succeeded in
the longer of the watchdog limit and two intervals.

Click the icon for the last and next backup, the last upload and the destination. **Back Up
Now** starts the backup job at once, as the schedule would. **Restore Files…** opens Restore.
The Overview window explains the same state in words.

### Alerts

The scripts raise an alert when:

- a backup fails (`Backup failed`), or is saved with unreadable files (`Backup incomplete`)
- the config mirror fails (`Config copy failed`)
- the daily cleanup fails (`Cleanup failed`), the monthly integrity check fails (`Backup check
  failed`) or the monthly restore test finds a difference (`Restore test failed`)
- the watchdog finds no successful backup for `WATCHDOG_HOURS` (`No backup in N hours`), which
  also catches a backup job that stopped running

An alert is a notification, and an `ALERT` line in `status.log` that Activity shows. Files that
vanish while being read (a download finishing, an app saving) are normal. The backup counts as a
success and shows as a warning, with no alert.

Alerts are local. If the Mac is off or asleep, or the app has quit, nothing tells you the
backups stopped, and Security keeps a standing warning about it. For a stronger guarantee, have
a service outside the Mac, such as Healthchecks.io, expect a ping after each backup.

### Scheduled jobs

- **Every `BACKUP_INTERVAL_MINUTES` (60 by default), counted from when the last run finished, and at login:** Mirror the config files (if `MIRROR_DIR` is set), then back up the folders in `backup-paths`
- **After the first successful backup each day:** `forget --prune`: keep every backup for `KEEP_HOURLY`, one a day for `KEEP_DAILY`. Then record the repository size for Storage
- **After the first successful backup each month:** `restic check` of `CHECK_SUBSET` of the data, then the restore test
- **Every hour:** The watchdog, a separate job, so a stopped backup job is still noticed

A run that outlasts its interval makes the next one skip (`SKIP previous run still going`). A
failed check or restore test is retried the next day, not every hour. Full restic output goes to
`~/Library/Logs/restic-data/restic-YYYY-MM.log`. Logs older than about six months are deleted.

### File locations

- **Settings, folder list, skip rules:** `~/.config/backup-monitor/` (`config`, `backup-paths`, `excludes`, `mirror-rules`)
- **Scripts:** `~/.local/bin/restic-data*`
- **Jobs:** `~/Library/LaunchAgents/com.simmeringc.restic-data-{backup,watchdog}.plist`
- **Logs and state:** `~/Library/Logs/restic-data/` (`status.log`, `restic-YYYY-MM.log`, `last-success`, `current-run.jsonl`)
- **Secrets:** Login keychain, under the item names in `config`
- **Files the installer replaced:** `~/Library/Application Support/Backup Monitor/replaced/`

### Commands

`restic-data` is restic pointed at your repository with the secrets supplied, so any restic
command works through it. Put `~/.local/bin` on your `PATH`, or give the full path.

```sh
# last success, recent runs, latest snapshots
restic-data-status

# every snapshot
restic-data snapshots

# verify part of the repository now
restic-data check --read-data-subset=1%

# the settings in effect
restic-data-config show

# run a backup now
launchctl kickstart "gui/$(id -u)/com.simmeringc.restic-data-backup"

# the backup job's state, run count and last exit
launchctl print "gui/$(id -u)/com.simmeringc.restic-data-backup" | grep -E 'state|runs|last exit'
```

### Configuration

Use **Schedule > Setup > Edit Settings** for the folders, skip rules, schedule, history, host
name and monthly checks. It writes only the lines it owns, keeps the rest of the file, and
reinstalls the jobs.

To edit by hand, change `~/.config/backup-monitor/config` and run `backup/install.sh`. A new
`BACKUP_INTERVAL_MINUTES` rewrites the job's plist, and the job is reloaded when no backup is
running.

A new repository or password is a different repository: use **Run Setup Again**. Keep
`RESTIC_HOST` the same for the life of a repository, so cleanup and the restore test see the
same history.

### Updating

Pull the new version, then:

```sh
# scripts and jobs: only what changed
make install

# the app
scripts/build-app.sh
```

Schedule > Setup shows **Older version** when the installed scripts differ from the ones in the
app, and **Update** fixes it. A running backup finishes with the script it started with.

### Uninstalling

```sh
# unload both jobs, remove the scripts and plists
backup/install.sh uninstall

# also remove the settings and the logs
backup/install.sh uninstall --purge
```

Then delete the app. Neither step touches the repository or your files. The Keychain items stay
until you remove them (`security delete-generic-password -s restic-data-repo`, and the same for
the two key items). To delete the backup itself, remove the repository from the storage side.

### Troubleshooting

- **`FAIL exit 1 ... Fatal: unable to open repository` or a key error:** The repository, the storage key or the password is wrong or expired. Run `restic-data-config show`, then `restic-data snapshots` for the exact error. Make a new key and update the Keychain item
- **`WARN ... operation not permitted` or `Backup incomplete`:** restic lacks Full Disk Access. Add the path the installer printed (`/opt/homebrew/Cellar/restic/<version>/bin/restic`) in System Settings > Privacy & Security > Full Disk Access. A Homebrew upgrade installs a new path, which is why the app checks that restic is pinned (`brew pin restic`)
- **`SKIP previous run still going` for many hours:** A run is stuck or a lock is held. Look for a restic process. If there is none, run `restic-data unlock` and kick the job
- **`repository is already locked`:** Another restic run, often the monthly check, holds the lock. It clears when that run ends. The monthly check waits for it. A backup or cleanup that meets the lock fails at once with an alert, and the next run goes through
- **The icon has a yellow clock (late):** The Mac was asleep or off. The next run catches up. If it stays late, check that both jobs are loaded (Schedule)
- **Schedule says Older version, Missing or Not loaded:** Click Update or Repair, or run `backup/install.sh`
- **No alerts arrive:** Notifications for Backup Monitor are off in System Settings, or the app is not running. Security checks the permission
- **A backup fails with a quota or cap message:** The storage provider's daily cap is lower than the run needs. Raise it, or wait for the next day
- **Restore fails or stops partway:** Check the free space on the destination and the provider's download cap, then run the restore again. A retry goes to a new folder and downloads the files again

## Development

```sh
# build, install to ~/Applications/Backup Monitor.app, launch
scripts/build-app.sh

# build and install only
scripts/build-app.sh --no-run
```

Requires Xcode (Swift 6) and macOS 15 or later.

The build signs with a self-signed "Backup Monitor Local Signing" code-signing certificate from
the login keychain when it exists (Keychain Access > Certificate Assistant > Create a
Certificate, type Code Signing), so macOS keeps the app's permissions across rebuilds.
Without it the app is signed ad hoc.

```sh
# swift test, then the installer and script tests (temporary folders only)
make test

# release app and drag-to-Applications disk image in dist/
make dmg
```

`make test` includes a full setup run against a throwaway local restic repository in a
temporary home folder. It installs the scripts there, runs a real backup and restore test, and
checks the results. The tests use temporary folders and a stand-in for launchd, so they write no
real settings and load no real job. A few read-only Keychain lookups (whether an item exists,
never its value) still run against your login keychain.

`make dmg` signs the app ad hoc. [docs/releasing.md](docs/releasing.md) covers opening it on
another Mac and how to sign with a Developer ID and notarize it.

### Screenshots

The app renders every screen itself, in light and dark, with no Screen Recording permission.
It reads the live repository, so point it at a demo home folder with `CFFIXED_USER_HOME` before
you publish the images:

```sh
"$HOME/Applications/Backup Monitor.app/Contents/MacOS/BackupMonitor" --snapshot <folder>
```

Add `--setup` to render every setup step instead, with sample answers and nothing saved. Add
`--scale-test` to render Storage, Activity and every history range from two years of synthetic
hourly history, and to time parsing it (`scale-test.txt`).

## Disaster recovery

Everything you need is in B2 and your offline copy of the secrets (a password manager). Nothing
in this repository is secret. Restore the backup first, then reinstall the scripts and jobs.

From the offline copy you need the **restic repository password**, the **B2 master application
key** (key ID and key) and the Backblaze account login.

1. **Install restic:** Install Homebrew, then run `brew install restic`. Any restic from 0.19 on
   reads the repository.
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
   # Authorize with the master key ID and key
   b2 account authorize

   # Create the new key
   b2 key create --bucket <bucket> <new key name> listBuckets,listFiles,readFiles,writeFiles

   # Store the repository password and the new key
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

## Trademarks

Backblaze and B2 are trademarks of Backblaze, Inc. restic is an independent open source
project. Apple, Mac, macOS, iCloud and Keychain are trademarks of Apple Inc. Backup Monitor is
an independent project: it is not affiliated with, sponsored by or endorsed by Backblaze, the
restic project or Apple, and it uses those names only to say what it works with.
