#!/bin/bash
# Builds build/Enma.app. Set ENMA_SIGN_ID to choose a certificate, and ENMA_OUT for another folder.
set -euo pipefail
cd "$(dirname "$0")/.."
# Optimised for size. It is as fast here, because drawing dominates.
# The rest leaves names out of the file: fields and exported symbols. Not "-disable-reflection-metadata", because SwiftUI needs that to find its state.
swift build -c release --product Enma -Xswiftc -Osize -Xswiftc -Xfrontend -Xswiftc -disable-reflection-names \
  -Xlinker -dead_strip -Xlinker -no_exported_symbols
APP="${ENMA_OUT:-build}/Enma.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Enma" "$APP/Contents/MacOS/Enma"
# Debug names are more than half of the file.
strip -rSTx "$APP/Contents/MacOS/Enma"
cp Support/Info.plist "$APP/Contents/Info.plist"
# Only official builds count usage. The key is kept out of the repository, so other people's builds send nothing.
KEY="${ENMA_USAGE_KEY:-$(cat Support/usage-key 2>/dev/null || true)}"
[ -n "$KEY" ] && plutil -insert EnmaUsageKey -string "$KEY" "$APP/Contents/Info.plist"
# The layered icon for macOS 26 and later, plus a flat one for older versions.
xcrun actool design/AppIcon.icon --compile "$APP/Contents/Resources" --app-icon AppIcon --platform macosx \
  --minimum-deployment-target 14.0 --optimization space --output-partial-info-plist "$(mktemp)" --errors >/dev/null
# actool can make nothing and still report success.
for f in Assets.car AppIcon.icns; do [ -s "$APP/Contents/Resources/$f" ] || { echo "The icon is missing: $f." >&2; exit 1; }; done
# Ad-hoc by default. Never pick a certificate automatically: it could be the wrong one.
STAMP=--timestamp=none
# Apple only notarizes an app with a trusted time in its signature.
[ -n "${ENMA_SIGN_ID:-}" ] && STAMP=--timestamp
codesign --force --options runtime "$STAMP" --entitlements Support/Enma.entitlements --sign "${ENMA_SIGN_ID:--}" "$APP"
codesign --verify --strict "$APP"
echo "Built $PWD/$APP"
