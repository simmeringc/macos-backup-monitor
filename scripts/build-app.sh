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

# Build first, so a failed build leaves the installed app alone.
swift build -c release --product BackupMonitor

# Quit a running copy before replacing it.
pkill -x BackupMonitor 2>/dev/null && sleep 1 || true

if [[ -d "$LEGACY" ]]; then
  mv -n "$LEGACY" "$APP"
  [[ ! -e "$LEGACY" ]] || exit 1
fi

# Replace the contents, not the bundle: a bundle deleted and recreated at the same path can show
# up twice in Spotlight.
rm -rf "${APP:?}/Contents"
scripts/bundle.sh "$APP"
# Sign with the local certificate when it is in the keychain: macOS ties privacy permissions
# (Downloads access, notifications) to the signer, so they survive rebuilds. The certificate is
# self-signed and need not be trusted; it is found by name and used by its hash. Without it,
# sign ad hoc, and macOS may ask for permissions again after each build.
IDENTITY=$(security find-identity -p codesigning 2>/dev/null \
  | awk -F'"' '/"Backup Monitor Local Signing"/ { split($1, f, " "); print f[2]; exit }')
codesign --force --sign "${IDENTITY:--}" "$APP" >/dev/null
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
if [[ -n "$IDENTITY" ]]; then signer="Backup Monitor Local Signing"; else signer="ad hoc"; fi
echo "installed: $APP (signed: $signer)"

[[ "${1:-}" == "--no-run" ]] || open "$APP"
