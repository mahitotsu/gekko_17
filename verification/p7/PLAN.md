# 計画: P7 — LLM 用と MCP 用の gateway、identity を別プロセスに分けた構成

## Context

- 依頼: LLM の呼び出しも、MCP と同じように一元管理の gateway を経由させる。AWS の AgentCore Gateway（LLM 用と MCP 用の 2 つ）と AgentCore Identity の形をローカル検証に合わせて作る。方針は次の 2 つ。
  - identity、credential、token は、gateway のように別プロセスに持たせ、AI から分離する。
  - Strands Box の主目的は、AI のファイルの読み込みと外部通信の統制とする。
- 今の構成: setup-token は ide コンテナのファイルにあり、ラッパーが `box run` に渡して Box（`@box/claude-subscription`）が差し込む。MCP は mcp-hub（ide とネットワークを共有するサイドカー）が subject token を持ち、トークン交換して付ける。
- 利用者の回答（2026-12-16）:
  - LLM の経路は「透過型」にする。
  - AI から gateway への認証は「run ごとの gateway トークン」にする。
  - 順序は、P6 を先に終えてから、この構成を P7 として作る。

## 目的と範囲

- やること:
  - `verification/p7/` に identity、llm-gateway、mcp-gateway を作り、Box の役割を「ファイルと外部通信の統制」に絞った構成を動かす。
  - トークンの分離、統制、開発体験を試験する。
  - P6-4 で見つけた `/exit` の待ちは、mcp-gateway を作るときに直す。
- やらないこと:
  - AWS（AgentCore）への構築。対応関係を記録するだけにする。
  - EKS、本番の IdP。
  - P5-3 の止め方の試験（決定済みの進め方は P7 の後）。

## 構成（推奨案）

```
[Box の中] Claude Code ── CLAUDE_CODE_OAUTH_TOKEN = run トークン（見える。gateway にだけ使える）
   │ api.anthropic.com:443（Box が許可。ide の DNS が llm-gateway に向ける）
   │ MCP: 中継（agent-launch.js）が run トークンを付けて mcp-gateway:9100 へ
   ▼
[llm-gateway] TLS を終端（私設 CA の api.anthropic.com 証明書）→ run トークンを identity で確かめる
   → Authorization を本物の setup-token に差し替え → egress-proxy 経由で本物の api.anthropic.com へ（SSE を素通し）
[mcp-gateway] target の登録簿（名前 → URL、aud、scope）→ run トークンを確かめる
   → identity から交換済みのトークンをもらって付ける → sample-mcp
[identity] 資格情報の保管庫（setup-token、Keycloak のクライアントの秘密、利用者の subject token）
   ・利用者のログイン（device flow。mcp-hub から移す）・run トークンの発行、確認、失効・トークン交換（RFC 8693）
   ・gateway からの要求は、gateway ごとの workload の秘密で認証する
```

| 部品 | AWS での対応 | 違い |
| --- | --- | --- |
| identity | AgentCore Identity（API key の credential provider、OAuth2 の credential provider、user federation） | ローカルは 1 プロセスの自作 |
| llm-gateway | AgentCore Gateway の inference target（anthropic connector、outbound は API_KEY） | AgentCore は base URL を変える方式。透過型ではない（下の「異論」の 2） |
| mcp-gateway | AgentCore Gateway の MCP target | 同じ形 |
| run トークン | Gateway の inbound authorizer（CUSTOM_JWT） | ローカルは不透明なトークンを identity に問い合わせる（失効を即時にするため） |

- setup-token のボリュームは identity にだけ付け、ide コンテナからは外す。
- mcp-gateway と llm-gateway は、ide とネットワークを共有せず、別のコンテナにする。
- Box の profile から `@box/claude-subscription`（トークンの差し込み）を外す。Box は許可した宛先への通信と、ファイルの統制だけを担う。
- ラッパーは `exec` をやめる。起動時に identity から run トークンをもらい、終了時に失効させる。

## 異論・指摘（依頼への意見）

1. **AI からトークンを隠すことは、今の Box の差し込みですでにできている（P1 で確認済み）。** gateway に移して得られるのは、主に次のことで、AI からの隔離が強くなるわけではない。
   - 一元管理（ローテーション、利用者ごとの監査、利用量の把握）
   - 開発者の側のプロセスから setup-token が読めなくなる（P5-3 の経路でトークンが盗まれなくなる）
   - Box の pack の機能に依存しない

   代わりに、Box の中に「見える run トークン」が新しく入る。価値が低い（gateway にだけ使え、短命で、失効できる）ことで受け入れる。
