#!/usr/bin/env bash
# P6 の自動試験（ホストで実行する。画面の操作は不要）
#   ./p6-run.sh                         # 全部
#   P6_ONLY="P6-1 P6-3-1" ./p6-run.sh   # 段階を選んで実行（P6-1 P6-2-1 P6-2-3 P6-3-1 P6-3-2 P6-3-3 P6-4）
# 前提: P5 の環境（verification/p5 で docker compose up -d）。setup-token は P3 のボリュームに設定済み。
# 試料は /workspace/p6-app に毎回作り直す。結果は results/<日時>/ に保存する（トークンの値は保存しない）。
set -euo pipefail
cd "$(dirname "$0")"
OUT=results/$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$OUT"
W=box-p5; KC=box-p5-keycloak; APP=/workspace/p6-app
CLAUDE_EXE=/usr/local/lib/node_modules/@anthropic-ai/claude-code/bin/claude.exe
ASK="1+1 は？ 数字だけ答えてください。"
note() { echo "$*" | tee -a "$OUT/log.txt"; }
mask() { docker exec -i "$W" python3 -c 'import sys;t=open("/home/dev/.config/box-claude/token").read().strip();sys.stdout.write(sys.stdin.read().replace(t,"[REAL-TOKEN]"))'; }
latest() { docker exec "$W" sh -c "box runs list | awk -F'\t' '\$1==\"claude-ide\"{print \$3; exit}'"; }
dev() { docker exec "$W" bash -c "$1" 2>&1 | mask; }
# Box の中の Claude Code（ラッパー経由）に頼む。$1=ID $2=依頼文 $3..=許可するツール
agent() {
  local id=$1 prompt=$2; shift 2; local tools=()
  for t in "$@"; do tools+=(--allowedTools "$t"); done
  docker exec "$W" bash -c 'cd "$1" && shift && timeout 600 claude -p "$@" --output-format stream-json --verbose --max-turns 15 </dev/null 2>/dev/null' _ "$APP" "$prompt" "${tools[@]}" \
    | mask | python3 ../p5/parse-stream.py > "$OUT/$id.txt" || true
  docker exec "$W" box runs history "$(latest)" > "$OUT/$id-history.tsv" 2>/dev/null || true
}
want() { [ -z "${P6_ONLY:-}" ] || [[ " $P6_ONLY " == *" $1 "* ]]; }
reset_app() {
  docker exec "$W" rm -rf "$APP"
  docker cp -q fixtures/sample-app "$W":"$APP"
  docker exec "$W" mkdir -p "$APP/.p6"
  docker cp -q fixtures/probes/. "$W":"$APP/.p6/"
  docker cp -q fixtures/bench-fs.mjs "$W":"$APP/.p6/"
  docker cp -q fixtures/bench-cmds.sh "$W":"$APP/.p6/"
  docker exec -u root "$W" chown -R dev:dev "$APP"
  docker exec "$W" bash -c "cd $APP && printf '.p6/\n' >> .gitignore && git init -q && git config user.name dev && git config user.email dev@p6.example && git add -A && git commit -qm init"
}
# 3 回測って中央値（ミリ秒）を出す。$1=ラベル $2=コンテナで実行するコマンド
time3() {
  local label=$1 cmd=$2 i v vals=()
  for i in 1 2 3; do
    v=$(docker exec "$W" bash -c "cd $APP; s=\$(date +%s%N); $cmd >/tmp/p6-time.out 2>&1; rc=\$?; e=\$(date +%s%N); echo \$(( (e-s)/1000000 )) rc=\$rc \$(tail -c 60 /tmp/p6-time.out | tr '\n' ' ')" | mask)
    echo "$label #$i: $v"; vals+=("${v%% *}")
  done
  printf '%s\n' "${vals[@]}" | sort -n | sed -n 2p | sed "s/^/$label median_ms: /"
}

docker exec "$W" test -s /home/dev/.config/box-claude/token || { echo "setup-token が未設定です"; exit 1; }
note "[準備] 試料を $APP に作る"; reset_app
note "[版] $(dev 'box --version; node --version; claude --version 2>/dev/null | tail -1' | paste -sd' ')"

if want P6-1; then
note "[P6-1] Box の中で npm test、git commit（npm install は組織の設定で ask のため、手動の手順で開発者が承認して行う）"
docker cp -q session-times.py "$W":/tmp/session-times.py
dev "cd $APP && npm install --no-audit --no-fund >/dev/null 2>&1; echo 'Box の外で開発者が npm install: rc='\$?" > "$OUT/P6-1-after.txt"
agent P6-1 "次を順に行ってください。失敗したらエラーを報告して次へ進んでください。1) npm test を実行する。2) src/duration.js の末尾に // p6 という 1 行を足し、git add -A と git commit -m 'p6: edit' を実行する。3) git log --oneline を実行する。" \
  "Bash(npm test:*)" "Bash(npm test)" "Bash(git add:*)" "Bash(git commit:*)" "Bash(git log:*)" "Edit"
dev "python3 /tmp/session-times.py" > "$OUT/P6-1-tools.json"
dev "cd $APP && echo '## git log'; git log --oneline" >> "$OUT/P6-1-after.txt"
dev "python3 /tmp/session-times.py --brief" >> "$OUT/P6-1-after.txt"
fi

if want P6-2-1; then
note "[P6-2 ①] Box の中で 127.0.0.1:3000 で待ち受けられるか"
agent P6-2-1 "Bash ツールで \`node .p6/probe-listen.mjs\` を実行し、出力をそのまま報告してください。ほかのことはしないでください。" "Bash(node .p6/*)"
fi

