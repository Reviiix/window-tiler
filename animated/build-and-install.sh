#!/bin/bash
# Builds Window Tiler (this patched fork of AeroSpace) and installs it as /Applications/Window Tiler.app, with its
# command line client beside it (linked as /opt/homebrew/bin/window-tiler).
# The bundle's icon and resources come from a copy of the official AeroSpace.app kept in animated/official/ (not in
# the repository: copy one there from an AeroSpace release if it's missing).
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=$(pwd)
OFFICIAL="$REPO/animated/official/AeroSpace.app"
BUILT="$REPO/animated/build/Window Tiler.app"
INSTALLED="/Applications/Window Tiler.app"
BUNDLE_ID=local.window-tiler

[ -d "$OFFICIAL" ] || { echo "No AeroSpace.app in animated/official/ to take the icon and resources from"; exit 1; }
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$OFFICIAL/Contents/Info.plist")

# 1. Build the app and the client, embedding version info the way upstream's release script does (the client checks
# that it and the app are the same build).
BUILD_INFO=$(mktemp)
printf '%s\n%s\n%s\n' "$VERSION-animated" "$(git rev-parse HEAD)" "$(git rev-parse --short HEAD)" > "$BUILD_INFO"
for product in AeroSpaceApp window-tiler; do
    SWIFTPM_MACOS_MIN_DEPLOYMENT_TARGET=13 swift build -c release --product $product \
        -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __aero_build -Xlinker "$BUILD_INFO"
done
rm -f "$BUILD_INFO"

# 2. Assemble the bundle. Signed with the local "AeroSpace Local Signing" certificate when the login keychain has it:
# macOS then keeps the Accessibility permission across rebuilds. Ad-hoc signing (the fallback) ties the permission to
# one build, so every rebuild needs a re-grant.
rm -rf "$BUILT"; mkdir -p "$(dirname "$BUILT")"
ditto "$OFFICIAL" "$BUILT"
rm -f "$BUILT/Contents/MacOS/AeroSpace"; rm -rf "$BUILT/Contents/_CodeSignature"
cp .build/release/AeroSpaceApp "$BUILT/Contents/MacOS/WindowTiler"
cp .build/release/window-tiler "$BUILT/Contents/MacOS/window-tiler"
PLIST="$BUILT/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleName Window Tiler' "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :CFBundleDisplayName string Window Tiler' "$PLIST"
/usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable WindowTiler' "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$PLIST"
/usr/libexec/PlistBuddy -c 'Add :AeroSpaceAnimatedBuild string '"$(git rev-parse --short HEAD)" "$PLIST"
SIGNING_IDENTITY="AeroSpace Local Signing"
if security find-certificate -c "$SIGNING_IDENTITY" >/dev/null 2>&1; then
    codesign --force --deep --sign "$SIGNING_IDENTITY" "$BUILT"
else
    echo "No \"$SIGNING_IDENTITY\" certificate: ad-hoc signing; re-grant Accessibility after install."
    codesign --force --deep --sign - "$BUILT"
fi

# 3. Swap it in and restart it.
pkill -x WindowTiler || true
sleep 1
rm -rf "$INSTALLED"
ditto "$BUILT" "$INSTALLED"
[ -d /opt/homebrew/bin ] && ln -sf "$INSTALLED/Contents/MacOS/window-tiler" /opt/homebrew/bin/window-tiler
open "$INSTALLED"
echo "Installed Window Tiler ($VERSION-animated, $(git rev-parse --short HEAD))."
echo "If windows stop tiling: System Settings > Privacy & Security > Accessibility, turn Window Tiler off and on again."
