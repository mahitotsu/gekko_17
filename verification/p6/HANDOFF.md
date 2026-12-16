# P6 の引き継ぎ（2026-12-15 時点）

新しいセッションで P6 を始めるときは、このファイル、[PLAN.md](PLAN.md)（承認済みの P6 の計画）、計画書 [docs/verification-plan.md](../../docs/verification-plan.md) を読む。

## 状態

- P0〜P5 は完了し、結果は計画書にまとめてある。git の `main` に push 済み（https://github.com/mahitotsu/gekko_17）。
- P6 は計画の承認まで済んでいる。まだ何も作っていない（このファイルと PLAN.md だけ）。
- 2026-12-16: `pty-exit.py` を作成し、claude-ide で 3 回測った。長い待ちは再現しなかった（`/exit` から終了まで: 会話なし 0.90 秒、1 往復の後 0.52 秒、1 往復＋IDE の端末の環境変数（`CLAUDE_CODE_SSE_PORT` などで、待ち受けなし）0.59 秒）。結果は `verification/p6/results/probe1/`（git 管理外）。
  - P5 で待ちが出た起動は code-server の端末からで、ラッパーのログに `CLAUDE_CODE_SSE_PORT`、`VSCODE_*` が残っている。残る条件は「IDE の拡張が実際に待ち受けていて、接続する」こと【推論】。次は、利用者にブラウザで IDE を開いてもらい（拡張のホストが動き、`~/.claude/ide/<port>.lock` が新しくなる）、その port を指定して `pty-exit.py` で測る。
  - IDE を開いた状態で、拡張の port（新しい lock）を指定して外から起動しても 0.59 秒（接続の跡はなし）。
  - 利用者が IDE の端末から手で起動（ラッパーのログに `CLAUDE_CODE_SSE_PORT`、`VSCODE_*` あり）し、`watch-exit.py` で外から見た: claude.exe の終了から box run の終了まで 0.5 秒。画面でもすぐ端末に戻った（利用者の確認）。この時点では hub は未ログイン。
  - **再現（2026-12-16）: hub に alice でログインした状態で `pty-exit.py` を実行すると、`/exit` から終了まで 281 秒。** 結果は `results/probe1/claude-ide-hub.json`。
    - claude.exe と Box の中のプロセスは 5 秒以内に終わり、ホスト側の `box run` だけが残った（確認済み）。
    - Claude Code が開いた MCP の SSE ストリーム（hub 経由の `GET /sample/mcp`、01:41:37）を、sample-mcp が 300 秒後（01:46:37）に閉じた。その時刻に hub が「Cannot write to closing transport」で失敗し、同時に `box run` が終わった（確認済み）。
    - 解釈【推論】: `box run` は、中継している MCP の接続が終わるまで待つ。hub（`p4/hub/hub.py` の `mcp_proxy`）は、下流（Box）が接続を閉じても上流（sample-mcp）への要求を止めない。そのため、sample-mcp がストリームを閉じる 300 秒後まで終わらない。hub が未ログインのときは 503 を返してストリームができないので、待ちは起きない。
    - 300 秒が sample-mcp（MCP の Python SDK）のどの設定によるかは【要確認】。
    - 直し方は P6 の範囲外（PLAN の「やらないこと」）。利用者の判断待ち。
  - `pty-exit.py` は `ps` の記録から `--target-env-json` を伏せる（Box の中の placeholder のトークンが載るため。実トークンではないことは確認済み）。

## 環境

- P6 は P5 の環境をそのまま使う: `cd verification/p5 && docker compose up -d`。
  - コンテナは `box-p5`、`box-p5-keycloak`、`box-p5-mcp-hub`、`box-p5-egress`、`box-p5-dns`、`box-p5-oauth2-proxy`、`box-p5-sample-mcp`。
  - ワークスペースは `verification/p5/workspace`（`/workspace`）。
