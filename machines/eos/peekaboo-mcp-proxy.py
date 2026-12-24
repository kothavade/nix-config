"""Rewrite Tailscale Serve requests so Peekaboo's loopback MCP
listener accepts them.

Peekaboo admits only Host/Origin values of 127.0.0.1, localhost, or [::1].
Tailscale Serve preserves the MagicDNS Host (and a browser Origin), so this
loopback proxy sits between Serve and Peekaboo.
"""

from __future__ import annotations

import http.client
import http.server
import sys

LISTEN_HOST = "127.0.0.1"
LISTEN_PORT = 8768
BACKEND_HOST = "127.0.0.1"
BACKEND_PORT = 8767
BACKEND_HOST_HEADER = f"{BACKEND_HOST}:{BACKEND_PORT}"
# Peekaboo cancels a tool call at 120s; leave a little room for the reply.
BACKEND_TIMEOUT_SECONDS = 130

HOP_BY_HOP = {
    "connection",
    "keep-alive",
    "proxy-authenticate",
    "proxy-authorization",
    "te",
    "trailers",
    "transfer-encoding",
    "upgrade",
    "host",
    "origin",
}


class PeekabooProxy(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt: str, *args) -> None:
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    def do_GET(self) -> None:
        self._forward()

    def do_HEAD(self) -> None:
        self._forward()

    def do_POST(self) -> None:
        self._forward()

    def do_PUT(self) -> None:
        self._forward()

    def do_PATCH(self) -> None:
        self._forward()

    def do_DELETE(self) -> None:
        self._forward()

    def do_OPTIONS(self) -> None:
        self._forward()

    def _forward(self) -> None:
        length = int(self.headers.get("Content-Length", "0") or "0")
        body = self.rfile.read(length) if length else b""
        headers = {
            key: value
            for key, value in self.headers.items()
            if (
                key.lower() not in HOP_BY_HOP
                and not key.lower().startswith("x-forwarded-")
                and not key.lower().startswith("tailscale-")
            )
        }
        headers["Host"] = BACKEND_HOST_HEADER
        conn = http.client.HTTPConnection(
            BACKEND_HOST, BACKEND_PORT, timeout=BACKEND_TIMEOUT_SECONDS
        )
        try:
            conn.request(self.command, self.path, body=body, headers=headers)
            response = conn.getresponse()
            payload = response.read()
        except OSError:
            self.send_error(502, "Peekaboo MCP backend unavailable")
            return
        finally:
            conn.close()

        self.send_response(response.status, response.reason)
        for key, value in response.getheaders():
            if key.lower() in {
                "transfer-encoding",
                "connection",
                "content-length",
            }:
                continue
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(payload)


def main() -> None:
    server = http.server.ThreadingHTTPServer(
        (LISTEN_HOST, LISTEN_PORT), PeekabooProxy
    )
    server.serve_forever()


if __name__ == "__main__":
    main()
