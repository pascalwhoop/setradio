#!/usr/bin/env bash
# Builds dist/SetRadio.app. Pass --install to copy it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=dist/SetRadio.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/SetRadio "$APP/Contents/MacOS/SetRadio"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "built $APP"
if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  pkill -x SetRadio || true
  rm -rf ~/Applications/SetRadio.app
  cp -R "$APP" ~/Applications/
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/SetRadio.app
  # Unregister the build copy so LaunchServices only knows the installed app.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$PWD/$APP" 2>/dev/null || true
  mkdir -p ~/.local/bin
  ln -sf ~/Applications/SetRadio.app/Contents/MacOS/SetRadio ~/.local/bin/setradio
  echo "installed ~/Applications/SetRadio.app and ~/.local/bin/setradio"
fi
