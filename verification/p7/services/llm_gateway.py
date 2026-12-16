"""llm-gateway（AgentCore Gateway に LLM の target を登録したときの構造に合わせる。Box の外の別のコンテナ）。

入口:
  - 透過型: ide の DNS が api.anthropic.com をこのコンテナに向ける。私設 CA の api.anthropic.com 証明書で TLS を終端する
    （Claude Code は api.anthropic.com に送ったまま。組織の server-managed settings を保つため）
  - AgentCore 形式: /inference/v1/messages なども受ける（base URL 型の利用者向け。/inference を外して同じ target に振り分ける）
処理:
  1. パスで target を選ぶ（inference: operations、http: pathPrefixes）。どれにも当たらなければ 404
  2. inbound authorizer（CUSTOM_JWT 相当）で run トークンを検証する。http target の unauthenticatedPaths だけは、
     トークンなしの要求を資格情報を付けずに転送する
  3. inference target では、要求の model を modelPatterns で確かめる
  4. outbound の資格情報を identity（API key credential provider）からもらい、決めたヘッダに付けて上流へ送る
  5. 応答はバッファせずにそのまま流す（SSE）。下流が切れたら上流への要求も止める（handler_cancellation）
ログ（監査）: target、利用者、パス、モデル、状態、時間。トークンの値は出さない。
"""
import asyncio
import fnmatch
import json
import os
import ssl
import time

import aiohttp
from aiohttp import web

from common import HOP, IdentityClient, JwtAuthorizer, load_config, log, who

CFG = load_config("P7_LLM_GATEWAY_CONFIG")
AUTHZ = JwtAuthorizer(CFG["inbound"])
IDENTITY = IdentityClient(os.environ["P7_IDENTITY_URL"], os.environ["P7_WORKLOAD_KEY"])
http = None


def anthropic_error(status, kind, message):
    return web.json_response({"type": "error", "error": {"type": kind, "message": f"llm-gateway: {message}"}}, status=status)


def pick_target(path):
    for t in CFG["targets"]:
        if t["type"] == "inference" and path in t["operations"]:
            return t
        if t["type"] == "http" and any(path.startswith(p) for p in t["pathPrefixes"]):
            return t
    return None


async def handle(request):
    t0 = time.monotonic()
    path = request.path
    entry = "transparent"
    if path.startswith("/inference/"):
        path, entry = path[len("/inference"):], "inference"
    target = pick_target(path)
    rec = {"entry": entry, "method": request.method, "path": path}
    if not target:
        log(event="deny", reason="no target", **rec)
        return anthropic_error(404, "not_found_error", f"no target for {path}")
    rec["target"] = target["name"]

    authz = request.headers.get("authorization")
    claims, why = (None, "missing bearer token") if not authz else await AUTHZ.verify(http, authz)
    unauth_ok = (not authz) and any(path.startswith(p) for p in target.get("unauthenticatedPaths", []))
    if not claims and not unauth_ok:
        log(event="deny", reason=why, **rec)
        return anthropic_error(401, "authentication_error", why)
    if claims:
        rec["user"] = who(claims)

    body = await request.read()
    if target["type"] == "inference" and request.method == "POST" and body:
        try:
            model = json.loads(body).get("model", "")
        except ValueError:
            model = ""
        rec["model"] = model
        if not any(fnmatch.fnmatch(model, p) for p in target.get("modelPatterns", ["*"])):
            log(event="deny", reason="model not allowed", **rec)
            return anthropic_error(400, "invalid_request_error", f"model {model!r} is not allowed by target {target['name']}")

    headers = {k: v for k, v in request.headers.items() if k.lower() not in HOP | {"authorization", "cookie"}}
    if claims:
        o = target["outbound"]
        try:
            key = await IDENTITY.api_key(http, o["credentialProvider"])
        except RuntimeError as e:
            log(event="error", reason=str(e), **rec)
            return anthropic_error(502, "api_error", "credential unavailable")
        headers[o["credentialParameterName"]] = o.get("credentialPrefix", "") + key
    else:
        rec["credential"] = "none (unauthenticated path)"

    url = target["endpoint"].rstrip("/") + path + (("?" + request.query_string) if request.query_string else "")
    try:
        async with http.request(request.method, url, headers=headers, data=body or None,
                                timeout=aiohttp.ClientTimeout(total=None, sock_connect=15, sock_read=900)) as r:
            out = web.StreamResponse(status=r.status)
            for k, v in r.headers.items():
                if k.lower() not in HOP:
                    out.headers[k] = v
            await out.prepare(request)
            first, n = None, 0
            async for chunk in r.content.iter_any():
                if first is None:
                    first = time.monotonic()
                n += len(chunk)
                await out.write(chunk)
            await out.write_eof()
            log(event="forward", status=r.status, bytes=n, ms=int((time.monotonic() - t0) * 1000),
                first_byte_ms=None if first is None else int((first - t0) * 1000), **rec)
            return out
    except (aiohttp.ClientError, asyncio.TimeoutError) as e:
        log(event="error", reason=f"upstream: {type(e).__name__}: {e}", **rec)
        return anthropic_error(502, "api_error", "upstream unavailable")


async def main():
    global http
    # 上流（本物の api.anthropic.com）の TLS は、公開の CA で検証する。応答は展開せずにそのまま流す
    http = aiohttp.ClientSession(auto_decompress=False)
    app = web.Application(client_max_size=64 * 1024 * 1024)
    app.add_routes([web.route("*", "/{tail:.*}", handle)])
    ctx = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
    ctx.load_cert_chain(os.environ["P7_TLS_CERT"], os.environ["P7_TLS_KEY"])
    r = web.AppRunner(app, access_log=None, handler_cancellation=True)
    await r.setup()
    await web.TCPSite(r, "0.0.0.0", 443, ssl_context=ctx).start()
    log(event="start", targets=[t["name"] for t in CFG["targets"]], audience=CFG["inbound"]["allowedAudience"])
    await asyncio.Event().wait()


if __name__ == "__main__":
    asyncio.run(main())
