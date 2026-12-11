#!/bin/bash
# Builds this patched AeroSpace and installs it in place of /Applications/AeroSpace.app.
# The official app is kept in animated/official/ so restore-official.sh can put it back.
# After an AeroSpace update (brew upgrade replaces the app with the official one): rebase this branch onto the new
# release tag, then run this again.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=$(pwd)
OFFICIAL="$REPO/animated/official/AeroSpace.app"
BUILT="$REPO/animated/build/AeroSpace.app"
INSTALLED=/Applications/AeroSpace.app

# 1. If the installed app is the official one (no AeroSpaceAnimatedBuild marker), keep a copy of it.
if ! /usr/libexec/PlistBuddy -c 'Print :AeroSpaceAnimatedBuild' "$INSTALLED/Contents/Info.plist" >/dev/null 2>&1; then
    rm -rf "$OFFICIAL"; mkdir -p "$(dirname "$OFFICIAL")"
    ditto "$INSTALLED" "$OFFICIAL"
    echo "Saved the official app to $OFFICIAL"
fi
[ -d "$OFFICIAL" ] || { echo "No official AeroSpace.app to build from"; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$OFFICIAL/Contents/Info.plist")

# 2. Build, embedding version info the way upstream's release script does.
BUILD_INFO=$(mktemp)
printf '%s\n%s\n%s\n' "$VERSION-animated" "$(git rev-parse HEAD)" "$(git rev-parse --short HEAD)" > "$BUILD_INFO"
SWIFTPM_MACOS_MIN_DEPLOYMENT_TARGET=13 swift build -c release --product AeroSpaceApp \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __aero_build -Xlinker "$BUILD_INFO"
rm -f "$BUILD_INFO"

# 3. Assemble: the official bundle (icon, resources, Info.plist) with the patched executable, ad-hoc signed.
rm -rf "$BUILT"; mkdir -p "$(dirname "$BUILT")"
ditto "$OFFICIAL" "$BUILT"
cp .build/release/AeroSpaceApp "$BUILT/Contents/MacOS/AeroSpace"
/usr/libexec/PlistBuddy -c 'Add :AeroSpaceAnimatedBuild string '"$(git rev-parse --short HEAD)" "$BUILT/Contents/Info.plist"
codesign --force --deep --sign - "$BUILT"

# 4. Swap it in and restart AeroSpace.
pkill -x AeroSpace || true
sleep 1
rm -rf "$INSTALLED"
ditto "$BUILT" "$INSTALLED"
open "$INSTALLED"
echo "Installed patched AeroSpace ($VERSION-animated, $(git rev-parse --short HEAD))."
echo "If windows stop tiling: System Settings > Privacy & Security > Accessibility, turn AeroSpace off and on again."
