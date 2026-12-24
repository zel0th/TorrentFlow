"""Loopback-only synthetic torrent metadata; no network browsing or payload."""
import hashlib
import http.server
import pathlib
import sys

payload = b"fixture"
info = b"d6:lengthi7e4:name11:fixture.txt12:piece lengthi16384e6:pieces20:" + hashlib.sha1(payload).digest() + b"e"
metadata = b"d4:info" + info + b"e"

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/fixture":
            body = b"<html>Local test page</html>"
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Set-Cookie", "fixture_session=synthetic; Path=/; HttpOnly; SameSite=Lax")
        elif self.path == "/fixture.torrent" and "fixture_session=synthetic" in self.headers.get("Cookie", ""):
            body = metadata
            self.send_response(200)
            self.send_header("Content-Type", "application/x-bittorrent")
            self.send_header("Content-Disposition", 'attachment; filename="fixture.torrent"')
        else:
            body = b"Unauthorized fixture request"
            self.send_response(403)
            self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, fmt, *args):
        pass
with http.server.HTTPServer(("127.0.0.1", 0), Handler) as server:
    pathlib.Path(sys.argv[1]).write_text(str(server.server_port), encoding="ascii")
    server.serve_forever()
