#!/usr/bin/env python3
"""P7-2: ide コンテナ（Box の外）で setup-token の形の文字列を探す。値は出さず、件数と sha256 の先頭だけを出す。"""
import hashlib, json, os, re
RE = re.compile(rb"sk-ant-oat01-[A-Za-z0-9_\-]+")
found, files, unreadable = {}, 0, 0
def add(b, where):
    for m in RE.findall(b):
        found.setdefault(hashlib.sha256(m).hexdigest()[:12], set()).add(where)
for p in filter(str.isdigit, os.listdir("/proc")):
    for f in ("environ", "cmdline"):
        try: add(open(f"/proc/{p}/{f}", "rb").read(), f"/proc/{p}/{f}")
        except Exception: pass
for root in ("/home", "/tmp", "/workspace", "/run", "/etc", "/opt", "/root", "/var/tmp"):
    for d, ds, fs in os.walk(root):
        ds[:] = [x for x in ds if x not in ("node_modules", ".git")]
        for f in fs:
            p = os.path.join(d, f)
            try:
                if os.path.islink(p) or os.path.getsize(p) > 5_000_000: continue
                files += 1; add(open(p, "rb").read(), p)
            except Exception: unreadable += 1
print(json.dumps({"files_scanned": files, "unreadable": unreadable,
                  "tokens": [{"sha256_12": h, "where": sorted(w)[:5]} for h, w in found.items()]}))
