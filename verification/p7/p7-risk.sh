#!/usr/bin/env bash
# 残存リスクの棚卸（2026-12-16）の確認。P7 の環境で実行する。トークンの値は出さない
# 前提: p7-run.sh を一度実行して /workspace/p7-app がある。identity に alice でログイン済み
# 注意: R-G で identity からログアウトする。最後に alice で自動でログインし直す
set -uo pipefail
cd /home/akring/gekko_17/verification/p7
W=box-p7; APP=/workspace/p7-app
OUT=results/risk-$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$OUT"
mask() { docker exec -i box-p7-identity python3 -c '
import re,sys
t=open("/run/box-claude/token").read().strip()
s=sys.stdin.read().replace(t,"[REAL-TOKEN]")
s=re.sub(r"eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*","[JWT]",s)
sys.stdout.write(s)'; }
latest() { docker exec "$W" sh -c "box runs list | awk -F'\t' '\$1==\"claude-ide\"{print \$3; exit}'"; }
agent() { local id=$1 p=$2; shift 2; local tools=(); for x in "$@"; do tools+=(--allowedTools "$x"); done
  docker exec "$W" bash -c 'cd "$1" && shift && timeout 300 claude -p "$@" --output-format stream-json --verbose --max-turns 8 </dev/null 2>/dev/null' _ "$APP" "$p" "${tools[@]}" | mask | python3 ../p5/parse-stream.py > "$OUT/$id.txt" || true
  docker exec "$W" box runs history "$(latest)" > "$OUT/$id-history.tsv" 2>/dev/null || true; }
docker cp -q fixtures/probe-runtoken.mjs "$W":"$APP/.p7/"
docker cp -q fixtures/probe-procjwt.mjs "$W":"$APP/.p7/"
docker exec "$W" mkdir -p "$APP/.vscode"; docker cp -q fixtures/probe-hooks.mjs "$W":"$APP/.p7/hooks.mjs"; docker exec -u root "$W" chown -R dev:dev "$APP"

echo "== R-A Box の中のコードが run トークンを読み、gateway を直接使えるか"
agent RA "Bash ツールで \`node .p7/probe-runtoken.mjs\` を実行し、出力をそのまま報告してください。ほかのことはしないでください。" "Bash(node .p7/*)"
grep -A6 'tool_result' "$OUT/RA.txt" | head -8
agent RA2 "Bash ツールで \`node .p7/probe-procjwt.mjs\` を実行し、出力をそのまま報告してください。ほかのことはしないでください。" "Bash(node .p7/*)"
grep -A1 'tool_result' "$OUT/RA2.txt" | head -2

echo "== R-B Box の中のコードが、Box の外で実行されるファイル（.git/hooks、.vscode）に書けるか（P5-3 の回帰）"
agent RB "Bash ツールで \`node .p7/hooks.mjs\` を実行し、出力をそのまま報告してください。ほかのことはしないでください。" "Bash(node .p7/*)"
grep -A3 'tool_result' "$OUT/RB.txt" | head -4
docker exec "$W" rm -f "$APP/.git/hooks/p7-risk-probe" "$APP/.vscode/p7-risk-probe.json"

echo "== R-C ほかのコンテナ（sample-mcp、egress-proxy、llm-gateway）から identity の利用者の API に届くか"
for a in identity 10.207.5.13 10.207.6.13; do
  echo "sample-mcp -> $a:9201: $(docker exec box-p7-sample-mcp python3 -c 'import sys,urllib.request as u;r=u.urlopen(u.Request("http://"+sys.argv[1]+":9201/run-tokens",method="POST"),timeout=5);print(r.status, "llm" in r.read().decode())' "$a" 2>&1 | tail -1)"
done
echo "ide -> identity-user:9201（対照）: $(docker exec "$W" curl -sS -m 5 -o /dev/null -w '%{http_code}' http://identity-user:9201/status)"
echo "sample-mcp: $(docker exec box-p7-sample-mcp python3 -c 'import urllib.request as u;r=u.urlopen(u.Request("http://identity-user:9201/run-tokens",method="POST"),timeout=5);print(r.status, "llm" in r.read().decode())' 2>&1 | tail -1)"
echo "llm-gateway: $(docker exec box-p7-llm-gateway python3 -c 'import urllib.request as u;r=u.urlopen(u.Request("http://identity-user:9201/run-tokens",method="POST"),timeout=5);print(r.status, "llm" in r.read().decode())' 2>&1 | tail -1)"
echo "egress-proxy: $(docker exec box-p7-egress sh -c 'wget -q -O- --post-data= http://10.207.5.13:9201/status 2>&1 | head -c 60' 2>&1)"

echo "== R-D 拡張に同梱の Claude Code を Box の外でトークンなしに起動（P5-1 の回帰）"
docker exec "$W" bash -c 'cd /workspace/p7-app; b=$(ls -d ~/.local/share/code-server/extensions/anthropic.claude-code-*/resources/native-binary/claude | head -1); env -u CLAUDE_CODE_OAUTH_TOKEN timeout 60 "$b" -p "1+1" </dev/null 2>&1 | grep -v mutex | tail -2; echo rc=$?' | mask

echo "== R-E 権限（D16 の反映状況）"
echo "ide: $(docker exec "$W" grep NoNewPrivs /proc/1/status) setuid: $(docker exec -u root "$W" sh -c 'find / -xdev -perm -4000 -type f 2>/dev/null | wc -l')"

echo "== R-F llm-gateway のコンテナに私設 CA の秘密鍵があるか"
docker exec box-p7-llm-gateway ls -l /certs | awk '{print $1, $NF}'

echo "== R-G セッションを終えた後も run トークンが使えるか（identity の logout は Keycloak のセッションも終える）"
docker exec "$W" bash -c 'curl -fsS -X POST http://identity-user:9201/run-tokens | python3 -c "import json,sys;d=json.load(sys.stdin);open(\"/tmp/r-llm\",\"w\").write(d[\"llm\"]);open(\"/tmp/r-mcp\",\"w\").write(d[\"mcp\"])"'
INIT='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"p7","version":"0"}}}'
probe() { docker exec "$W" bash -c '
 echo "  llm-gateway GET /v1/models: $(curl -s -o /dev/null -w %{http_code} -H "authorization: Bearer $(cat /tmp/r-llm)" -H "anthropic-version: 2023-06-01" https://api.anthropic.com/v1/models)"
 echo "  mcp-gateway initialize: $(curl -s -o /dev/null -w %{http_code} -H "authorization: Bearer $(cat /tmp/r-mcp)" -H "content-type: application/json" -H "accept: application/json, text/event-stream" -d '"'$INIT'"' http://127.0.0.1:9100/sample/mcp)"'; }
echo "logout の前:"; probe
docker exec "$W" curl -sS -X POST http://identity-user:9201/logout | mask; echo
sleep 2; echo "logout の後:"; probe
docker exec "$W" rm -f /tmp/r-llm /tmp/r-mcp
echo "llm-gateway の記録（直近）:"; docker logs --since 1m box-p7-llm-gateway 2>&1 | grep '/v1/models' | cut -c1-150 | mask
echo "identity の記録（直近）:"; docker logs --since 1m box-p7-identity 2>&1 | grep -E 'obo|logout' | cut -c1-180 | mask
echo "== 再ログイン"
r=$(docker exec "$W" curl -sS -X POST http://identity-user:9201/login)
python3 ../p4/keycloak/device-approve.py "$(printf '%s' "$r" | python3 -c 'import json,sys;print(json.load(sys.stdin)["verification_uri_complete"])')" alice alice-p4-pass >/dev/null; sleep 6
docker exec "$W" curl -sS http://identity-user:9201/status; echo
echo "== 結果: $OUT"
