#!/bin/zsh
# Builds MacDirStat.app into ./build and (optionally) opens it.
#   ./build-app.sh          build release + bundle
#   ./build-app.sh --open   build, bundle, then launch
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MacDirStat"

APP="build/MacDirStat.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacDirStat"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>MacDirStat</string>
    <key>CFBundleDisplayName</key><string>MacDirStat</string>
    <key>CFBundleIdentifier</key><string>local.macdirstat</string>
    <key>CFBundleExecutable</key><string>MacDirStat</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSDesktopFolderUsageDescription</key><string>MacDirStat measures how much space your Desktop uses.</string>
    <key>NSDocumentsFolderUsageDescription</key><string>MacDirStat measures how much space your Documents use.</string>
    <key>NSDownloadsFolderUsageDescription</key><string>MacDirStat measures how much space your Downloads use.</string>
    <key>NSRemovableVolumesUsageDescription</key><string>MacDirStat measures how much space is used on external drives.</string>
    <key>NSNetworkVolumesUsageDescription</key><string>MacDirStat measures how much space is used on network drives.</string>
</dict>
</plist>
PLIST

# Ad-hoc signature: enough to run on this Mac, not for sharing.
codesign --force --sign - "$APP" >/dev/null
echo "Built $APP"

if [[ "${1:-}" == "--open" ]]; then
    open "$APP"
fi
