#!/bin/zsh
# Build Restic Pilot and install it as ~/Applications/Restic Pilot.app.
#   scripts/build-app.sh          build, install, relaunch
#   scripts/build-app.sh --no-run build and install only
set -euo pipefail
cd "${0:A:h}/.."

APP="$HOME/Applications/Restic Pilot.app"
# Keep the same bundle identity and signing certificate across the rename.
LEGACY="$HOME/Applications/Backup Monitor.app"
for candidate in "$LEGACY" "$APP"; do
  if [[ -L "$candidate" || ( -e "$candidate" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$candidate/Contents/Info.plist" 2>/dev/null)" != com.simmeringc.backup-monitor ) ]]; then
    echo "Cannot replace an unrecognized app at $candidate" >&2
    exit 1
  fi
done
if [[ -d "$LEGACY" && -d "$APP" ]]; then
  echo "Both Backup Monitor and Restic Pilot are installed. Keep one copy before rebuilding." >&2
  exit 1
fi

# Stage the entire replacement on the same volume. Keep the previous Contents
# outside a .app so Spotlight and login items see only one copy of the app.
mkdir -p "$HOME/Applications"
ROOT="$HOME/Library/Application Support/Backup Monitor/replaced"
mkdir -p "$ROOT"
STAGE=$(mktemp -d "$ROOT/app.XXXXXX")
NEW="$STAGE/Restic Pilot.app"
scripts/bundle.sh "$NEW"
# Sign with the local certificate when it is in the keychain: macOS ties privacy permissions
# (Downloads access, notifications) to the signer, so they survive rebuilds. The certificate is
# self-signed and need not be trusted; it is found by name and used by its hash. Without it,
# sign ad hoc, and macOS may ask for permissions again after each build.
IDENTITY=$(security find-identity -p codesigning 2>/dev/null \
  | awk -F'"' '/"Backup Monitor Local Signing"/ { split($1, f, " "); print f[2]; exit }')
codesign --force --sign "${IDENTITY:--}" "$NEW" >/dev/null
codesign --verify --strict "$NEW"
swiftc scripts/replace-app.swift -o "$STAGE/replace-app"

reopen_previous() {
  if [[ -e "$STAGE/was-running" ]] && codesign --verify --strict "$previous"; then
    open "$previous"
  fi
}

# Exchange the Contents directories in one filesystem operation. A build,
# packaging or signing failure above cannot quit or modify the installed app.
previous="$APP"
[[ ! -d "$LEGACY" ]] || previous="$LEGACY"
had_app=0
[[ ! -d "$previous" ]] || had_app=1
if ! "$STAGE/replace-app" "$previous" "$NEW"; then
  reopen_previous
  exit 1
fi
if [[ "$previous" != "$APP" ]]; then
  mv -n "$previous" "$APP"
  [[ ! -e "$previous" ]] || exit 1
fi
if ! codesign --verify --strict "$APP" || { [[ "${1:-}" != "--no-run" ]] && ! open "$APP"; }; then
  if (( had_app )); then
    "$STAGE/replace-app" "$APP" "$NEW"
    [[ "$previous" == "$APP" ]] || mv -n "$APP" "$previous"
    echo "Update failed. Restored $previous." >&2
    reopen_previous
  fi
  exit 1
fi
if (( had_app )); then
  mv "$NEW/Contents" "$STAGE/Contents"
  rmdir "$NEW"
  echo "previous contents: $STAGE/Contents"
fi
rm -f "$STAGE/replace-app" "$STAGE/was-running"
if (( ! had_app )); then rmdir "$STAGE"; fi
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
if [[ -n "$IDENTITY" ]]; then signer="Backup Monitor Local Signing"; else signer="ad hoc"; fi
echo "installed: $APP (signed: $signer)"
