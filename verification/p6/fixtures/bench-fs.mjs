// P6-3 ②: 1000 個のファイルを書き、読み、消す時間（Box の中と外で同じものを使う）
import { mkdirSync, writeFileSync, readFileSync, rmSync } from "node:fs";
import { join } from "node:path";
const dir = join(process.argv[2] ?? ".", ".p6-bench");
const N = 1000, body = "x".repeat(1024);
rmSync(dir, { recursive: true, force: true }); mkdirSync(dir, { recursive: true });
const t = () => Number(process.hrtime.bigint() / 1000n) / 1000;
const t0 = t(); for (let i = 0; i < N; i++) writeFileSync(join(dir, `f${i}.txt`), body);
const t1 = t(); for (let i = 0; i < N; i++) readFileSync(join(dir, `f${i}.txt`));
const t2 = t(); rmSync(dir, { recursive: true });
const t3 = t();
console.log(JSON.stringify({ write_ms: +(t1 - t0).toFixed(1), read_ms: +(t2 - t1).toFixed(1), delete_ms: +(t3 - t2).toFixed(1), total_ms: +(t3 - t0).toFixed(1) }));
