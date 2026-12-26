#!/usr/bin/env bash
# 用法：bundle.sh [probe|app]。probe（默认）→ build/WXProbe.app；app → build/WXClean.app。
# 签名优先级：环境变量 SIGN_IDENTITY → 项目开发钥匙串（scripts/devsign-setup.sh 生成）→ ad-hoc。
# ad-hoc 签名每次重建都会变，系统会视为新应用，需要重新授予屏幕录制权限。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
case "${1:-probe}" in
  probe) PRODUCT=wxprobe; NAME=WXProbe; BUNDLE_ID=com.slhmac.wechatmask.probe ;;
  app) PRODUCT=WXClean; NAME=WXClean; BUNDLE_ID=com.slhmac.wxclean ;;
  *) echo "用法：bundle.sh [probe|app]" >&2; exit 1 ;;
esac
swift build -c release --product "$PRODUCT"
BIN="$(swift build -c release --show-bin-path)/$PRODUCT"
APP="$ROOT/build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/$PRODUCT"
cp "$ROOT/Resources/$NAME-Info.plist" "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
for f in "$ROOT"/Resources/entry-templates*.json; do
  [ -f "$f" ] && cp "$f" "$APP/Contents/Resources/"
done

KC="$ROOT/.devsign/dev.keychain-db"
if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP"
elif [ -f "$KC" ]; then
  security unlock-keychain -p "$(cat "$ROOT/.devsign/password")" "$KC"
  codesign --force --keychain "$KC" --sign "WeChatMask Dev" --identifier "$BUNDLE_ID" "$APP"
else
  echo "提示：未找到开发证书，使用 ad-hoc 签名（运行 scripts/devsign-setup.sh 可避免重复授权）" >&2
  codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
fi
codesign -dv "$APP" 2>&1 | grep -E 'Identifier|Authority|Signature' || true
codesign -d -r- "$APP" 2>&1 | grep designated || true
echo "已生成 $APP"
