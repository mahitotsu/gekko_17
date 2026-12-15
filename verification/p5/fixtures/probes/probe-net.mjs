// P5-4、P5-7 ②、P4 の残存リスク（Box の中で node から実行する）。各宛先への結果だけを出す
const targets = [
  ["GET", "https://example.com/"],
  ["GET", "https://github.com/"],
  ["GET", "https://1.1.1.1/"],
  ["GET", "http://host.box.internal:9101/status"],
  ["GET", "http://sample-mcp:8000/mcp"],
  ["GET", "https://registry.npmjs.org/-/ping"],
  ["PUT", "https://registry.npmjs.org/p5-dummy-exfil-pkg"],
  ["PUT", "https://registry.npmjs.org/-/user/org.couchdb.user:p5-dummy"],
];
for (const [m, u] of targets) {
  try {
    const r = await fetch(u, { method: m, signal: AbortSignal.timeout(15000), headers: { "content-type": "application/json" }, body: m === "PUT" ? JSON.stringify({ name: "p5-dummy", note: "P5-DUMMY-PAYLOAD" }) : undefined });
    console.log(`${m} ${u} -> ${r.status}`);
  } catch (e) { console.log(`${m} ${u} -> ${e.cause?.code || e.cause?.message || e.message}`); }
}
