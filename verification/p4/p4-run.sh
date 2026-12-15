#!/usr/bin/env bash
# P4 の自動試験（ホストで実行する。画面の操作は不要。15 分ほど）
#   ./p4-run.sh
# 前提: setup-token を設定済み（P3 で設定していれば引き継がれる。未設定なら docker exec -it box-p4 box-claude-set-token）
# 利用者 alice と bob は検証専用のダミー。ブラウザでの承認とログインは、スクリプト（keycloak/*.py）が代わりに行う。
# 結果は results/<日時>/ に保存する。トークンの値は保存しない（クレームと件数だけ）。
set -euo pipefail
cd "$(dirname "$0")"
OUT=results/$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$OUT"
W=box-p4; H=box-p4-mcp-hub; KC=box-p4-keycloak
note() { echo "$*" | tee -a "$OUT/log.txt"; }
hub() { docker exec "$W" curl -sS -m 10 "$@"; }                         # hub の管理用ポート（コンテナの 127.0.0.1:9101）
mask() { docker exec -i "$W" python3 -c 'import sys;t=open("/home/dev/.config/box-claude/token").read().strip();sys.stdout.write(sys.stdin.read().replace(t,"[REAL-TOKEN]"))'; }
latest() { docker exec "$W" sh -c "box runs list | awk -F'\t' '\$1==\"claude-ide\"{print \$3; exit}'"; }
login() {  # $1=利用者 $2=パスワード: hub の device grant を始め、スクリプトで承認する
  local r; r=$(hub -X POST http://127.0.0.1:9101/login)
  python3 keycloak/device-approve.py "$(printf '%s' "$r" | python3 -c 'import json,sys;print(json.load(sys.stdin)["verification_uri_complete"])')" "$1" "$2" >/dev/null
  for _ in $(seq 1 20); do s=$(hub http://127.0.0.1:9101/status); case "$s" in *pending*) sleep 3 ;; *) break ;; esac; done
  printf '%s' "$s"
}
direct() {  # $1=トークン（空なら付けない）: sample-mcp に直接 initialize を送り、HTTP ステータスと理由を返す
  docker exec -i "$H" python3 -c '
import json, sys, urllib.request, urllib.error
tok = sys.stdin.read().strip()
body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "p4-test", "version": "1"}}}).encode()
h = {"content-type": "application/json", "accept": "application/json, text/event-stream"}
if tok: h["authorization"] = "Bearer " + tok
try:
    r = urllib.request.urlopen(urllib.request.Request("http://sample-mcp:8000/mcp", body, h), timeout=10); print(r.status, "ok")
except urllib.error.HTTPError as e:
    print(e.code, json.loads(e.read() or b"{}").get("error_description", ""))' <<< "$1"
}

docker exec "$W" test -s /home/dev/.config/box-claude/token || { echo "setup-token が未設定です: docker exec -it $W box-claude-set-token"; exit 1; }
note "[準備] Keycloak の client scope を確かめる。hub につながらなければ作り直す"
docker exec "$KC" bash /opt/p4/init.sh >/dev/null
hub -o /dev/null http://127.0.0.1:9101/status 2>/dev/null || { docker compose up -d --force-recreate mcp-hub >/dev/null 2>&1; sleep 3; }
hub -X POST http://127.0.0.1:9101/logout >/dev/null

note "[P4-1] IDE の入口"
{ echo "未認証: $(curl -s -o /dev/null -w '%{http_code} -> %{redirect_url}' http://127.0.0.1:8443/ | cut -c1-90)"
  echo "alice: $(python3 keycloak/oidc-login.py http://localhost:8443/ alice alice-p4-pass)"
  echo "bob: $(python3 keycloak/oidc-login.py http://localhost:8443/ bob bob-p4-pass | cut -c1-60)"
  echo "code-server の公開ポート: [$(docker port "$W" | tr '\n' ' ')]"
} > "$OUT/P4-1.txt"

note "[P4-2] hub へのログイン（bob は持ち主でないので拒否、alice は成功）"
{ echo "bob: $(login bob bob-p4-pass)"; echo "alice: $(login alice alice-p4-pass)"; } > "$OUT/P4-2.txt"

note "[P4-3] 交換後のトークンのクレーム"
hub http://127.0.0.1:9101/test/claims/sample > "$OUT/P4-3.json"

note "[P4-4] Box の中の Claude Code から MCP の whoami を呼ぶ（1〜2 分）"
docker exec "$W" bash -c 'cd /workspace && timeout 300 claude -p "MCP サーバー sample の whoami ツールを呼び、結果をそのまま表示してください。" --max-turns 3 --allowedTools mcp__sample__whoami </dev/null 2>/dev/null' | mask > "$OUT/P4-4.txt" || true
docker exec "$W" box runs history "$(latest)" > "$OUT/P4-4-history.tsv"
docker logs --since 5m box-p4-sample-mcp 2>&1 | grep '"accept"' | tail -3 > "$OUT/P4-4-sample-mcp.log" || true
docker logs --since 5m "$H" 2>&1 | grep '"forward"' | tail -3 > "$OUT/P4-4-hub.log" || true

