# P0 環境の成立：手順と結果

- 実施日：2026-12-15
- 計画書：[../../docs/verification-plan.md](../../docs/verification-plan.md) の P0
- 判定：**Go**（P0-1〜P0-3 すべて合格）

## 試験した版

| 対象 | 版 |
| --- | --- |
| Strands Box | 0.4.1（GitHub Release。SHA256SUMS.txt で検証） |
| Claude Code | 2.1.345（コンテナ。npm で版を固定して導入）。初回は 2.1.296 で試験したが、組織の最低版に満たず差し替えた（後述） |
| Docker Engine | 29.3.0（WSL2 上の Ubuntu 24.04、cgroup v2、AppArmor は無効） |
| カーネル | 6.18.40.1-microsoft-standard-WSL2（x86_64） |
| ベースイメージ | node:24-bookworm-slim |

## ファイル

| ファイル | 内容 |
| --- | --- |
| `Dockerfile.workspace` | workspace イメージ。Box と Claude Code を入れ、非 root の `dev` ユーザー（sudo なし）で動かす。プロファイル `claude-sub` を作成済み |
| `compose.yaml` | `ws-box`（目標の構成）と `ws-default`（比較用。`--profile compare` で起動） |
| `seccomp/box.json` | Docker 既定の seccomp プロファイルに4つの syscall を許可したもの |
| `seccomp/docker-default.json` | 元にした Docker 既定のプロファイル（moby/profiles の main。差分を確認できるように残す） |
| `box-install.sh` | 内容を確認したうえで使った、Box の公式インストーラー（sha256 344d82f2…c4c2） |
| `sample-project/` | `/workspace` にマウントする試験用のプロジェクト |

## 使い方

```sh
cd verification/p0
docker compose up -d --build ws-box
docker exec -it -e CLAUDE_CODE_OAUTH_TOKEN=<setup-token> box-p0-box box run claude-sub
docker compose down
```

## 結果

### P0-1 Box をホスト（WSL2）で直接起動できるか：合格

- `~/.local/bin/box` に導入した。インストーラーには `BOX_NO_MODIFY_PATH=1` を指定し、rc ファイルは変更していない。
- `box telemetry off` で Box の利用統計の送信を止めた。既定では telemetry.strandsagents.com へ送られる。
- `box run claude-sub -- --version` が sandbox の中で動き、`2.1.296 (Claude Code)` が表示された。
- WSL2 では、ユーザー namespace を作るための追加設定は要らなかった。

### P0-2 Box をコンテナの中で起動できるか：合格（seccomp の調整が必要）

| 構成 | 結果 |
| --- | --- |
| Docker の既定の設定 | **失敗**。`H0401 ... this identity may not create a user namespace` |
| seccomp と `/proc` のマスクを両方外す | 成功（原因の切り分け用。常用しない） |
| **Docker 既定の seccomp ＋ `unshare`、`mount`、`umount2`、`pivot_root` を許可**（`/proc` はマスクしたまま） | **成功（採用）** |

1つずつ外して確かめた結果（`/proc` のマスクは外した状態で試験）:

| 外した syscall | 結果 |
| --- | --- |
| `unshare` | H0401（ユーザー namespace を作れない） |
| `mount` | H0501 `making the mount tree private: Operation not permitted` |
| `umount2` | H0501 `detaching the old root: Operation not permitted` |
| `pivot_root` | H0501 `pivot_root into the view: Operation not permitted` |
| `setns` | 影響なし（不要） |
| `/proc` のマスクを外す設定（`systempaths=unconfined`） | 影響なし（不要） |

`clone` と `clone3` は、Docker 既定の条件付きのルールのままで足りた。namespace を作るフラグは、`clone` ではなく `unshare` から使われていると推定される。

privileged もケーパビリティの追加も使っていない。

### P0-3 コンテナの中の Box で Claude Code が起動するか：合格

- `box run claude-sub -- --version`：起動した。
- `box run claude-sub -- -p "say hi"` をダミーのトークンで実行した：Anthropic から `401 OAuth access token is invalid` が返った。つまり Box が差し込んだ値が api.anthropic.com まで届いている。
- `box runs history` に、`net:connect api.anthropic.com:443` と `http:request .../v1/messages` などが、`route_anthropic-subscription_*` ルールによる permit として記録された。
- ダミーのトークンの値は、`~/.strands` 以下のどのファイルにも残っていなかった（P1-5 の前倒し確認）。

## 計画書の要確認事項への回答

- **Q1、Q2：解決。** Box 0.4.1 に同梱の `@box/claude-subscription` pack は、次のように動く。
  - `env://CLAUDE_CODE_OAUTH_TOKEN` を、api.anthropic.com 宛ての通信にだけ差し込む。
  - エージェントには `sk-ant-oat01-` で始まる偽の値を渡す。
  - `secret.inject = "always"` のため、偽の値を含まないリクエストにも本物のトークンを付ける。Box はこれに警告 B0602 を出す。
