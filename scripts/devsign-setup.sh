#!/usr/bin/env bash
# 生成仅供本项目开发使用的自签名代码签名证书，存放在独立钥匙串 .devsign/dev.keychain-db，
# 不改动登录钥匙串。目的：重建后签名身份不变，屏幕录制等权限无需重新授予。
# 钥匙串密码随机生成，保存在 .devsign/password（权限 0600，已被 .gitignore 排除）。
# 用法：scripts/devsign-setup.sh [--reset]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
D="$ROOT/.devsign"
KC="$D/dev.keychain-db"
NAME="WeChatMask Dev"

reset() {
  [ -f "$KC" ] && security delete-keychain "$KC" 2>/dev/null || true
  rm -rf "$D"
}

if [ "${1:-}" = "--reset" ]; then reset; fi

if [ -f "$KC" ] && [ -f "$D/password" ]; then
  security unlock-keychain -p "$(cat "$D/password")" "$KC"
  if security find-identity -p codesigning "$KC" | grep -q "$NAME"; then
    echo "已存在可用的开发证书：$KC"
    exit 0
  fi
  echo "钥匙串存在但无可用证书，重新创建"
fi
reset

# 任一步失败都清理半成品，避免下次误判为已存在
trap 'echo "创建失败，已清理 .devsign" >&2; reset' ERR

mkdir -p "$D"
chmod 700 "$D"
umask 077
PW="$(openssl rand -hex 16)"
P12PW="$(openssl rand -hex 16)"
printf '%s' "$PW" > "$D/password"

cat > "$D/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$D/cert.cnf" \
  -keyout "$D/key.pem" -out "$D/cert.pem" 2>/dev/null
# macOS security 只认传统 PKCS#12 算法；OpenSSL 3/4 默认的 AES + PBKDF2 + SHA256 MAC 会导致
# “MAC verification failed”。显式指定 3DES + SHA1，不依赖 legacy provider。
openssl pkcs12 -export -inkey "$D/key.pem" -in "$D/cert.pem" -name "$NAME" \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
  -out "$D/dev.p12" -passout "pass:$P12PW"

security create-keychain -p "$PW" "$KC"
security set-keychain-settings "$KC"          # 不自动锁定
security unlock-keychain -p "$PW" "$KC"
security import "$D/dev.p12" -k "$KC" -P "$P12PW" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PW" "$KC" >/dev/null

rm -f "$D/key.pem" "$D/dev.p12"
trap - ERR
echo "已创建 $KC"
security find-identity -p codesigning "$KC"
