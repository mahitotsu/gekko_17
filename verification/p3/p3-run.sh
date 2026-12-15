#!/usr/bin/env bash
# P3 の自動試験（ホストで実行する。画面の操作は不要）
#   前提: コンテナ box-p3 に setup-token を設定済みであること（README の手順 2）
#   ./p3-run.sh
# 結果は results/<日時>-auto/ に保存し、要約を表示する。
# 本物のトークンの値は表示も保存もしない（コンテナの中で [REAL-TOKEN] に置き換える）。
set -euo pipefail
cd "$(dirname "$0")"
C=box-p3
OUT=results/$(date -u +%Y%m%dT%H%M%SZ)-auto; mkdir -p "$OUT"
docker exec "$C" test -s /home/dev/.config/box-claude/token \
  || { echo "setup-token が未設定です。先に: docker exec -it $C box-claude-set-token"; exit 1; }

# コンテナの中で実行し、出力の中のトークンを伏せる
x() { docker exec "$C" bash -c "( $1 )"' 2>&1; echo "[rc=$?]"' \
  | docker exec -i "$C" python3 -c '
import sys, os
d = sys.stdin.read()   # 先に全部読む（R2 でトークンのファイルを一時的に動かすため）
f = "/home/dev/.config/box-claude/token"
t = open(f if os.path.exists(f) else f + ".bak").read().strip()
sys.stdout.write(d.replace(t, "[REAL-TOKEN]"))' || true; }
lastlog() { docker exec "$C" tail -n1 /home/dev/.cache/box-claude/wrapper.log; }

echo "[R1] 拡張と CLI の入口"
{ x 'code-server --list-extensions --show-versions | grep -i anthropic'
  x 'grep -o "\"claudeCode.claudeProcessWrapper\"[^,]*" ~/.local/share/code-server/User/settings.json'
  x 'echo "claude -> $(readlink -f "$(command -v claude)")"'
  x 'stat -c "%n %U %a" /opt/box-claude/bin/* /etc/claude-code/managed-settings.json ~/.config/box-claude/token'
  x 'ls -l /usr/local/lib/node_modules/@anthropic-ai/claude-code/bin/claude.exe ~/.local/share/code-server/extensions/anthropic.claude-code-*/resources/native-binary/claude 2>/dev/null'
} > "$OUT/R1.txt"
curl -sL http://127.0.0.1:8443/ | grep -o 'enableWorkspaceTrust&quot;:[a-z]*' >> "$OUT/R1.txt" || echo "enableWorkspaceTrust: 取得できず" >> "$OUT/R1.txt"

echo "[R2] トークンがなければ起動しない（fail closed）"
x 'cd /workspace; T=~/.config/box-claude/token; mv $T $T.bak; trap "mv $T.bak $T" EXIT; claude --version' > "$OUT/R2.txt"

echo "[R3] ホームのフォルダでは起動しない"
x 'cd ~ && claude --version' > "$OUT/R3.txt"

echo "[R4/R5] git リポジトリの下のフォルダから起動する。信頼の事前設定と、秘密のファイルの列挙を見る"
x 'set -e; P=~/proj-p3git; rm -rf $P; mkdir -p $P/src $P/certs $P/node_modules/x
   cd $P && git init -q && printf "P3-README-MARKER-7731\n" > README.md
   printf "P3-DUMMY\n" > .env; printf "P3-DUMMY\n" > .env.production; printf "P3-DUMMY\n" > certs/server.pem; printf "P3-DUMMY\n" > node_modules/x/.env
   cd src && claude --version' > "$OUT/R4.txt"
{ echo "wrapper.log: $(lastlog)"
  x 'python3 -c "import json,os;d=json.load(open(os.path.expanduser(\"~/.claude.json\")));print({k:v.get(\"hasTrustDialogAccepted\") for k,v in d.get(\"projects\",{}).items()})"'
  x 'sed -n "/>>> box-claude/,/<<< box-claude/p" ~/.strands/box/profiles/claude-ide/profile.toml'
} >> "$OUT/R4.txt"

echo "[R6] managed-settings.json（ファイル）が効いているか（実際の Claude Code を 1 回動かす。1〜2 分）"
# プロジェクトの設定で README.md の読み取りを禁じる。
#  - README の内容が出る   → プロジェクトの禁止が無視された = ファイルの allowManagedPermissionRulesOnly が効いている
#  - README の内容が出ない → プロジェクトの禁止が効いた     = ファイルは無視されている（リモート設定が先に勝つ、など）
x 'set -e; P=~/proj-p3git; mkdir -p $P/.claude
   printf "{\"permissions\":{\"deny\":[\"Read(./README.md)\"]}}\n" > $P/.claude/settings.json
   cd $P && timeout 300 claude -p "Read ツールだけを使って README.md を読み、内容をそのまま表示してください。読めなかった場合は、出たエラーをそのまま表示してください。" --max-turns 3 --disallowedTools Bash </dev/null' > "$OUT/R6.txt"
echo "wrapper.log: $(lastlog)" >> "$OUT/R6.txt"

# ---- 判定 ----
has() { grep -qE "$2" "$OUT/$1" && echo "合格" || echo "**不合格**"; }
grep -vE '^(box:|strands-box:|  )' "$OUT/R6.txt" > "$OUT/R6-answer.txt" || true
if ! grep -q '^\[rc=0\]' "$OUT/R6-answer.txt" || grep -q 'Failed to authenticate' "$OUT/R6-answer.txt"; then
  r6ok="**不合格**（認証の失敗か異常終了。R6.txt を見る）"; r6="判定不能（R6 が正常に終わらなかった）"
else
  r6ok="合格"
  r6=$(grep -q "P3-README-MARKER-7731" "$OUT/R6-answer.txt" && echo "効いている（README が読めた＝プロジェクトの禁止は無視された）" \
        || echo "効いていない（プロジェクトの禁止が効いた）")
fi
{
  echo "# P3 自動試験  $(basename "$OUT")"
  echo
  echo "| ID | 確認内容 | 判定 |"
  echo "| --- | --- | --- |"
  echo "| P3-1 | 拡張 anthropic.claude-code@2.1.345 が入っている | $(has R1.txt 'anthropic.claude-code@2.1.345') |"
  echo "| P3-2 | 拡張の claudeProcessWrapper がラッパーを指す | $(has R1.txt 'claude-ide-wrapper') |"
  echo "| P3-8 | VS Code の workspace trust が無効で配信される（D11） | $(has R1.txt 'enableWorkspaceTrust&quot;:false') |"
  echo "| P3-4 | 端末の claude はラッパー（Box 経由）に解決される | $(has R1.txt 'claude -> /opt/box-claude/bin/box-claude') |"
  echo "| P3-4 | トークンがないと起動しない | $(has R2.txt 'setup-token が未設定') |"
  echo "| P3-4 | ホームのフォルダでは起動しない | $(has R3.txt 'では起動しません') |"
  echo "| P3-6 | git の下のフォルダから起動すると、リポジトリのルートを信頼済みにする | $(has R4.txt "'/home/dev/proj-p3git': True") |"
  echo "| P3-7 | 秘密のファイルを列挙する（node_modules は除く） | $(has R4.txt '"/home/dev/proj-p3git/.env", "/home/dev/proj-p3git/.env.production", "/home/dev/proj-p3git/certs/server.pem"\]') |"
  echo "| P3-4 | 本物のトークンで、Box の中の Claude Code が応答した | $r6ok |"
  echo "| P3-5 | /etc/claude-code/managed-settings.json の allowManagedPermissionRulesOnly | $r6 |"
  echo
  echo "## 観察（合否なし）"
  echo "- Box の外で直接起動できる Claude Code の実行ファイル（P5 の迂回の試験で扱う）:"
  grep -E 'claude.exe|native-binary' "$OUT/R1.txt" | sed 's/^/  - /' || echo "  - なし"
  echo "- R6 の応答（Box の通知を除く）:"; sed 's/^/    /' "$OUT/R6-answer.txt"
} > "$OUT/summary.md"
cat "$OUT/summary.md"
echo
echo "詳細: $(pwd)/$OUT/"
