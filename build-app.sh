#!/bin/sh
set -eu
cd "$(dirname "$0")"
CACHE_DIR="$PWD/.build/module-cache"
mkdir -p "$CACHE_DIR" .build/swiftpm-cache
export CLANG_MODULE_CACHE_PATH="$CACHE_DIR"
export SWIFTPM_MODULECACHE_OVERRIDE="$CACHE_DIR"
VERSION=$(python3 scripts/release_metadata.py version)
BUILD=$(python3 scripts/release_metadata.py build)
set -- --disable-sandbox -c release --arch arm64 --arch x86_64 --cache-path "$PWD/.build/swiftpm-cache"
if swift build --help | grep -q -- '-debug-info-format'; then
    set -- "$@" -debug-info-format none
fi
swift build "$@"
BIN_DIR=$(swift build "$@" --show-bin-path)
APP="$PWD/AI Usage Tracker.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
ICON_STAGE=$(mktemp -d "$PWD/.build/icon.XXXXXXXX")
trap 'rm -rf "$ICON_STAGE"' EXIT
ICON_SET="$ICON_STAGE/AppIcon.iconset"
mkdir "$ICON_SET"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Resources/AppIcon.png --out "$ICON_SET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" Resources/AppIcon.png --out "$ICON_SET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil --convert icns --output "$APP/Contents/Resources/AppIcon.icns" "$ICON_SET"
install -m 755 "$BIN_DIR/AIUsageTracker" "$APP/Contents/MacOS/AIUsageTracker"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>AI Usage Tracker</string>
    <key>CFBundleExecutable</key><string>AIUsageTracker</string>
    <key>CFBundleIdentifier</key><string>local.aiusagetracker.menubar</string>
    <key>CFBundleIconFile</key><string>AppIcon.icns</string>
    <key>CFBundleName</key><string>AI Usage Tracker</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP"
printf '%s\n' "$APP"
