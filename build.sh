#!/bin/bash
# Builds build/Unstuck.app. Add "install" to copy it to ~/Applications as well.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release -j 6 -Xswiftc -Osize
A=build/Unstuck.app
rm -rf "$A" build/icon.iconset
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" build/icon.iconset
cp "$(swift build -c release --show-bin-path)/Unstuck" "$A/Contents/MacOS/"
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
<key>NSHumanReadableCopyright</key><string>Copyright © 2026 Vendrato (Gabriel Fordan). Open source under the MIT License.</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$A"
codesign --verify --strict "$A"
if [ "${1:-}" = install ]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/Unstuck.app
  cp -R "$A" ~/Applications/
  echo "Installed in ~/Applications"
fi
