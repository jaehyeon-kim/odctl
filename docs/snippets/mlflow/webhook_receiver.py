"""Receives MLflow webhooks on port 8000 and checks each signature.

MLflow signs "<delivery id>.<timestamp>.<body>" with HMAC-SHA256 and the
webhook's secret, and sends it as "v1,<base64>" in X-MLflow-Signature.
"""

import base64
import hashlib
import hmac
import json
import os
from http.server import BaseHTTPRequestHandler, HTTPServer

SECRET = os.environ["WEBHOOK_SECRET"].encode()


class Receiver(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        signed = (
            f"{self.headers.get('X-MLflow-Delivery-Id', '')}."
            f"{self.headers.get('X-MLflow-Timestamp', '')}.".encode()
            + body
        )
        digest = hmac.new(SECRET, signed, hashlib.sha256).digest()
        expected = "v1," + base64.b64encode(digest).decode()
        if not hmac.compare_digest(expected, self.headers.get("X-MLflow-Signature", "")):
            # Answer before reading the body, which an unsigned request may not hold as JSON.
            print("signature BAD")
            self.send_response(401)
            self.end_headers()
            return
        event = json.loads(body)
        print(f"{event['entity']}.{event['action']} signature ok")
        self.send_response(200)
        self.end_headers()

    def log_message(self, *args):
        pass


HTTPServer(("0.0.0.0", 8000), Receiver).serve_forever()