- IDE は http://localhost:8443。ログインは alice / `alice-p4-pass`（検証専用のダミー）。
- setup-token は Docker のボリューム `p3_box-claude-token` に設定済み。値を会話やファイルに出さない。結果では伏せ字（`[REAL-TOKEN]`）と件数だけを残す。
- 使い回す部品: `verification/p5/p5-run.sh` の関数（`agent`、`mask`、`latest`、`dev`、`P5_ONLY` による段階の選択）と `verification/p5/parse-stream.py`。
- `docker exec` にヒアドキュメントを渡すときは `-i` を付ける（P5 で、付け忘れにより一時的な変種の適用と復元が空振りした）。

## P6 の試験の作り（2026-12-16）

- `p6-run.sh`、`p6-manual.sh`、`README.md`、試料（`fixtures/`）、`session-times.py` を作った。段階ごとに試し、通しで 1 回実行した。
- 分かったこと（確認済み）:
  - 組織の server-managed settings は `npm install`、`npm i` を `ask` にしている。組織の `ask` は `--allowedTools` より優先され、`claude -p` では拒否になる。Box の中の `npm install` は手動の手順で、開発者が承認して行う。確認の画面に自動で答える方式は、自動の確認（auto mode）で止められた。組織の統制の迂回にあたるので、採らない。
  - `npm test`（`node --test`）、`git add`、`git commit` は Box の中で動いた（`ask` にないものは確認なしで実行された）。
  - Box の中のエージェントの Bash から、`bash` を新しく起動することは Box が拒否した（`/usr/bin/bash` は profile の tool ではない。default-deny）。
  - P6-2 ①: Box の中の node は 127.0.0.1:3000 で待ち受けでき、自分に接続できた（Box の文書の「待ち受けできない」とは食い違う）。③: Box の中から `host.box.internal:3000` への接続は、Box が既定で拒否した。
- 手動の手順:
  - P6-2 ②（2026-12-16、利用者が確認）: Box の外で起動した dev server（127.0.0.1:3000）を、ブラウザで `http://localhost:8443/proxy/3000/` から開けた（oauth2-proxy と code-server の proxy を経由）。code-server の proxy は `0.0.0.0:3000` に接続する（dev server を止めているときのエラー表示より）。
  - 拡張での 1 往復の作業（2026-12-16、`results/manual-20261216T033140Z`）: Box の中の `npm install` は、利用者の承認で実行された（許可の判定は `accept/policySettings`）。続けてテストの追加（Edit）と `npm test`（3 件とも成功）ができた。Box の記録では registry.npmjs.org への要求（`/ms` と tarball）が同じ 1 秒の中に収まった。会話の記録の 5.6 秒は、承認を待つ時間を含む【推論】。利用者の体感: 確認の画面、待ち時間、エラーのいずれも問題なし。
- **P6 は完了（2026-12-16）。** 計画書への反映は、依頼を受けてから行う。

## P7（gateway 構成）

