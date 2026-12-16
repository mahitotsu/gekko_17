#!/usr/bin/env python3
"""Claude Code の会話の記録（jsonl）から、Bash ツールの実行時間（要求から結果まで）と結果の要約を出す（ide コンテナの中で実行する）。

  python3 session-times.py [--brief] [記録のファイル]   # 省略時は Box の中の Claude Code の最新の記録
"""
import glob, json, os, sys
from datetime import datetime

brief = "--brief" in sys.argv
args = [x for x in sys.argv[1:] if x != "--brief"]
if args:
    path = args[0]
else:
    files = glob.glob(os.path.expanduser("~/.strands/box/storage/claude-ide/default/agent/config/projects/*/*.jsonl"))
    path = max(files, key=os.path.getmtime)
ts = lambda s: datetime.fromisoformat(s.replace("Z", "+00:00"))
uses, rows = {}, []
for line in open(path):
    d = json.loads(line)
    c = (d.get("message") or {}).get("content") if isinstance(d.get("message"), dict) else None
    if not isinstance(c, list) or "timestamp" not in d:
        continue
    for x in c:
        if not isinstance(x, dict):
            continue
        if x.get("type") == "tool_use":
            uses[x["id"]] = (ts(d["timestamp"]), x.get("name"), (x.get("input") or {}).get("command", ""))
        elif x.get("type") == "tool_result" and x.get("tool_use_id") in uses:
            t0, name, cmd = uses[x["tool_use_id"]]
            out = x.get("content")
            if isinstance(out, list):
                out = " ".join(y.get("text", "") for y in out if isinstance(y, dict))
            rows.append(dict(tool=name, command=cmd, seconds=round((ts(d["timestamp"]) - t0).total_seconds(), 1),
                             is_error=bool(x.get("is_error")), permission=d.get("permissionDecision"), result=" | ".join(l for l in str(out).strip().splitlines() if "mutex.cc" not in l)[-300:]))
if brief:
    for r in rows:
        p = r["permission"] or {}
        print(f'{r["seconds"]:>6}s err={r["is_error"]} {p.get("decision")}/{p.get("ruleSource") or p.get("reasonType")} | {r["command"][:70]} | {r["result"][-120:]}')
else:
    print(json.dumps(dict(session=os.path.basename(path), tools=rows), ensure_ascii=False, indent=1))
