"""Answers every request with HTTP 200 and a page saying why DefectDojo isn't running.
Railway's healthcheck passes, so the deploy stays up and shows the page instead of
restarting in a loop. Usage: notice.py PORT TITLE BODY"""
import html
import signal
import socket
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

port, title, body = int(sys.argv[1]), sys.argv[2], sys.argv[3]
page = f"""<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="refresh" content="30">
<title>DefectDojo is not running</title>
<style>body{{font:16px/1.5 system-ui,sans-serif;max-width:42rem;margin:4rem auto;padding:0 1rem;color:#222}}
h1{{font-size:1.4rem}}p{{white-space:pre-line}}</style></head>
<body><h1>DefectDojo is not running: {html.escape(title)}</h1><p>{html.escape(body)}</p>
<p>Fix it in the service's Variables tab on Railway; changing a variable redeploys the service.
The deploy logs have the details. This page reloads every 30 seconds.</p>
</body></html>""".encode()


class Handler(BaseHTTPRequestHandler):
    def _send(self, with_body=True):
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(page)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        if with_body:
            self.wfile.write(page)
        self.close_connection = True

    def do_GET(self):
        self._send()

    def do_HEAD(self):
        self._send(False)

    def do_POST(self):
        self._send()

    def log_message(self, *args):
        pass


class Server(ThreadingHTTPServer):
    address_family = socket.AF_INET6  # [::] with v6only off also takes IPv4
    daemon_threads = True
    allow_reuse_address = True

    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        super().server_bind()


# As the container's PID 1 (the entrypoint execs it), SIGTERM would be ignored without a handler.
signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
print(f"railway: serving the notice page on port {port}", flush=True)
Server(("::", port), Handler).serve_forever()