- 計画は承認済み: [verification/p7/PLAN.md](../p7/PLAN.md)（変更 1〜3 と「変更 2: run トークンを IdP の JWT にする」も承認済み）。
- 2026-12-16 の進み具合:
  - 実現性の試験 F1〜F3 を終えた（結果は PLAN.md）。
  - `verification/p7/` に identity、llm-gateway、mcp-gateway（`services/`）、設定（`config/`）、ide のイメージ（`box/`）、compose を作り、起動した。P5 は `docker compose stop` で止めてある（ポートが同じため）。
  - 起動手順: `cd verification/p7 && ./ca/make-ca.sh && docker build -f box/Dockerfile.ide -t box-p7-ide:0.1 . && docker build -t box-p7-services:0.1 services && docker compose up -d --no-build && docker exec box-p7-keycloak bash /opt/p7/init.sh`（compose の build は buildx の builder が手元のイメージを見ないので、docker build で作る）。
  - 確認済み: identity から run トークン（JWT、aud=llm-gateway／mcp-gateway、10 時間）が発行される。`claude -p` が llm-gateway 経由で動いた（`/v1/messages` は inference target、`/api/*` は HTTP target。監査ログに利用者 alice）。MCP は mcp-gateway 経由で sample に届いた。
  - 対話の起動では、組織の server-managed settings（hooks を含む）の承認の画面が出た（新しい Box の保存場所のため）。組織の設定が llm-gateway 経由で届いた証拠。承認は開発者が画面で行う（自動では答えない）。
  - 利用者が IDE の端末で組織の設定を承認した。以後、対話の起動で組織の設定の表示（Welcome to the Accenture deployment…）が出る（P7-1 の確認）。
  - **`/exit` の待ちの本当の原因（P7 で確認）:** Box（`box run`）は、エージェントが終わっても、開いたままの MCP の SSE ストリーム（`GET /mcp`）の接続を閉じず、応答が終わるまで待つ。gateway 側の `handler_cancellation` では直らない（P6-4 の「hub が切断を上流へ伝えない」という推論は誤り）。対策: mcp-gateway が GET に 405 を返す（target の `serverInitiatedStream: false`。MCP の Streamable HTTP で認められた応答。サーバーからの通知は届かなくなる）。直した後は、MCP がつながった状態で `/exit` から 0.51 秒。
  - IDE を開いた直後（04:42:53）に、トークンのない MCP の要求が mcp-gateway に届き、拒否された（その後、OAuth の discovery の `/.well-known` も拒否）。同じ時刻の拡張の `workspace-trust`（ラッパー経由の `box run`）の Box の記録には 9100 への接続がなく、同じコマンドをラッパー経由で実行しても MCP の要求は出なかった。よって、要求は Box を通らない ide のコンテナの中のプロセスから来た（確認済み）。拡張そのもの（拡張ホスト）か、拡張が Box の外で起動した同梱の Claude Code かは未確認。P5 では認証なしで使えた経路で、P7 では run トークンがないので拒否される。
  - services のイメージを作り直すと identity も作り直され、ログインが消える（subject token はメモリにだけ置くため。意図どおり）。そのときは box-login し直す。
  - 未確認: `/api/claude_cli/bootstrap` が上流から 403（変更前の状態と比べる）。
  - `p7-run.sh`（P7-1〜P7-8）を作り、全部合格した。結果は [verification/p7/README.md](../p7/README.md)、申し送りは PLAN.md の末尾。Box の外のプロセスが run トークンで llm-gateway を使える残存リスクを確認した。
  - 手動の手順（読み取り専用の拡張機能のフォルダ）も合格（README）。P7 の試験はすべて終わった。
- 計画書の決定事項の表に、D2、D5、D6、D8 の変更と D13 の追加を記録した（2026-12-16、利用者の承認）。

## 決定（2026-12-16 に利用者が承認）

- P5-3: fsmonitor の無効化と Git 拡張の設定を試験してから止め方を決める。それで止まらなければ deny_write。試験そのものは P6 の範囲外（PLAN.md の「やらないこと」）で、まだ行っていない。
- code-server の `task.allowAutomaticTasks` を `off` に固定する。
- P5-5: ide コンテナで `no-new-privileges` を有効にし、setuid ビットを除く。
- Q7: リポジトリの `permissions` が効くことを受け入れ、残存リスクとして記録する。

## 未決定

- なし（`.github/hooks/` は利用者の承認で追跡から外した。commit `0c61991`。push はしていない）。

## 既知の小さな問題

- mcp-hub の状態が、subject token の期限切れ後も `logged_in` と表示される（`verification/p4/hub/hub.py` の `/status`）。
- P6-4 の `/exit` の待ち（hub にログイン中に 281 秒）は、P7 の mcp-gateway で直す（`handler_cancellation=True`）。
