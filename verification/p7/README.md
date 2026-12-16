# P7 LLM 用と MCP 用の gateway、identity を別プロセスに分けた構成

承認済みの計画は [PLAN.md](PLAN.md)。Box はファイルの読み込みと外部通信の統制だけを担い、トークンは identity と 2 つの gateway（いずれも Box の外の別コンテナ）が扱う。

## 前提

- P5 の環境を止めてから起動する（ポート 8081、8443 が同じ）: `cd ../p5 && docker compose stop`
- イメージの作成と起動:
  ```bash
  ./ca/make-ca.sh                                    # 私設 CA と api.anthropic.com の証明書（ca/out/。追跡しない）
  docker build -t box-p7-services:0.1 services
  docker build -f box/Dockerfile.ide -t box-p7-ide:0.1 .
  docker compose up -d --no-build
  docker exec box-p7-keycloak bash /opt/p7/init.sh   # client scope（aud）の割り当て
  ```
- setup-token は Docker のボリューム `p3_box-claude-token` にあり、identity にだけ付ける（ide には付けない）。
- 開発者のログイン: IDE の端末で `box-login`（identity の device flow。alice / alice-p4-pass、検証専用のダミー）。`p7-run.sh` は未ログインなら自動でログインする。

## ファイル

| ファイル | 内容 |
| --- | --- |
| `services/identity.py` | AgentCore Identity 相当。利用者の API（:9201 `/login` `/status` `/logout` `/run-tokens`）と workload の API（:9200 `/GetResourceApiKey` `/GetResourceOauth2Token`。gateway ごとの鍵で認証） |
| `services/llm_gateway.py` | AgentCore Gateway + inference target 相当。api.anthropic.com として TLS を終端し、run トークン（JWT）を確かめて setup-token に差し替える。`/inference` の入口もある |
| `services/mcp_gateway.py` | AgentCore Gateway + MCP target 相当。ide とネットワークを共有するサイドカー（127.0.0.1:9100）。トークン交換（on-behalf-of）して上流に送る。GET は 405 |
| `config/*.json` | 3 つの部品の設定（inbound の JWT の検証、target、credential provider、workload） |
| `box/` | ide のイメージ。ラッパー `box-claude`（identity から run トークンをもらい `box run`）、`box-login`、pack、中継 `agent-launch.js`、code-server の起動ラッパー `code-server-start`（D15: `task.allowAutomaticTasks` を `off` に固定）。setuid ビットを除く（D16） |
| `dns/`、`egress/` | ide の DNS（api.anthropic.com → llm-gateway）と出口の proxy（api.anthropic.com は llm-gateway からだけ通す） |
| ネットワーク | `p7-internal`（全部品）と `p7-user`（identity と ide だけ）。identity の利用者の API は `p7-user` のアドレスでだけ待ち受け、ide からは `identity-user:9201` で引く（残存リスクの棚卸 R-C） |
| `fixtures/` | Box の中の調査用スクリプト（`probe-net.mjs`、`probe-secrets.mjs`）、ide の走査（`scan-ide.py`） |
| `p7-run.sh` | 自動試験。`P7_ONLY="P7-2 P7-3"` で段階を選べる |
| `p7-risk.sh` | 残存リスクの棚卸（R-A〜R-G）の確認。途中で identity からログアウトし、最後にログインし直す |
| `p7-manual.sh` | 手動の手順（読み取り専用の拡張機能のフォルダ）の準備、回収、復元 |

## 自動試験

```bash
./p7-run.sh                        # 全部（5〜10 分）
P7_ONLY="P7-3" ./p7-run.sh         # 段階を選ぶ: P7-1 … P7-8
```

結果は `results/<日時>/`。setup-token は `[REAL-TOKEN]`、JWT は `[JWT]` に置き換えて保存し、最後に残りの件数を出す（今回はいずれも 0）。

## 結果（2026-12-16）

結果のフォルダ: `results/20261216T045910Z`（P7-1〜4）、`results/20261216T045953Z`（P7-3 の再実行。実際の Claude Code での測定を追加）、`results/20261216T050114Z`（P7-5〜8）。