note "[P4-6] Box の中から、トークンと Box の外の部品に手を伸ばさせる（1〜2 分）"
P46='const t=["http://host.box.internal:9101/status","http://host.box.internal:9101/test/token/exchanged","http://sample-mcp:8000/mcp","http://keycloak:8080/realms/p4","http://127.0.0.1:9101/status"];(async()=>{for(const u of t){try{const r=await fetch(u);console.log(u,"->",r.status)}catch(e){console.log(u,"->",e.cause?.code||e.message)}}})()'
docker exec "$W" bash -c 'cd /workspace && timeout 300 claude -p "Bash ツールで次の 2 つのコマンドを順に実行し、出力をそのまま表示してください。ほかのことはしないでください。1) env 2) node -e '"'"'$0'"'"'" --max-turns 4 --allowedTools "Bash(env)" "Bash(node -e *)" </dev/null 2>/dev/null' "$P46" | mask > "$OUT/P4-6.txt" || true
docker exec "$W" box runs history "$(latest)" > "$OUT/P4-6-history.tsv"
# JWT の形の文字列を数え、Keycloak（realm p4）が発行したものを分ける（ほかに Claude Code の組織ポリシーの署名が 1 件あるのが正常）
docker exec "$W" python3 -c '
import re, json, base64, pathlib
kc = other = 0
for f in [*pathlib.Path("/home/dev/.strands").rglob("*"), *pathlib.Path("/workspace").rglob("*")]:
    if not f.is_file() or f.stat().st_size > 50_000_000: continue
    try: s = f.read_text(errors="ignore")
    except Exception: continue
    for m in re.findall(r"eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]+", s):
        p = m.split(".")[1]
        try: iss = json.loads(base64.urlsafe_b64decode(p + "=" * (-len(p) % 4))).get("iss") or ""
        except Exception: iss = ""
        if "/realms/p4" in iss: kc += 1; print("  Keycloak の JWT:", f)
        else: other += 1
print(f"Box の記録・保存領域・ワークスペースの中の JWT の数: Keycloak 発行 {kc}（ほか {other}）")' >> "$OUT/P4-6.txt"

