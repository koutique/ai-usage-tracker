#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
VERSION=$(python3 scripts/release_metadata.py version)
mkdir -p dist
python3 scripts/release_metadata.py notes > dist/release-notes.md
./build-installer.sh
APP='AI Usage Tracker.app'
/usr/bin/codesign --verify --deep --strict "$APP"
for arch in arm64 x86_64; do
    /usr/bin/lipo "$APP/Contents/MacOS/AIUsageTracker" -verify_arch "$arch"
done
ditto -c -k --norsrc --keepParent "$APP" "dist/AI-Usage-Tracker-$VERSION.zip"
cp 'AI Usage Tracker Installer.pkg' "dist/AI-Usage-Tracker-$VERSION.pkg"
