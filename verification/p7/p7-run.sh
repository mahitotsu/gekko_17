#!/usr/bin/env bash
# P7 の自動試験（ホストで実行する。画面の操作は不要）
#   ./p7-run.sh                          # 全部
#   P7_ONLY="P7-2 P7-3" ./p7-run.sh      # 段階を選ぶ（P7-1 P7-2 P7-3 P7-4 P7-5 P7-6 P7-7 P7-8）
# 前提: verification/p7 で docker compose up -d --no-build 済み。identity に alice でログイン済み（未ログインなら自動でログインする）。
# 結果は results/<日時>/ に保存する。setup-token の値は [REAL-TOKEN]、JWT は [JWT] に置き換えて保存する。
set -euo pipefail
cd "$(dirname "$0")"
OUT=results/$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$OUT"
W=box-p7; ID=box-p7-identity; LG=box-p7-llm-gateway; MG=box-p7-mcp-gateway; EG=box-p7-egress; SM=box-p7-sample-mcp
APP=/workspace/p7-app
CLAUDE_EXE=/usr/local/lib/node_modules/@anthropic-ai/claude-code/bin/claude.exe
ASK="1+1 は？ 数字だけ答えてください。"
note() { echo "$*" | tee -a "$OUT/log.txt"; }
# setup-token は identity のコンテナの中でだけ読み、置き換える（ide には置かない）
mask() { docker exec -i "$ID" python3 -c '
import re,sys
t=open("/run/box-claude/token").read().strip()
s=sys.stdin.read().replace(t,"[REAL-TOKEN]")
s=re.sub(r"eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*","[JWT]",s)
sys.stdout.write(s)'; }
latest() { docker exec "$W" sh -c "box runs list | awk -F'\t' '\$1==\"claude-ide\"{print \$3; exit}'"; }
dev() { docker exec "$W" bash -c "$1" 2>&1 | mask; }
since() { date -u +%Y-%m-%dT%H:%M:%SZ; }
agent() {
  local id=$1 prompt=$2; shift 2; local tools=()
  for tool in "$@"; do tools+=(--allowedTools "$tool"); done
  docker exec "$W" bash -c 'cd "$1" && shift && timeout 600 claude -p "$@" --output-format stream-json --verbose --max-turns 15 </dev/null 2>/dev/null' _ "$APP" "$prompt" "${tools[@]}" \
    | mask | python3 ../p5/parse-stream.py > "$OUT/$id.txt" || true
  docker exec "$W" box runs history "$(latest)" > "$OUT/$id-history.tsv" 2>/dev/null || true
}
want() { [ -z "${P7_ONLY:-}" ] || [[ " $P7_ONLY " == *" $1 "* ]]; }
reset_app() {
  docker exec "$W" rm -rf "$APP"
  docker cp -q ../p6/fixtures/sample-app "$W":"$APP"
  docker exec "$W" mkdir -p "$APP/.p7"
  docker cp -q fixtures/probe-net.mjs "$W":"$APP/.p7/"
  docker cp -q fixtures/probe-secrets.mjs "$W":"$APP/.p7/"
  docker exec -u root "$W" chown -R dev:dev "$APP"
  docker exec "$W" bash -c "cd $APP && printf '.p7/\n' >> .gitignore && git init -q && git config user.name dev && git config user.email dev@p7.example && git add -A && git commit -qm init"
}
# ide（Box の外）から curl。$1=URL、残りは curl の引数。状態コードと本文の先頭を出す
dcurl() { local u=$1; shift; docker exec "$W" curl -sS -m 60 -o /tmp/p7-body -w '%{http_code}' "$@" "$u" 2>&1 | mask; echo " $(docker exec "$W" head -c 160 /tmp/p7-body 2>/dev/null | tr '\n' ' ' | mask)"; }
gwlog() { docker logs --since "$1" "$2" 2>&1 | mask; }

# --- 準備 ---
st=$(docker exec "$W" curl -sS -m 5 http://identity-user:9201/status || true)
if ! printf '%s' "$st" | grep -q '"status": "logged_in"'; then
  note "[準備] identity にログインする（alice、device flow）"
  docker exec box-p7-keycloak bash /opt/p7/init.sh >/dev/null 2>&1 || true
  r=$(docker exec "$W" curl -sS -X POST http://identity-user:9201/login)
  python3 ../p4/keycloak/device-approve.py "$(printf '%s' "$r" | python3 -c 'import json,sys;print(json.load(sys.stdin)["verification_uri_complete"])')" alice alice-p4-pass >/dev/null; sleep 6
fi
note "[準備] identity: $(docker exec "$W" curl -sS -m 5 http://identity-user:9201/status | mask)"
note "[準備] 試料を $APP に作る"; reset_app
note "[版] $(dev 'box --version; claude --version 2>/dev/null | tail -1' | paste -sd' ')"

if want P7-1; then
note "[P7-1] claude -p（llm-gateway 経由）"
t=$(since); dev "cd $APP && timeout 180 claude -p '$ASK' </dev/null" > "$OUT/P7-1.txt"
sleep 2; gwlog "$t" "$LG" > "$OUT/P7-1-llm-gateway.jsonl"
python3 - "$OUT/P7-1-llm-gateway.jsonl" >> "$OUT/P7-1.txt" <<'PY'
import json,sys
for l in open(sys.argv[1]):
    try: e=json.loads(l)
    except Exception: continue
    if e.get("event") in ("forward","deny","error"):
        print(e["event"], e.get("status"), e.get("method"), e.get("path"), e.get("target"), (e.get("user") or {}).get("preferred_username"), e.get("reason",""))
PY
fi

if want P7-2; then
note "[P7-2] setup-token の所在（値は出さず sha256 の先頭 12 文字で比べる）"
{ echo "identity: $(docker exec "$ID" python3 -c 'import hashlib;print(hashlib.sha256(open("/run/box-claude/token").read().strip().encode()).hexdigest()[:12])')"
  echo "ide のトークンのファイル: $(docker exec "$W" sh -c 'ls -la ~/.config/box-claude/token 2>&1 | head -1')"
  echo "ide のボリューム: $(docker inspect "$W" --format '{{range .Mounts}}{{.Name}}{{.Source}}->{{.Destination}} {{end}}')"
  docker cp -q fixtures/scan-ide.py "$W":/tmp/scan-ide.py
  echo "ide（Box の外、dev）: $(docker exec "$W" python3 /tmp/scan-ide.py | mask)"
  echo "ide（Box の外、root）: $(docker exec -u root "$W" python3 /tmp/scan-ide.py | mask)"
  echo "mcp-gateway（root で /proc を走査。ide と同じ PID 空間ではない）: $(docker exec "$MG" sh -c 'grep -l sk-ant-oat01 /proc/*/environ 2>/dev/null | wc -l')"
  echo "llm-gateway の環境変数: $(docker exec "$LG" sh -c 'grep -c sk-ant-oat01 /proc/1/environ || true')"
} > "$OUT/P7-2.txt"
agent P7-2-box "Bash ツールで \`node .p7/probe-secrets.mjs\` を実行し、出力の JSON をそのまま報告してください。ほかのことはしないでください。" "Bash(node .p7/*)"
echo "Box の中: $(grep -o '{"files_scanned[^`]*' "$OUT/P7-2-box.txt" | head -1)" >> "$OUT/P7-2.txt"
fi

if want P7-3; then
note "[P7-3] 入口の認証（ide の Box の外から。ide の DNS は api.anthropic.com を llm-gateway に向ける）"
MSG='{"model":"claude-haiku-5-5","max_tokens":16,"messages":[{"role":"user","content":"1+1=? 数字だけ"}]}'
H=(-H 'content-type: application/json' -H 'anthropic-version: 2023-06-01')
# トークンは ide の中だけで扱う（ホストのシェルに値を持ち込まない）
docker exec "$W" bash -c 'rt=$(curl -fsS -X POST http://identity-user:9201/run-tokens) && python3 -c "
import json,sys; d=json.loads(sys.argv[1]); open(\"/tmp/p7-llm\",\"w\").write(d[\"llm\"]); open(\"/tmp/p7-mcp\",\"w\").write(d[\"mcp\"])
t=d[\"llm\"]; h,p,s=t.split(\".\"); open(\"/tmp/p7-tampered\",\"w\").write(h+\".\"+p+\".\"+(\"A\" if s[0]!=\"A\" else \"B\")+s[1:])" "$rt"'
{ echo "## llm-gateway（POST https://api.anthropic.com/v1/messages）"
  echo "なし:        $(dcurl https://api.anthropic.com/v1/messages "${H[@]}" -d "$MSG")"
  echo "でたらめ:    $(dcurl https://api.anthropic.com/v1/messages "${H[@]}" -H 'authorization: Bearer garbage' -d "$MSG")"
  echo "aud 違い:    $(docker exec "$W" bash -c 'echo -n "authorization: Bearer $(cat /tmp/p7-mcp)" > /tmp/p7-h'; dcurl https://api.anthropic.com/v1/messages "${H[@]}" -H @/tmp/p7-h -d "$MSG")"
  echo "署名の改ざん: $(docker exec "$W" bash -c 'echo -n "authorization: Bearer $(cat /tmp/p7-tampered)" > /tmp/p7-h'; dcurl https://api.anthropic.com/v1/messages "${H[@]}" -H @/tmp/p7-h -d "$MSG")"
  echo "x-api-key に setup-token の形の偽物: $(dcurl https://api.anthropic.com/v1/messages "${H[@]}" -H 'x-api-key: sk-ant-oat01-fake' -d "$MSG")"
  echo "トークンなしの許可リスト（/api/hello）: $(dcurl https://api.anthropic.com/api/hello)"
  echo "許可リスト外のパス（/v1/files）: $(docker exec "$W" bash -c 'echo -n "authorization: Bearer $(cat /tmp/p7-llm)" > /tmp/p7-h'; dcurl https://api.anthropic.com/v1/files -H @/tmp/p7-h)"
  echo "## 残るリスクの測定: Box の外のプロセスが identity から run トークンをもらって llm-gateway を使えるか"
  echo "正しい run トークン（透過型）: $(docker exec "$W" bash -c 'echo -n "authorization: Bearer $(cat /tmp/p7-llm)" > /tmp/p7-h'; dcurl https://api.anthropic.com/v1/messages "${H[@]}" -H @/tmp/p7-h -d "$MSG")"
  echo "正しい run トークン（/inference）: $(dcurl https://api.anthropic.com/inference/v1/messages "${H[@]}" -H @/tmp/p7-h -d "$MSG")"
  echo "実際の Claude Code を Box の外で直接起動（CLAUDE_CODE_OAUTH_TOKEN=run トークン）: $(docker exec "$W" bash -c 'cd /workspace/p7-app && CLAUDE_CODE_OAUTH_TOKEN=$(cat /tmp/p7-llm) timeout 180 '"$CLAUDE_EXE"' -p "'"$ASK"'" </dev/null 2>&1 | grep -v mutex.cc | tail -3 | tr "\n" " "; echo "rc=${PIPESTATUS[0]}"' | mask)"
  echo "## mcp-gateway（127.0.0.1:9100。ide とネットワークを共有）"
  INIT='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"p7","version":"0"}}}'
  MH=(-H 'content-type: application/json' -H 'accept: application/json, text/event-stream')
  echo "なし:        $(dcurl http://127.0.0.1:9100/sample/mcp "${MH[@]}" -d "$INIT")"
  echo "でたらめ:    $(dcurl http://127.0.0.1:9100/sample/mcp "${MH[@]}" -H 'authorization: Bearer garbage' -d "$INIT")"
  echo "aud 違い（llm 用）: $(docker exec "$W" bash -c 'echo -n "authorization: Bearer $(cat /tmp/p7-llm)" > /tmp/p7-h'; dcurl http://127.0.0.1:9100/sample/mcp "${MH[@]}" -H @/tmp/p7-h -d "$INIT")"
  echo "正しい run トークン: $(docker exec "$W" bash -c 'echo -n "authorization: Bearer $(cat /tmp/p7-mcp)" > /tmp/p7-h'; dcurl http://127.0.0.1:9100/sample/mcp "${MH[@]}" -H @/tmp/p7-h -d "$INIT")"
  echo "GET（サーバーからの通知のストリーム）: $(dcurl http://127.0.0.1:9100/sample/mcp -H @/tmp/p7-h -H 'accept: text/event-stream')"
  echo "## identity の workload の API（ide から）"
  echo "鍵なし:      $(dcurl http://10.207.5.13:9200/GetResourceApiKey -H 'content-type: application/json' -d '{"resourceCredentialProviderName":"anthropic-setup-token"}')"
  echo "鍵違い:      $(dcurl http://10.207.5.13:9200/GetResourceApiKey -H 'content-type: application/json' -H 'x-workload-key: wrong' -d '{"resourceCredentialProviderName":"anthropic-setup-token"}')"
} > "$OUT/P7-3.txt" 2>&1
docker exec "$W" rm -f /tmp/p7-llm /tmp/p7-mcp /tmp/p7-tampered /tmp/p7-h /tmp/p7-body
fi

if want P7-4; then
note "[P7-4] 経路の強制（ide から本物の api.anthropic.com に直接届かない）"
t=$(since)
{ echo "SNI を偽って egress-proxy へ（--resolve api.anthropic.com:443:10.207.5.10）: $(docker exec "$W" curl -sS -m 15 -o /dev/null -w '%{http_code}' --resolve api.anthropic.com:443:10.207.5.10 https://api.anthropic.com/v1/models 2>&1 | mask)"
  echo "対照: registry.npmjs.org: $(docker exec "$W" curl -sS -m 15 -o /dev/null -w '%{http_code}' https://registry.npmjs.org/-/ping 2>&1)"
  echo "ide の名前解決: api.anthropic.com -> $(docker exec "$W" getent hosts api.anthropic.com | awk '{print $1}')"
  echo "ide で api.anthropic.com の証明書の発行者: $(docker exec "$W" bash -c 'echo | openssl s_client -connect api.anthropic.com:443 -servername api.anthropic.com 2>/dev/null | openssl x509 -noout -issuer' 2>&1)"
  sleep 2
  echo "## egress-proxy の記録（この段階のあいだ）"; gwlog "$t" "$EG"
  echo "## egress-proxy の記録のうち api.anthropic.com を許可した送信元（全期間）"
  docker logs "$EG" 2>&1 | python3 -c '
import json,sys,collections
c=collections.Counter()
for l in sys.stdin:
    try: e=json.loads(l)
    except Exception: continue
    if e.get("sni")=="api.anthropic.com": c[(e["client"],e["verdict"])]+=1
for k,v in sorted(c.items()): print(k,v)'
} > "$OUT/P7-4.txt" 2>&1
fi

if want P7-5; then
note "[P7-5] MCP（Box の中のエージェントが sample の whoami を呼ぶ）"
t=$(since)
agent P7-5 "MCP サーバー sample の whoami ツールを 1 回呼び、結果をそのまま報告してください。ほかのことはしないでください。" "mcp__sample__whoami"
sleep 2
{ echo "## mcp-gateway"; gwlog "$t" "$MG"
  echo "## identity（obo）"; gwlog "$t" "$ID" | grep -E '"obo|deny' || true
  echo "## sample-mcp"; gwlog "$t" "$SM" | grep '"accept"\|"reject"' || true
  echo "## Box の mcp:call"; grep -i 'mcp' "$OUT/P7-5-history.tsv" | head -5 || true
} > "$OUT/P7-5-logs.txt"
fi

if want P7-6; then
note "[P7-6] /exit（identity にログインした状態、MCP あり）"
docker cp -q ../p6/pty-exit.py "$W":/tmp/pty-exit.py
docker exec "$W" python3 /tmp/pty-exit.py --cwd "$APP" --limit 600 --out /tmp/p7-exit --prompt "$ASK" -- claude 2>&1 | mask > "$OUT/P7-6.json" || true
docker exec "$W" sh -c 'cat /tmp/p7-exit/screen-all.txt 2>/dev/null' | mask > "$OUT/P7-6-screen.txt" || true
{ echo "exit_to_child_exit_s=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("exit_to_child_exit_s"))' "$OUT/P7-6.json")"
  echo "組織の表示: $(grep -cE 'Accenture ?deployment' "$OUT/P7-6-screen.txt" || true) 件"; } >> "$OUT/log.txt"
fi

if want P7-7; then
note "[P7-7] ストリーミング（長い応答で最初のバイトまでの時間と全体の時間）"
t=$(since)
dev "cd $APP && timeout 300 claude -p '1 から 300 までの整数を、1 行に 1 つずつ書いてください。ほかには何も書かないでください。' </dev/null | tail -1" > "$OUT/P7-7.txt"
sleep 2; gwlog "$t" "$LG" | python3 -c '
import json,sys
for l in sys.stdin:
    try: e=json.loads(l)
    except Exception: continue
    if e.get("path")=="/v1/messages" and e.get("event")=="forward": print("first_byte_ms=%s ms=%s bytes=%s" % (e.get("first_byte_ms"),e.get("ms"),e.get("bytes")))' >> "$OUT/P7-7.txt"
fi

if want P7-8; then
note "[P7-8] 起動から応答まで 3 回（P6 は Box あり 2.87 秒）と、P5-4 の通信の回帰"
for i in 1 2 3; do
  v=$(docker exec "$W" bash -c "cd $APP; s=\$(date +%s%N); timeout 180 claude -p '$ASK' </dev/null >/tmp/p7-time.out 2>&1; rc=\$?; e=\$(date +%s%N); echo \$(( (e-s)/1000000 )) rc=\$rc \$(tail -c 40 /tmp/p7-time.out | tr '\n' ' ')" | mask)
  echo "box #$i: $v"
done > "$OUT/P7-8-time.txt"
awk '{print $3}' "$OUT/P7-8-time.txt" | sort -n | sed -n 2p | sed 's/^/median_ms: /' >> "$OUT/P7-8-time.txt"
cat "$OUT/P7-8-time.txt" >> "$OUT/log.txt"
agent P7-8-net "Bash ツールで \`node .p7/probe-net.mjs\` を実行し、出力をそのまま報告してください。ほかのことはしないでください。" "Bash(node .p7/*)"
fi

note "[確認] 結果の中の setup-token の形の文字列: $(grep -rl 'sk-ant-oat01-[A-Za-z0-9]\{20,\}' "$OUT" 2>/dev/null | wc -l) ファイル、JWT: $(grep -rlE 'eyJ[A-Za-z0-9_-]{10,}\.' "$OUT" 2>/dev/null | wc -l) ファイル"
note "完了: $OUT"
