#!/usr/bin/env python3
"""Minimal IPP Get-Printer-Attributes client to probe CUPS path routing."""
import os
import struct
import sys
import urllib.request

HOST = os.environ.get("IPP_PROBE_HOST", "192.168.1.50:631")


def build_req(printer_uri: str) -> bytes:
    def attr(tag: int, name: str, value: bytes) -> bytes:
        return (
            struct.pack(">B", tag)
            + struct.pack(">H", len(name)) + name.encode()
            + struct.pack(">H", len(value)) + value
        )

    uri = printer_uri.encode()
    return (
        b"\x02\x00"                              # IPP 2.0
        b"\x00\x0b"                              # Get-Printer-Attributes
        b"\x00\x00\x00\x01"                      # request-id 1
        b"\x01"                                  # operation-attributes
        + attr(0x47, "attributes-charset", b"utf-8")
        + attr(0x48, "attributes-natural-language", b"en")
        + attr(0x45, "printer-uri", uri)
        + b"\x03"                                # end
    )


def probe(resource: str, uri: str):
    req = urllib.request.Request(
        f"http://{HOST}{resource}",
        data=build_req(uri),
        headers={"Content-Type": "application/ipp"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            body = r.read()
            status = struct.unpack(">h", body[2:4])[0]
            statuses = {
                0x0000: "successful-ok",
                0x0403: "client-error-forbidden",
                0x0404: "client-error-not-found",
                0x0406: "client-error-not-authorized",
                0x0500: "server-error",
            }
            msg = ""
            # crude: find status-message text
            if b"status-message" in body:
                i = body.index(b"status-message")
                ln = struct.unpack(">H", body[i-2:i])[0]
                msg = body[i+len(b"status-message"):i+len(b"status-message")+ln].decode("latin-1")
            print(f"{resource:40s} uri={uri:55s} -> {statuses.get(status, hex(status))} {msg}")
            print(f"    attrs in response: {body.count(chr(0x44).encode())} (0x44=keyword tag count)")
            # print make/model if present (sanitized: grep-friendly text only)
            if b"printer-make-and-model" in body:
                i = body.index(b"printer-make-and-model")
                ln = struct.unpack(">H", body[i-2:i])[0]
                raw = body[i+len(b"printer-make-and-model"):i+len(b"printer-make-and-model")+ln].decode("latin-1")
                print("    make-and-model:", "".join(c if 32 <= ord(c) < 127 else "." for c in raw))
    except Exception as e:
        body = b""
        if hasattr(e, "read"):
            body = e.read()
        txt = body.decode("latin-1", "replace")
        print(f"{resource}: ERROR {e}")
        if "status-message" in txt:
            i = txt.index("status-message")
            print("    body tail:", txt[i:i+120])


probe("/ipp/print", f"ipp://{HOST}/ipp/print")
probe("/ipp/printer", f"ipp://{HOST}/ipp/printer")
probe("/printers/LaserJet_1018", f"ipp://{HOST}/printers/LaserJet_1018")
