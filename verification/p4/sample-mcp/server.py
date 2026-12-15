"""サンプルの MCP サーバー（Streamable HTTP）。OAuth のリソースサーバーとして JWT を検証する。

検証すること: 署名（Keycloak の JWKS）、iss、aud に sample-mcp を含むこと、exp、azp が許可したワークスペースであること。
受け付けた要求と拒否した要求を、1 行の JSON でログに出す（トークンの値は出さない）。
ツールは whoami だけ。検証済みの呼び出し主体を返す。
"""
import contextvars
import json
import os
import sys
import time

import jwt
import uvicorn
from mcp.server.fastmcp import Context, FastMCP

ISSUER = os.environ["P4_ISSUER"]            # http://localhost:8081/realms/p4（ブラウザから見える URL。トークンの iss）
JWKS_URL = os.environ["P4_JWKS_URL"]        # http://keycloak:8080/realms/p4/protocol/openid-connect/certs
AUDIENCE = os.environ.get("P4_AUDIENCE", "sample-mcp")
ALLOWED_AZP = set(os.environ.get("P4_ALLOWED_AZP", "ws-alice").split(","))

jwks = jwt.PyJWKClient(JWKS_URL, cache_keys=True)
caller = contextvars.ContextVar("caller", default=None)


def log(**kw):
    print(json.dumps({"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), **kw}, ensure_ascii=False), flush=True)


def verify(token):
    key = jwks.get_signing_key_from_jwt(token).key
    c = jwt.decode(token, key, algorithms=["RS256"], audience=AUDIENCE, issuer=ISSUER,
                   options={"require": ["exp", "iat", "iss", "aud", "sub"]})
    if c.get("azp") not in ALLOWED_AZP:
        raise jwt.InvalidTokenError(f"azp {c.get('azp')!r} is not an allowed workspace")
    return c


mcp = FastMCP("sample", stateless_http=True, json_response=True, host="0.0.0.0", port=8000)
try:  # ホスト名の確認（DNS rebinding 対策）は、hub からの Host: sample-mcp:8000 を拒否しないよう外す
    from mcp.server.transport_security import TransportSecuritySettings
    mcp.settings.transport_security = TransportSecuritySettings(enable_dns_rebinding_protection=False)
except Exception:
    pass


@mcp.tool()
def whoami(ctx: Context) -> dict:
    """Return the verified caller of this MCP server: the developer (sub, preferred_username) and the workspace (azp)."""
    req = ctx.request_context.request          # 検証済みのクレームは、要求の scope["state"] に入れてある
    c = (getattr(req, "scope", {}) or {}).get("state", {}).get("caller") or caller.get() or {}
    return {k: c.get(k) for k in ("sub", "preferred_username", "azp", "act", "aud", "exp")}


app = mcp.streamable_http_app()


async def auth_app(scope, receive, send):
    if scope["type"] != "http":
        return await app(scope, receive, send)
    headers = {k.decode().lower(): v.decode() for k, v in scope["headers"]}
    h = headers.get("authorization", "")

    async def reject(reason):
        log(event="reject", method=scope["method"], path=scope["path"], reason=reason)
        body = json.dumps({"error": "invalid_token", "error_description": reason}).encode()
        await send({"type": "http.response.start", "status": 401,
                    "headers": [(b"content-type", b"application/json"),
                                (b"www-authenticate", b'Bearer error="invalid_token"')]})
        await send({"type": "http.response.body", "body": body})

    if not h.lower().startswith("bearer "):
        return await reject("no bearer token")
    try:
        c = verify(h[7:].strip())
    except Exception as e:  # 署名、iss、aud、exp、azp のいずれか
        return await reject(f"{type(e).__name__}: {e}")
    log(event="accept", method=scope["method"], path=scope["path"], sub=c.get("sub"),
        preferred_username=c.get("preferred_username"), azp=c.get("azp"), act=c.get("act"),
        aud=c.get("aud"), exp=c.get("exp"))
    scope.setdefault("state", {})["caller"] = c
    token = caller.set(c)
    try:
        return await app(scope, receive, send)
    finally:
        caller.reset(token)


if __name__ == "__main__":
    log(event="start", issuer=ISSUER, audience=AUDIENCE, allowed_azp=sorted(ALLOWED_AZP))
    uvicorn.run(auth_app, host="0.0.0.0", port=8000, log_level="warning")
