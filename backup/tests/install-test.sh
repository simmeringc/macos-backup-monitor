#!/bin/zsh
# Installer test: installs into a staging folder, checks what landed, runs it again to prove
# nothing changes, edits a script by hand, updates, and uninstalls. Never touches the real home
# folder or launchd.
setopt err_exit pipe_fail
SRC=${0:A:h:h}
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/bm-install-test.XXXXXX")
trap 'rm -rf -- "$STAGE"' EXIT
CONF="$STAGE$HOME/.config/backup-monitor"
pass=0
ok() { print -r -- "ok    $*"; (( pass++ )) || true; }
fail() { print -r -- "FAIL  $*"; exit 1; }
inst() { BACKUP_MONITOR_CONFIG_DIR= "$SRC/install.sh" "$@" --destdir "$STAGE"; }

# First run: creates the settings from the examples and stops for the config to be filled in.
set +e; out=$(inst install 2>&1); rc=$?; set -e
(( rc == 3 )) && [[ $out == *"Fill in"* ]] || fail "first run should stop for the config (exit $rc): $out"
[[ -f $CONF/config && -f $CONF/excludes && -f $CONF/backup-paths && -f $CONF/mirror-rules ]] || fail "settings not created"
[[ $(stat -f %Lp "$CONF/config") == 600 ]] || fail "config should be 600"
[[ ! -e $STAGE$HOME/.local/bin/restic-data ]] || fail "scripts installed before the config was filled in"
ok "first run creates the settings and stops"

# An unchanged example is refused.
set +e; out=$(inst install 2>&1); rc=$?; set -e
(( rc != 0 )) && [[ $out == *"still the example"* ]] || fail "the example config was accepted"
ok "the unedited example is refused"

sed -i '' -e 's/my-backup-bucket/test-bucket/' -e 's/^RESTIC_HOST=.*/RESTIC_HOST="test-host"/' "$CONF/config"
out=$(inst install 2>&1) || fail "install failed: $out"
for f in $SRC/bin/*(.); do
  cmp -s "$f" "$STAGE$HOME/.local/bin/${f:t}" || fail "${f:t} not installed"
  [[ $(stat -f %Lp "$STAGE$HOME/.local/bin/${f:t}") == 700 ]] || fail "${f:t} should be 700"
done
for job in backup watchdog; do
  plist=$STAGE$HOME/Library/LaunchAgents/com.simmeringc.restic-data-$job.plist
  plutil -lint -s "$plist" || fail "$job plist does not lint"
  [[ $(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$plist") == $HOME/.local/bin/restic-data-$job ]] || fail "$job plist path"
  [[ $(/usr/libexec/PlistBuddy -c 'Print :StandardOutPath' "$plist") == $HOME/Library/Logs/restic-data/launchd-$job.log ]] || fail "$job log path"
done
[[ -f "$STAGE$HOME/Library/Application Support/Backup Monitor/install-manifest" ]] || fail "no manifest"
ok "install puts every script and plist in place"

out=$(inst install 2>&1)
[[ $out != *"installed  "* && $out != *"updated  "* ]] || fail "a second run changed something: $out"
inst status >/dev/null || fail "status should report current"
ok "a second run changes nothing and status is current"

print "# edited" >> "$STAGE$HOME/.local/bin/restic-data-status"
report=$(inst status --porcelain || true)
[[ $report == *$'script\trestic-data-status\tedited'* ]] || fail "a hand edit is not reported: $report"
out=$(inst update 2>&1)
[[ $out == *"updated  ~/.local/bin/restic-data-status"* && $out == *"kept the previous"* ]] || fail "update did not restore and keep the edit: $out"
cmp -s "$SRC/bin/restic-data-status" "$STAGE$HOME/.local/bin/restic-data-status" || fail "update did not restore the script"
ok "update replaces a hand-edited script and keeps a copy"

rm "$STAGE$HOME/.local/bin/restic-data-watchdog"
out=$(inst install --dry-run 2>&1)
[[ ! -e $STAGE$HOME/.local/bin/restic-data-watchdog ]] || fail "dry run wrote a file"
inst status >/dev/null && fail "status should report the missing script" || true
ok "dry run changes nothing; status reports a missing script"

inst uninstall >/dev/null
[[ -z $(ls "$STAGE$HOME/.local/bin" 2>/dev/null) && ! -e $STAGE$HOME/Library/LaunchAgents/com.simmeringc.restic-data-backup.plist ]] || fail "uninstall left files"
[[ -f $CONF/config ]] || fail "uninstall removed the settings"
inst uninstall --purge >/dev/null
[[ ! -e $CONF ]] || fail "--purge kept the settings"
ok "uninstall removes the scripts and jobs; --purge removes the settings"

print "$pass installer checks passed"
