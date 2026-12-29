#!/bin/bash
# Builds a test copy, waits until nobody has touched the Mac for a minute, then runs every key-press check.
# The installed copy in dist is quit for the test and opened again afterwards.
set -uo pipefail
cd "$(dirname "$0")/.."
./scripts/build.sh && swiftc -O -o .build/e2e scripts/e2e.swift && swiftc -O -o .build/idle scripts/idle.swift || exit 1
.build/idle
[ -d dist/Enma.app ] && osascript -e "tell application \"$PWD/dist/Enma.app\" to quit" 2>/dev/null; sleep 1
pkill -f build/Enma.app/Contents/MacOS/Enma && sleep 1
QUIET=8 OCR_WAIT=10 .build/e2e build/Enma.app/Contents/MacOS/Enma > build/keytest.txt 2>&1
code=$?
[ -d dist/Enma.app ] && open dist/Enma.app
grep -v '^ok' build/keytest.txt; echo "$(grep -c '^ok' build/keytest.txt) checks ok, exit $code"
exit $code
