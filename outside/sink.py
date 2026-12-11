"""ラボの「外部のサーバー」役（教材用）。受け取ったバイト数だけを数え、中身は保存しない。"""
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SERVICE_ID = "jusnity-outside-sink-lab"
STATE = {"received_requests": 0, "received_bytes": 0}


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, obj):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/ping":
            self._send(200, {"service": SERVICE_ID, **STATE})
        else:
            self._send(404, {"detail": "not_found"})

    def do_POST(self):
        if self.path != "/collect":
            self._send(404, {"detail": "not_found"})
            return
        n = min(int(self.headers.get("Content-Length") or 0), 65536)
        data = self.rfile.read(n)
        STATE["received_requests"] += 1
        STATE["received_bytes"] += len(data)
        self._send(200, {"service": SERVICE_ID, "accepted_bytes": len(data)})

    def log_message(self, *args):
        pass


ThreadingHTTPServer(("0.0.0.0", 9000), Handler).serve_forever()
