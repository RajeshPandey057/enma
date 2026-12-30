#!/bin/bash
# Makes a signed and notarized release, uploads it to GitHub as a draft, and updates the Homebrew cask.
# Nobody sees the draft or gets the update until it is published by hand. Needs the same two variables as dmg.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -n "${ENMA_SIGN_ID:-}" ] && [ -n "${ENMA_NOTARY_PROFILE:-}" ] || { echo "Set ENMA_SIGN_ID and ENMA_NOTARY_PROFILE first." >&2; exit 1; }
[ -s Support/usage-key ] || [ -n "${ENMA_USAGE_KEY:-}" ] || { echo "The usage key is missing." >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Commit your changes first." >&2; exit 1; }
VERSION=$(plutil -extract CFBundleShortVersionString raw Support/Info.plist)
TAP="${ENMA_TAP:-../homebrew-tap}" CASK="${ENMA_TAP:-../homebrew-tap}/Casks/enma.rb"
[ -f "$CASK" ] || { echo "No cask at $CASK." >&2; exit 1; }
swift test
./scripts/dmg.sh
# The updater and Homebrew use the zip, people use the disk image. dmg.sh has already stapled Apple's ticket to the app.
rm -f dist/Enma.zip
# Without the version in its name, so the website can always link to the newest one.
cp "dist/Enma-$VERSION.dmg" dist/Enma.dmg
ditto -c -k --keepParent dist/Enma.app dist/Enma.zip
SUM=$(shasum -a 256 dist/Enma.zip | cut -d' ' -f1)
git push
gh release create "v$VERSION" dist/Enma.zip dist/Enma.dmg --draft --target "$(git rev-parse HEAD)" --title "Enma $VERSION" --notes "${1:-}"
sed -i '' -E "s/^  version .*/  version \"$VERSION\"/; s/^  sha256 .*/  sha256 \"$SUM\"/" "$CASK"
echo "Look at the draft on GitHub and publish it. Then: git -C $TAP commit -am \"Enma $VERSION\" && git -C $TAP push"
