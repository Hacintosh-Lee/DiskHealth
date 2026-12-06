#!/bin/zsh
# Builds 硬盘健康.app next to this script.
set -e
cd "${0:A:h}"
APP="build/硬盘健康.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for arch in arm64 x86_64; do
  swiftc -O -parse-as-library -target $arch-apple-macos15.0 \
    Sources/DiskHealth.swift -o build/DiskHealth-$arch
done
lipo -create build/DiskHealth-arm64 build/DiskHealth-x86_64 -output "$APP/Contents/MacOS/DiskHealth"

# Icon
ICONSET=build/AppIcon.iconset && mkdir -p $ICONSET
swift Icon/icon.swift build/icon.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon.png --out $ICONSET/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon.png --out $ICONSET/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns $ICONSET -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>硬盘健康</string>
  <key>CFBundleDisplayName</key><string>硬盘健康</string>
  <key>CFBundleIdentifier</key><string>local.diskhealth</string>
  <key>CFBundleExecutable</key><string>DiskHealth</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF

codesign --force -s - "$APP"
echo "Built $APP"
