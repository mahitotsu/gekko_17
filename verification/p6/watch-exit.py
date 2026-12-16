#!/usr/bin/env python3
"""P6-4（手動の起動の計測）: IDE の端末で起動した claude の終わり方を、外からプロセスを見て記録する（ide コンテナの中で実行する）。

  python3 watch-exit.py [--timeout 1200]

新しく現れた `box run claude-ide` を追い、次の時刻を出す（秒、box run の検出からの経過）。
- claude.exe（Box の中の Claude Code）が消えた時刻 … /exit が効いた時刻の近似
- 各プロセス（agent-launch.js、Box の中継など）が消えた時刻
- box run が消えた時刻 … 端末に戻った時刻
"""
import argparse, json, re, subprocess, time

ap = argparse.ArgumentParser()
ap.add_argument("--timeout", type=float, default=1200)
ap.add_argument("--interval", type=float, default=0.5)
a = ap.parse_args()

def procs():
    out = subprocess.run(["ps", "-eo", "pid,ppid,args"], capture_output=True, text=True).stdout.splitlines()[1:]
    res = {}
    for l in out:
        pid, ppid, args = l.strip().split(None, 2)
        res[int(pid)] = (int(ppid), args)
    return res

def label(args):
    if args.startswith("box run"): return "box run"
    if "agent-launch.js" in args and "claude.exe" in args and not args.startswith("/usr/local/bin/node"): return "box-containment"
    if args.startswith("/usr/local/bin/node") and "agent-launch.js" in args: return "agent-launch.js"
    if "claude.exe" in args: return "claude.exe"
    return re.sub(r"--target-env-json \{.*?\} --", "--target-env-json {…} --", args)[:80]

def tree(ps, root):
    out, todo = [], [root]
    while todo:
        p = todo.pop(); out.append(p)
        todo += [c for c, (pp, _) in ps.items() if pp == p]
    return out

start = time.monotonic()
existing = {p for p, (_, args) in procs().items() if args.startswith("box run claude-ide")}
print(f"待機中: 新しい box run claude-ide を待つ（既存 {len(existing)} 個は無視）", flush=True)
root = None
while root is None:
    for p, (_, args) in procs().items():
        if args.startswith("box run claude-ide") and p not in existing:
            root = p
    if time.monotonic() - start > a.timeout:
        raise SystemExit("時間切れ: box run が現れなかった")
    time.sleep(a.interval)
t0 = time.monotonic(); seen = {}; gone = {}
print(f"検出: box run pid={root}", flush=True)
while True:
    ps = procs(); now = round(time.monotonic() - t0, 1)
    alive = set(tree(ps, root)) if root in ps else set()
    for p in alive:
        if p not in seen:
            seen[p] = (now, label(ps[p][1]))
    for p, (t, lab) in seen.items():
        if p not in alive and p not in gone:
            gone[p] = now
            print(f"+{now:7.1f}s 終了: {lab} (pid {p}, 生存 {now - t:.1f}s)", flush=True)
    if root not in ps:
        break
    if time.monotonic() - t0 > a.timeout:
        print("時間切れ"); break
    time.sleep(a.interval)
ce = [gone[p] for p, (_, lab) in seen.items() if lab == "claude.exe" and p in gone]
print(json.dumps(dict(
    claude_exe_gone_s=min(ce) if ce else None,
    box_run_gone_s=gone.get(root),
    wait_after_claude_exe_s=None if not ce or root not in gone else round(gone[root] - min(ce), 1),
    processes=[dict(pid=p, label=lab, start_s=t, end_s=gone.get(p)) for p, (t, lab) in sorted(seen.items(), key=lambda x: x[1][0])],
), ensure_ascii=False, indent=1))
