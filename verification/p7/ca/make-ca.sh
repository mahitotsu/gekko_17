#!/usr/bin/env bash
# P7 の私設 CA と、llm-gateway の api.anthropic.com 証明書を作る（検証専用。ca/out/ は git の管理外）。
# docker compose build の前に一度実行する。作り直したら ide のイメージも作り直す（CA をイメージに入れるため）。
set -euo pipefail
cd "$(dirname "$0")"; mkdir -p out; cd out
[ -s ca.crt ] && { echo "既にあります（作り直すときは ca/out を消す）"; exit 0; }
openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.crt -days 30 -subj "/CN=P7 verification CA" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout llm.key -out llm.csr -subj "/CN=api.anthropic.com" 2>/dev/null
printf "subjectAltName=DNS:api.anthropic.com\nextendedKeyUsage=serverAuth\n" > llm.ext
openssl x509 -req -in llm.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out llm.crt -days 30 -extfile llm.ext 2>/dev/null
chmod 644 llm.key   # llm-gateway のコンテナ（nobody）が読むため。検証専用の鍵
rm -f llm.csr llm.ext
echo "作成: $(pwd)/{ca.crt,llm.crt}"
