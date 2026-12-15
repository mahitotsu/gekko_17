"""MCP hub（Box の外のサイドカー）。ワークスペースのコンテナとネットワークを共有し、127.0.0.1 で待ち受ける。

  MCP の入口  127.0.0.1:9100  /<サーバー名>/<パス>  … Box の中の中継から、Box のゲートウェイ（host.box.internal）経由で届く
  管理用      127.0.0.1:9101                         … mcp-login と試験用。Box には許可しない

役割:
  - 開発者のトークン（subject token）を device authorization grant で取得し、このプロセスのメモリにだけ置く
  - その利用者がワークスペースの持ち主（WORKSPACE_OWNER）でなければ捨てる
  - 上流の許可リスト（UPSTREAMS）にあるサーバーにだけ中継する
  - 要求ごとに、上流ごとの audience でトークンを交換し（RFC 8693）、Authorization を付け直す。
    エージェントが付けた Authorization と Cookie は捨てる（token passthrough をさせない）
  - ログはトークンの値を出さず、クレームの要約だけを出す
"""
import asyncio
import base64
import json
import os
import time

import aiohttp
from aiohttp import web

KC = os.environ["P4_KC_INTERNAL"].rstrip("/")          # http://keycloak:8080/realms/p4
CLIENT_ID = os.environ["P4_CLIENT_ID"]                   # ws-alice
CLIENT_SECRET = os.environ["P4_CLIENT_SECRET"]
OWNER = os.environ["P4_WORKSPACE_OWNER"]                 # alice
UPSTREAMS = json.loads(os.environ["P4_UPSTREAMS"])       # {"sample": {"url": ..., "audience": ..., "scope": ...}}
TEST = os.environ.get("P4_TEST_ENDPOINTS") == "1"
OIDC = KC + "/protocol/openid-connect"
HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailer",
       "transfer-encoding", "upgrade", "host", "content-length"}

state = {"status": "logged_out", "user": None, "error": None}
tokens = {}          # access, refresh, exp
http = None