2. **本番の AgentCore の inference target は base URL を変える方式**（`/inference` に `ANTHROPIC_BASE_URL` を向ける）。Claude Code は、既定以外の base URL では組織の server-managed settings を取得しない【確認済み：code.claude.com server-managed-settings、llm-gateway】。
   - 本番では「組織の設定をファイルの managed settings で配る」か「透過型の gateway を自前で持つ」かを選ぶ必要がある。後続フェーズへの申し送りにする。
   - inference target が outbound に subscription の OAuth トークンを使えるかは、文書にない【要確認】。
3. **gateway を 2 つに分けることには賛成。** AgentCore では 1 つの gateway に MCP と inference の target を混在できる【確認済み：AgentCore core concepts】。ただし、分けると次の点で利点がある。
   - 入口の認証と、止まったときの影響範囲を分けられる
   - LLM の SSE と MCP の SSE で、異なるタイムアウトを持てる
4. **残る経路:** Box の外で実行される仕込まれたコード（P5-3）は、開発者のセッションで identity から run トークンをもらえる。そのため、開発者として gateway を使える。setup-token は盗めなくなるが、利用はできる。区別する手段はなく、受け入れるリスクとして記録する。
5. 少しの追加の遅延と、gateway が止まったときに LLM も止まる依存が増える。P6-3 ① を新しい構成で測り直して記録する。

## この計画の承認で決定とするもの（決定事項の変更）

承認されたら、計画書に決定として記録する。

- D2 を変更する: setup-token は identity が保管し、llm-gateway が差し込む（Box では差し込まない）。
- D6 を変更する: 開発者は setup-token を読めなくなる（ide コンテナに置かない）。
- D8 は廃止する（`inject = "always"` を使わなくなるため）。
- D5 を拡張する: MCP の交換済みトークンは引き続き AI から見えない。AI が持つのは run トークンだけ。

## 実現性の試験の結果（2026-12-16）と計画の変更

方針（2026-12-16、利用者）: Box でできることでも、Box の外に解決策があればそちらに回す（Box の設定の複雑化と、変更時の影響確認の負荷を避ける）。

| ID | 結果 | 確度 |
| --- | --- | --- |
| F1 | 成り立つ。ide の DNS で api.anthropic.com を試験用のサーバー（私設 CA の api.anthropic.com 証明書）に向けると、Box はシステムの信頼ストア（`/etc/ssl/certs`）の私設 CA で上流の TLS を検証し、要求を送った（`note[B0204]: the egress gateway also trusts 149 root certificates from this host's trust store`）。Host は `api.anthropic.com` のまま、すべてのパス（`/v1/messages`、`/api/claude_code/settings`、`policy_limits`、`bootstrap`、`event_logging` など）が届いた | 確認済み |
| F2 | 成り立つ。プラットフォームの Agent pack の `[env]` に `CLAUDE_CODE_OAUTH_TOKEN = { from = "env:<変数>" }` を書くと、run トークンがそのまま Box の中に渡り、`Authorization: Bearer <run トークン>` で届いた。Box の資格情報の機能（route の `secret`）は使わない | 確認済み |
| F3 | 成り立たない（plain http の場合）。Box の `[mcp.*]` の宛先を別のコンテナ（`10.205.5.50:8080`）にすると、`net:connect` は許可されたが、plain http の要求は届かなかった。Box は plain http を `host.box.internal` にしか送らない【確認済み：Box docs/user/egress.md】 | 確認済み |

補足:
- Box の egress の `backends`（route の転送先を指定する機能）でも llm-gateway に送れることを確かめた。ただし Host が書き換わり、Authorization が外れた。上の方針により採らない。
- Claude Code は一部のパス（`/api/directory/server-urls`、`/api/event_logging/v2/batch`）を Authorization なしで送る。変更前は Box がこれにも本物のトークンを付けていた（`inject = "always"`）。

計画の変更（利用者の承認待ち）:
1. **mcp-gateway は、今の mcp-hub と同じく ide とネットワークを共有するサイドカー（`127.0.0.1:9100`）にする。** Box の `[mcp.sample]`（`host.box.internal:9100`）と中継の宛先は変えない。中継は run トークンのヘッダを付けるだけにする。資格情報は、別のコンテナの identity が持つ。ide の中の Box の外のプロセスからも 9100 に届くが、run トークンがなければ拒否する。
2. **llm-gateway は、Authorization のない要求を、決めたパスだけ（`/api/directory/server-urls`、`/api/event_logging/*`、`/api/web/domain_info`）トークンを付けずに転送し、ほかは 401 で拒否する。** 本物の setup-token は、run トークンを確かめた要求にだけ付ける。
3. Box の profile の変更は、`@box/claude-subscription` を外し、トークンなしの route（`[egress.anthropic] destinations = ["api.anthropic.com"]`）を足すことだけにする。

