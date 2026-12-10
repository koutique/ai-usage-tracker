#!/bin/sh
set -eu
cd "$(dirname "$0")"
./build-app.sh

APP_NAME='AI Usage Tracker.app'
INSTALLER='AI Usage Tracker Installer.pkg'
STAGE=$(mktemp -d "$PWD/.build/installer.XXXXXXXX")
trap 'rm -rf "$STAGE"' EXIT
mkdir "$STAGE/root"
/usr/bin/ditto --norsrc --noextattr --noqtn "$APP_NAME" "$STAGE/root/$APP_NAME"
VERSION=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$APP_NAME/Contents/Info.plist")
/usr/bin/pkgbuild --analyze --root "$STAGE/root" "$STAGE/components.plist"
/usr/bin/plutil -replace 0.BundleIsRelocatable -bool NO "$STAGE/components.plist"
/usr/bin/plutil -replace 0.BundleOverwriteAction -string upgrade "$STAGE/components.plist"
/usr/bin/plutil -replace 0.BundleHasStrictIdentifier -bool YES "$STAGE/components.plist"
COPYFILE_DISABLE=1 /usr/bin/pkgbuild --root "$STAGE/root" --component-plist "$STAGE/components.plist" \
    --scripts "$PWD/scripts/installer" \
    --install-location /Applications --identifier local.aiusagetracker.menubar.installer \
    --version "$VERSION" "$STAGE/AIUsageTracker.pkg"
cat > "$STAGE/Distribution.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>AI Usage Tracker</title>
    <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
    <allowed-os-versions><os-version min="14.0"/></allowed-os-versions>
    <choices-outline><line choice="app"/></choices-outline>
    <choice id="app" title="AI Usage Tracker" visible="false">
        <pkg-ref id="local.aiusagetracker.menubar.installer"/>
    </choice>
    <pkg-ref id="local.aiusagetracker.menubar.installer">AIUsageTracker.pkg</pkg-ref>
</installer-gui-script>
XML
/usr/bin/productbuild --distribution "$STAGE/Distribution.xml" --package-path "$STAGE" "$STAGE/$INSTALLER"
mv -f "$STAGE/$INSTALLER" "$INSTALLER"
printf '%s\n' "$PWD/$INSTALLER"
