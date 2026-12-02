#!/bin/bash
# Builds "Max ZWSP.app" (universal: Apple Silicon + Intel). Run on macOS with Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-1.0.0}"
OUT="build"
APP="$OUT/Max ZWSP.app"
rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Binary (universal)
for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macos12.0" macos/main.swift -o "$OUT/MaxZWSP-$arch" \
    -framework Cocoa -framework WebKit -framework UniformTypeIdentifiers -framework AVFoundation
done
lipo -create "$OUT/MaxZWSP-arm64" "$OUT/MaxZWSP-x86_64" -output "$APP/Contents/MacOS/MaxZWSP"
rm "$OUT"/MaxZWSP-*

# Web UI
cp index.html "$APP/Contents/Resources/index.html"

# Icon
ICONSET="$OUT/AppIcon.iconset"; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s macos/icon_1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s*2)); sips -z $d $d macos/icon_1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Max ZWSP</string>
  <key>CFBundleDisplayName</key><string>Max ZWSP</string>
  <key>CFBundleIdentifier</key><string>com.maxburonov.maxzwsp</string>
  <key>CFBundleExecutable</key><string>MaxZWSP</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>© maxburonov</string>
</dict></plist>
PLIST

# Ad-hoc signature (lets it run on Apple Silicon)
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

# Zip for release
( cd "$OUT" && ditto -c -k --sequesterRsrc --keepParent "Max ZWSP.app" "Max-ZWSP-macOS.zip" )
echo "Built: $APP"
