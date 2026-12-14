#!/bin/zsh
# Builds build/GuiderSlicer.app (Apple silicon, ad-hoc signed).
# --install also copies it to /Applications.
set -euo pipefail

cd "${0:A:h}/.."
VERSION=$(git describe --tags --always 2>/dev/null || echo 0.1)
APP=build/GuiderSlicer.app

swift build -c release --arch arm64
BIN=$(swift build -c release --arch arm64 --show-bin-path)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/GuiderSlicer" "$APP/Contents/MacOS/GuiderSlicer"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>GuiderSlicer</string>
  <key>CFBundleDisplayName</key><string>GuiderSlicer</string>
  <key>CFBundleIdentifier</key><string>uk.co.dorada.GuiderSlicer</string>
  <key>CFBundleExecutable</key><string>GuiderSlicer</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>GuiderSlicer finds your FlashForge printer on the network and sends print files to it.</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>3D Model</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>CFBundleTypeExtensions</key><array><string>stl</string><string>obj</string><string>3mf</string></array>
    </dict>
  </array>
</dict>
</plist>
EOF

codesign --force --sign - "$APP"
echo "Built $APP ($VERSION)"

if [[ "${1:-}" == "--install" ]]; then
  rm -rf /Applications/GuiderSlicer.app
  ditto "$APP" /Applications/GuiderSlicer.app
  echo "Installed /Applications/GuiderSlicer.app"
fi
