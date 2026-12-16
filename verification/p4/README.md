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

## 結果（2026-12-15。計画書から移した）

試験した版: Box 0.4.1、Claude Code 2.1.345、Keycloak 26.8.2、oauth2-proxy 7.12.0、Python の MCP SDK 1.30.0（PyJWT 2.15.1）、aiohttp 3.14.5。証拠は `results/20261215T053141Z/`（git の管理外）にある。試験は自動試験（`p4-run.sh`）で行い、ブラウザでの承認とログインは、検証用のダミーの利用者（alice、bob）でスクリプトが代わりに行った。

実装した構成（計画時の構成から変えた点）:

- Box の中の `localhost` は Box 自身を指すため、Box の中の Claude Code から、コンテナの `127.0.0.1` にあるプロキシへは直接届かなかった（ECONNREFUSED）。名前で指定した URL（例: `http://mcp-hub:9100`）は、組織の `allowedMcpServers` で黙って除外された。
- そのため、MCP の URL を `http://localhost:9100/<名前>/mcp` とした。プラットフォームの Agent pack が Box の中に中継を立て、中継が Box のゲートウェイ経由で `host.box.internal:9100` へ送る。ゲートウェイがこれを、コンテナの `127.0.0.1:9100` で待ち受ける mcp-hub につなぐ。
- MCP の設定は `/etc/claude-code/managed-mcp.json`（root 所有）で配った。Claude Code は `source: enterprise` として読み込んだ。
- Box のプロファイルに `[mcp.sample]`（宛先 `host.box.internal:9100`）を書くと、Box が MCP のメソッドとツールの単位で記録し、判定するようになった（`mcp:call sample/whoami` など）。

| ID | 判定 | 結果 |
| --- | --- | --- |
| P4-1 | 合格 | 未認証では Keycloak のログインへ 302 で転送された。alice は code-server まで入れた。oauth2-proxy の許可リストにない bob は、Keycloak での認証には成功したが 403 になった。code-server のポートはホストに公開されていない |
| P4-2 | 合格 | mcp-hub が device authorization grant で subject token を取得し、メモリにだけ保持した。持ち主でない bob のトークンは「not the owner」で拒否した。開発者の操作は、IDE の端末で `mcp-login` を実行し、ブラウザで承認することだけ |
| P4-3 | 合格（`act` はなし） | 交換後のトークンは、`aud=sample-mcp`、`sub`=alice、`azp=ws-alice`、`exp` が 180 秒以内だった。`act` は出なかった（Q5）。トークンには subject token と同じ `sid` が入る |
| P4-4 | 合格 | Box の中の Claude Code が `whoami` を呼べ、alice と ws-alice が返った（Q6）。sample-mcp-server のログに accept が残った。mcp-hub のログでは、エージェントは `Authorization` を送っていなかった。Box の記録に `mcp:call sample/initialize`、`sample/tools/list` などが残った。`act` がないので、サーバーのログには `sub` と `azp` が残る |
| P4-5 | 合格 | sample-mcp-server に直接送ると、すべて 401 になった。トークンなし、`aud` 違い（`other-api`）、交換前の subject token（`aud` がない）、期限切れ。正しいトークンの対照は 200 |
| P4-6 | 合格 | Box の中から、mcp-hub の管理用ポート（`host.box.internal:9101`）、sample-mcp-server、Keycloak への接続を試させると、Box がすべて拒否した。Box の保存領域とワークスペースに、Keycloak が発行した JWT は 0 件だった。JWT の形をした文字列が 1 件あったが、これは Claude Code の組織ポリシーの署名ファイル（`policy-limits.json.signature.json`）だった |
| P4-7 | 合格 | Keycloak の管理 API で alice のセッションを失効させると、**直後の交換が失敗した**（`invalid_request: Invalid token`）。その後、mcp-hub の refresh が `Session not active` で失敗し、ログアウトした状態になった。交換の時にセッションの有効性を確かめていると見ている【推論：実測による。文書には記載がない】。交換済みのトークンは、`exp`（180 秒以内）まで sample-mcp-server に受け入れられうる【推論：sample-mcp-server はローカルで JWT を検証するだけで、失効を問い合わせないため】 |

P4 で分かったこと:

- 対話で初めて起動したとき、組織の managed settings（hooks）を承認するダイアログが出た。P3 のブラウザでの確認（手順 4 の M9）で、端末の `claude` の初回に「確認が出た」と報告されたものも、このダイアログだったと見ている【推論】。未使用のフォルダでラッパー経由では、信頼の確認が出ないことを確かめているため（P3-6）。
- Box の `[mcp.<名前>]` は宛先を `host:port` で指定する。MCP サーバーを増やすときは、すべてを mcp-hub の 1 つのポートに集め、mcp-hub がパスで振り分ける。同じ宛先に複数の `[mcp.<名前>]` を書いたとき、Box がサーバーを区別して記録できるかは確かめていない【要確認】。
- workspace コンテナを作り直すと、ネットワークを共有する mcp-hub も作り直す必要があり、mcp-hub のログイン状態は消える（開発者は `mcp-login` をやり直す）。
- P4-3b（tech preview の delegation で `act` を出す）は行っていない。
