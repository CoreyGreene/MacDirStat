#!/bin/zsh
# Builds MacDirStat.app into ./build and (optionally) opens it.
#   ./build-app.sh          build release + bundle
#   ./build-app.sh --open   build, bundle, then launch
#   ./build-app.sh --install  build, copy to /Applications, and put a shortcut on the Desktop
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MacDirStat"

APP="build/MacDirStat.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacDirStat"

# App icon: Resources/AppIcon.png (drawn by scripts/make-icon.swift) → every size macOS wants → AppIcon.icns.
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for px in 16 32 128 256 512; do
    sips -z $px $px Resources/AppIcon.png --out "$ICONSET/icon_${px}x${px}.png" >/dev/null
    sips -z $((px * 2)) $((px * 2)) Resources/AppIcon.png --out "$ICONSET/icon_${px}x${px}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>MacDirStat</string>
    <key>CFBundleDisplayName</key><string>MacDirStat</string>
    <key>CFBundleIdentifier</key><string>local.macdirstat</string>
    <key>CFBundleExecutable</key><string>MacDirStat</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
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

if [[ "${1:-}" == "--install" ]]; then
    # /Applications keeps a stable path (Spotlight, Launchpad, Full Disk Access) while ./build gets rebuilt.
    ditto "$APP" /Applications/MacDirStat.app
    ln -sfn /Applications/MacDirStat.app "$HOME/Desktop/MacDirStat"
    # Tell Finder and the Dock the icon changed.
    touch /Applications/MacDirStat.app
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/MacDirStat.app
    echo "Installed /Applications/MacDirStat.app, shortcut on the Desktop"
fi
