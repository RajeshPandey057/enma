#!/bin/bash
# Makes dist/Enma-<version>.dmg.
# For other people's Macs, set both:
#   ENMA_SIGN_ID         "Developer ID Application: <your name> (<team>)"
#   ENMA_NOTARY_PROFILE  made once with: xcrun notarytool store-credentials
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${ENMA_SIGN_ID:-}" PROFILE="${ENMA_NOTARY_PROFILE:-}"
if [ -n "$PROFILE" ] && [[ "$ID" != "Developer ID Application:"* ]]; then
  echo "Notarizing needs ENMA_SIGN_ID with a Developer ID Application certificate." >&2; exit 1
fi
VERSION=$(plutil -extract CFBundleShortVersionString raw Support/Info.plist)
DMG="dist/Enma-$VERSION.dmg"
ENMA_OUT=dist ./scripts/build.sh

STAGE=$(mktemp -d); trap 'rm -rf "$STAGE"' EXIT
notarize() { xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait; }
if [ -n "$PROFILE" ]; then
  # The app gets its own ticket, so it also opens without a connection once it is out of the disk image.
  ditto -c -k --keepParent dist/Enma.app "$STAGE/Enma.zip"
  notarize "$STAGE/Enma.zip"
  xcrun stapler staple dist/Enma.app
  rm "$STAGE/Enma.zip"
fi
ditto dist/Enma.app "$STAGE/Enma.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname Enma -srcfolder "$STAGE" -fs APFS -format ULMO "$DMG"
[ -n "$ID" ] && codesign --timestamp --sign "$ID" "$DMG"
if [ -n "$PROFILE" ]; then
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature "$DMG"
else
  echo "Not notarized: other Macs will refuse to open it."
fi
echo "Built $PWD/$DMG, $(du -k "$DMG" | cut -f1) KB"
