#!/bin/bash
# Builds build/Snap.app (universal: Apple silicon + Intel).
#
#   scripts/build.sh [version] [signing-identity]
#
# version           defaults to 0.0.0-dev
# signing-identity  defaults to "-" (ad hoc). Releases use the "Snap Self-Signed" certificate
#                   so the window permission survives updates.
#
# Needs Xcode Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-0.0.0-dev}"
SIGN_ID="${2:--}"
SPARKLE_VERSION="2.10.1"
SPARKLE_SHA256="1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27"
FEED_URL="https://github.com/justinwelgraven/snap/releases/latest/download/appcast.xml"
SPARKLE_PUBLIC_KEY="VZcHChToHmqunuOLZcPwRaEvjBYhy2lUh+bhrc+PapI="
MIN_MACOS="13.0"

BUILD="build"
APP="$BUILD/Snap.app"
SPARKLE="$BUILD/Sparkle"

# 1. Sparkle (the auto-updater), downloaded once per version and checked against its checksum.
if [ "$(cat "$SPARKLE/.version" 2>/dev/null)" != "$SPARKLE_VERSION" ]; then
    echo "Downloading Sparkle ${SPARKLE_VERSION}..."
    rm -rf "$SPARKLE"
    mkdir -p "$SPARKLE"
    curl -fsSL -o "$BUILD/Sparkle.tar.xz" \
        "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
    echo "$SPARKLE_SHA256  $BUILD/Sparkle.tar.xz" | shasum -a 256 -c -
    tar -xJf "$BUILD/Sparkle.tar.xz" -C "$SPARKLE"
    rm "$BUILD/Sparkle.tar.xz"
    echo "$SPARKLE_VERSION" > "$SPARKLE/.version"
fi

# 2. App bundle skeleton.
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
iconutil -c icns Resources/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Snap</string>
    <key>CFBundleDisplayName</key><string>Snap</string>
    <key>CFBundleIdentifier</key><string>com.justinwelgraven.snap</string>
    <key>CFBundleExecutable</key><string>Snap</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSUIElement</key><true/>
    <key>SUFeedURL</key><string>$FEED_URL</string>
    <key>SUPublicEDKey</key><string>$SPARKLE_PUBLIC_KEY</string>
    <key>SUEnableAutomaticChecks</key><true/>
    <key>SUScheduledCheckInterval</key><integer>86400</integer>
</dict>
</plist>
PLIST

# 3. Compile for both architectures and merge.
for ARCH in arm64 x86_64; do
    swiftc -O -wmo Sources/*.swift \
        -target "$ARCH-apple-macos$MIN_MACOS" \
        -F "$SPARKLE" -framework Sparkle \
        -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
        -o "$BUILD/Snap-$ARCH"
done
lipo -create "$BUILD/Snap-arm64" "$BUILD/Snap-x86_64" -output "$APP/Contents/MacOS/Snap"
rm "$BUILD/Snap-arm64" "$BUILD/Snap-x86_64"

# 4. Embed Sparkle and sign everything with one identity.
ditto "$SPARKLE/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --deep --sign "$SIGN_ID" "$APP"
codesign --verify --deep --strict "$APP"

echo "Built $APP ($VERSION)"
