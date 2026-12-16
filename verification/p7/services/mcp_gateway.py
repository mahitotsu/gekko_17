"""mcp-gateway（AgentCore Gateway に MCP server の target を登録したときの構造に合わせる）。

ide のコンテナとネットワークを共有するサイドカーとして 127.0.0.1:9100 で待ち受ける。Box の中の中継から、
Box のゲートウェイ（host.box.internal:9100）経由で届く（Box は plain http を host.box.internal にしか送らないため。P7 の F3）。
資格情報は持たない。上流への token は、identity の OAuth2 credential provider（on-behalf-of の token exchange）からもらう。

処理:
  1. /<target 名>/<パス> で target を選ぶ。登録にない target は 404
  2. inbound authorizer（CUSTOM_JWT 相当）で run トークン（aud=mcp-gateway）を検証する
  3. その JWT を subject にして identity に交換を頼み、上流向けの短命な token を Authorization に付ける。
     エージェントが付けた Authorization と Cookie は上流へ送らない（token passthrough をさせない）
  4. 応答はそのまま流す。下流（Box）が接続を閉じたら、上流への要求も止める（handler_cancellation）
  5. target の serverInitiatedStream が false なら、GET（サーバーからの SSE ストリーム）に 405 を返す（MCP の Streamable HTTP で認められた応答）。
     Box は、エージェントが終わっても開いたままのストリームを閉じず、応答が終わるまで box run を終えない（P6-4 の /exit の待ちの原因。P7 で確認）
"""
import asyncio
import os

import aiohttp
from aiohttp import web

from common import HOP, IdentityClient, JwtAuthorizer, claims_unverified, load_config, log, who

CFG = load_config("P7_MCP_GATEWAY_CONFIG")
AUTHZ = JwtAuthorizer(CFG["inbound"])
IDENTITY = IdentityClient(os.environ["P7_IDENTITY_URL"], os.environ["P7_WORKLOAD_KEY"])
TARGETS = {t["name"]: t for t in CFG["targets"]}
http = None


async def handle(request):
    name, tail = request.match_info["target"], request.match_info["tail"]
    target = TARGETS.get(name)
    if not target:
        log(event="deny", reason="unknown target", target=name)
        return web.json_response({"error": f"mcp-gateway: {name!r} is not a registered target"}, status=404)
    if request.method == "GET" and not target.get("serverInitiatedStream", True):
        return web.Response(status=405, headers={"Allow": "POST, DELETE"})
    authz = request.headers.get("authorization")
    claims, why = await AUTHZ.verify(http, authz)
    if not claims:
        log(event="deny", reason=why, target=name, method=request.method)
        return web.json_response({"error": f"mcp-gateway: {why}"}, status=401)
    try:
        token = await IDENTITY.oauth2_obo(http, target["outbound"]["credentialProvider"], authz[7:].strip())
    except RuntimeError as e:
        log(event="error", reason=str(e), target=name, user=who(claims))
        return web.json_response({"error": "mcp-gateway: credential unavailable"}, status=502)
    headers = {k: v for k, v in request.headers.items() if k.lower() not in HOP | {"authorization", "cookie"}}
    headers["Authorization"] = "Bearer " + token
    body = await request.read()
    url = target["endpoint"].rstrip("/") + "/" + tail
    async with http.request(request.method, url, headers=headers, data=body or None, params=request.query,
                            timeout=aiohttp.ClientTimeout(total=None, sock_read=600)) as r:
        log(event="forward", target=name, method=request.method, path="/" + tail, status=r.status,
            user=who(claims), upstream_token=who(claims_unverified(token)))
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
    app = web.Application()
    app.add_routes([web.route("*", "/{target}/{tail:.*}", handle)])
    r = web.AppRunner(app, access_log=None, handler_cancellation=True)
    await r.setup()
    await web.TCPSite(r, "127.0.0.1", 9100).start()
    log(event="start", targets=sorted(TARGETS), audience=CFG["inbound"]["allowedAudience"])
    await asyncio.Event().wait()


if __name__ == "__main__":
    asyncio.run(main())