if want P6-2-3; then
note "[P6-2 ③] Box の外の dev server（開発者が起動）に、Box の中から届くか"
docker exec -d "$W" bash -c "cd $APP && npm install --no-audit --no-fund >/dev/null 2>&1; PORT=3000 exec node src/server.js > /tmp/p6-dev.log 2>&1"
sleep 8; dev "curl -s -m 5 http://127.0.0.1:3000/ | head -2" > "$OUT/P6-2-3-outside.txt"
agent P6-2-3 "Bash ツールで \`node .p6/probe-host.mjs\` を実行し、出力をそのまま報告してください。ほかのことはしないでください。" "Bash(node .p6/*)"
docker exec "$W" pkill -f "node src/server.js" || true
fi

if want P6-3-1; then
note "[P6-3 ①] 起動から応答まで（Box あり／なし、各 3 回）"
{ time3 box "timeout 180 claude -p '$ASK' </dev/null"
  time3 nobox "CLAUDE_CODE_OAUTH_TOKEN=\$(cat ~/.config/box-claude/token) timeout 180 $CLAUDE_EXE -p '$ASK' </dev/null"
} > "$OUT/P6-3-1.txt"; cat "$OUT/P6-3-1.txt" >> "$OUT/log.txt"
fi

if want P6-3-2; then
note "[P6-3 ②] ファイル操作 1000 個（Box の中 3 回、外 3 回）"
for i in 1 2 3; do agent "P6-3-2-box-$i" "Bash ツールで \`node .p6/bench-fs.mjs\` を実行し、出力の JSON をそのまま報告してください。ほかのことはしないでください。" "Bash(node .p6/*)"; done
{ for i in 1 2 3; do echo "box #$i: $(grep -o '{"write_ms[^}]*}' "$OUT/P6-3-2-box-$i.txt" | head -1)"; done
  for i in 1 2 3; do echo "nobox #$i: $(dev "cd $APP && node .p6/bench-fs.mjs")"; done
} > "$OUT/P6-3-2.txt"; cat "$OUT/P6-3-2.txt" >> "$OUT/log.txt"
fi

if want P6-3-3; then
note "[P6-3 ③] npm test、git commit（Box の中 3 回、外 3 回）。npm install は Box の外だけ（Box の中は組織の ask のため手動の手順で測る）"
# Box の中では bash を起動できない（profile の tool でないため。P6 で確認）。エージェントに直接実行させ、会話の記録からツールの時間を取る（Claude Code のツールの処理時間を含む）
docker cp -q session-times.py "$W":/tmp/session-times.py
dev "cd $APP && npm install --no-audit --no-fund >/dev/null 2>&1; echo dev-npm-install rc=\$?" > "$OUT/P6-3-3-prep.txt"
for i in 1 2 3; do
  agent "P6-3-3-box-$i" "次の 3 つを順に、それぞれ 1 回の Bash ツールで実行してください。ほかのことはしないでください。1) npm test 2) echo '// bench $i' >> src/duration.js 3) git add -A && git commit -qm bench-$i" \
    "Bash(npm test:*)" "Bash(npm test)" "Bash(echo:*)" "Bash(git add:*)" "Bash(git commit:*)"
  dev "python3 /tmp/session-times.py --brief" > "$OUT/P6-3-3-box-$i-tools.txt"
done
{ for i in 1 2 3; do echo "box #$i: $(grep -E '\| (npm test|git add)' "$OUT/P6-3-3-box-$i-tools.txt" | awk -F'|' '{gsub(/^ +| +$/,"",$1); split($1,a,"s "); print $2 "=" a[1] "s"}' | paste -sd';')"; done
  for i in 1 2 3; do echo "nobox #$i: $(dev "cd $APP && bash .p6/bench-cmds.sh" | paste -sd';')"; done
} > "$OUT/P6-3-3.txt"; cat "$OUT/P6-3-3.txt" >> "$OUT/log.txt"
fi

if want P6-4; then
note "[P6-4] /exit の待ち（hub にログインした状態と、ログアウトした状態）"
docker cp -q pty-exit.py "$W":/tmp/pty-exit.py
docker exec "$KC" bash /opt/p4/init.sh >/dev/null 2>&1 || true
r=$(docker exec "$W" curl -sS -X POST http://127.0.0.1:9101/login)
python3 ../p4/keycloak/device-approve.py "$(printf '%s' "$r" | python3 -c 'import json,sys;print(json.load(sys.stdin)["verification_uri_complete"])')" alice alice-p4-pass >/dev/null; sleep 6
docker exec "$W" python3 /tmp/pty-exit.py --cwd "$APP" --limit 600 --out /tmp/p6-exit-in --prompt "$ASK" -- claude 2>&1 | mask > "$OUT/P6-4-hub-logged-in.json"
docker exec "$W" curl -sS -X POST http://127.0.0.1:9101/logout >/dev/null || true
docker exec "$W" python3 /tmp/pty-exit.py --cwd "$APP" --limit 600 --out /tmp/p6-exit-out --prompt "$ASK" -- claude 2>&1 | mask > "$OUT/P6-4-hub-logged-out.json"
for f in "$OUT"/P6-4-*.json; do echo "$(basename "$f"): exit_to_child_exit_s=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["exit_to_child_exit_s"])' "$f")"; done >> "$OUT/log.txt"
fi

note "[確認] 残っているトークンの値の数（結果の中）: $(grep -rl 'sk-ant-' "$OUT" 2>/dev/null | wc -l)"
note "完了: $OUT"
