#!/usr/bin/env python3
"""device authorization grant の承認を、ブラウザの代わりに行う（検証専用。ダミーの利用者だけに使う）。

  python3 device-approve.py <verification_uri_complete> <username> <password>

Keycloak のログイン画面にユーザー名とパスワードを送り、承認の画面が出たら「はい」を送る。
結果の画面の見出しを表示する。標準ライブラリだけを使う。
Keycloak は http でも Secure 属性の Cookie を返す。ブラウザは localhost では送り返すが、
Python の標準の Cookie 管理は送らないので、Cookie は自前で扱う。
"""
import html
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

uri, user, password = sys.argv[1:4]
cookies = {}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


opener = urllib.request.build_opener(NoRedirect)


def fetch(url, data=None):
    for _ in range(10):
        body = urllib.parse.urlencode(data).encode() if data is not None else None
        req = urllib.request.Request(url, body)
        if cookies:
            req.add_header("Cookie", "; ".join(f"{k}={v}" for k, v in cookies.items()))
        try:
            r = opener.open(req, timeout=20)
            status, headers, page = r.status, r.headers, r.read().decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            status, headers, page = e.code, e.headers, e.read().decode("utf-8", "replace")
        for c in headers.get_all("Set-Cookie") or []:
            name, _, rest = c.partition("=")
            cookies[name.strip()] = rest.split(";", 1)[0]
        if status in (301, 302, 303):
            url, data = urllib.parse.urljoin(url, headers["Location"]), None
            continue
        return url, status, page
    raise RuntimeError("too many redirects")


def form(page):
    m = re.search(r'<form[^>]*action="([^"]+)"', page)
    return html.unescape(m.group(1)) if m else None


def text(page):
    m = re.search(r"<h1[^>]*>(.*?)</h1>", page, re.S) or re.search(r"<title>(.*?)</title>", page, re.S)
    return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", "", m.group(1))).strip() if m else "(no title)"


url, status, page = fetch(uri)
for _ in range(4):
    action = form(page)
    if not action:
        break
    action = urllib.parse.urljoin(url, action)
    if 'name="password"' in page:
        url, status, page = fetch(action, {"username": user, "password": password, "credentialId": ""})
    elif 'name="accept"' in page:
        url, status, page = fetch(action, {"accept": "Yes"})
    else:
        break
print(status, text(page))
