#!/bin/bash
# Builds build/Unstuck.app. Add "install" to copy it to ~/Applications as well.
# tools/release.sh sets UNIVERSAL and SIGN_IDENTITY to make the public download.
set -euo pipefail
cd "$(dirname "$0")"
FLAGS=(-c release -j 6 -Xswiftc -Osize)
[ -z "${UNIVERSAL:-}" ] || FLAGS+=(--arch arm64 --arch x86_64)
swift build "${FLAGS[@]}"
A=build/Unstuck.app
rm -rf "$A" build/icon.iconset
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" build/icon.iconset
cp "$(swift build "${FLAGS[@]}" --show-bin-path)/Unstuck" "$A/Contents/MacOS/"
strip -x "$A/Contents/MacOS/Unstuck"
swift tools/icon.swift build/icon.png
for s in 16 32 128 256; do
  sips -z $s $s build/icon.png --out build/icon.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon.png --out build/icon.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns build/icon.iconset -o "$A/Contents/Resources/AppIcon.icns"
cat > "$A/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.fordang.unstuck</string>
<key>CFBundleName</key><string>Unstuck</string>
<key>CFBundleExecutable</key><string>Unstuck</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.4</string>
<key>CFBundleVersion</key><string>5</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>LSUIElement</key><true/>
<key>LSRequiresNativeExecution</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$A"
else
  codesign --force --sign - "$A"
fi
codesign --verify --strict "$A"
if [ "${1:-}" = install ]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/Unstuck.app
  cp -R "$A" ~/Applications/
  echo "Installed in ~/Applications"
fi
