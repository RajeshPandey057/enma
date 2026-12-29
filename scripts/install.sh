#!/bin/bash
# Puts the tested build in dist, where the daily copy runs from, and opens it.
set -euo pipefail
cd "$(dirname "$0")/.."
pkill -f "enma/dist/Enma.app/Contents/MacOS/Enma" && sleep 1 || true
rm -rf dist/Enma.app; mkdir -p dist; ditto build/Enma.app dist/Enma.app; open dist/Enma.app
