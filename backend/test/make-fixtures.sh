#!/bin/bash
# 生成测试用证书链（root P-384 → intermediate P-384 → leaf P-256），带 Apple 的两个标记扩展。
# 只用于单元测试；私钥是一次性的测试密钥。
set -euo pipefail
out="$(cd "$(dirname "$0")" && pwd)/fixtures/chain.json"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
openssl ecparam -name secp384r1 -genkey -noout -out root.key
openssl req -new -x509 -key root.key -sha384 -days 7300 -subj "/CN=Test Root CA G3" -out root.pem
openssl ecparam -name secp384r1 -genkey -noout -out int.key
openssl req -new -key int.key -subj "/CN=Test WWDR Intermediate" -out int.csr
printf 'basicConstraints=critical,CA:TRUE\n1.2.840.113635.100.6.2.1=DER:0500\n' > int.ext
openssl x509 -req -in int.csr -CA root.pem -CAkey root.key -CAcreateserial -sha384 -days 7300 -extfile int.ext -out int.pem
openssl ecparam -name prime256v1 -genkey -noout -out leaf.key
openssl req -new -key leaf.key -subj "/CN=Test App Store Signing" -out leaf.csr
printf 'basicConstraints=critical,CA:FALSE\n1.2.840.113635.100.6.11.1=DER:0500\n' > leaf.ext
openssl x509 -req -in leaf.csr -CA int.pem -CAkey int.key -CAcreateserial -sha384 -days 7300 -extfile leaf.ext -out leaf.pem
# 一张没有标记扩展的叶子证书，用来测“链对但不是 App Store 证书”
printf 'basicConstraints=critical,CA:FALSE\n' > plain.ext
openssl x509 -req -in leaf.csr -CA int.pem -CAkey int.key -CAcreateserial -sha384 -days 7300 -extfile plain.ext -out plain.pem
der() { openssl x509 -in "$1" -outform der | base64 | tr -d '\n'; }
openssl pkcs8 -topk8 -nocrypt -in leaf.key -out leaf.pk8
jq -n --arg root "$(der root.pem)" --arg int "$(der int.pem)" --arg leaf "$(der leaf.pem)" --arg plain "$(der plain.pem)" --rawfile key leaf.pk8 \
  '{root:$root, intermediate:$int, leaf:$leaf, leaf_without_marker:$plain, leaf_private_key_pkcs8_pem:$key}' > "$out"
echo "wrote $out"
