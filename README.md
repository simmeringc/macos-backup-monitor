# Backup Monitor

A native macOS menu bar app for the restic backup of this Mac to Backblaze B2. It shows the
backup's health at a glance, explains every run, and audits the protections around it. It
reads what the backup scripts write and asks restic and B2 directly. It changes nothing on
its own: Back Up Now starts the backup job, and Restore writes into a new folder you confirm.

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
| Security | Live checks: key cannot delete, one bucket, 90-day lifecycle, Full Disk Access, restic pinned, optional deny rules for command-line tools (so they cannot prune the repository or read its keys), Keychain, notifications allowed, and a standing warning that there are no off-Mac alerts (if the Mac is off or asleep, or the app has quit, nobody is told backups stopped; fix: an external heartbeat such as Healthchecks.io); the monthly data checks and restore tests |

It also shows the backup alerts: the scripts call `restic-data-notify`, which opens
`backup-monitor://notify?subtitle=…&message=…`. Clicking an alert opens the window.

## Install

Open Backup Monitor. With no settings yet, it opens a setup window that walks through:

1. **Storage**: a Backblaze B2 bucket (endpoint, bucket, optional folder) and an application
   key, or any other restic repository (a local folder, `sftp:` or `rest:`).
2. **Password**: create a new repository, or connect to an existing one (moving to a new Mac).
   Suggest Password makes a strong one.
3. **This Mac**: the host name restic records, defaulting to the Mac's name.
4. **Folders**: the whole home folder, or chosen folders, and the skip rules.
5. **Schedule**: how often to back up, how much history to keep, and when the watchdog alerts.
6. **Full Disk Access**: how to give it to restic.
7. **Finish**: Set Up tests the connection (or creates the repository), saves the password and
   key in the login keychain, writes the settings, installs the scripts and jobs, and starts
   the first backup with its progress shown. If a step fails, it says why and changes nothing
   after it.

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
backup/install.sh uninstall     # unload the jobs, remove scripts and plists (--purge: settings and logs too)
```

Schedule shows the same status and runs the bundled installer with one click. The repository
password and B2 key never leave Keychain (or `RESTIC_PASSWORD_FILE`, if you set it), and the
settings file holds no secrets.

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
make test                       # swift test, then the installer test (stages an install in a temporary folder)
make dmg                        # release app and drag-to-Applications disk image in dist/
```

`make test` includes a full setup run against a throwaway local restic repository in a
temporary home folder: it installs the scripts there, runs a real backup and restore test,
and checks the results. It never touches the real settings, Keychain or launchd jobs.

`make dmg` signs the app ad hoc. [docs/releasing.md](docs/releasing.md) covers opening it on
another Mac and how to sign with a Developer ID and notarize it.

## Screenshots for review

The app can render every screen itself, in light and dark, without Screen Recording permission:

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

1. **Install restic.** Install Homebrew, then `brew install restic`. Any restic from 0.19 on
   reads this repository.
2. **Allow the download.** In the B2 console, under Caps & Alerts, set the daily download cap
   above what you will restore. A cap stops a restore partway.
3. **Connect to the repository** in a terminal, using the master key for now:

   ```sh
   export RESTIC_REPOSITORY="s3:s3.<region>.backblazeb2.com/<bucket>"
   export AWS_ACCESS_KEY_ID="<master key ID>"
   read -s AWS_SECRET_ACCESS_KEY && export AWS_SECRET_ACCESS_KEY
   read -s RESTIC_PASSWORD && export RESTIC_PASSWORD
   restic snapshots
   ```

4. **Restore the home folder.** Snapshots store full paths (`/Users/<name>/...`), so restore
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
5. **Make a new backup key** that cannot delete, and store it with the password in Keychain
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
6. **Start the backup.** Clone this repository and run `make install`: it installs the scripts
   and loads the jobs with the restored settings. Then give restic (the path the installer
   prints) Full Disk Access in System Settings. The first backup finds the restored files
   already in B2 and uploads almost nothing.
7. **Reinstall Backup Monitor** from the same clone: `make app`.

Steps 6 and 7 can also be done in the app instead of the terminal: install it (`make app`, or
from the disk image), and in setup choose **Connect to an existing repository**, enter the key
from step 5 and the repository password, and give the Mac the old host name so cleanup and the
restore test carry on with the same history. Setup saves both in Keychain, so the `security`
commands in step 5 can be skipped.
