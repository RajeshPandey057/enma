#!/bin/bash
# Films the main features on a covered screen. Usage: scripts/showcase.sh <movie.mov>
# Needs Accessibility and Screen Recording access for the terminal. Do not touch the Mac while it runs.
set -uo pipefail
cd "$(dirname "$0")/.."
OUT="${1:?Say where the movie goes}"
[ -e "$OUT" ] && { echo "$OUT is already there"; exit 1; }
./scripts/build.sh && swiftc -O -o .build/Notepad scripts/showcase.swift || exit 1
[ -d dist/Enma.app ] && osascript -e "tell application \"$PWD/dist/Enma.app\" to quit" 2>/dev/null; sleep 1
.build/Notepad build/Enma.app/Contents/MacOS/Enma design/icon.png "$OUT"
code=$?
[ -d dist/Enma.app ] && open dist/Enma.app
exit $code
