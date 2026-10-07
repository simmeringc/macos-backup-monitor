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

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BackupMonitor"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/MenuBarFlame.png "$APP/Contents/Resources/"
codesign --force --sign - "$APP" >/dev/null
echo "installed: $APP"

[[ "${1:-}" == "--no-run" ]] || open "$APP"
