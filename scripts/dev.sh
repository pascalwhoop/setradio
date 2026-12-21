#!/usr/bin/env bash
# Builds and starts "SetRadio Dev": a second app that runs next to the released one.
# Own bundle id (com.pascalwhoop.setradio.dev), own data folder (<repo>/.dev-home), own socket.
# The released app and its data in ~/Library/Application Support/SetRadio are never touched.
#   scripts/dev.sh            build + (re)start the dev app
#   scripts/dev.sh cli ...    talk to the dev app, e.g.  scripts/dev.sh cli status
#   scripts/dev.sh stop       quit the dev app
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
HOME_DIR="$ROOT/.dev-home"
APP="$ROOT/dist/SetRadio Dev.app"
BIN="$APP/Contents/MacOS/SetRadio"
case "${1:-run}" in
  cli) shift; SETRADIO_HOME="$HOME_DIR" exec "$BIN" "$@" ;;
  stop) SETRADIO_HOME="$HOME_DIR" "$BIN" quit || true; exit 0 ;;
esac
swift build -c release
mkdir -p "$HOME_DIR"
SETRADIO_HOME="$HOME_DIR" "$BIN" quit >/dev/null 2>&1 || true
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp .build/release/SetRadio "$BIN"
cp Info.plist "$APP/Contents/Info.plist"
P=/usr/libexec/PlistBuddy
$P -c "Set :CFBundleIdentifier com.pascalwhoop.setradio.dev" "$APP/Contents/Info.plist"
$P -c "Set :CFBundleName SetRadio Dev" "$APP/Contents/Info.plist"
$P -c "Set :CFBundleDisplayName SetRadio Dev" "$APP/Contents/Info.plist"
$P -c "Add :LSEnvironment dict" "$APP/Contents/Info.plist" 2>/dev/null || true
$P -c "Add :LSEnvironment:SETRADIO_HOME string $HOME_DIR" "$APP/Contents/Info.plist"
if security find-identity -p codesigning 2>/dev/null | grep -q '"SetRadio Local"'; then
  codesign --force --sign "SetRadio Local" "$APP"
else
  codesign --force --sign - "$APP"
fi
open "$APP"
echo "SetRadio Dev running. Data: $HOME_DIR   CLI: scripts/dev.sh cli status"
