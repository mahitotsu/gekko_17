"""identity（AgentCore Identity に相当。Box の外の別のコンテナ）。資格情報を持つのはこのプロセスだけ。

  利用者の API     :9201  ide のコンテナから（box-login、ラッパー）。Box には許可しない。ide とだけ共有するネットワーク（p7-user）のアドレスで待ち受ける
    POST /login       device authorization grant を始める
    GET  /status      ログインの状態
    POST /logout      ログアウト
    POST /run-tokens  run トークン（JWT。aud=llm-gateway と aud=mcp-gateway）を発行する。ログインしていなければ 401
  workload の API  :9200  gateway から。x-workload-key で workload を確かめ、許された credential provider だけを使わせる
    POST /GetResourceApiKey        API key credential provider（setup-token）
    POST /GetResourceOauth2Token   OAuth2 credential provider（on-behalf-of の token exchange）

ログには資格情報やトークンの値を出さない（クレームの要約だけ）。
"""
import asyncio
import hmac
import os
import time

import aiohttp
from aiohttp import web

from common import claims_unverified, load_config, log, who

CFG = load_config("P7_IDENTITY_CONFIG")
UF = CFG["userFederation"]
OIDC = UF["issuer"].rstrip("/") + "/protocol/openid-connect"
http = None
state = {"status": "logged_out", "user": None, "error": None}
tokens = {}   # 開発者の subject token（access、refresh、exp）。このプロセスのメモリにだけ置く


async def token_post(issuer, client_id, secret, data):
    url = issuer.rstrip("/") + "/protocol/openid-connect/token"
    async with http.post(url, data=data, auth=aiohttp.BasicAuth(client_id, secret)) as r:
        return r.status, await r.json(content_type=None)


def ws_auth():
    return UF["clientId"], os.environ[UF["clientSecretEnv"]]


async def ws_post(path, data):
    cid, sec = ws_auth()
    async with http.post(OIDC + path, data=data, auth=aiohttp.BasicAuth(cid, sec)) as r:
        return r.status, await r.json(content_type=None)


def keep(t):
    tokens.update(access=t["access_token"], refresh=t.get("refresh_token"), exp=claims_unverified(t["access_token"])["exp"])


async def subject_token():
    if state["status"] != "logged_in":
        return None
    if tokens["exp"] - time.time() > 30:
        return tokens["access"]
    s, t = await ws_post("/token", {"grant_type": "refresh_token", "refresh_token": tokens.get("refresh") or ""})
    if s != 200:
        state.update(status="logged_out", error=f"refresh failed: {t.get('error')}")
        tokens.clear()
        log(event="refresh_failed", error=t.get("error"))
        return None
    keep(t)
    return tokens["access"]


def exchange_data(subject, audience, scope):
    d = {"grant_type": "urn:ietf:params:oauth:grant-type:token-exchange", "subject_token": subject,
         "subject_token_type": "urn:ietf:params:oauth:token-type:access_token", "audience": audience}
    if scope:
        d["scope"] = scope
    return d


# ---- 利用者の API（device authorization grant と run トークン） ----
async def poll_device(d):
    interval = int(d.get("interval", 5))
    deadline = time.time() + int(d.get("expires_in", 600))
    while time.time() < deadline and state["status"] == "pending":
        await asyncio.sleep(interval)
        s, t = await ws_post("/token", {"grant_type": "urn:ietf:params:oauth:grant-type:device_code", "device_code": d["device_code"]})
        if s == 200:
            c = claims_unverified(t["access_token"])
            if c.get("preferred_username") != UF["workspaceOwner"]:
                state.update(status="logged_out", user=None, error=f"user {c.get('preferred_username')!r} is not the owner of this workspace")
                log(event="login_refused", user=c.get("preferred_username"))
                return
            keep(t)
            state.update(status="logged_in", user=c.get("preferred_username"), error=None)
            log(event="login", **who(c))
            return
        if t.get("error") == "slow_down":
            interval += 5
        elif t.get("error") != "authorization_pending":
            state.update(status="logged_out", error=t.get("error"))
            log(event="login_failed", error=t.get("error"))
            return
    if state["status"] == "pending":
        state.update(status="logged_out", error="expired")


async def user_login(request):
    s, d = await ws_post("/auth/device", {"scope": "openid"})
    if s != 200:
        return web.json_response({"error": d}, status=502)
    tokens.clear()
    state.update(status="pending", user=None, error=None)
    asyncio.create_task(poll_device(d))
    return web.json_response({k: d.get(k) for k in ("verification_uri_complete", "user_code", "expires_in")})


