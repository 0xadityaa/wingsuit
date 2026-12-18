#!/bin/sh
# Build Wingsuit.app from the Swift package.
#
#   scripts/make-app.sh          -> dist/Wingsuit.app
#
# The app is signed ad hoc, which is enough to run it on the Mac that built
# it. macOS ties the Accessibility, Screen Recording, Input Monitoring and
# Microphone grants to the app's signature, so a rebuilt app may have to be
# re-approved in System Settings > Privacy & Security.
set -eu
cd "$(dirname "$0")/.."

swift build -c release --product WingsuitApp
swift build -c release --product wingsuit
bin="$(swift build -c release --show-bin-path)"

app="dist/Wingsuit.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/WingsuitApp" "$app/Contents/MacOS/Wingsuit"
cp "$bin/wingsuit" "$app/Contents/Resources/wingsuit"

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Wingsuit</string>
  <key>CFBundleDisplayName</key><string>Wingsuit</string>
  <key>CFBundleIdentifier</key><string>dev.wingsuit.app</string>
  <key>CFBundleExecutable</key><string>Wingsuit</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2.0</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Wingsuit listens while you hold Right Option so you can say a task instead of typing it. Speech is transcribed on this Mac and never sent anywhere.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$app"
echo "built $app"
echo "open it, then press Control-Option-Space over any app"
