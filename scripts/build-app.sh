#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MAC_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

APP_NAME="OrbitDesk"
BUNDLE_ID="com.orbitdesk.macagent"
VERSION="2.0.0"
IDENTITY="${ORBITDESK_SIGN_IDENTITY:-}"
if [[ -n "$IDENTITY" ]]; then
  [[ "$IDENTITY" == "Developer ID Application: "* ]] || { echo "Developer ID Application required" >&2; exit 1; }
  security find-identity -v -p codesigning | grep -F "\"$IDENTITY\"" >/dev/null || { echo "Signing identity unavailable" >&2; exit 1; }
fi
REVISION=unknown
if [[ -e "$MAC_ROOT/.git" ]]; then
  REVISION="$(git -C "$MAC_ROOT" rev-parse --verify HEAD)"
  if [[ -n "$(git -C "$MAC_ROOT" status --porcelain)" ]]; then REVISION="$REVISION-dirty"; fi
fi
BUILT_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

OUTPUT_DIR="${1:-$(mktemp -d /tmp/orbitdesk-mac-native.XXXXXXXX)}"
APP_BUNDLE="$OUTPUT_DIR/$APP_NAME.app"

echo "==> 1. Checking offline sandboxed Word editor bundle..."
test -s "$MAC_ROOT/Sources/OrbitDeskApp/Resources/word-editor.html"

echo "==> 2. Compiling native arm64 SwiftUI app (release)..."
cd "$MAC_ROOT"
swift build -c release
BIN_PATH="$(swift build -c release --show-bin-path)"
EXECUTABLE="$BIN_PATH/OrbitDesk"
RESOURCE_BUNDLE="$BIN_PATH/OrbitDesk_OrbitDeskApp.bundle"

echo "==> 3. Assembling macOS .app bundle at $APP_BUNDLE ..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

if [ -d "$RESOURCE_BUNDLE" ]; then
  cp -R "$RESOURCE_BUNDLE" "$APP_BUNDLE/Contents/Resources/"
fi

cp "$MAC_ROOT/assets/AppIcon.icns" "$MAC_ROOT/LICENSE" "$MAC_ROOT/BRAND.md" "$MAC_ROOT/PROVENANCE.md" "$MAC_ROOT/THIRD_PARTY_NOTICES.txt" "$APP_BUNDLE/Contents/Resources/"

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>NSHumanReadableCopyright</key>
  <string>Copyright © 2026 hechaofeng-cell</string>
  <key>OrbitDeskSourceRevision</key>
  <string>$REVISION</string>
  <key>OrbitDeskBuiltAtUTC</key>
  <string>$BUILT_AT</string>
  <key>OrbitDeskUpstream</key>
  <string>https://github.com/hechaofeng-cell/OrbitDesk</string>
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
  <key>NSDocumentsFolderUsageDescription</key>
  <string>用于读取和保存你打开的文稿项目，或位于文稿中的笔记、图片和待办。</string>
  <key>NSRemindersFullAccessUsageDescription</key>
  <string>将待办与苹果提醒事项中的 OrbitDesk 专用清单双向同步。</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>OrbitDesk 需要访问 Apple 备忘录，以实现你手动勾选的笔记与备忘录「OrbitDesk」文件夹的双向同步及导入。</string>
  <key>NSLocalNetworkUsageDescription</key>
  <string>OrbitDesk 需要通过 SSH 连接你选定的局域网主机，读取项目和对话，并运行远程 Agent。</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
  <key>NSSupportsAutomaticTermination</key>
  <false/>
  <key>NSSupportsSuddenTermination</key>
  <false/>
</dict>
</plist>
EOF

echo "==> 4. Signing & verifying macOS signature..."
xattr -cr "$APP_BUNDLE" 2>/dev/null || true
if [[ -n "$IDENTITY" ]]; then
  codesign --force --options runtime --timestamp --entitlements "$SCRIPT_DIR/OrbitDesk.entitlements" --sign "$IDENTITY" "$APP_BUNDLE"
else
  codesign --force --deep --sign - "$APP_BUNDLE"
fi
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Done! Native app ready at:"
echo "    $APP_BUNDLE"
du -sh "$APP_BUNDLE"
