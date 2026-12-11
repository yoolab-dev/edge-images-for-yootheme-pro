"""Captures one S3 request made by the AWS CLI (the signing reference) and writes it as JSON.

Usage: python3 -I dev/sigv4-capture.py <port> <out.json>   (serves exactly one request)
Used by dev/sigv4-reference.sh; fake credentials only.
"""
import http.server
import json
import sys


class Handler(http.server.BaseHTTPRequestHandler):
    def _capture(self) -> None:
        length = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(length) if length else b""
        auth = self.headers.get("Authorization", "")
        signed = auth.split("SignedHeaders=", 1)[1].split(",", 1)[0].split(";") if "SignedHeaders=" in auth else []
        # Only what the signature covers: no User-Agent or other machine details in the fixture.
        headers = {k.lower(): v for k, v in self.headers.items() if k.lower() in signed or k.lower() == "authorization"}
        with open(sys.argv[2], "w", encoding="utf-8") as fh:
            json.dump({"method": self.command, "path": self.path, "headers": headers, "body_len": len(body)}, fh, indent=1, sort_keys=True)
        self.send_response(200)
        self.send_header("ETag", '"x"')
        self.send_header("Content-Length", "0")
        self.end_headers()

    do_PUT = do_HEAD = do_GET = _capture

    def log_message(self, *args) -> None:  # keep stdout clean
        pass


http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).handle_request()
