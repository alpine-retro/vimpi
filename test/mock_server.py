#!/usr/bin/env python3
"""Tiny OpenAI-compatible mock used by the vimpi test suite.

First request streams a short text plus a bash tool call.  Once the tool result
is present in the conversation it streams a final answer.  No dependencies
beyond Python 3.
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        body = json.loads(self.rfile.read(n) or b"{}")
        messages = body.get("messages", [])
        has_tool = any(m.get("role") == "tool" for m in messages)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()

        def send(obj):
            self.wfile.write(b"data: " + json.dumps(obj).encode() + b"\n\n")
            self.wfile.flush()

        if not has_tool:
            send({"choices": [{"delta": {"content": "Hello from mock. "}}]})
            send({"choices": [{"delta": {"tool_calls": [{
                "index": 0,
                "id": "call_1",
                "type": "function",
                "function": {"name": "bash", "arguments": "{\"command\":\"echo tool-ok\"}"},
            }]}}]})
            send({"choices": [{"delta": {}, "finish_reason": "tool_calls"}],
                  "usage": {"prompt_tokens": 10, "completion_tokens": 5}})
        else:
            send({"choices": [{"delta": {"content": "All done."}}]})
            send({"choices": [{"delta": {}, "finish_reason": "stop"}],
                  "usage": {"prompt_tokens": 20, "completion_tokens": 2}})
        self.wfile.write(b"data: [DONE]\n\n")
        self.wfile.flush()


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
    HTTPServer(("127.0.0.1", port), Handler).serve_forever()


if __name__ == "__main__":
    main()
