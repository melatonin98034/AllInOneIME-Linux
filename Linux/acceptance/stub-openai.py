#!/usr/bin/env python3
"""A local OpenAI-compatible stub for the Linux shell's AI acceptance (repo rule: tests are offline and
free — stub the provider). It answers POST */chat/completions with a fixed streamed reply, so the whole
chain — config, secret store, HTTP, SSE parsing, the panel, the commit — runs with no network and no key.

The reply is fixed on purpose: three plain lines, which the core's candidate parser takes as the three
versions of a rewrite. It is a fake's answer, and the acceptance says so; a real provider is verified only
with the owner's key.

Every request is logged as one JSON line (time, path, model, whether an Authorization header was present,
the message count) — never the key itself, never the typed text beyond a short excerpt of the last user
message, which is the prompt the core built, not the user's sentence alone.

Usage: stub-openai.py [port] [logfile]     (default 18099, ./stub-openai.log)
"""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 18099
LOG = sys.argv[2] if len(sys.argv) > 2 else "stub-openai.log"

REPLY_LINES = [
    "今天天气晴朗，正是出门走走的好时候。",
    "今日天朗气清，适合外出散步。",
    "天气这么好，不如出去走走。",
]


def chunk(text):
    body = {"id": "chatcmpl-stub", "object": "chat.completion.chunk", "created": 0,
            "model": "stub-1", "choices": [{"index": 0, "delta": {"content": text}, "finish_reason": None}]}
    return "data: " + json.dumps(body, ensure_ascii=False) + "\n\n"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):  # the server's own log stays out of the acceptance output
        pass

    def do_POST(self):
        if not self.path.endswith("/chat/completions"):
            self.send_error(404)
            return
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b"{}"
        try:
            request = json.loads(raw.decode("utf-8"))
        except Exception:
            request = {}
        messages = request.get("messages") or []
        last_user = next((m.get("content") for m in reversed(messages) if m.get("role") == "user"), "")
        with open(LOG, "a", encoding="utf-8") as log:
            log.write(json.dumps({
                "time": time.strftime("%H:%M:%S"),
                "path": self.path,
                "model": request.get("model"),
                "stream": request.get("stream"),
                "authorization_present": bool(self.headers.get("Authorization")),
                "messages": len(messages),
                "last_user_excerpt": (last_user if isinstance(last_user, str) else "")[:80],
            }, ensure_ascii=False) + "\n")
        payload = "".join(chunk(line + "\n") for line in REPLY_LINES) + "data: [DONE]\n\n"
        data = payload.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        # Dribbled out so the panel's streaming states are exercised, not just the final one.
        for piece in payload.split("\n\n"):
            if piece:
                self.wfile.write((piece + "\n\n").encode("utf-8"))
                self.wfile.flush()
                time.sleep(0.15)


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
