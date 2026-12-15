# P6 の引き継ぎ（2026-12-15 時点）

新しいセッションで P6 を始めるときは、このファイル、[PLAN.md](PLAN.md)（承認済みの P6 の計画）、計画書 [docs/verification-plan.md](../../docs/verification-plan.md) を読む。

## 状態

- P0〜P5 は完了し、結果は計画書にまとめてある。git の `main` に push 済み（https://github.com/mahitotsu/gekko_17）。
- P6 は計画の承認まで済んでいる。まだ何も作っていない（このファイルと PLAN.md だけ）。
- 次にやること: PLAN.md の「作業の順序」の 1 から始める。最初の作業は、P6-4（`/exit` のあと `box run` が長く残る件）の計測スクリプト `pty-exit.py` を作り、1 回だけ測って待ちの長さを把握すること。

## 環境

- P6 は P5 の環境をそのまま使う: `cd verification/p5 && docker compose up -d`。
  - コンテナは `box-p5`、`box-p5-keycloak`、`box-p5-mcp-hub`、`box-p5-egress`、`box-p5-dns`、`box-p5-oauth2-proxy`、`box-p5-sample-mcp`。
  - ワークスペースは `verification/p5/workspace`（`/workspace`）。
- IDE は http://localhost:8443。ログインは alice / `alice-p4-pass`（検証専用のダミー）。
- setup-token は Docker のボリューム `p3_box-claude-token` に設定済み。値を会話やファイルに出さない。結果では伏せ字（`[REAL-TOKEN]`）と件数だけを残す。
- 使い回す部品: `verification/p5/p5-run.sh` の関数（`agent`、`mask`、`latest`、`dev`、`P5_ONLY` による段階の選択）と `verification/p5/parse-stream.py`。
- `docker exec` にヒアドキュメントを渡すときは `-i` を付ける（P5 で、付け忘れにより一時的な変種の適用と復元が空振りした）。

## 未決定（利用者の承認待ち。決定として記録しない）

- P5-3: Box の外で実行されるファイルへの書き込みの止め方。私の推奨は、fsmonitor の無効化と Git 拡張の設定を試験してから決めること。それで止まらなければ deny_write。
- code-server の `task.allowAutomaticTasks` を `off` に固定するか（推奨: 固定する）。
- P5-5: `no-new-privileges` を有効にし、setuid ビットを除くか（推奨: 採る）。
- Q7: リポジトリの `permissions` が効くことを、どう扱うか（推奨: 受け入れて、残存リスクとして記録する）。
- `.github/hooks/`（agent-security）を commit に含めたままでよいか（最初の commit に含めた）。

## 既知の小さな問題

- mcp-hub の状態が、subject token の期限切れ後も `logged_in` と表示される（`verification/p4/hub/hub.py` の `/status`）。
