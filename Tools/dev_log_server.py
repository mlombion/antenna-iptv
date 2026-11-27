#!/usr/bin/env python3
"""Receives the log lines the LG app sends in a dev build (Tools/package_lg.sh --dev http://<this-mac>:8799).
Prints each line and keeps them in /tmp/lg-antenna.log. Dev tool only: release builds send nothing."""
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlparse, parse_qs

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8799
LOG = "/tmp/lg-antenna.log"


class H(BaseHTTPRequestHandler):
    def do_GET(self):
        q = parse_qs(urlparse(self.path).query)
        msg = (q.get("m") or [""])[0]
        if msg:
            line = f"{self.client_address[0]}  {msg}"
            print(line, flush=True)
            with open(LOG, "a") as f:
                f.write(line + "\n")
        self.send_response(204)
        self.end_headers()

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    print(f"Listening for LG app logs on :{PORT}, writing {LOG}", flush=True)
    HTTPServer(("0.0.0.0", PORT), H).serve_forever()
