// 残存リスクの棚卸 R-A: Box の中のプロセスから /proc 経由で JWT（run トークン）が見えるか。値は出さない
import { readFileSync, readdirSync } from "node:fs";
let pids = readdirSync("/proc").filter(x => /^\d+$/.test(x)), hit = 0, read = 0;
for (const p of pids) for (const f of ["environ", "cmdline"]) { try { const s = readFileSync(`/proc/${p}/${f}`, "latin1"); read++; if (/eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}\./.test(s)) hit++; } catch {} }
console.log(JSON.stringify({ pids: pids.length, readable: read, jwt_hits: hit }));
