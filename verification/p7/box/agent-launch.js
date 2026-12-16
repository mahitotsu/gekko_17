// Box の中で Claude Code の前に動く起動役（プラットフォームの部品。root 所有で /opt/box-claude/lib に置く）。
//   node agent-launch.js <claude の実体> [claude の引数...]
// 1. 127.0.0.1:9100 に MCP の中継を立てる。Box の中の localhost は Box 自身なので、ここで受けた要求を、
//    Box のゲートウェイ（HTTP_PROXY）を通して host.box.internal:9100（Box の外の MCP hub）へ送る。
//    組織の MCP の許可リスト（http://localhost*）に合わせるための転送役で、守りの境界ではない（境界は Box のゲートウェイと hub）。
//    P7: 要求に run トークン（環境変数 BOX_MCP_TOKEN。aud=mcp-gateway の JWT）を Authorization として付ける。
//    hub は mcp-gateway になり、この JWT を検証してから identity で上流向けの token に交換する。
// 2. Claude Code を子プロセスとして起動し、標準入出力を引き継ぐ。終了コードをそのまま返す。
"use strict";
const http = require("http");
const { spawn } = require("child_process");

const LISTEN_PORT = 9100;
const HUB = { host: "host.box.internal", port: 9100 };
const proxy = process.env.HTTP_PROXY || process.env.http_proxy;
const [claude, ...args] = process.argv.slice(2);
if (!claude) { console.error("agent-launch: Claude Code のパスがありません"); process.exit(2); }

function relay(req, res) {
  const target = `http://${HUB.host}:${HUB.port}${req.url}`;
  const headers = { ...req.headers, host: `${HUB.host}:${HUB.port}` };
  delete headers["proxy-authorization"];
  delete headers["authorization"];
  if (process.env.BOX_MCP_TOKEN) headers["authorization"] = `Bearer ${process.env.BOX_MCP_TOKEN}`;
  const opts = proxy
    ? (() => { const u = new URL(proxy); return { host: u.hostname, port: u.port, path: target, method: req.method, headers }; })()
    : { host: HUB.host, port: HUB.port, path: req.url, method: req.method, headers };
  const up = http.request(opts, (ur) => { res.writeHead(ur.statusCode, ur.headers); ur.pipe(res); });
  up.on("error", (e) => {
    if (!res.headersSent) { res.writeHead(502, { "content-type": "application/json" }); }
    res.end(JSON.stringify({ error: `box mcp relay: ${e.message}` }));
  });
  req.pipe(up);
}

let child;
const server = http.createServer(relay);
server.on("error", (e) => { console.error(`box mcp relay: ${e.code} ${e.message}（MCP は使えません）`); start(); });
server.listen(LISTEN_PORT, "127.0.0.1", start);

function start() {
  if (child) return;
  child = spawn(claude, args, { stdio: "inherit" });
  for (const sig of ["SIGTERM", "SIGHUP", "SIGQUIT"]) process.on(sig, () => child.kill(sig));
  process.on("SIGINT", () => {});   // 端末の Ctrl+C は Claude Code が受ける
  child.on("exit", (code, signal) => { server.close(); process.exit(signal ? 128 + (require("os").constants.signals[signal] || 0) : code); });
  child.on("error", (e) => { console.error(`agent-launch: ${e.message}`); process.exit(127); });
}
