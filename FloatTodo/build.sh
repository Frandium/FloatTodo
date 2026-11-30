#!/bin/bash
# 构建 FloatTodo.app（arm64，macOS 13+，M2~M5 通用）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/dist/FloatTodo.app"
BIN_DIR="$ROOT/.build/arm64-apple-macosx/release"

cd "$ROOT"
echo "→ swift build -c release (arm64)"
swift build -c release --disable-sandbox

BIN="$(swift build -c release --disable-sandbox --show-bin-path 2>/dev/null)/FloatTodo"
if [[ ! -x "$BIN" && -x "$BIN_DIR/FloatTodo" ]]; then
  BIN="$BIN_DIR/FloatTodo"
fi
if [[ ! -x "$BIN" ]]; then
  echo "× 找不到编译产物"; exit 1
fi

echo "→ 组装 .app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/FloatTodo"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>          <string>FloatTodo</string>
    <key>CFBundleIdentifier</key>          <string>local.float-todo.app</string>
    <key>CFBundleName</key>                <string>FloatTodo</string>
    <key>CFBundleDisplayName</key>         <string>FloatTodo</string>
    <key>CFBundlePackageType</key>         <string>APPL</string>
    <key>CFBundleShortVersionString</key>  <string>0.1.0</string>
    <key>CFBundleVersion</key>             <string>1</string>
    <key>LSMinimumSystemVersion</key>      <string>13.0</string>
    <key>LSUIElement</key>                 <true/>
    <key>NSHighResolutionCapable</key>    <true/>
    <key>NSSupportsAutomaticTermination</key> <false/>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "→ ad-hoc 签名"
codesign --force --sign - "$APP" 2>/dev/null || true

echo "✓ 完成: $APP"
du -sh "$APP" | awk '{print "  体积: " $1}'
