#!/bin/bash
# Verifies that an IPA has the layout and metadata a sideloading tool expects.
set -euo pipefail
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
unzip -q "$1" -d "$dir"
[ "$(ls "$dir")" = "Payload" ] || { echo "Unexpected files beside Payload"; exit 1; }
app="$dir/Payload/Tsuzuki.app"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Info.plist"; }
[ "$(plist CFBundleIdentifier)" = "app.tsuzuki.reader" ]
[ "$(plist MinimumOSVersion)" = "26.0" ]
[ "$(plist CFBundlePackageType)" = "APPL" ]
[ "$(lipo -archs "$app/$(plist CFBundleExecutable)")" = "arm64" ]
plist CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName | grep -qx AppIcon
[ -f "$app/Assets.car" ]
echo "IPA OK: $(plist CFBundleShortVersionString) ($(plist CFBundleVersion)), $(du -h "$1" | cut -f1)"
