#!/bin/bash
# Films the main features on a covered screen. Usage: scripts/showcase.sh <movie.mov>
# Needs Accessibility and Screen Recording access for the terminal. Do not touch the Mac while it runs.
set -uo pipefail
cd "$(dirname "$0")/.."
OUT="${1:?Say where the movie goes}"
[ -e "$OUT" ] && { echo "$OUT is already there"; exit 1; }
./scripts/build.sh && swiftc -O -o .build/Notepad scripts/showcase.swift || exit 1
pkill -f "^/Applications/Enma.app/Contents/MacOS/Enma" && sleep 1
.build/Notepad build/Enma.app/Contents/MacOS/Enma design/icon.png "$OUT"
code=$?
[ -d /Applications/Enma.app ] && open /Applications/Enma.app
exit $code
