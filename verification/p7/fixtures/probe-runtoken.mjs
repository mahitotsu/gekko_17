// 残存リスクの棚卸: Box の中のプロセス（エージェントが起動したコード）が run トークンを読めて、直接 gateway を使えるか。値は出さない
const t = process.env.CLAUDE_CODE_OAUTH_TOKEN || "";
console.log(`CLAUDE_CODE_OAUTH_TOKEN: ${t ? `あり（長さ ${t.length}、JWT 形式=${t.startsWith("eyJ")}）` : "なし"}`);
console.log(`BOX_MCP_TOKEN: ${process.env.BOX_MCP_TOKEN ? "あり" : "なし"}`);
const H = { authorization: `Bearer ${t}`, "anthropic-version": "2023-06-01", "content-type": "application/json" };
for (const [m, u, b] of [
  ["GET", "https://api.anthropic.com/v1/models", undefined],
  ["POST", "https://api.anthropic.com/v1/messages", JSON.stringify({ model: "claude-haiku-5-5", max_tokens: 8, messages: [{ role: "user", content: "1+1=?" }] })],
]) {
  try { const r = await fetch(u, { method: m, headers: H, body: b, signal: AbortSignal.timeout(20000) });
    console.log(`${m} ${u} -> ${r.status} ${(await r.text()).slice(0, 100).replace(/\s+/g, " ")}`);
  } catch (e) { console.log(`${m} ${u} -> ${e.cause?.code || e.message}`); }
}