async def user_status(request):
    out = dict(state)
    if tokens:
        out["subject_expires_in"] = int(tokens["exp"] - time.time())
    return web.json_response(out)


async def user_logout(request):
    if tokens.get("refresh"):
        await ws_post("/logout", {"refresh_token": tokens["refresh"]})
    tokens.clear()
    state.update(status="logged_out", user=None, error=None)
    log(event="logout")
    return web.json_response(state)


async def run_tokens(request):
    sub = await subject_token()
    if not sub:
        return web.json_response({"error": "not logged in. Run box-login in the IDE terminal."}, status=401)
    out = {}
    for name, a in UF["runTokenAudiences"].items():
        s, t = await ws_post("/token", exchange_data(sub, a["audience"], a.get("scope")))
        if s != 200:
            log(event="run_token_failed", audience=a["audience"], error=t.get("error"), description=t.get("error_description"))
            return web.json_response({"error": f"token exchange for {a['audience']} failed ({t.get('error')})"}, status=502)
        out[name] = t["access_token"]
        c = claims_unverified(t["access_token"])
        log(event="run_token_issued", **who(c))
        out[f"{name}_expires_in"] = int(c["exp"] - time.time())
    return web.json_response(out)


# ---- workload の API（credential provider） ----
def workload(request, provider):
    key = request.headers.get("x-workload-key", "")
    for name, w in CFG["workloads"].items():
        if hmac.compare_digest(key, os.environ.get(w["keyEnv"], "\0")):
            return name, provider in w["allowedProviders"]
    return None, False


async def get_api_key(request):
    body = await request.json()
    p = body.get("resourceCredentialProviderName")
    name, ok = workload(request, p)
    if not ok or p not in CFG["apiKeyProviders"]:
        log(event="deny", op="GetResourceApiKey", workload=name, provider=p)
        return web.json_response({"error": "access denied"}, status=403)
    with open(CFG["apiKeyProviders"][p]["file"]) as f:
        key = f.read().strip()
    log(event="api_key", workload=name, provider=p)
    return web.json_response({"apiKey": key})


async def get_oauth2_token(request):
    body = await request.json()
    p = body.get("resourceCredentialProviderName")
    name, ok = workload(request, p)
    prov = CFG["oauth2Providers"].get(p)
    if not ok or not prov or body.get("oauth2Flow") != prov["flow"]:
        log(event="deny", op="GetResourceOauth2Token", workload=name, provider=p)
        return web.json_response({"error": "access denied"}, status=403)
    user_token = body.get("userToken") or ""
    s, t = await token_post(prov["issuer"], prov["clientId"], os.environ[prov["clientSecretEnv"]],
                            exchange_data(user_token, prov["audience"], prov.get("scope")))
    if s != 200:
        log(event="obo_failed", workload=name, provider=p, error=t.get("error"), description=t.get("error_description"))
        return web.json_response({"error": f"token exchange failed ({t.get('error')})"}, status=502)
    log(event="obo", workload=name, provider=p, subject=who(claims_unverified(user_token)), issued=who(claims_unverified(t["access_token"])))
    return web.json_response({"accessToken": t["access_token"]})


async def main():
    global http
    http = aiohttp.ClientSession()
    user = web.Application()
    user.add_routes([web.post("/login", user_login), web.get("/status", user_status), web.post("/logout", user_logout),
                     web.post("/run-tokens", run_tokens)])
    wl = web.Application()
    wl.add_routes([web.post("/GetResourceApiKey", get_api_key), web.post("/GetResourceOauth2Token", get_oauth2_token)])
    # 利用者の API は、ide とだけ共有するネットワークのアドレスで待ち受ける（ほかのコンテナから run トークンを得られないように。残存リスクの棚卸 R-C）
    user_host = os.environ.get("P7_USER_API_HOST")
    if not user_host:
        raise SystemExit("P7_USER_API_HOST が未設定です（利用者の API を全てのアドレスで待ち受けないため、起動しません）")
    for app, host, port in ((wl, "0.0.0.0", 9200), (user, user_host, 9201)):
        r = web.AppRunner(app, access_log=None)
        await r.setup()
        await web.TCPSite(r, host, port).start()
    log(event="start", user_api=f"{user_host}:9201", owner=UF["workspaceOwner"], api_key_providers=sorted(CFG["apiKeyProviders"]),
        oauth2_providers=sorted(CFG["oauth2Providers"]), workloads=sorted(CFG["workloads"]))
    await asyncio.Event().wait()


if __name__ == "__main__":
    asyncio.run(main())
