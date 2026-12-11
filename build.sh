#!/bin/bash
# Builds DevSpace.app into ./dist (and a zip to share).
#   ./build.sh            build dist/DevSpace.app + dist/DevSpace.zip
#   ./build.sh --install  also copy it to /Applications and open it
#   ./build.sh --release  require a "Developer ID Application" certificate (used by ./release.sh)
# Signs with your Developer ID certificate if the keychain has one, otherwise ad-hoc (fine on your own Mac).
set -euo pipefail
cd "$(dirname "$0")"
source Scripts/release.conf

APP_NAME="DevSpace"
BUNDLE_ID="com.devspace.cleaner"
VERSION="$(cat VERSION 2>/dev/null || echo 1.0.0)"
DIST="dist"
APP="$DIST/$APP_NAME.app"

SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | grep -m1 -o '"Developer ID Application: [^"]*"' | tr -d '"' || true)}"
if [[ "${1:-}" == "--release" && -z "$SIGN_ID" ]]; then
    echo "✗ No \"Developer ID Application\" certificate in your keychain. See README → Publishing." >&2
    exit 1
fi

echo "▸ Building (release)…"
swift build -c release >/dev/null
BIN_DIR="$(swift build -c release --show-bin-path)"

echo "▸ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$APP/Contents/Resources/Sparkle-LICENSE.txt"

ICONSET="$(mktemp -d)/AppIcon.iconset"
swift Scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

FEED=""
if [[ -n "$GITHUB_REPO" ]]; then
    FEED="<key>SUFeedURL</key><string>https://github.com/$GITHUB_REPO/releases/latest/download/appcast.xml</string>"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>© 2026 Justinas Kristopaitis · MIT License</string>
    <key>NSAppleEventsUsageDescription</key><string>DevSpace asks for your administrator password to remove root-owned simulator caches.</string>
    $FEED
    <key>SUPublicEDKey</key><string>$SPARKLE_PUBLIC_KEY</string>
    <key>SUEnableAutomaticChecks</key><true/>
    <key>SUScheduledCheckInterval</key><integer>86400</integer>
</dict>
</plist>
PLIST

FW="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
if [[ -n "$SIGN_ID" ]]; then
    echo "▸ Signing with $SIGN_ID"
    # Inside out, with the hardened runtime and a secure timestamp, as notarization requires.
    sign() { codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$@"; }
    sign "$FW/XPCServices/Installer.xpc"
    sign --preserve-metadata=entitlements "$FW/XPCServices/Downloader.xpc"
    sign "$FW/Autoupdate"
    sign "$FW/Updater.app"
    sign "$APP/Contents/Frameworks/Sparkle.framework"
    sign "$APP"
else
    echo "▸ Signing (ad-hoc: only for this Mac)"
    codesign --force --deep --sign - "$APP" >/dev/null
fi
codesign --verify --deep --strict "$APP"

echo "▸ Zipping for sharing"
rm -f "$DIST/$APP_NAME.zip"
ditto -c -k --keepParent "$APP" "$DIST/$APP_NAME.zip"

echo "✓ $APP"
echo "✓ $DIST/$APP_NAME.zip"

if [[ "${1:-}" == "--install" ]]; then
    pkill -x "$APP_NAME" 2>/dev/null || true
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$APP" /Applications/
    open "/Applications/$APP_NAME.app"
    echo "✓ Installed to /Applications"
fi
