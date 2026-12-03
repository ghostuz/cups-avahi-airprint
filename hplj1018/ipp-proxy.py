#!/usr/bin/env python3
"""IPP path proxy for CUPS.

Android OEM print services (Mopria) manual "add by IP" only probe the
standard IPP paths /ipp/print and /ipp/printer (RFC 3510).  CUPS does not
implement those paths - it serves printers only under /printers/<name> -
so the probe gets "printer or class does not exist" and the phone reports
"no printer found" even though the queue is perfectly healthy.

This proxy owns port 631 and forwards everything to cupsd on port 632,
rewriting the printer-uri attribute inside IPP request bodies:
    ipp://<host>:631/ipp/print   -> ipp://127.0.0.1:632/printers/<queue>
    ipp://<host>:631/ipp/printer -> ipp://127.0.0.1:632/printers/<queue>
Anything else (web UI, other IPP paths, admin forms) passes through
untouched.  No external dependencies - stdlib only.

Environment:
    HPLJ1018_QUEUE     target queue name (default: first queue whose
                       device-uri mentions 1018)
    IPP_PROXY_UPSTREAM upstream host:port (default 127.0.0.1:632)
    IPP_PROXY_LISTEN   listen host:port (default 0.0.0.0:631)
"""

import http.client
import http.server
import os
import re
import struct
import subprocess
import sys
import threading

LISTEN = os.environ.get("IPP_PROXY_LISTEN", "0.0.0.0:631")
UPSTREAM = os.environ.get("IPP_PROXY_UPSTREAM", "127.0.0.1:632")
QUEUE = os.environ.get("HPLJ1018_QUEUE", "")

URI_RE = re.compile(
    rb"(?P<head>\x45\x00\x0bprinter-uri)(?P<vlen>..)"
    rb"(?P<uri>ipp://[^/]+:(?P<port>\d+)/(?P<path>ipp/printer|ipp/print))"
)


_queue_cache = {"name": "", "at": 0.0}


def find_queue():
    import time

    now = time.monotonic()
    if _queue_cache["name"] and now - _queue_cache["at"] < 60:
        return _queue_cache["name"]
    name = QUEUE
    if not name:
        try:
            out = subprocess.run(
                ["lpstat", "-v"], capture_output=True, text=True, timeout=10
            ).stdout
            for line in out.splitlines():
                if "1018" in line and line.startswith("device for "):
                    name = line.split()[2].rstrip(":")
                    break
        except Exception:
            pass
    _queue_cache.update(name=name, at=now)
    return name


def rewrite_ipp_body(body: bytes, queue: str) -> bytes:
    if not queue:
        return body

    def repl(m):
        new_uri = "ipp://%s/printers/%s" % (UPSTREAM, queue)
        nb = new_uri.encode()
        return (
            m.group("head")
            + struct.pack(">H", len(nb))
            + nb
        )

    return URI_RE.sub(repl, body)


class ProxyHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _forward(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        is_ipp = self.headers.get("Content-Type", "").startswith(
            "application/ipp"
        )
        queue = find_queue() if is_ipp else ""
        path = self.path
        if is_ipp:
            body = rewrite_ipp_body(body, queue)
            # normalize the HTTP path as well: cupsd never sees the
            # Mopria-style paths at all
            base, _, query = self.path.partition("?")
            if base in ("/ipp/print", "/ipp/printer") and queue:
                path = "/printers/" + queue + ("?" + query if query else "")

        try:
            conn = http.client.HTTPConnection(
                *UPSTREAM.split(":"), timeout=30
            )
            # http.client re-sets Content-Length from the body; forwarding
            # the original one produces duplicate CL headers that cupsd's
            # parser rejects with 400.  Expect: 100-continue is already
            # consumed by this proxy, so drop it too.  Drop Host as well:
            # cupsd rejects loopback connections whose Host header is a
            # foreign IP (DNS-rebinding protection) - http.client fills in
            # the upstream's own Host instead.
            headers = {
                k: v
                for k, v in self.headers.items()
                if k.lower()
                not in (
                    "content-length",
                    "expect",
                    "transfer-encoding",
                    "connection",
                    "host",
                )
            }
            conn.request(
                self.command,
                path,
                body=body or None,
                headers=headers,
            )
            resp = conn.getresponse()
            data = resp.read()
            self.send_response(resp.status, resp.reason)
            for k, v in resp.getheaders():
                if k.lower() not in ("transfer-encoding", "connection"):
                    self.send_header(k, v)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            conn.close()
        except OSError:
            self.send_response(502)
            self.send_header("Content-Length", "0")
            self.end_headers()

    do_GET = _forward
    do_POST = _forward
    do_HEAD = _forward
    do_PUT = _forward

    def log_message(self, fmt, *args):
        sys.stderr.write(
            "[ipp-proxy] %s %s\n" % (self.address_string(), fmt % args)
        )


def main():
    host, port = LISTEN.rsplit(":", 1)
    queue = find_queue()
    print(
        "[ipp-proxy] listening %s -> %s (queue: %s)"
        % (LISTEN, UPSTREAM, queue or "auto-detect"),
        flush=True,
    )
    srv = http.server.ThreadingHTTPServer((host, int(port)), ProxyHandler)
    srv.daemon_threads = True
    srv.serve_forever()


if __name__ == "__main__":
    main()
