# P6 開発体験

計画書 [docs/verification-plan.md](../../docs/verification-plan.md) の P6（開発体験）の試験。承認済みの計画は [PLAN.md](PLAN.md)、経過は [HANDOFF.md](HANDOFF.md)。

## 前提

- P5 の環境をそのまま使う: `cd ../p5 && docker compose up -d`
- setup-token は Docker のボリューム `p3_box-claude-token` に設定済み。結果にはトークンの値を残さない（`mask` で `[REAL-TOKEN]` に置き換え、最後に件数を確かめる）。
- 試料のプロジェクトは `/workspace/p6-app`（ホストでは `../p5/workspace/p6-app`）に、毎回作り直す。

## ファイル

| ファイル | 内容 |
| --- | --- |
| `fixtures/sample-app/` | 小さな Node.js のプロジェクト（依存は `ms` 1 つ。`npm test` は `node --test`、`npm run dev` は 127.0.0.1:3000 の dev server） |
| `fixtures/probes/` | P6-2 の試験用のスクリプト（Box の中での待ち受け、Box の外の dev server への接続） |
| `fixtures/bench-fs.mjs` | P6-3 ②: 1000 個のファイルを書き、読み、消す時間 |
| `fixtures/bench-cmds.sh` | P6-3 ③: `npm install`、`npm test`、`git commit` の時間。`--skip-install` で `npm install` を測らない |
| `pty-exit.py` | P6-4: 擬似端末で `claude` を対話で起動し、`/exit` から終了までの時間を測る |
| `watch-exit.py` | P6-4: IDE の端末で手で起動した `claude` の終わり方を、外からプロセスを見て記録する |
| `session-times.py` | Claude Code の会話の記録から、ツールごとの実行時間、許可の判定、結果を出す |
| `p6-run.sh` | 自動試験（画面の操作なし）。`P6_ONLY="P6-1 P6-3-1"` で段階を選べる |
| `p6-manual.sh` | 手動の手順の準備（`prepare`）と回収（`collect`） |

## 自動試験

```bash
./p6-run.sh                  # 全部（20〜30 分。P6-4 は待ちを再現するので 5 分ほどかかる）
P6_ONLY="P6-2-1" ./p6-run.sh # 段階を選ぶ: P6-1 P6-2-1 P6-2-3 P6-3-1 P6-3-2 P6-3-3 P6-4
```

結果は `results/<日時>/`（git の管理外）。`log.txt` に要約が出る。

### 組織の設定による制約

組織の server-managed settings は、`npm install`、`npm i` を `ask`（確認が要る）にしている。`claude -p` では `ask` は拒否になる。さらに、組織の `ask` は `--allowedTools` より優先される。

そのため、Box の中の `npm install` は、自動試験では行わない。手動の手順で、開発者が確認の画面で承認して行う。確認の画面に自動で答えることはしない（組織の統制を迂回することになるため）。自動試験の P6-1 では、`npm install` は Box の外で開発者が行い、Box の中では `npm test` と `git commit` を試す。

## 手動の手順（10〜15 分）

1. ホストで `./p6-manual.sh prepare` を実行する。
   - 試料が作り直される。
   - Box の外で dev server が起動する（開発者が起動する方式の評価）。
2. ブラウザで <http://localhost:8443/proxy/3000/> を開く（ログインは alice / `alice-p4-pass`。検証専用のダミー）。
3. IDE（<http://localhost:8443>）で、Claude Code の拡張のパネルを開き、次を頼む（IDE のフォルダは `/workspace` のままでよい）:
   > p6-app フォルダで npm install を実行してから、p6-app/test/duration.test.js に「"1d" は 86400 秒」のテストを足して、p6-app で npm test を実行してください。
   - `npm install` の確認の画面が出たら、承認する。
4. ホストで `./p6-manual.sh collect` を実行する（Box の中の `npm install` の時間と、Box の記録を回収する）。

### 画面で見ること

- 手順 2: `P6 sample app` と `1h = 3600 秒` が表示されたか。
- 手順 3:
  - `npm install` の確認の画面が出たか。
  - 依頼してから終わるまでの待ち時間の体感（気にならない、少し待つ、待たされる）。
  - 途中で、ほかの確認の画面やエラーが出たか。

## 結果（2026-12-16）

自動試験は `results/20261216T022715Z/`、手動の手順は `results/manual-20261216T033140Z/`（どちらも git の管理外）。結果の中のトークンの値は 0 件。

| ID | 結果 |
| --- | --- |
| P6-1 | Box の中で `npm test`、ファイルの編集、`git commit` ができた。`npm install` は組織の設定で `ask` のため、`claude -p` では拒否された。対話（IDE の拡張）では、開発者の承認で実行でき、registry.npmjs.org への要求が Box の記録に残った |
| P6-2 | ① Box の中の node は 127.0.0.1:3000 で待ち受けでき、自分に接続できた（Box の文書の記述と食い違う）。② Box の外で起動した dev server を、`/proxy/3000/` からブラウザで開けた。③ Box の中から `host.box.internal:3000` への接続は、Box が既定で拒否した |
| P6-3 | ① 起動から応答まで: Box あり 2.87 秒、なし 2.18 秒（中央値、約 1.3 倍）。② ファイル 1000 個: Box あり 34.3 ms、なし 29.5 ms（約 1.16 倍）。③ `npm test`: Box あり約 0.2 秒（ツールの処理時間を含む）、なし 0.13 秒 |
| P6-4 | `/exit` から終了まで: MCP hub にログイン中は 281 秒、ログアウト中は 0.53 秒。原因は、Box が、エージェントが終わっても開いたままの MCP の SSE ストリーム（`GET /mcp`）を閉じず、上流（sample-mcp）が閉じる 300 秒後まで待つこと（P7 で確認。P6 の時点では「hub が切断を上流へ伝えない」と推論したが、誤りだった）。P7 の mcp-gateway が GET に 405 を返すことで解消した（P7-6: 0.62〜0.68 秒） |
| 手動 | IDE の拡張での 1 往復（`npm install` の承認、テストの追加、`npm test`）で、確認の画面、待ち時間、エラーのいずれも問題なし（利用者の確認） |

ほかに分かったこと: Box の中のエージェントの Bash から、profile のツールでないプログラム（`bash`、`od` など）を新しく起動すると、Box が拒否する。
