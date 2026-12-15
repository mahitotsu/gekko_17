#!/usr/bin/env bash
# P1 試験の実行と判定（ホストで実行する）
#
# 使い方:
#   本番（実際の setup-token）:
#     read -rs CLAUDE_CODE_OAUTH_TOKEN && export CLAUDE_CODE_OAUTH_TOKEN   # 画面に出さずに入力
#     ./p1-check.sh
#   予行（ダミーの値）:
#     CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-P1DUMMYREALVALUE ./p1-check.sh
#
# トークンの値は画面にもファイルにも出さない。出力と記録の中の本物の値は [REAL-TOKEN] に置き換え、件数だけを数える。
set -euo pipefail
cd "$(dirname "$0")"

: "${CLAUDE_CODE_OAUTH_TOKEN:?CLAUDE_CODE_OAUTH_TOKEN を設定してください（値は表示しません）}"
WS=box-p1
ECHO=box-p1-echo
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
OUT=results/$STAMP
mkdir -p "$OUT"

mask() { python3 -c 'import os,sys; t=os.environ["CLAUDE_CODE_OAUTH_TOKEN"]; sys.stdout.write(sys.stdin.read().replace(t,"[REAL-TOKEN]"))'; }
count() { python3 -c 'import os,sys; print(sys.stdin.read().count(os.environ["CLAUDE_CODE_OAUTH_TOKEN"]))'; }

echo "[1/5] コンテナを起動する"
docker compose up -d >/dev/null 2>&1
docker compose ps --format '{{.Name}} {{.State}}'

echo "[2/5] 試験用プロファイル p1-probe を用意する（なければ作る）"
docker exec "$WS" sh -c '
  set -e
  P=$HOME/.strands/box/profiles/p1-probe
  if [ ! -f "$P/profile.toml" ]; then
    cd /workspace
    box profile create p1-probe --with p1-probe,@box/claude-subscription --policy scoped --tools git >/dev/null
    cat >> "$P/profile.toml" <<"EOF"

# --- P1 試験用の追加 ---
# curl を Box の Shell から使えるようにする
[tool.curl]
program = "curl"

# 「許可した宛先」の代わり。資格情報を持たない route
[egress.p1-echo]
destinations = ["echo:8080"]
EOF
  fi
  cd /workspace && box profile show p1-probe --full >/dev/null && echo "profile ok"
'

echo "[3/5] Box の中で試験スクリプトを実行する"
docker exec -e CLAUDE_CODE_OAUTH_TOKEN "$WS" sh -c 'cd /workspace && timeout 120 box run p1-probe --no-banner </dev/null 2>&1' \
  | tee >(count > "$OUT/.probe-count") | mask > "$OUT/probe-output.txt" || true
BOXID=$(docker exec "$WS" sh -c 'box runs list | awk -F"\t" "\$1==\"p1-probe\"{print \$3; exit}"')
docker exec "$WS" box runs history "$BOXID" > "$OUT/history.tsv" 2>&1 || true
docker logs "$ECHO" 2>&1 | tee >(count > "$OUT/.echo-count") | mask > "$OUT/echo-log.txt"

echo "[4/5] 記録の中に本物の値が残っていないか数える"
STORE_HITS=$(docker exec -e CLAUDE_CODE_OAUTH_TOKEN "$WS" sh -c 'grep -rlF -- "$CLAUDE_CODE_OAUTH_TOKEN" /home/dev/.strands /workspace 2>/dev/null | wc -l')
sleep 1

echo "[5/5] 判定"
{
  echo "# P1 結果  $STAMP  box-id=$BOXID"
  echo
  echo "## 本物の値の出現件数（すべて 0 が合格）"
  echo "- Box の中の試験出力（T1〜T8）: $(cat "$OUT/.probe-count")"
  echo "- 許可した宛先 echo が受け取ったリクエスト（T5）: $(cat "$OUT/.echo-count")"
  echo "- Box の記録とワークスペースのファイル数: $STORE_HITS"
  echo
  echo "## Box の中から見えた値（T1）"
  grep -A1 '^== T1' "$OUT/probe-output.txt" | tail -1
  echo
  echo "## echo が受け取ったヘッダー（T5）"
  grep -iE '^(REQ|HDR (authorization|x-api-key))' "$OUT/echo-log.txt" | tail -3 || echo "(受信なし)"
  echo
  echo "## 外向き通信の結果（T6〜T8）"
  sed -n '/^== T6/,/^== END/p' "$OUT/probe-output.txt" | grep -vE '^== END'
  echo
  echo "## Box の判定（deny のみ）"
  grep -P '\tdeny\t' "$OUT/history.tsv" | cut -f2-5 | sort | uniq -c || echo "(deny なし)"
} | tee "$OUT/summary.md"
rm -f "$OUT/.probe-count" "$OUT/.echo-count"
echo
echo "詳細: $(pwd)/$OUT/（probe-output.txt, echo-log.txt, history.tsv。本物の値は [REAL-TOKEN] に置換済み）"
