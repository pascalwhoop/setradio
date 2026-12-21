#!/usr/bin/env bash
# Builds a universal, Developer-ID-signed, notarized SetRadio.app and zips it for GitHub Releases.
#
# One-time setup (yours, not scripted):
#   1. Install a "Developer ID Application" certificate in your login keychain
#      (Xcode → Settings → Accounts → Manage Certificates, or developer.apple.com).
#   2. Store notarization credentials once (prompts for an app-specific password):
#        xcrun notarytool store-credentials setradio-notary --apple-id <you> --team-id <TEAMID>
#
# Usage: ./release.sh <version>      e.g. ./release.sh 0.2.0
# Env:   SIGN_IDENTITY  override the certificate name (default: first "Developer ID Application")
#        NOTARY_PROFILE keychain profile name (default: setradio-notary)
set -euo pipefail
cd "$(dirname "$0")"
VERSION="${1:?usage: ./release.sh <version>}"
PROFILE="${NOTARY_PROFILE:-setradio-notary}"
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)}"
[[ -n "$IDENTITY" ]] || { echo "no 'Developer ID Application' certificate in the keychain" >&2; exit 1; }
echo "signing as: $IDENTITY"

# Multi-arch `swift build` needs full Xcode; one build per arch plus lipo works with the Command Line Tools.
BIN=()
for a in arm64 x86_64; do
  rm -rf ".build-$a"   # never lipo a stale binary from an old scratch dir
  swift build -c release --triple "$a-apple-macosx13.0" --scratch-path ".build-$a"
  BIN+=("$(swift build -c release --triple "$a-apple-macosx13.0" --scratch-path ".build-$a" --show-bin-path)/SetRadio")
done
for b in "${BIN[@]}"; do [[ -n "$(find "$b" -mmin -30 2>/dev/null)" ]] || { echo "stale or missing binary: $b" >&2; exit 1; }; done
APP=dist/SetRadio.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
lipo -create "${BIN[@]}" -output "$APP/Contents/MacOS/SetRadio"
# Version the copy inside the bundle, never the repo's Info.plist.
cp Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD)" "$APP/Contents/Info.plist"
lipo -archs "$APP/Contents/MacOS/SetRadio"

codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"

ZIP="dist/SetRadio-$VERSION.zip"
rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
echo "notarizing (takes a few minutes)…"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"
rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"   # re-zip with the staple
spctl --assess --type execute --verbose=2 "$APP"
echo; shasum -a 256 "$ZIP"
echo "next: gh release create v$VERSION $ZIP --title v$VERSION, then update the cask version and sha256"
