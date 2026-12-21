#!/usr/bin/env bash
# Release SetRadio end to end: notarized build → GitHub release → Homebrew tap bump.
# Usage: scripts/publish.sh 0.2.0
# Needs: release.sh prerequisites (Developer ID cert, notarytool profile), gh logged in with push
# rights to pascalwhoop/setradio and pascalwhoop/homebrew-tap.
set -euo pipefail
cd "$(dirname "$0")/.."
V="${1:?usage: scripts/publish.sh <version>}"
GH_USER="${GH_USER:-pascalwhoop}"
export GH_TOKEN="${GH_TOKEN:-$(gh auth token -u "$GH_USER")}"

[[ -z "$(git status --porcelain -- . ':!.pi' ':!assets/social')" ]] || { echo "commit your changes first" >&2; exit 1; }
# Release notes: this version's section of CHANGELOG.md.
NOTES=$(awk -v v="## $V" 'index($0, v) == 1 {on=1; next} /^## / {on=0} on' CHANGELOG.md)
[[ -n "${NOTES//[[:space:]]/}" ]] || { echo "add a '## $V' section to CHANGELOG.md first" >&2; exit 1; }
./release.sh "$V"
ZIP="dist/SetRadio-$V.zip"
SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)

git tag -a "v$V" -m "v$V" && git push -q origin "v$V"
gh release create "v$V" "$ZIP" --repo "$GH_USER/setradio" --title "v$V" --notes "$NOTES"

TAP=$(mktemp -d)
gh repo clone "$GH_USER/homebrew-tap" "$TAP" -- -q
mkdir -p "$TAP/Casks"
sed -e "s/^  version \".*\"/  version \"$V\"/" -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" \
  packaging/homebrew-tap/Casks/setradio.rb > "$TAP/Casks/setradio.rb"
cp packaging/homebrew-tap/README.md "$TAP/README.md"
git -C "$TAP" add -A
git -C "$TAP" commit -q -m "setradio $V"
git -C "$TAP" push -q
echo "published v$V. Users: brew install --cask $GH_USER/tap/setradio  (or brew upgrade --cask setradio)"
