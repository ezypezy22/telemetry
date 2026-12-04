#!/bin/zsh
# Builds FlexFan and wraps it in FlexFan.app
set -e
cd "$(dirname "$0")"
swift build -c release
APP=FlexFan.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/FlexFan "$APP/Contents/MacOS/FlexFan"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>FlexFan</string>
  <key>CFBundleIdentifier</key><string>local.flexfan</string>
  <key>CFBundleExecutable</key><string>FlexFan</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>FlexFan connects to your FlexRadio to read telemetry.</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Built $APP"