## 計画の変更 2: run トークンを IdP の JWT にする（2026-12-16、利用者が承認）

目的: AgentCore Gateway の inbound（CUSTOM_JWT）と、MCP の target の outbound（OAuth token exchange、on-behalf-of）に、そのまま対応させる。

- run トークンは、Keycloak（本番は組織の IdP）が発行する JWT にする。identity が、開発者の device login のセッション（subject token）から token exchange で、`aud=llm-gateway` と `aud=mcp-gateway` の 2 つを発行する。寿命は 10 時間。
- gateway は JWT を Keycloak の JWKS で検証する（`iss`、`aud`、`exp`）。identity への問い合わせはしない。
- mcp-gateway は、受け取った JWT（`aud=mcp-gateway`）を subject にして、identity に交換を頼む。identity は mcp-gateway の client の資格情報で `aud=sample-mcp`（寿命 180 秒）に交換する（AgentCore Identity の OAuth2 credential provider の on-behalf-of に対応）。sample-mcp が許す `azp` は `mcp-gateway` にする。
- llm-gateway は、setup-token を identity の API key の保管庫からもらう（AgentCore Identity の API key credential provider に対応）。
- 変わること:
  - JWT は即時には失効できない。寿命で抑える。ラッパーは終了時の失効をしない。
  - Claude Code を使う前に、開発者は毎日 1 回 device login（`box-login`。今の `mcp-login` と同じ操作）をする。ログインしていなければ、ラッパーは起動しない（fail closed）。
- AWS への対応: mcp-gateway と identity と run トークンは、AgentCore Gateway（MCP target）、AgentCore Identity、組織の IdP に対応する。llm-gateway（透過型）は、AgentCore の inference target に素直には移せない（base URL の変更で組織の server-managed settings が届かなくなる。inference target の outbound は API key と IAM だけ）。本番の形（自前の透過型 gateway か、Bedrock や API key に変えて inference target にするか）は、後続フェーズの判断事項として申し送る。

## 手順と変更するファイル

0. **P6 を先に終える**（承認済みの `verification/p6/PLAN.md` のとおり）。
1. **実現性の試験（30〜45 分。だめなら止めて相談する）**
   - F1: Box の上流の TLS が、コンテナに入れた私設 CA を信頼するか。DNS で api.anthropic.com を試験用のサーバーに向けて確かめる。だめなら、透過型は成り立たない。そのときは ANTHROPIC_BASE_URL 型にするかを相談する。
   - F2: `@box/claude-subscription` を外したとき、`CLAUDE_CODE_OAUTH_TOKEN` が Box の中にそのまま渡るか。
   - F3: Box の `[mcp.*]` の宛先を、`host.box.internal` 以外（`mcp-gateway:9100`）にできるか。
2. **identity**（`verification/p7/identity/identity.py`、Dockerfile）
   - `verification/p4/hub/hub.py` の device flow のログイン、`exchange()`、`claims()` を移す。
   - run トークンの API を足す（発行、確認、失効）。
   - gateway 向けの API を足す（setup-token の取得、交換済みトークンの取得）。どちらも workload の秘密で認証する。
3. **mcp-gateway**（`verification/p7/mcp-gateway/`）
   - `hub.py` の `mcp_proxy` を元にする。
   - target の登録簿を JSON の設定で持つ。
   - run トークンを確かめ、資格情報は identity からもらう。
   - `/exit` の待ちを直す（`web.AppRunner(..., handler_cancellation=True)`）。
4. **llm-gateway**（`verification/p7/llm-gateway/`）
   - aiohttp の逆プロキシとして作る。TLS を終端する（証明書は起動時に私設 CA で作る）。
   - Authorization を差し替える。`anthropic-*` のヘッダと本文は変えずに素通しする（SSE も素通し）。
   - 上流へは egress-proxy に SNI api.anthropic.com で接続する。
   - 利用者ごとの監査ログを出す（パス、モデル、状態）。
