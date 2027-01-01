#!/bin/bash
# Builds dist/Headroom.app (Apple silicon and Intel) and a zip of it.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! xcodebuild -version >/dev/null 2>&1; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
VERSION=1.1.0
APP=dist/Headroom.app
# A test copy with its own ID has its own settings, so it can't switch anything on in the real app.
ID="${HEADROOM_ID:-com.akdarrah.headroom}"
swift build -c release --arch arm64 --arch x86_64
BIN=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)
rm -rf dist && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# SwiftPM stamps the minimum macOS as the SDK version, which makes macOS draw the app in its old style.
SDK=$(xcrun --sdk macosx --show-sdk-version)
for tool in Headroom headroomctl; do
  xcrun vtool -set-build-version macos 14.0 "$SDK" -replace -output "$APP/Contents/MacOS/$tool" "$BIN/$tool"
done
swift scripts/icon.swift dist/AppIcon.iconset
iconutil -c icns dist/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleName</key><string>Headroom</string>
  <key>CFBundleExecutable</key><string>Headroom</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$(git rev-list --count HEAD)</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSDesktopFolderUsageDescription</key><string>Headroom measures what’s in this folder so you can see what takes up space.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Headroom measures what’s in this folder so you can see what takes up space.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Headroom measures what’s in this folder so you can see what takes up space.</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 Akdarrah LLC</string>
</dict></plist>
PLIST
# Sign with the Akdarrah LLC team when its certificate is here; otherwise ad hoc, which still runs locally.
IDENTITY="${HEADROOM_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  while read -r hash; do
    if security find-certificate -a -Z -p | awk -v h="$hash" '/SHA-1/{on=($3==h)} on' | openssl x509 -noout -subject 2>/dev/null | grep -q 5FQ5X7L68A; then IDENTITY=$hash; fi
  done < <(security find-identity -v -p codesigning | grep -oE '[0-9A-F]{40}')
fi
codesign --force --options runtime ${HEADROOM_IDENTITY:+--timestamp} --sign "${IDENTITY:--}" "$APP/Contents/MacOS/headroomctl"
codesign --force --options runtime ${HEADROOM_IDENTITY:+--timestamp} --sign "${IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
ditto -c -k --keepParent "$APP" dist/Headroom.zip
rm -rf dist/AppIcon.iconset
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/Headroom"))"
