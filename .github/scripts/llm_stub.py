"""An OpenAI-compatible model server for the e2e checks of host model access.

It stands in for Ollama or LM Studio on the host: smoke.sh starts it bound to
0.0.0.0, and containers reach it at host.docker.internal. It answers
GET /v1/models with one model and POST /v1/chat/completions with a fixed reply, in
one piece or as a stream.

Usage: python3 llm_stub.py <port>
"""

import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

REPLY = "hello from the odctl stub"
MODEL = "llama3.2"


class Stub(BaseHTTPRequestHandler):
    def _send(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _stream(self, model):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        parts = [({"role": "assistant", "content": REPLY}, None), ({}, "stop")]
        for delta, reason in parts:
            chunk = {
                "id": "chatcmpl-odctl",
                "object": "chat.completion.chunk",
                "created": int(time.time()),
                "model": model,
                "choices": [{"index": 0, "delta": delta, "finish_reason": reason}],
            }
            self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
        self.wfile.write(b"data: [DONE]\n\n")

    def do_GET(self):
        if self.path.rstrip("/") == "/v1/models":
            self._send(
                200,
                {
                    "object": "list",
                    "data": [{"id": MODEL, "object": "model", "owned_by": "odctl"}],
                },
            )
        else:
            self._send(404, {"error": {"message": f"no route {self.path}"}})

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        request = json.loads(self.rfile.read(length) or b"{}")
        if self.path.rstrip("/") != "/v1/chat/completions":
            self._send(404, {"error": {"message": f"no route {self.path}"}})
            return
        if request.get("stream"):
            self._stream(request.get("model", MODEL))
            return
        self._send(
            200,
            {
                "id": "chatcmpl-odctl",
                "object": "chat.completion",
                "created": int(time.time()),
                "model": request.get("model", MODEL),
                "choices": [
                    {
                        "index": 0,
                        "message": {"role": "assistant", "content": REPLY},
                        "finish_reason": "stop",
                    }
                ],
                "usage": {
                    "prompt_tokens": 1,
                    "completion_tokens": 5,
                    "total_tokens": 6,
                },
            },
        )

    def log_message(self, *args):
        pass


# Started only when run as a script, so smoke.sh can import MODEL without
# starting a server.
if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", int(sys.argv[1])), Stub).serve_forever()
