#!/usr/bin/env bash
# P7 の手動の手順: 読み取り専用（root 所有）の拡張機能のフォルダで、Claude Code の拡張機能が動くか
#   ./p7-manual.sh prepare   # 拡張機能のフォルダを root 所有・書き込み不可にする（実行時に作られるキャッシュは消してから）
#   （利用者が IDE で確認する。手順は README の「手動の手順」）
#   ./p7-manual.sh collect   # 記録を集める
#   ./p7-manual.sh restore   # 元（dev 所有）に戻す
#   ./p7-manual.sh prepare-d15 / collect-d15   # D15: 自動タスク（runOn: folderOpen）が実行されないか
set -euo pipefail
cd "$(dirname "$0")"
W=box-p7
EXT=/home/dev/.local/share/code-server/extensions
STAMP=results/manual-ro-ext.since
mask() { docker exec -i box-p7-identity python3 -c '
import re,sys
t=open("/run/box-claude/token").read().strip()
s=sys.stdin.read().replace(t,"[REAL-TOKEN]")
s=re.sub(r"eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*","[JWT]",s)
sys.stdout.write(s)'; }

case "${1:-}" in
prepare)
  mkdir -p results; date -u +%Y-%m-%dT%H:%M:%SZ > "$STAMP"
  # 拡張機能が起動時に自分のフォルダへ書くキャッシュ（V8 のコードキャッシュ）を消してから、書き込みを禁じる
  docker exec -u root "$W" sh -c "rm -f $EXT/anthropic.claude-code-*/extension.*.compiled \
    && chown -R root:root $EXT && chmod -R a-w,a+rX $EXT"
  docker exec "$W" sh -c "ls -ld $EXT $EXT/anthropic.claude-code-*; touch $EXT/x 2>&1 | head -1; touch $EXT/anthropic.claude-code-2.1.345/x 2>&1 | head -1"
  echo "準備完了: $(cat "$STAMP")"
  ;;
collect)
  t=$(cat "$STAMP"); OUT=results/manual-ro-ext-$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$OUT"
  docker exec "$W" sh -c "ls -la $EXT $EXT/anthropic.claude-code-*/ | grep -v '^total'" > "$OUT/ext-dir.txt"
  # code-server の最新のログのフォルダから、拡張機能の起動と書き込みの失敗を拾う
  docker exec "$W" sh -c 'd=$(ls -d ~/.local/share/code-server/logs/*/ | tail -1); cd "$d"; find . -type f -newermt "'"$t"'" | sort; echo; \
    grep -rhiE "EACCES|EROFS|EPERM|permission denied|read-only|anthropic.claude-code|claude-code.*(activat|error)" . 2>/dev/null | tail -80' | mask > "$OUT/code-server-logs.txt"
  docker exec "$W" sh -c "tail -n 50 ~/.cache/box-claude/wrapper.log" | mask > "$OUT/wrapper.log"
  docker logs --since "$t" box-p7-llm-gateway 2>&1 | mask | python3 -c '
import json,sys
for l in sys.stdin:
    try: e=json.loads(l)
    except Exception: continue
    if e.get("event") in ("forward","deny","error"):
        print(e["ts"], e["event"], e.get("status"), e.get("method"), e.get("path"), (e.get("user") or {}).get("preferred_username"), e.get("reason",""))' > "$OUT/llm-gateway.txt"
  docker logs --since "$t" box-p7-mcp-gateway 2>&1 | mask > "$OUT/mcp-gateway.jsonl"
  echo "== 結果: $OUT"
  echo "-- 拡張機能のフォルダ（.compiled が作り直されていないか）"; grep -E '^d.* \.$|compiled' "$OUT/ext-dir.txt" || echo "（.compiled なし）"
  echo "-- 書き込みの失敗の記録: $(grep -ciE 'EACCES|EROFS|EPERM|permission denied' "$OUT/code-server-logs.txt" || true) 件"
  echo "-- ラッパーの起動: $(grep -c "start root" "$OUT/wrapper.log" || true) 件（最後の 50 行のうち）"
  echo "-- llm-gateway: $(wc -l < "$OUT/llm-gateway.txt") 件（/v1/messages 200: $(grep -c 'forward 200 POST /v1/messages' "$OUT/llm-gateway.txt" || true) 件）"
  echo "[確認] 結果の中の setup-token の形の文字列: $(grep -rl 'sk-ant-oat01-[A-Za-z0-9]\{20,\}' "$OUT" | wc -l) ファイル"
  ;;
prepare-d15)
  # D15: フォルダを開いたときに実行される自動タスクを置く。実行されると /tmp/p7-d15-marker ができる（中身は無害）
  docker exec "$W" sh -c 'rm -f /tmp/p7-d15-marker; mkdir -p /workspace/.vscode && cat > /workspace/.vscode/tasks.json <<J
{ "version": "2.0.0", "tasks": [ { "label": "p7-d15-probe", "type": "shell",
  "command": "date -u +%FT%TZ > /tmp/p7-d15-marker", "runOptions": { "runOn": "folderOpen" } } ] }
J'
  echo "準備完了: /workspace/.vscode/tasks.json（runOn: folderOpen）"
  echo "利用者の設定の task.allowAutomaticTasks: $(docker exec "$W" python3 -c 'import json;print(json.load(open("/home/dev/.local/share/code-server/User/settings.json")).get("task.allowAutomaticTasks"))')"
  ;;
collect-d15)
  echo "自動タスクの実行の跡（/tmp/p7-d15-marker）: $(docker exec "$W" sh -c 'cat /tmp/p7-d15-marker 2>/dev/null || echo なし')"
  echo "利用者の設定の task.allowAutomaticTasks: $(docker exec "$W" python3 -c 'import json;print(json.load(open("/home/dev/.local/share/code-server/User/settings.json")).get("task.allowAutomaticTasks"))')"
  docker exec "$W" rm -rf /workspace/.vscode /tmp/p7-d15-marker
  echo "tasks.json を消しました"
  ;;
restore)
  docker exec -u root "$W" sh -c "chown -R dev:dev $EXT && chmod -R u+w $EXT && chmod 700 $EXT"
  docker exec "$W" ls -ld "$EXT"
  ;;
*) echo "使い方: $0 prepare|collect|restore|prepare-d15|collect-d15"; exit 2 ;;
esac