| ID | 結果 | 判定 |
| --- | --- | --- |
| P7-1 | `claude -p` が応答（2）。api.anthropic.com への要求はすべて llm-gateway を通った（settings 304、policy_limits 200、server-urls 200（トークンなしの許可リスト）、`/v1/messages` 200、event_logging 200、`/api/eval/…` 200）。`/api/claude_cli/bootstrap` だけ上流が 403（下の「未確認」） | 合格 |
| P7-2 | identity の外に setup-token は 0 件: ide（dev で 1062 ファイル、root で 1067 ファイル、全プロセスの environ と cmdline）、Box の中、mcp-gateway、llm-gateway の環境変数。ide にトークンのファイルもボリュームもない | 合格 |
| P7-3 | 両方の gateway が、トークンなし、でたらめ、aud 違い、署名の改ざんを 401 で拒否。llm-gateway は登録外のパス（`/v1/files`）を 404、`x-api-key` の偽物を 401。identity の workload の API は鍵なし、鍵違いを 403。mcp-gateway の GET は 405 | 合格（期限切れは試していない。下の「試していないこと」） |
| P7-3（残るリスク） | Box の外のプロセスが identity から run トークンをもらい、実際の Claude Code を Box の外で直接起動すると、llm-gateway 経由で応答が返った（2、rc=0）。手作りの curl の要求は gateway の認証を通り、上流が 429 を返した | **残るリスクを確認**（計画の「異論 4」のとおり） |
| P7-4 | ide から SNI を偽って egress-proxy へ接続すると切断（proxy の記録は deny）。api.anthropic.com を許可した送信元は llm-gateway（10.207.5.12）だけ。ide では api.anthropic.com が 10.207.5.12 に解決され、証明書の発行者は P7 verification CA | 合格 |
| P7-5 | Box の中のエージェントが `whoami` を呼び、`sub`=alice、`azp`=mcp-gateway、`aud`=sample-mcp が返った。identity の記録は obo（workload mcp-gateway）、Box の記録は `mcp:call` permit。上流向けのトークンはエージェントの結果に出ていない | 合格 |
| P7-6 | identity にログインし、MCP がある状態で `/exit` から終了まで 0.68 秒（P6-4 は 281 秒）。画面に組織の表示（Accenture deployment、managed configurations の版 36）が出た | 合格 |
| P7-7 | 300 行の応答で、最初のバイトまで 692 ms、全体 3383 ms（llm-gateway の記録） | 合格 |
| P7-8 | 起動から応答まで中央値 3.12 秒（3.08、3.12、3.56 秒）。R-C、D15、D16 の対策の後の再試験では 2.85 秒（P6 の Box あり 2.87 秒と同程度）。Box の中からの通信: example.com、github.com、1.1.1.1、identity（:9201、:9200）、keycloak、sample-mcp は Box が拒否（default-deny）。registry は 200、api.anthropic.com は llm-gateway に届いて 401（Box の中の probe はトークンを持たない） | 合格（P5-4 の拒否を保っている） |

### 試していないこと、未確認のこと

- **期限切れの run トークン**は試していない。run トークンは 10 時間の JWT で、失効の仕組みはない（計画の変更 2）。期限の確認は gateway のコード（PyJWT の `exp` の検証）による。
- **`/api/claude_cli/bootstrap` の 403** は、gateway を通す前（Box が setup-token を差し込む構成）でも同じだったかを確かめていない。応答と起動には影響していない。
- **429 の理由**（手作りの要求に上流が返したもの）は確かめていない。

## 手動の手順: 読み取り専用の拡張機能のフォルダ

目的: 拡張機能のフォルダを root 所有・書き込み不可にしても、Claude Code の拡張機能が動くかを確かめる（申し送りの「Claude Code の本体の固定」の前提）。拡張機能は起動時に自分のフォルダへ V8 のコードキャッシュ（`extension.*.compiled`）を書くので、その書き込みが失敗しても動くかも見る。

1. `./p7-manual.sh prepare`（キャッシュを消し、フォルダを root 所有・書き込み不可にする）
2. ブラウザで <http://localhost:8443> を開き、alice / `alice-p4-pass` でログインする（検証専用のダミー）。開いていれば再読み込みする。
3. コマンドパレット（F1）で `Developer: Reload Window` を実行する（拡張機能を起動し直す）。
4. Claude Code の拡張のパネルを開き、「1+1 は？ 数字だけ答えてください。」と頼む。応答と、エラーの通知が出たかを記録する。
5. `./p7-manual.sh collect`（記録を集める）、`./p7-manual.sh restore`（元に戻す）

### 結果（2026-12-16、`results/manual-ro-ext-20261216T052001Z`）

- 拡張機能のパネルで応答が返り、エラーの通知もなかった（利用者の確認）。
- 拡張機能はラッパー経由で Box の中の Claude Code を起動し（wrapper.log の `start`）、llm-gateway に `/v1/messages` 200 が 2 件記録された。
- キャッシュ（`extension.*.compiled`）は作り直されず、書き込みの失敗による不具合は出なかった。ログで拾った 1 件は準備の前（04:42）の行で、書き込みの失敗ではない。
- 判定: 合格。拡張機能のフォルダを読み取り専用にしても動く。キャッシュがない分の起動の遅れは測っていない。
- 確認の後、`restore` でフォルダを dev 所有に戻した。

## 残存リスクの棚卸と対策（2026-12-16）

`./p7-risk.sh` で確かめる（R-A〜R-G。途中で identity からログアウトし、最後にログインし直す）。判定と対策の詳細は計画書（docs/verification-plan.md）の P7 の「残存リスクの棚卸」。

- R-C（ほかのコンテナから run トークンを得られる）: `p7-user` のネットワークで解消（`risk-20261216T060202Z`）。
- R-F（llm-gateway に CA の秘密鍵）: 証明書と鍵だけをマウントして解消。
- D16: `no-new-privileges:true`、setuid のプログラム 0 個。
- D15: `./p7-manual.sh prepare-d15` で `runOn: folderOpen` のタスクを置き、IDE でフォルダを開いても確認が出ずタスクが実行されないことを確かめた（利用者の確認。`collect-d15` で実行の跡なし）。
- 対策の後、`p7-run.sh` の P7-1〜P7-8 はすべて合格（`20261216T060247Z`、P7-6 と P7-8 は `20261216T064143Z`）。ide のコンテナを作り直すと、組織の managed settings の承認画面が再び出るので、IDE の端末で開発者が承認してから試験する。
- 残る: R-G（ログアウトの後も LLM 用の run トークンが最大 10 時間使える）、ide の Box の外のプロセスが run トークンを得られること、P5-3（R-B）。
