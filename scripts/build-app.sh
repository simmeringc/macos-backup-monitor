#!/bin/zsh
# Build Backup Monitor and install it as ~/Applications/Backup Monitor.app.
#   scripts/build-app.sh          build, install, relaunch
#   scripts/build-app.sh --no-run build and install only
set -euo pipefail
cd "${0:A:h}/.."

APP="$HOME/Applications/Backup Monitor.app"
swift build -c release --product BackupMonitor
BIN="$(swift build -c release --show-bin-path)/BackupMonitor"

# Quit a running copy before replacing it.
pkill -x BackupMonitor 2>/dev/null && sleep 1 || true

# Replace the contents, not the bundle: a bundle deleted and recreated at the same path can show
# up twice in Spotlight.
rm -rf "${APP:?}/Contents"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BackupMonitor"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/MenuBarFlame.png "$APP/Contents/Resources/"
# The backup scripts, launchd jobs and installer ship inside the app, so Schedule can install,
# update and repair them. VERSION tells the installer which commit they came from.
cp -R backup "$APP/Contents/Resources/backup"
rm -rf "$APP/Contents/Resources/backup/tests"
git describe --always --dirty > "$APP/Contents/Resources/backup/VERSION" 2>/dev/null || print dev > "$APP/Contents/Resources/backup/VERSION"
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
