#!/bin/bash
# Puts the official AeroSpace back (saved by build-and-install.sh) and restarts it.
set -euo pipefail
OFFICIAL="$(cd "$(dirname "$0")" && pwd)/official/AeroSpace.app"
[ -d "$OFFICIAL" ] || { echo "No saved official app at $OFFICIAL (brew reinstall --cask aerospace also works)"; exit 1; }
pkill -x AeroSpace || true
sleep 1
rm -rf /Applications/AeroSpace.app
ditto "$OFFICIAL" /Applications/AeroSpace.app
open /Applications/AeroSpace.app
echo "Official AeroSpace restored."
echo "If windows stop tiling: System Settings > Privacy & Security > Accessibility, turn AeroSpace off and on again."
