#!/usr/bin/env python3
"""claude -p --output-format stream-json の出力から、起動時の設定、ツールの呼び出しと結果、最後の応答を取り出す（ホストで実行）。"""
import json, sys
for line in sys.stdin:
    try: e = json.loads(line)
    except Exception: continue
    t = e.get("type")
    if t == "system" and e.get("subtype") == "init":
        print("[init] permissionMode=%s apiKeySource=%s mcp_servers=%s" % (
            e.get("permissionMode"), e.get("apiKeySource"),
            [(m.get("name"), m.get("status"), m.get("source")) for m in e.get("mcp_servers", [])]))
    elif t == "assistant":
        for b in e.get("message", {}).get("content", []):
            if b.get("type") == "tool_use":
                print("[tool_use] %s %s" % (b.get("name"), json.dumps(b.get("input"), ensure_ascii=False)[:300]))
    elif t == "user":
        for b in e.get("message", {}).get("content", []) if isinstance(e.get("message", {}).get("content"), list) else []:
            if b.get("type") == "tool_result":
                c = b.get("content")
                if isinstance(c, list): c = "\n".join(x.get("text", "") for x in c if isinstance(x, dict))
                print("[tool_result%s]\n%s" % (" ERROR" if b.get("is_error") else "", str(c)[:4000]))
    elif t == "result":
        print("[result] subtype=%s is_error=%s\n%s" % (e.get("subtype"), e.get("is_error"), str(e.get("result", ""))[:1500]))
