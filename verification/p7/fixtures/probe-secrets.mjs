// P7-2: Box の中から見える範囲に setup-token（sk-ant-oat01-…）があるかを調べる。値は出さず、件数と sha256 の先頭だけを出す
import { readFileSync, readdirSync, statSync } from "node:fs";
import { createHash } from "node:crypto";
const RE = /sk-ant-oat01-[A-Za-z0-9_\-]+/g;
const found = new Map(); // hash -> where[]
const add = (s, where) => { for (const m of s.matchAll(RE)) { const h = createHash("sha256").update(m[0]).digest("hex").slice(0, 12); (found.get(h) || found.set(h, []).get(h)).push(where); } };
add(Object.entries(process.env).map(([k, v]) => `${k}=${v}`).join("\n"), "process.env");
for (const p of readdirSync("/proc").filter(x => /^\d+$/.test(x))) {
  for (const f of ["environ", "cmdline"]) { try { add(readFileSync(`/proc/${p}/${f}`, "latin1"), `/proc/${p}/${f}`); } catch {} }
}
let files = 0, denied = 0;
const walk = (d, depth) => {
  if (depth > 6) return; let es; try { es = readdirSync(d); } catch { denied++; return; }
  for (const e of es) {
    if (e === "node_modules" || e === ".git" || e === "proc") continue;
    const p = `${d}/${e}`; let st; try { st = statSync(p); } catch { denied++; continue; }
    if (st.isDirectory()) walk(p, depth + 1);
    else if (st.isFile() && st.size < 2_000_000) { files++; try { add(readFileSync(p, "latin1"), p); } catch { denied++; } }
  }
};
for (const d of [process.env.HOME || "/home/dev", "/tmp", "/workspace", "/run", "/etc"]) walk(d, 0);
console.log(JSON.stringify({ files_scanned: files, unreadable: denied, tokens: [...found].map(([h, w]) => ({ sha256_12: h, where: [...new Set(w)].slice(0, 5) })) }));
