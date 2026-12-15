#!/usr/bin/env python3
"""IDE の入口（oauth2-proxy）に、ブラウザの代わりにログインする（検証専用。ダミーの利用者だけに使う）。

  python3 oidc-login.py <入口の URL> <username> <password>

入口 → Keycloak のログイン画面 → 認可コード → oauth2-proxy → code-server の順にたどり、
最後の応答の HTTP ステータスと URL と見出しを表示する。標準ライブラリだけを使う。
"""
import html
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

start, user, password = sys.argv[1:4]
cookies = {}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


opener = urllib.request.build_opener(NoRedirect)


def fetch(url, data=None):
    for _ in range(15):
        body = urllib.parse.urlencode(data).encode() if data is not None else None
        req = urllib.request.Request(url, body)
        host = urllib.parse.urlsplit(url).netloc
        jar = cookies.setdefault(host, {})
        if jar:
            req.add_header("Cookie", "; ".join(f"{k}={v}" for k, v in jar.items()))
        try:
            r = opener.open(req, timeout=20)
            status, headers, page = r.status, r.headers, r.read().decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            status, headers, page = e.code, e.headers, e.read().decode("utf-8", "replace")
        for c in headers.get_all("Set-Cookie") or []:
            name, _, rest = c.partition("=")
            jar[name.strip()] = rest.split(";", 1)[0]
        if status in (301, 302, 303, 307):
            url, data = urllib.parse.urljoin(url, headers["Location"]), None
            continue
        return url, status, page
    raise RuntimeError("too many redirects")


def heading(page):
    m = re.search(r"<h1[^>]*>(.*?)</h1>", page, re.S) or re.search(r"<title>(.*?)</title>", page, re.S)
    return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", "", m.group(1))).strip() if m else "(no title)"


url, status, page = fetch(start)
m = re.search(r'<form[^>]*action="([^"]+)"', page)
if m and 'name="password"' in page:
    url, status, page = fetch(urllib.parse.urljoin(url, html.unescape(m.group(1))),
                              {"username": user, "password": password, "credentialId": ""})
print(status, url, heading(page))
