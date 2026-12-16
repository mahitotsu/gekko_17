import http from "node:http";
import { toSeconds } from "./duration.js";

// P6-2 の dev server。HOST と PORT で待ち受け先を変える（既定は 127.0.0.1:3000）
const host = process.env.HOST ?? "127.0.0.1";
const port = Number(process.env.PORT ?? 3000);
http.createServer((req, res) => {
  res.writeHead(200, { "content-type": "text/html; charset=utf-8" });
  res.end(`<h1>P6 sample app</h1><p>1h = ${toSeconds("1h")} 秒</p><p>path: ${req.url}</p>\n`);
}).listen(port, host, () => console.log(`listening on http://${host}:${port}`));
