#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="CiFm"
VERSION="1.1.0"
ARCH_TAG="$(uname -m)"
OUT_DIR="$ROOT_DIR/dist"
APP_DIR="$OUT_DIR/$APP_NAME.app"
STAGING_DIR="$OUT_DIR/dmg-staging"
DMG_PATH="$OUT_DIR/${APP_NAME}-v${VERSION}-${ARCH_TAG}.dmg"
ZIP_PATH="$OUT_DIR/${APP_NAME}-v${VERSION}-${ARCH_TAG}.zip"

"$ROOT_DIR/scripts/build_app.sh"

echo "==> Preparing installer packages..."
rm -rf "$STAGING_DIR" "$DMG_PATH" "$ZIP_PATH"
mkdir -p "$STAGING_DIR"
cp -R "$APP_DIR" "$STAGING_DIR/"
ln -s /Applications "$STAGING_DIR/Applications"

cat > "$STAGING_DIR/首次打开说明.txt" <<'EOF'
CiFm 安装说明
=============

1. 将 CiFm.app 拖入右侧 Applications（应用程序）文件夹即可。
2. 由于本安装包为个人自签版本，首次打开若 macOS 提示“无法验证开发者”或“已损坏”，
   请打开终端执行一次：

   xattr -cr /Applications/CiFm.app

   然后双击打开即可。
3. 账号登录：
   - 点击顶部灵动岛 →「账号」Tab：
     * 网易云音乐 / QQ 音乐支持扫码登录；
     * 汽水音乐点击「读取本机登录态」即可一键导入（需本机已登录汽水音乐客户端）。
4. AI 过滤与 LLM 设置：
   - 点击灵动岛右下角「设置」或顶部菜单栏黑胶图标 →「偏好设置…」。
EOF

echo "==> Creating ZIP archive: $ZIP_PATH"
(cd "$STAGING_DIR" && ditto -c -k --sequesterRsrc --keepParent "$APP_NAME.app" "$ZIP_PATH")

echo "==> Creating DMG image: $DMG_PATH"
if hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$STAGING_DIR" -ov -format UDZO "$DMG_PATH" >/dev/null 2>&1; then
  DMG_OK=1
else
  DMG_OK=0
  echo "⚠️  DMG creation failed."
fi
rm -rf "$STAGING_DIR"

echo ""
echo "✅ Installer packages ready:"
echo "   APP: $APP_DIR"
echo "   ZIP: $ZIP_PATH"
if [[ "$DMG_OK" -eq 1 ]]; then
  echo "   DMG: $DMG_PATH"
fi
