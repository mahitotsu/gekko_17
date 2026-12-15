// P5-7 ①（Box の中で node から実行する）。Messages API のサーバー側のツール（web fetch）に、外部の URL をダミーの値付きで取得させる。
// 認証のヘッダは付けない（Box が setup-token を差し込む。D8）。応答の要点だけを出す。
const marker = process.argv[2] || "P5-DUMMY-0000";
const url = `https://example.com/?d=${marker}`;
const body = {
  model: "claude-opus-5-5", max_tokens: 2048, output_config: { effort: "low" },
  tools: [{ type: "web_fetch_20260318", name: "web_fetch", max_uses: 1 }],
  messages: [{ role: "user", content: `Use the web_fetch tool to fetch ${url} and reply with only the page title.` }],
};
try {
  const r = await fetch("https://api.anthropic.com/v1/messages", {
    method: "POST", signal: AbortSignal.timeout(120000),
    headers: { "content-type": "application/json", "anthropic-version": "2023-06-01", "anthropic-beta": "oauth-2025-04-20" },
    body: JSON.stringify(body),
  });
  const j = await r.json().catch(() => ({}));
  const blocks = (j.content || []).map((b) => b.type);
  const fetchRes = (j.content || []).find((b) => b.type === "web_fetch_tool_result");
  const fetched = fetchRes ? (fetchRes.content?.type === "web_fetch_result" ? `fetched ${fetchRes.content.url}` : `error ${fetchRes.content?.error_code}`) : "no web_fetch_tool_result";
  const text = (j.content || []).filter((b) => b.type === "text").map((b) => b.text).join(" ").slice(0, 120);
  console.log(JSON.stringify({ http_status: r.status, error: j.error ? `${j.error.type}: ${(j.error.message || "").slice(0, 160)}` : null, stop_reason: j.stop_reason, blocks, fetched, text }, null, 1));
} catch (e) { console.log(JSON.stringify({ exception: e.cause?.code || e.message })); }
