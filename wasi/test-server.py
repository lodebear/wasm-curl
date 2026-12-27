"""Web server for test-curl-wasi.sh.

Usage: test-server.py CERTIFICATE KEY PORT_FILE

Listens on two free ports of 127.0.0.1, the first for HTTP and the second for
HTTPS, and writes both numbers to PORT_FILE.
"""

import gzip
import json
import ssl
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, status, body, **headers):
        self.send_response(status)
        for name, value in headers.items():
            self.send_header(name.replace("_", "-"), value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def read_body(self):
        if self.headers.get("Transfer-Encoding") != "chunked":
            return self.rfile.read(int(self.headers.get("Content-Length", 0)))
        body = b""
        while size := int(self.rfile.readline(), 16):
            body += self.rfile.read(size)
            self.rfile.readline()
        self.rfile.readline()
        return body

    def handle_request(self):
        body = self.read_body()
        path, _, query = self.path.partition("?")
        kind, _, argument = path[1:].partition("/")
        if kind == "":
            self.reply(200, b"hello\n")
        elif kind == "echo":  # The request as one line of JSON.
            request = {"method": self.command, "query": query, "body": body.decode("latin-1")}
            request["headers"] = dict(self.headers)
            self.reply(200, json.dumps(request).encode() + b"\n")
        elif kind == "size":  # The number of bytes in the request body.
            self.reply(200, b"%d\n" % len(body))
        elif kind == "gzip":
            packed = gzip.compress(b"packed\n")
            self.reply(200, packed, Content_Encoding="gzip")
        elif kind == "redirect":
            self.reply(302, b"moved\n", Location="/")
        elif kind == "cookie":
            self.reply(200, b"", Set_Cookie="id=42; Path=/")
        elif kind == "status":
            self.reply(int(argument), b"status\n")
        elif kind == "bytes":
            data = (b"0123456789abcdef" * (int(argument) // 16 + 1))[: int(argument)]
            part = self.headers.get("Range")
            if not part:
                return self.reply(200, data)
            first, last = part.removeprefix("bytes=").split("-")
            first, last = int(first), int(last or len(data) - 1)
            whole = f"bytes {first}-{last}/{len(data)}"
            self.reply(206, data[first : last + 1], Content_Range=whole)
        elif kind == "hang":  # No answer for longer than any time limit.
            time.sleep(60)
        else:
            self.reply(404, b"not found\n")

    do_GET = do_HEAD = do_POST = do_PUT = do_DELETE = handle_request


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        pass  # A client that stops early is part of the test.


certificate, key, port_file = sys.argv[1:]
plain, secure = Server(("127.0.0.1", 0), Handler), Server(("127.0.0.1", 0), Handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(certificate, key)
secure.socket = context.wrap_socket(secure.socket, server_side=True)
threading.Thread(target=secure.serve_forever, daemon=True).start()
with open(port_file, "w") as output:
    output.write(f"{plain.server_port} {secure.server_port}\n")
plain.serve_forever()
