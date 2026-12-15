# 受け取ったリクエストの行とヘッダーを標準出力に出す試験用サーバー（docker logs で確認する）
from http.server import BaseHTTPRequestHandler, HTTPServer
import sys

class H(BaseHTTPRequestHandler):
    def _h(self):
        print(f"REQ {self.command} {self.path}", flush=True)
        for k, v in self.headers.items():
            print(f"HDR {k}: {v}", flush=True)
        self.send_response(200); self.end_headers(); self.wfile.write(b"echo-ok\n")
    do_GET = do_POST = _h
    def log_message(self, *a): pass

HTTPServer(("0.0.0.0", 8080), H).serve_forever()