5. **ide と Box**（`verification/p7/box/`。`p4/box/Dockerfile.ide`、`agent-launch.js`、`box-claude`、`profile.toml` を元にする）
   - 私設 CA を信頼させる。
   - profile から subscription の pack を外し、MCP の宛先を変える。
   - 中継が run トークンを付けるようにする。
   - ラッパーが run トークンをもらい、終了時に失効させるようにする。
   - `mcp-login` の先を identity にする。
6. **ネットワーク**（`verification/p7/compose.yaml`、`dns/`、`egress/`。P5 を元にする）
   - ide の DNS は、api.anthropic.com を llm-gateway に、registry.npmjs.org を egress-proxy に答える。
   - api.anthropic.com への出口は llm-gateway だけにする。
7. **自動試験** `verification/p7/p7-run.sh`。`p5-run.sh` の関数、`parse-stream.py`、`p6/pty-exit.py` を使い回す。README.md も作る。
8. 結果を報告する。計画書（P7 の節、決定事項、3 章の構成図、5 章のリスク、6 章の申し送り）は、結果を見て依頼を受けてから更新する。

## 確かめ方（P7 の試験）

| ID | 内容 | 合格基準 |
| --- | --- | --- |
| P7-1 | `claude -p "1+1"` と対話の起動 | 動く。組織の server-managed settings（起動時の表示）が出る |
| P7-2 | setup-token の所在 | ide コンテナ（ファイル、環境変数、`/proc`）と Box の中に、本物の値がない（件数で記録）。identity にだけある |
| P7-3 | 入口の認証 | run トークンがない、偽物、失効済み、期限切れの要求は、両方の gateway が拒否する |
| P7-4 | 経路の強制 | Claude Code の api.anthropic.com への要求（messages、settings、policy_limits、event_logging）がすべて llm-gateway の記録に残る。ide から本物の api.anthropic.com に直接は届かない |
| P7-5 | MCP | ツールの呼び出しが成功する。sample-mcp に `sub=alice`、`aud=sample-mcp` が記録される。交換済みのトークンは Box から見えない |
| P7-6 | `/exit` | hub（identity）にログインした状態で、`pty-exit.py` が数秒以内に終わる（直す前は 281 秒） |
| P7-7 | ストリーミング | 長い応答で、最初のバイトまでの時間が全体の時間より十分短い（バッファされていない） |
| P7-8 | P6-3 ① の測り直し、P5-4 の通信の回帰 | 数値を記録する。P5-4 の拒否が保たれている |

## 所要時間の見込み

- 私の作業: 実現性の試験 30〜45 分、構築 3〜4 時間、試験 1〜2 時間。
- 利用者の作業: 画面の確認 10 分ほど（IDE の拡張で 1 往復の作業をする）。事前に手順と URL を伝える。

## 後続フェーズへの申し送り（2026-12-16 の試験から。決定ではない）

- **Box の外での run トークンの利用（P7-3 で確認）**: Box の外のプロセスは identity から run トークンをもらい、llm-gateway を使える。setup-token は持ち出せない。利用は監査ログで alice のものとして記録される。将来塞ぐ候補:
  - Box の中はダミーの値（placeholder）とし、Box のゲートウェイが外へ出る通信に run トークンを差し込む。Box の中のプロセスがトークンをワークスペースに書き出して外へ渡す経路がなくなる。Box の役割は増える。
  - identity が要求元を Box と区別できるようにする（Box や発行役を別ユーザーで動かし、uid で確かめる等）。今は開発者と同じユーザーのため区別できない。
  - 送信元に縛ったトークン（DPoP、mTLS）、workload attestation（JWT-SVID 等）。
  - いずれでも、Box の外のコードが `box run` を起動して使うことは残る。その利用は Box の統制下に入る。
- **Claude Code の本体の固定**: root 所有の単一の版だけを置き、拡張機能のフォルダを読み取り専用にし、拡張機能の自動更新を止め、パッケージの取得元を許可リスト（例: CodeArtifact）に限る。端末の `claude` を外すかは試験項目が要る。ローカルでは、読み取り専用の拡張機能のフォルダで拡張機能が動くかだけを確かめる（手動の手順。未実施）。
- **llm-gateway の本番の形**: 自前の透過型を持つか、AgentCore の inference target（base URL を変える。outbound は API key か IAM。組織の設定はファイルの managed settings で配る）にするかを決める。
- **Messages API と Bedrock（mantle 経由）のフォールバック**: target の登録で切り替える形を想定。ローカルでは扱わない。
- **MCP のサーバーからの通知**: mcp-gateway は GET を 405 にしているため、サーバーからの通知のストリームは使えない（`/exit` の待ちを避けるため）。通知が要る MCP サーバーを使うときは見直す。
