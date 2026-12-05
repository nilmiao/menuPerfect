#!/usr/bin/env bash
# 生成一个只用于本机代码签名的自签名证书「MenuPerfect Local」，导入登录钥匙串。
# 作用：MenuPerfect 每次重新构建后签名身份不变，系统授予的「辅助功能」权限不会失效。
#
# 用法：scripts/create-signing-cert.sh
# 自检：脚本末尾会列出 codesigning 身份；已存在同名证书时直接退出，不重复创建。
# 撤销：钥匙串访问 > 登录 > 我的证书，删除「MenuPerfect Local」即可。
#
# 说明：私钥只放进登录钥匙串，且只允许 /usr/bin/codesign 使用；不修改任何系统信任设置。
set -euo pipefail

NAME="MenuPerfect Local"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning "$KEYCHAIN" | grep -q "$NAME"; then
    echo "已存在：$NAME，无需重复创建"
    security find-identity -p codesigning "$KEYCHAIN" | grep "$NAME"
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/cfg.cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = MenuPerfect Local
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/cfg.cnf" 2>/dev/null
PASS="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -name "$NAME" -out "$WORK/id.p12" -passout "pass:$PASS" 2>/dev/null

security import "$WORK/id.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign

echo "==> 证书信息"
/usr/bin/openssl x509 -in "$WORK/cert.pem" -noout -subject -enddate -fingerprint -sha1
echo "==> 钥匙串中的签名身份（自签名会显示 CSSMERR_TP_NOT_TRUSTED，属正常，不影响本机签名）"
security find-identity -p codesigning "$KEYCHAIN" | grep "$NAME" || { echo "FAIL: 导入后未找到身份"; exit 1; }
echo "==> 完成，临时文件已清理"
