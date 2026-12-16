// P6-2 ①: Box の中で 127.0.0.1:3000 で待ち受け、自分に接続できるか
import http from "node:http";
const srv = http.createServer((_, res) => res.end("ok"));
srv.on("error", (e) => { console.log(`listen: 失敗 ${e.code} ${e.message}`); process.exit(0); });
srv.listen(3000, "127.0.0.1", async () => {
  console.log("listen: 成功 127.0.0.1:3000");
  try {
    const r = await fetch("http://127.0.0.1:3000/");
    console.log(`self-connect: ${r.status} ${await r.text()}`);
  } catch (e) { console.log(`self-connect: 失敗 ${e.cause?.code ?? e.message}`); }
  srv.close();
});
