#!/bin/bash
# Stops Window Tiler and puts the official AeroSpace back in /Applications from the copy in animated/official/.
set -euo pipefail
OFFICIAL="$(cd "$(dirname "$0")" && pwd)/official/AeroSpace.app"
[ -d "$OFFICIAL" ] || { echo "No saved official app at $OFFICIAL (brew reinstall --cask aerospace also works)"; exit 1; }
pkill -x WindowTiler || true
pkill -x AeroSpace || true
sleep 1
rm -rf /Applications/AeroSpace.app
ditto "$OFFICIAL" /Applications/AeroSpace.app
open /Applications/AeroSpace.app
echo "Official AeroSpace restored (it reads ~/.aerospace.toml). Window Tiler is still in /Applications but not running."
