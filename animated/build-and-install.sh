#!/bin/bash
# Builds Window Tiler and installs it as /Applications/Window Tiler.app, with its command line client inside it (linked
# as /opt/homebrew/bin/window-tiler), then starts it.
#
# Signing: with a code-signing certificate named by WINDOW_TILER_SIGNING_IDENTITY (default "Window Tiler Local
# Signing") in the login keychain, macOS keeps the Accessibility permission across rebuilds. Without one the app is
# signed ad hoc, which ties the permission to one build: every rebuild then needs a re-grant.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=$(pwd)
BUILT="$REPO/animated/build/Window Tiler.app"
INSTALLED="/Applications/Window Tiler.app"
BUNDLE_ID=local.window-tiler
VERSION=1.0.0
SIGNING_IDENTITY=${WINDOW_TILER_SIGNING_IDENTITY:-Window Tiler Local Signing}

# 1. Build the app and the client with the same version info embedded (the client checks that it and the app match).
BUILD_INFO=$(mktemp)
printf '%s\n%s\n%s\n' "$VERSION" "$(git rev-parse HEAD)" "$(git rev-parse --short HEAD)" > "$BUILD_INFO"
for product in WindowTilerApp window-tiler; do
    SWIFTPM_MACOS_MIN_DEPLOYMENT_TARGET=13 swift build -c release --product $product \
        -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __tiler_build -Xlinker "$BUILD_INFO"
done
rm -f "$BUILD_INFO"

# 2. Assemble the bundle.
rm -rf "$BUILT"
mkdir -p "$BUILT/Contents/MacOS" "$BUILT/Contents/Resources"
cp .build/release/WindowTilerApp "$BUILT/Contents/MacOS/WindowTiler"
cp .build/release/window-tiler "$BUILT/Contents/MacOS/window-tiler"
cp resources/AppIcon.icns "$BUILT/Contents/Resources/AppIcon.icns"
cp docs/config-examples/default-config.toml "$BUILT/Contents/Resources/default-config.toml"
cat > "$BUILT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Window Tiler</string>
    <key>CFBundleDisplayName</key><string>Window Tiler</string>
    <key>CFBundleExecutable</key><string>WindowTiler</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$(git rev-parse --short HEAD)</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
if security find-certificate -c "$SIGNING_IDENTITY" >/dev/null 2>&1; then
    codesign --force --deep --sign "$SIGNING_IDENTITY" "$BUILT"
else
    echo "No \"$SIGNING_IDENTITY\" certificate: signing ad hoc; re-grant Accessibility after install."
    codesign --force --deep --sign - "$BUILT"
fi

# 3. Swap it in and start it.
pkill -x WindowTiler || true
sleep 1
rm -rf "$INSTALLED"
ditto "$BUILT" "$INSTALLED"
[ -d /opt/homebrew/bin ] && ln -sf "$INSTALLED/Contents/MacOS/window-tiler" /opt/homebrew/bin/window-tiler
open "$INSTALLED"
echo "Installed Window Tiler $VERSION ($(git rev-parse --short HEAD))."
echo "If windows stop tiling: System Settings > Privacy & Security > Accessibility (System & App Protection Override from macOS 27.3), turn Window Tiler off and on again."
