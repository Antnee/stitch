#!/bin/sh
# Builds build/Stitch.app. Pass "debug" for a debug build.
set -eu
cd "$(dirname "$0")/.."
config=${1:-release}
swift build -c "$config" --product Stitch
app=build/Stitch.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c "$config" --show-bin-path)/Stitch" "$app/Contents/MacOS/Stitch"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Stitch</string>
    <key>CFBundleIdentifier</key><string>local.stitch</string>
    <key>CFBundleName</key><string>Stitch</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$app"
echo "Built $PWD/$app"
