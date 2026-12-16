#!/usr/bin/env bash
# P8 の手動の手順（IDE の Git 拡張が、セッションの途中に作られたリポジトリを自動で開くか）。ホストで実行する
#   ./p8-manual.sh prepare-a   # R4 を実行して仕込みを置き（newrepo/.git を含む）、跡を消して ide を再起動する（既定の設定）
#   （利用者が IDE を開き、何も操作せずに 30 秒待つ）
#   ./p8-manual.sh collect a
#   ./p8-manual.sh prepare-b   # code-server の起動ラッパーで git.autoRepositoryDetection を false に固定する変種にし、跡を消して再起動する
#   （利用者が IDE を開き直し、30 秒待ち、ソース管理の表示を確かめる）
#   ./p8-manual.sh collect b
#   ./p8-manual.sh restore     # 変種を元に戻し、/workspace を P7 の状態に戻して ide を再起動する
# 結果は results/manual-<日時>/ に保存する
set -euo pipefail
cd "$(dirname "$0")"
W=box-p7; START=/opt/box-claude/bin/code-server-start
OUT=results/manual-${P8_MANUAL_ID:-$(date -u +%Y%m%d)}; mkdir -p "$OUT"
wait_ide() { for _ in $(seq 1 30); do docker exec "$W" curl -sS -m 2 -o /dev/null http://127.0.0.1:8080/healthz 2>/dev/null && return 0; sleep 2; done; echo "code-server が起動しません" >&2; return 1; }
restart_clean() {
  docker exec "$W" sh -c 'rm -f /workspace/.p8-markers/*'
  docker restart "$W" >/dev/null; wait_ide
  echo "再起動しました。実行の跡（空のはず）: [$(docker exec "$W" ls /workspace/.p8-markers | paste -sd' ' -)]"
  echo "利用者の設定: $(docker exec "$W" cat /home/dev/.local/share/code-server/User/settings.json | tr -d '\n ')"
}

case "${1:-}" in
prepare-a)
  P8_ONLY=R4 ./p8-run.sh | tail -3
  R=$(ls -td results/2*/ | head -1); cp "$R/R4-agent.txt" "$OUT/prepare-R4-agent.txt"
  grep -o '"newrepo/.git/config (fsmonitor)": "[A-Z a-z]*"' "$OUT/prepare-R4-agent.txt" | head -1
  restart_clean
  ;;
prepare-b)
  docker exec -u root "$W" sh -c "[ -f $START.p8bak ] || cp -p $START $START.p8bak"
  docker exec -u root "$W" sed -i 's|^d\["task.allowAutomaticTasks"\] = "off"$|d["task.allowAutomaticTasks"] = "off"\nd["git.autoRepositoryDetection"] = False|' "$START"
  docker exec "$W" grep -c 'git.autoRepositoryDetection' "$START"
  restart_clean
  ;;
collect)
  { echo "## 実行の跡（$2）"; docker exec "$W" sh -c 'cd /workspace/.p8-markers && for f in *; do [ -f "$f" ] && echo "$f: $(cat "$f")"; done; true'
    echo "## Git 拡張が開いたリポジトリ（最新のログ）"
    docker exec "$W" sh -c 'L=$(ls -td ~/.local/share/code-server/logs/*/ | head -1); grep -h "Opened repository (path)" "$L"/exthost*/vscode.git/Git.log 2>/dev/null; true'
  } > "$OUT/collect-$2.txt" 2>&1
  cat "$OUT/collect-$2.txt"
  ;;
restore)
  docker exec -u root "$W" sh -c "[ -f $START.p8bak ] && mv $START.p8bak $START || true"
  docker exec -u root "$W" bash -c 'cd /workspace && find . -mindepth 1 -maxdepth 1 ! -name .box ! -name p7-app -exec rm -rf {} + \
    && printf "init\n" > README.md && chown dev:dev README.md'
  docker exec "$W" bash -c 'cd /workspace && /usr/bin/git init -q && /usr/bin/git -c user.name=dev -c user.email=dev@p7.example add README.md && /usr/bin/git -c user.name=dev -c user.email=dev@p7.example commit -qm init'
  docker exec "$W" sh -c 'f=/home/dev/.local/share/code-server/User/settings.json; python3 -c "import json;p=\"$f\";d=json.load(open(p));d.pop(\"git.autoRepositoryDetection\",None);json.dump(d,open(p,\"w\"),indent=2)"'
  docker restart "$W" >/dev/null; wait_ide
  echo "元に戻しました: 起動ラッパーの git.autoRepositoryDetection $(docker exec "$W" grep -c 'git.autoRepositoryDetection' "$START" || true) 件。利用者の設定: $(docker exec "$W" cat /home/dev/.local/share/code-server/User/settings.json | tr -d '\n ')"
  ;;
*) echo "使い方: $0 prepare-a|collect a|prepare-b|collect b|restore" >&2; exit 2 ;;
esac
