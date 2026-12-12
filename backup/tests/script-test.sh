#!/bin/zsh
# Script tests: the watchdog's age logic and the notify fallback's quoting. Everything runs in a
# temporary home folder with a stand-in notify; it never touches the real settings, logs, Keychain
# or launchd, and never posts a notification.
setopt err_exit pipe_fail
SRC=${0:A:h:h}
T=$(mktemp -d "${TMPDIR:-/tmp}/bm-script-test.XXXXXX")
trap 'rm -rf -- "$T"' EXIT
pass=0
ok() { print -r -- "ok    $*"; (( pass++ )) || true; }
fail() { print -r -- "FAIL  $*"; exit 1; }

export HOME=$T/home BACKUP_MONITOR_CONFIG_DIR=$T/home/.config/backup-monitor
mkdir -p "$HOME/.local/bin" "$BACKUP_MONITOR_CONFIG_DIR" "$HOME/Library/Logs/restic-data"
for f in restic-data-config restic-data-watchdog; do cp "$SRC/bin/$f" "$HOME/.local/bin/$f"; done
# A restic path nothing is running from, so a real backup on this Mac cannot make the watchdog think restic is busy.
print -r -- 'RESTIC_REPOSITORY="/nonexistent/repo"
RESTIC_HOST="test"
RESTIC_BIN="/nonexistent/restic"
WATCHDOG_HOURS=3' > "$BACKUP_MONITOR_CONFIG_DIR/config"
CALLS=$T/notify-calls
print -r -- '#!/bin/zsh
print -r -- "$1|$2" >> '"$CALLS" > "$HOME/.local/bin/restic-data-notify"
chmod +x "$HOME/.local/bin/"*
source "$HOME/.local/bin/restic-data-config"
LOG=$LOGDIR
mkdir -p "$LOG"
watch() { : > "$CALLS"; "$HOME/.local/bin/restic-data-watchdog"; }
now=$(date +%s)

# Fresh install: no backup has ever succeeded. It must stay quiet and start counting.
watch
[[ ! -s $CALLS ]] || fail "alerted on a fresh install: $(<$CALLS)"
[[ -s $LOG/watchdog-first-seen ]] || fail "the watchdog did not record when it first looked"
ok "no alert before the first backup, and the watchdog starts counting"

# Still no backup after the limit: now it alerts, with a sensible age.
print $(( now - 5 * 3600 )) > "$LOG/watchdog-first-seen"
watch
[[ $(<$CALLS) == "No backup in 5 hours|Last good backup: never." ]] || fail "wrong alert for a first backup that never came: $(<$CALLS)"
ok "alerts after WATCHDOG_HOURS without a first backup, counted from the first look"

# An old last success alerts; a recent one does not.
rm -f "$LOG/watchdog-first-seen"; print $(( now - 5 * 3600 )) > "$LOG/last-success"
watch
[[ $(<$CALLS) == "No backup in 5 hours|Last good backup:"* ]] || fail "no alert for an old last success: $(<$CALLS)"
print $now > "$LOG/last-success"
watch
[[ ! -s $CALLS ]] || fail "alerted right after a successful backup: $(<$CALLS)"
ok "alerts for an old last success, stays quiet after a fresh one"

# A damaged first-seen file starts counting again; it never alerts with a nonsense age or stops the watchdog.
for bad in abc 12x '' 0 17914 $(( now - 400 * 86400 )) $(( now + 99999 )); do
  rm -f "$LOG/last-success"; print -r -- "$bad" > "$LOG/watchdog-first-seen"
  watch || fail "the watchdog failed on a first-seen file containing '$bad'"
  [[ ! -s $CALLS ]] || fail "alerted on a first-seen file containing '$bad': $(<$CALLS)"
  [[ $(<$LOG/watchdog-first-seen) == <-> ]] || fail "first-seen was not rewritten after '$bad'"
done
# A damaged last-success counts as no backup yet.
print -r -- 12x > "$LOG/last-success"; rm -f "$LOG/watchdog-first-seen"
watch || fail "the watchdog failed on a damaged last-success"
[[ ! -s $CALLS ]] || fail "alerted on a damaged last-success: $(<$CALLS)"
# A last-success from the future (a clock that was wrong) counts as now: fresh, so quiet.
print $(( now + 30 * 86400 )) > "$LOG/last-success"
watch || fail "the watchdog failed on a last-success from the future"
[[ ! -s $CALLS ]] || fail "alerted on a last-success from the future: $(<$CALLS)"
# After a successful backup the first-seen file is dropped, so a later loss of last-success starts fresh.
print $now > "$LOG/watchdog-first-seen"; print $now > "$LOG/last-success"
watch
[[ ! -e $LOG/watchdog-first-seen ]] || fail "first-seen survived a successful backup"
ok "a damaged first-seen or last-success file never causes a false alert, and first-seen is dropped after a success"

# The notify fallback passes text as AppleScript arguments, so quotes and backslashes are just text.
! grep -q 'osascript -e' "$SRC/bin/restic-data-notify" || fail "notify still builds AppleScript from the message"
payload='\" & (2+2) -- "quoted" \\'
out=$(/usr/bin/osascript - "$payload" x <<'APPLESCRIPT'
on run argv
  return item 1 of argv
end run
APPLESCRIPT
)
[[ $out == $payload ]] || fail "AppleScript arguments were not passed through as plain text: $out"
ok "notify passes the alert text as arguments, never as script source"

print "$pass script checks passed"
