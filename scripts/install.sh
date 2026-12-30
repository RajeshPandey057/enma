#!/bin/bash
# Puts the tested build in Applications and opens it. Sign it with the release certificate, or macOS asks for every permission again.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=/Applications/Enma.app
[ -d build/Enma.app ] || { echo "Run scripts/build.sh first." >&2; exit 1; }
pkill -f "^$APP/Contents/MacOS/Enma" && sleep 1 || true
rm -rf "$APP"; ditto build/Enma.app "$APP"; open "$APP"
