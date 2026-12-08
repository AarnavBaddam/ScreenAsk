#!/bin/bash
# Builds build/ScreenAsk.app and build/ScreenAsk.dmg.
set -euo pipefail
cd "$(dirname "$0")"

APP=build/ScreenAsk.app
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Universal: runs on Apple silicon and Intel Macs.
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $arch-apple-macos14.0 Sources/*.swift -o build/ScreenAsk-$arch
done
lipo -create build/ScreenAsk-arm64 build/ScreenAsk-x86_64 -output "$APP/Contents/MacOS/ScreenAsk"
rm build/ScreenAsk-arm64 build/ScreenAsk-x86_64
"$APP/Contents/MacOS/ScreenAsk" --selftest
cp Info.plist "$APP/Contents/"

if [ ! -f assets/AppIcon.icns ]; then
  mkdir -p assets build/AppIcon.iconset
  swift make_icon.swift build/icon.png
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon.png --out build/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
  done
  iconutil -c icns build/AppIcon.iconset -o assets/AppIcon.icns
fi
cp assets/AppIcon.icns "$APP/Contents/Resources/"

# A stable signing identity keeps the Screen Recording grant and Keychain access across rebuilds.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -m1 -oE '[0-9A-F]{40}' || true)}"
codesign --force --sign "${IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"

mkdir build/dmg
cp -R "$APP" build/dmg/
ln -s /Applications build/dmg/Applications
hdiutil create -quiet -volname ScreenAsk -srcfolder build/dmg -ov -format UDZO build/ScreenAsk.dmg
echo "Built build/ScreenAsk.dmg"
