#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MAC_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$MAC_ROOT/.." && pwd)"

APP_NAME="DeskSill Agent"
BUNDLE_ID="com.desksill.macagent"
VERSION="2.0.0"

OUTPUT_DIR="${1:-$(mktemp -d /tmp/desksill-mac-native.XXXXXXXX)}"
APP_BUNDLE="$OUTPUT_DIR/$APP_NAME.app"

echo "==> 1. Building offline sandboxed Word editor bundle..."
if [ -f "$MAC_ROOT/scripts/build-word-bundle.mjs" ] && [ -d "$REPO_ROOT/DeskSill/node_modules" ]; then
  node "$MAC_ROOT/scripts/build-word-bundle.mjs"
fi

echo "==> 2. Compiling native arm64 SwiftUI app (release)..."
cd "$MAC_ROOT"
swift build -c release
BIN_PATH="$(swift build -c release --show-bin-path)"
EXECUTABLE="$BIN_PATH/DeskSillAgent"
RESOURCE_BUNDLE="$BIN_PATH/DeskSillMac_DeskSillApp.bundle"

echo "==> 3. Assembling macOS .app bundle at $APP_BUNDLE ..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

if [ -d "$RESOURCE_BUNDLE" ]; then
  cp -R "$RESOURCE_BUNDLE" "$APP_BUNDLE/Contents/Resources/"
fi

if [ -f "$MAC_ROOT/assets/AppIcon.icns" ]; then
  cp "$MAC_ROOT/assets/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
elif [ -f "$REPO_ROOT/DeskSill/build/icon.icns" ]; then
  cp "$REPO_ROOT/DeskSill/build/icon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>$APP_NAME</string>
  <key>CFBundleExecutable</key>
  <string>$APP_NAME</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$VERSION</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSLocalNetworkUsageDescription</key>
  <string>DeskSill Agent 需要通过 SSH 连接你选定的局域网主机，读取项目和对话，并运行远程 Agent。</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
  <key>NSSupportsAutomaticTermination</key>
  <false/>
  <key>NSSupportsSuddenTermination</key>
  <false/>
</dict>
</plist>
EOF

echo "==> 4. Signing & verifying ad-hoc macOS signature..."
xattr -cr "$APP_BUNDLE" 2>/dev/null || true
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Done! Native app ready at:"
echo "    $APP_BUNDLE"
du -sh "$APP_BUNDLE"
