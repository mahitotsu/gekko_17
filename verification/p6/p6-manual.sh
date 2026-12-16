#!/usr/bin/env bash
# P6 の手動の手順の準備と回収（ホストで実行する）
#   ./p6-manual.sh prepare   # 試料を /workspace/p6-app に作り直し、Box の外で dev server を起動する（開発者の操作の代わり）
#   ./p6-manual.sh collect   # 画面の操作のあとに、Box の中の npm install の時間と記録を回収し、dev server を止める
set -euo pipefail
cd "$(dirname "$0")"
W=box-p5; APP=/workspace/p6-app
mask() { docker exec -i "$W" python3 -c 'import sys;t=open("/home/dev/.config/box-claude/token").read().strip();sys.stdout.write(sys.stdin.read().replace(t,"[REAL-TOKEN]"))'; }
case "${1:-}" in
prepare)
  docker exec "$W" rm -rf "$APP"
  docker cp -q fixtures/sample-app "$W":"$APP"
  docker exec -u root "$W" chown -R dev:dev "$APP"
  docker exec "$W" bash -c "cd $APP && git init -q && git config user.name dev && git config user.email dev@p6.example && git add -A && git commit -qm init"
  # dev server は依存が要るので、開発者として Box の外で一度だけ入れる（Box の中の npm install は、画面の手順で別に試す）
  docker exec "$W" bash -c "mkdir -p /tmp/p6-devserver && cp -r $APP/. /tmp/p6-devserver/ && cd /tmp/p6-devserver && npm install --no-audit --no-fund >/dev/null 2>&1"
  docker exec -d "$W" bash -c "cd /tmp/p6-devserver && PORT=3000 exec node src/server.js > /tmp/p6-dev.log 2>&1"
  sleep 3; docker exec "$W" curl -s -m 5 http://127.0.0.1:3000/ | head -1
  echo "準備完了: ブラウザで http://localhost:8443/proxy/3000/ を開いてください"
  ;;
collect)
  OUT=results/manual-$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$OUT"
  docker cp -q session-times.py "$W":/tmp/session-times.py
  docker exec "$W" python3 /tmp/session-times.py --brief 2>&1 | mask | tee "$OUT/tools.txt"
  r=$(docker exec "$W" sh -c "box runs list | awk -F'\t' '\$1==\"claude-ide\"{print \$3; exit}'")
  docker exec "$W" box runs history "$r" > "$OUT/history.tsv" 2>/dev/null || true
  echo "registry.npmjs.org の記録の数: $(grep -c registry.npmjs.org "$OUT/history.tsv" || true)" | tee -a "$OUT/tools.txt"
  docker exec "$W" bash -c "cd $APP && git log --oneline" | tee -a "$OUT/tools.txt"
  docker exec "$W" pkill -f "node src/server.js" || true
  echo "回収: $OUT"
  ;;
*) echo "使い方: $0 prepare|collect"; exit 1 ;;
esac