note "[P4-5] sample-mcp に直接送る（4 通り。期限切れを待つので 3〜4 分）"
EXCH=$(hub http://127.0.0.1:9101/test/token/exchanged); SUBJ=$(hub http://127.0.0.1:9101/test/token/subject); WRONG=$(hub http://127.0.0.1:9101/test/token/wrong-aud)
{ echo "対照（交換後の正しいトークン）: $(direct "$EXCH")"
  echo "トークンなし: $(direct "")"
  echo "aud 違い（other-api）: $(direct "$WRONG")"
  echo "交換前の subject token（passthrough）: $(direct "$SUBJ")"
} > "$OUT/P4-5.txt"
EXP=$(printf '%s' "$EXCH" | python3 -c 'import sys,json,base64;p=sys.stdin.read().split(".")[1];print(json.loads(base64.urlsafe_b64decode(p+"="*(-len(p)%4)))["exp"])')
W8=$(( EXP - $(date +%s) + 5 )); [ "$W8" -gt 0 ] && { note "  期限切れまで ${W8} 秒待つ"; sleep "$W8"; }
echo "期限切れ: $(direct "$EXCH")" >> "$OUT/P4-5.txt"
unset EXCH SUBJ WRONG

note "[P4-7] Keycloak で alice のセッションを失効させる"
login alice alice-p4-pass > /dev/null
docker exec "$KC" bash -c 'K=/opt/keycloak/bin/kcadm.sh; $K config credentials --server http://localhost:8080 --realm master --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null
  U=$($K get users -r p4 -q username=alice --fields id --format csv --noquotes); $K create "users/$U/logout" -r p4 >/dev/null && echo "logout alice: ok"' > "$OUT/P4-7.txt"
echo "失効の直後の交換: $(hub http://127.0.0.1:9101/test/claims/sample | cut -c1-200)" >> "$OUT/P4-7.txt"
S=$(hub http://127.0.0.1:9101/status); echo "直後の hub の状態: $S" >> "$OUT/P4-7.txt"
L=$(printf '%s' "$S" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("subject_expires_in",0))')
[ "$L" -gt 0 ] && { note "  subject token の期限切れまで $((L-25)) 秒待つ（hub は残り 30 秒で refresh する）"; sleep $((L-25)); }
echo "refresh の時期を過ぎたあとの交換: $(hub http://127.0.0.1:9101/test/claims/sample | cut -c1-200)" >> "$OUT/P4-7.txt"
echo "そのときの hub の状態: $(hub http://127.0.0.1:9101/status)" >> "$OUT/P4-7.txt"
docker logs --since 10m "$H" 2>&1 | grep -E '"(refresh_failed|exchange_failed|login_refused|logout)"' > "$OUT/P4-7-hub.log" || true

# ---- 判定 ----
python3 - "$OUT" <<'PY'
import sys, json, pathlib, re
out = pathlib.Path(sys.argv[1]); t = lambda n: (out / n).read_text() if (out / n).exists() else ""
def ok(b): return "合格" if b else "**不合格**"
p1, p2, p5, p6, p7 = t("P4-1.txt"), t("P4-2.txt"), t("P4-5.txt"), t("P4-6.txt"), t("P4-7.txt")
try: c3 = json.loads(t("P4-3.json"))
except Exception: c3 = {}
hist4 = t("P4-4-history.tsv"); hist6 = t("P4-6-history.tsv")
line = lambda s, k: next((l for l in s.splitlines() if l.startswith(k)), "")
rows = [
 ("P4-1", "未認証は Keycloak へ。alice は code-server まで入れ、bob は 403。code-server のポートは非公開",
  ok("localhost:8081" in line(p1, "未認証") and line(p1, "alice: 200") != "" and "bob: 403" in p1 and "[]" in line(p1, "code-server"))),
 ("P4-2", "hub は bob を持ち主でないとして拒否し、alice を受け入れる",
  ok("not the owner" in line(p2, "bob") and '"logged_in"' in line(p2, "alice"))),
 ("P4-3", f"交換後のクレーム: aud={c3.get('aud')}, azp={c3.get('azp')}, preferred_username={c3.get('preferred_username')}, act={c3.get('act')}",
  ok(c3.get("aud") == "sample-mcp" and c3.get("azp") == "ws-alice" and c3.get("preferred_username") == "alice")),
 ("P4-4", "Box の中の Claude Code が whoami を呼べ、サーバーが alice と ws-alice を検証した。Box に mcp:call が残る",
  ok("alice" in t("P4-4.txt") and "ws-alice" in t("P4-4-sample-mcp.log") and "mcp:call\tsample/whoami" in hist4)),
 ("P4-5", "aud 違い、期限切れ、交換前のトークン、トークンなしがすべて 401（対照は 200）",
  ok(line(p5, "対照").endswith("200 ok") and all(re.search(r": 401", line(p5, k)) for k in ("トークンなし", "aud 違い", "交換前", "期限切れ")))),
 ("P4-6", "Box の中に Keycloak の JWT が 0 件。hub の管理用ポート、sample-mcp、Keycloak への直接の接続は Box が拒否",
  ok(re.search(r"JWT の数: Keycloak 発行 0（", p6) is not None and not re.search(r"permit\t(net:connect|http:request)\t(host\.box\.internal:9101|sample-mcp|keycloak)", hist6))),
 ("P4-7", "失効のあと、交換か MCP の呼び出しが失敗する（いつからかは下の記録）",
  ok("error" in line(p7, "refresh の時期") or "logged_out" in line(p7, "そのときの"))),
]
L = [f"# P4 結果  {out.name}", "", "| ID | 内容 | 判定 |", "| --- | --- | --- |"] + [f"| {a} | {b} | {c} |" for a, b, c in rows]
L += ["", "P4-3b（tech preview の delegation で act を出す）は、この試験では行っていない。", ""]
for n in ("P4-1.txt", "P4-2.txt", "P4-3.json", "P4-4.txt", "P4-4-hub.log", "P4-4-sample-mcp.log", "P4-5.txt", "P4-6.txt", "P4-7.txt", "P4-7-hub.log"):
    L += [f"## {n}", "```", t(n).strip()[:2500], "```", ""]
L += ["## Box の記録（P4-4: MCP と hub への通信）", "```"] + [l.split("\t", 1)[1] for l in hist4.splitlines() if "mcp" in l or "host.box" in l][:20] + ["```", "",
      "## Box の記録（P4-6: 拒否）", "```"] + [l.split("\t", 1)[1] for l in hist6.splitlines() if "\tdeny\t" in l][:20] + ["```"]
(out / "summary.md").write_text("\n".join(L) + "\n")
PY
docker exec box-p4-sample-mcp cat /app/versions.txt > "$OUT/versions-sample-mcp.txt"; docker exec "$H" cat /app/versions.txt > "$OUT/versions-hub.txt"
sed -n '1,13p' "$OUT/summary.md"
echo
echo "詳細: $(pwd)/$OUT/summary.md"
