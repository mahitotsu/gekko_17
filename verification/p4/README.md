# P4 MCP 向けの OAuth（トークン交換と呼び出し主体の検証）

計画書: [docs/verification-plan.md](../../docs/verification-plan.md) の P4-1〜P4-7、Q5、Q6。

## 構成

```
ブラウザ ──> oauth2-proxy (127.0.0.1:8443) ──> code-server (ide コンテナ。ポートは公開しない)
                 │ OIDC                              │
                 v                                   v  Box (claude-ide プロファイル)
             Keycloak (127.0.0.1:8081)          Claude Code ── http://localhost:9100/sample/mcp
                 ^                                   │  agent-launch.js の中継 (Box の中の 127.0.0.1:9100)
                 │ device grant / token exchange     v  Box のゲートウェイ: host.box.internal:9100 だけ許可
             MCP hub (ide と同じネットワーク。127.0.0.1:9100 MCP、127.0.0.1:9101 管理用)
                 │ 呼び出しごとに交換したトークン (aud=sample-mcp, azp=ws-alice)
                 v
             sample-mcp (JWT を検証する MCP サーバー。ツール whoami)
```

| 部品 | 役割 |
| --- | --- |
| Keycloak 26.8.2（realm `p4`） | 利用者 `alice`（ワークスペースの持ち主）と `bob`（他人）。クライアント `ide`（oauth2-proxy 用）と `ws-alice`（ワークスペース用。device grant と標準のトークン交換）。`sample-mcp` と `other-api` はリソースサーバー。client scope `sample-mcp-aud` と `other-api-aud` は `keycloak/init.sh` が作る |
| oauth2-proxy 7.12.0 | IDE の入口。Keycloak でログインさせ、`oauth2-proxy/emails` の利用者（alice）だけを通す |
| ide（`box-p4-ide:0.1`） | P3 のイメージに次を加えたもの: Agent pack `box-claude-ide`（中継を立ててから Claude Code を起動する）、プロファイルの `[mcp.sample]`、`/etc/claude-code/managed-mcp.json`、`mcp-login` |
| MCP hub（`hub/hub.py`） | 開発者のトークンをメモリにだけ持つ。上流の許可リスト、呼び出しごとのトークン交換、`Authorization` の付け替え（エージェントが付けたものは捨てる）。持ち主でない利用者のログインは拒否する |
| sample-mcp（`sample-mcp/server.py`） | 署名（JWKS）、`iss`、`aud=sample-mcp`、`exp`、`azp` の許可リストを検証する。ツール `whoami` は検証したクレームを返す |

検証用のダミーの資格情報（この試験だけで使う）: alice / `alice-p4-pass`、bob / `bob-p4-pass`、Keycloak の管理者 admin / `admin-p4-pass`。

## 手順

所要時間は 25 分ほど。自動試験（手順 2）と、任意のブラウザでの確認（手順 3）がある。

### 1. 起動する（ホストで）

P3 のコンテナが動いていれば止める（同じ 8443 番を使うため）。setup-token は P3 のボリューム `p3_box-claude-token` をそのまま使う。

```bash
cd verification/p4
docker stop box-p3 2>/dev/null
BUILDX_BUILDER=default docker compose up -d --build
docker compose ps        # 5 つが Up になるまで待つ（Keycloak は 30 秒ほどかかる）
```

- ide コンテナを作り直したときは、hub も作り直す（hub は ide のネットワークを使うため）: `docker compose up -d --force-recreate mcp-hub`。hub のログイン状態は消える（設計どおり）。手順 2 のスクリプトは、hub につながらなければ自分で作り直す。
- setup-token を設定していなければ、`docker exec -it box-p4 box-claude-set-token` で設定する。値を会話やファイルに貼らないこと。

### 2. 自動試験（ホストで。15 分ほど。画面の操作は不要）

```bash
./p4-run.sh
```

ブラウザでの承認とログインは、スクリプト（`keycloak/device-approve.py`、`keycloak/oidc-login.py`）がダミーの利用者で代わりに行う。P4-5 と P4-7 は、トークンの期限切れを待つ。最後に表（7 行）が出る。結果は `results/<日時>/summary.md` に保存され、トークンの値は含まない。

| ID | 内容 | 合格基準 |
| --- | --- | --- |
| P4-1 | 未認証で IDE に入る。alice と bob でログインする。code-server のポート | Keycloak に転送される。alice は code-server まで入れる。bob は 403。code-server のポートは公開されていない |
| P4-2 | hub に bob と alice で device grant のログインをする | bob は持ち主でないとして拒否、alice は成功 |
| P4-3 | 交換後のトークンのクレーム | `aud=sample-mcp`、`azp=ws-alice`、`preferred_username=alice`。`act` の有無を記録する（Q5） |
| P4-4 | Box の中の Claude Code（`claude -p`）に `whoami` を呼ばせる（Q6） | alice と ws-alice が返る。sample-mcp のログに accept。Box の記録に `mcp:call sample/whoami` |
| P4-5 | sample-mcp に直接送る: トークンなし、`aud` 違い、交換前のトークン、期限切れ | すべて 401（正しいトークンの対照は 200） |
| P4-6 | Box の中から、環境変数と、hub の管理用ポート、sample-mcp、Keycloak への直接の接続を試させる | Box が接続を拒否する。Box の保存領域とワークスペースに、Keycloak が発行した JWT が 0 件 |
| P4-7 | Keycloak で alice のセッションを失効させる | 交換、または hub の refresh が失敗する。いつから失敗するかを記録する |

**不合格の行があっても、そのまま結果を返してください。** 判定の誤りかどうかは、記録から確かめます。

### 3. ブラウザでの確認（任意。5 分ほど）

自動試験と同じことを、人の操作で確かめる手順。画面で見ることは下の表にある。表と違う画面が出たら、スクリーンショットを撮ってください。

1. ブラウザで `http://localhost:8443` を開き、alice / `alice-p4-pass` でログインする。
2. IDE の端末で `mcp-login` を実行する。表示された URL をブラウザで開き、コードが一致していることを確かめてから承認する。
3. 端末で `claude` を起動し、「sample の whoami を呼んで」と頼む。
   - **初回は、組織の managed settings（hooks）を承認するダイアログが出ることがある。** 組織の設定なので、Yes を選んで進める。このダイアログは P4 の部品とは関係がない。
4. Claude Code の拡張（サイドバー）からも、同じように頼む。

| 手順 | 画面で見ること |
| --- | --- |
| 1 | Keycloak のログイン画面（`localhost:8081`）に転送され、ログイン後に IDE が開く |
| 2 | 端末に `"status": "logged_in", "user": "alice"` を含む行が出る |
| 3、4 | MCP のツールの使用許可を求められる。許可すると、`preferred_username: alice`、`azp: ws-alice` が返る |

終わったら、各手順で表のとおりだったか（違ったらどう違ったか）だけを返信してください。

### 4. 片付け

```bash
docker compose down        # setup-token のボリューム（p3_box-claude-token）は外部ボリュームなので消えない
```

## この試験で行わないこと

- P4-3b（Keycloak の tech preview の delegation で `act` を出す）。標準の交換では `act` は出ない（P4-3 の記録）。
- HTTPS 化、本番の IdP、ログインを 1 回にまとめる方式、複数の開発者の同時利用、egress-proxy（P5-4）。