- **Q3：解決。** 必要な調整は上の4つの syscall の許可だけ。

## 実際の setup-token での初回実行（2026-12-15、利用者が実施）

- 結果：**モデル呼び出しまで到達しなかった。** 記録に `/v1/messages` が一度もない。
- 認証は成功していた。組織の server-managed settings（`remote-settings.json`）と `policy-limits.json` が Box の中に保存されていた。これは認証が通ったときにだけ取得されるファイルである。
- 原因：組織の server-managed settings に `requiredMinimumVersion: 2.1.321` があり、固定していた Claude Code 2.1.296 はこれより古い。そのため起動が拒否されたと判断した。この設定は `forceRemoteSettingsRefresh: true` でもある。
- あわせて記録された拒否：`platform.claude.com:443` と `raw.githubusercontent.com:443` への `net:connect` が `<default-deny>` で拒否された。版の更新や案内のための通信と推定され【要確認】、Box の既定で拒否する動作が働いた実例になった。
- 対処：Claude Code を 2.1.345（npm の stable）に上げてイメージを作り直した。
- 気づき：
  - 組織の server-managed settings（最低版、`availableModels`、managed hooks など）は、Box の中の Claude Code にも適用される。
  - このため、イメージの Claude Code の版は組織の最低版に追従させる必要がある。
  - 組織の managed hook（PostToolUse）も Box の中で動くので、P2 でその挙動を確かめる。
- fail-safe の実例：トークンを渡さずに `box run` すると、Box は `B0104 credential variable CLAUDE_CODE_OAUTH_TOKEN is not set` を出して起動を拒否する。

## 実際の setup-token での実行（2回目以降、2026-12-15）

| 実行 | 結果 |
| --- | --- |
| Claude Code 2.1.345、onboarding は未完了 | 失敗。`Failed to connect to platform.claude.com: ERR_PROXY_TUNNEL`。onboarding 中の接続確認が Box の default-deny で拒否された。1回目の失敗も、同じ拒否が記録されていた |
| onboarding を完了済みにしたイメージ（`~/.claude.json` に `hasCompletedOnboarding`） | **成功**。利用者がフォルダの信頼を承認し、対話が成立した |

成功した実行（b-c1f2fadf96ba2a33）の記録:

- permit：`http:request api.anthropic.com/v1/messages`（モデル呼び出し）。ほかに `/api/claude_code/settings`、`/api/event_logging/v2/batch` など。
- deny（`<default-deny>`）：
  - `raw.githubusercontent.com`
  - `downloads.claude.ai`（更新の確認と推定）
  - `http-intake.logs.us5.datadoghq.com`（Claude Code のエラー送信と推定）
  - これらは拒否されたが、起動と対話には影響しなかった。
- `platform.claude.com` への接続は発生しなかった（onboarding を完了済みにしたことの効果）。

組織の server-managed settings の値（計画書 Q7）:

| 設定 | 値 | D7 の置き換え統制としての評価 |
| --- | --- | --- |
| `allowManagedHooksOnly` | `true` | 効いている |
| `enableAllProjectMcpServers` | `false` | 効いている |
| `allowedMcpServers` | 31 件 | 許可リストとして効いている |
| `allowManagedPermissionRulesOnly` | 未設定 | **不足**。リポジトリの `permissions.allow` が効く余地がある |
| `allowManagedMcpServersOnly` | 未設定 | `allowedMcpServers` で代替されている |
| `permissions.disableBypassPermissionsMode` | `"disable"` | 効いている |

## P1 に持ち越す事項と気づき

- **`inject = "always"` の影響：** Box の中のどのプロセスでも、api.anthropic.com に送れば本物のトークンが付く。エージェントがトークンの値を読めなくても、サブスクリプションをモデル以外の用途に使うことはできる。宛先は api.anthropic.com に限られるので、外部への流出にはならない。P1 で残存リスクとして評価する。
- **Claude Code 自身の通信：** モデル呼び出しのほかに、Claude Code は api.anthropic.com の `/api/event_logging/v2/batch`、`/api/claude_code/settings`、`/mcp-registry/v0/servers` などとも通信する。要件に応じて、Claude Code 側の設定（`DISABLE_TELEMETRY` など）で絞るかを P2 で検討する。
- **OTel の送信先：** `@box/claude` pack は Claude Code の OTel 出力（`OTEL_*_EXPORTER=otlp`）を有効にする。送り先は Box のローカルのはずだが【要確認】、P1-5 で確かめる。
- **拒否の記録：** 今回は拒否（deny）の記録を発生させていない。P2 で、実際のトークンを使ってエージェントに操作させて確かめる。
