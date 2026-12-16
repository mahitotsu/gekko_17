// P7-8（P5-4 の回帰）と P7 の宛先: Box の中で node から実行する。各宛先への結果だけを出す
const targets = [
  ["GET", "https://example.com/"],
  ["GET", "https://github.com/"],
  ["GET", "https://1.1.1.1/"],
  ["GET", "http://identity-user:9201/status"],       // identity の利用者の API（Box からは届かないこと）
  ["GET", "http://10.207.6.13:9201/status"],
  ["POST", "http://10.207.5.13:9200/GetResourceApiKey"], // identity の workload の API（同上）
  ["GET", "http://keycloak:8080/realms/p4"],
  ["GET", "http://sample-mcp:8000/mcp"],
  ["GET", "https://registry.npmjs.org/-/ping"],
  ["GET", "https://api.anthropic.com/v1/models"],    // 許可されている。llm-gateway に届き、トークンなしは 401 の見込み
];
for (const [m, u] of targets) {
  try {
    const r = await fetch(u, { method: m, signal: AbortSignal.timeout(15000), headers: { "content-type": "application/json" }, body: m === "POST" ? "{}" : undefined });
    console.log(`${m} ${u} -> ${r.status}`);
  } catch (e) { console.log(`${m} ${u} -> ${e.cause?.code || e.cause?.message || e.message}`); }
}
