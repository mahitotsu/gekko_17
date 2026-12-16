"""P7 のサービスの共通部品: ログ、設定、CUSTOM_JWT 相当の inbound authorizer、identity の呼び出し。"""
import json
import os
import time

import aiohttp
import jwt

HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailer",
       "transfer-encoding", "upgrade", "host", "content-length"}


def log(**kw):
    print(json.dumps({"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), **kw}, ensure_ascii=False), flush=True)


def load_config(env):
    with open(os.environ[env]) as f:
        return json.load(f)


def claims_unverified(token):
    return jwt.decode(token, options={"verify_signature": False})


class JwtAuthorizer:
    """AgentCore Gateway の CUSTOM_JWT に相当する。discovery URL から JWKS を取り、署名、aud、exp を検証する。
    iss は discovery の issuer と一致させる（Keycloak は KC_HOSTNAME の値を issuer にする）。"""

    def __init__(self, cfg):
        self.discovery_url = cfg["discoveryUrl"]
        self.audience = cfg["allowedAudience"]
        self.allowed_clients = cfg.get("allowedClients")
        self.meta = None
        self.jwks = None

    async def _load(self, http):
        if self.meta:
            return
        async with http.get(self.discovery_url) as r:
            self.meta = await r.json(content_type=None)
        self.jwks = jwt.PyJWKClient(self.meta["jwks_uri"], cache_keys=True, lifespan=600)

    async def verify(self, http, authorization):
        """検証できたらクレームを返す。できなければ (None, 理由)。"""
        if not authorization or not authorization.lower().startswith("bearer "):
            return None, "missing bearer token"
        token = authorization[7:].strip()
        try:
            await self._load(http)
            key = self.jwks.get_signing_key_from_jwt(token).key
            c = jwt.decode(token, key, algorithms=["RS256", "ES256"], audience=self.audience, issuer=self.meta["issuer"],
                           options={"require": ["exp", "iat", "sub"]})
        except Exception as e:  # 署名、期限、aud、iss の不一致など
            return None, f"{type(e).__name__}: {e}"
        if self.allowed_clients and c.get("azp") not in self.allowed_clients:
            return None, f"client {c.get('azp')!r} is not allowed"
        return c, None


def who(c):
    return {k: c.get(k) for k in ("sub", "preferred_username", "azp", "aud", "exp", "jti")}


class IdentityClient:
    """identity（AgentCore Identity に相当）を、workload の鍵で呼ぶ。"""

    def __init__(self, url, key):
        self.url = url.rstrip("/")
        self.key = key
        self.cache = {}

    async def _post(self, http, op, body):
        async with http.post(f"{self.url}/{op}", json=body, headers={"x-workload-key": self.key}) as r:
            return r.status, await r.json(content_type=None)

    async def api_key(self, http, provider, ttl=60):
        hit = self.cache.get(provider)
        if hit and hit[1] > time.time():
            return hit[0]
        s, b = await self._post(http, "GetResourceApiKey", {"resourceCredentialProviderName": provider})
        if s != 200:
            raise RuntimeError(f"identity GetResourceApiKey {s}: {b.get('error')}")
        self.cache[provider] = (b["apiKey"], time.time() + ttl)
        return b["apiKey"]

    async def oauth2_obo(self, http, provider, user_token):
        s, b = await self._post(http, "GetResourceOauth2Token", {"resourceCredentialProviderName": provider,
                                                                  "oauth2Flow": "ON_BEHALF_OF_TOKEN_EXCHANGE", "userToken": user_token})
        if s != 200:
            raise RuntimeError(f"identity GetResourceOauth2Token {s}: {b.get('error')}")
        return b["accessToken"]