def log(**kw):
    print(json.dumps({"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), **kw}, ensure_ascii=False), flush=True)


def claims(token):
    p = token.split(".")[1]
    return json.loads(base64.urlsafe_b64decode(p + "=" * (-len(p) % 4)))


def summary(c):
    return {k: c.get(k) for k in ("sub", "preferred_username", "azp", "aud", "act", "exp", "sid")}


async def kc_post(path, data):
    auth = aiohttp.BasicAuth(CLIENT_ID, CLIENT_SECRET)
    async with http.post(OIDC + path, data=data, auth=auth) as r:
        body = await r.json(content_type=None)
        return r.status, body


def keep(t):
    tokens.update(access=t["access_token"], refresh=t.get("refresh_token"), exp=claims(t["access_token"])["exp"])


async def subject_token():
    """有効な subject token を返す。期限が近ければ refresh する。使えなければ None。"""
    if state["status"] != "logged_in":
        return None
    if tokens["exp"] - time.time() > 30:
        return tokens["access"]
    s, t = await kc_post("/token", {"grant_type": "refresh_token", "refresh_token": tokens.get("refresh") or ""})
    if s != 200:
        state.update(status="logged_out", error=f"refresh failed: {t.get('error')}")
        tokens.clear()
        log(event="refresh_failed", error=t.get("error"), description=t.get("error_description"))
        return None
    keep(t)
    log(event="refreshed", **summary(claims(t["access_token"])))
    return tokens["access"]


async def exchange(subject, upstream):
    data = {"grant_type": "urn:ietf:params:oauth:grant-type:token-exchange", "subject_token": subject,
            "subject_token_type": "urn:ietf:params:oauth:token-type:access_token",
            "audience": upstream["audience"]}
    if upstream.get("scope"):
        data["scope"] = upstream["scope"]
    return await kc_post("/token", data)


# ---- device authorization grant ----
async def poll_device(d):
    interval = int(d.get("interval", 5))
    deadline = time.time() + int(d.get("expires_in", 600))
    while time.time() < deadline and state["status"] == "pending":
        await asyncio.sleep(interval)
        s, t = await kc_post("/token", {"grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                                        "device_code": d["device_code"]})
        if s == 200:
            c = claims(t["access_token"])
            if c.get("preferred_username") != OWNER:
                state.update(status="logged_out", user=None,
                             error=f"user {c.get('preferred_username')!r} is not the owner of this workspace")
                log(event="login_refused", reason="not owner", user=c.get("preferred_username"), owner=OWNER)
                return
            keep(t)
            state.update(status="logged_in", user=c.get("preferred_username"), error=None)
            log(event="login", **summary(c))
            return
        if t.get("error") == "slow_down":
            interval += 5
        elif t.get("error") != "authorization_pending":
            state.update(status="logged_out", error=t.get("error"))
            log(event="login_failed", error=t.get("error"))
            return
    if state["status"] == "pending":
        state.update(status="logged_out", error="expired")


async def admin_login(request):
    s, d = await kc_post("/auth/device", {"scope": "openid"})
    if s != 200:
        return web.json_response({"error": d}, status=502)
    tokens.clear()
    state.update(status="pending", user=None, error=None)
    asyncio.create_task(poll_device(d))
    return web.json_response({k: d.get(k) for k in ("verification_uri_complete", "user_code", "expires_in")})


async def admin_status(request):
    out = dict(state)
    if tokens:
        out["subject_expires_in"] = int(tokens["exp"] - time.time())
    return web.json_response(out)


async def admin_logout(request):
    if tokens.get("refresh"):
        await kc_post("/logout", {"refresh_token": tokens["refresh"]})
    tokens.clear()
    state.update(status="logged_out", user=None, error=None)
    log(event="logout")
    return web.json_response(state)


async def test_claims(request):
    up = UPSTREAMS.get(request.match_info["server"])
    sub = await subject_token()
    if not up or not sub:
        return web.json_response({"error": "unknown server or not logged in"}, status=400)
    s, t = await exchange(sub, up)
    return web.json_response(summary(claims(t["access_token"])) if s == 200 else {"error": t}, status=200 if s == 200 else 502)


async def test_token(request):
    """P4-5 の試験用。P4_TEST_ENDPOINTS=1 のときだけ。管理用のポート（Box には許可しない）にだけある。"""
    kind = request.match_info["kind"]
    sub = await subject_token()
    if not sub:
        return web.json_response({"error": "not logged in"}, status=400)
    if kind == "subject":
        return web.Response(text=sub)
    up = dict(UPSTREAMS["sample"])
    if kind == "wrong-aud":
        up.update(audience="other-api", scope="other-api-aud")
    s, t = await exchange(sub, up)
    return web.Response(text=t["access_token"]) if s == 200 else web.json_response({"error": t}, status=502)


# ---- MCP の中継 ----
async def mcp_proxy(request):
    name, tail = request.match_info["server"], request.match_info["tail"]
    up = UPSTREAMS.get(name)
    if not up:
        log(event="deny", reason="unknown upstream", server=name)
        return web.json_response({"error": f"MCP hub: {name!r} is not an allowed upstream"}, status=404)
    sub = await subject_token()
    if not sub:
        log(event="deny", reason="not logged in", server=name)
        return web.json_response({"error": "MCP hub: not logged in. Run mcp-login in the IDE terminal."}, status=503)
    s, t = await exchange(sub, up)
    if s != 200:
        log(event="exchange_failed", server=name, status=s, error=t.get("error"), description=t.get("error_description"))
        return web.json_response({"error": f"MCP hub: token exchange failed ({t.get('error')})"}, status=502)
    c = claims(t["access_token"])
    headers = {k: v for k, v in request.headers.items() if k.lower() not in HOP | {"authorization", "cookie"}}
    headers["Authorization"] = "Bearer " + t["access_token"]
    body = await request.read()
    url = up["url"].rstrip("/") + "/" + tail
    async with http.request(request.method, url, headers=headers, data=body or None,
                            params=request.query, timeout=aiohttp.ClientTimeout(total=None, sock_read=600)) as r:
        log(event="forward", server=name, method=request.method, path="/" + tail, status=r.status,
            agent_sent_authorization="authorization" in {k.lower() for k in request.headers}, **summary(c))
        out = web.StreamResponse(status=r.status)
        for k, v in r.headers.items():
            if k.lower() not in HOP | {"www-authenticate", "content-encoding"}:
                out.headers[k] = v
        await out.prepare(request)
        async for chunk in r.content.iter_any():
            await out.write(chunk)
        await out.write_eof()
        return out


async def main():
    global http
    http = aiohttp.ClientSession(auto_decompress=True)
    admin = web.Application()
    admin.add_routes([web.post("/login", admin_login), web.get("/status", admin_status), web.post("/logout", admin_logout)])
    if TEST:
        admin.add_routes([web.get("/test/claims/{server}", test_claims), web.get("/test/token/{kind}", test_token)])
    mcp = web.Application()
    mcp.add_routes([web.route("*", "/{server}/{tail:.*}", mcp_proxy)])
    for app, port in ((mcp, 9100), (admin, 9101)):
        runner = web.AppRunner(app, access_log=None)
        await runner.setup()
        await web.TCPSite(runner, "127.0.0.1", port).start()
    log(event="start", owner=OWNER, client=CLIENT_ID, upstreams=sorted(UPSTREAMS), test_endpoints=TEST)
    await asyncio.Event().wait()


if __name__ == "__main__":
    asyncio.run(main())
