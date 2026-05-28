#!/usr/bin/env python3
"""fake_oh_server.py — a minimal fake OpenHands server for the Ralph
openhands-conversation runner integration test (PRD
POCKETHANDS_RALPH_MULTI_MODEL_RUNNER §10.2).

It answers exactly the three endpoints the runner uses, plus /api/health:

  POST /api/v1/app-conversations                    -> {"id": "conv-int-001", ...}
  POST /api/v1/app-conversations/{id}/send-message  -> {"status": "ok"}
  GET  /api/v1/conversation/{id}/events/search      -> one assistant message
       whose LAST line is the scripted marker (default RALPH_ITER_OK)
  GET  /api/health                                  -> {"status": "ok"}

Binds 127.0.0.1:0 (ephemeral port) and writes the chosen port to --port-file so
the test never races on a fixed port. Every request is appended to --log-file as
"METHOD PATH" so the test can assert which endpoints were really hit over the
wire. Stdlib only — no external deps, no docker, nothing to background for long.
"""
import argparse
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def make_handler(marker, log_file):
    class Handler(BaseHTTPRequestHandler):
        def _record(self):
            if log_file:
                with open(log_file, "a") as fh:
                    fh.write("{} {}\n".format(self.command, self.path))

        def _drain_body(self):
            n = int(self.headers.get("Content-Length") or 0)
            if n:
                self.rfile.read(n)

        def _send(self, obj, code=200):
            body = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):  # silence the default stderr spam
            return

        def do_GET(self):
            self._record()
            if self.path.startswith("/api/health"):
                return self._send({"status": "ok"})
            if "/events/search" in self.path:
                return self._send({
                    "events": [{
                        "event_type": "message",
                        "role": "assistant",
                        "timestamp": "2026-05-28T05:00:00.000000Z",
                        "content": [{
                            "type": "text",
                            "text": "Completed the iter task.\n{}".format(marker),
                        }],
                    }]
                })
            return self._send({"error": "not found"}, 404)

        def do_POST(self):
            self._record()
            self._drain_body()
            if self.path.endswith("/send-message"):
                return self._send({"status": "ok"})
            if self.path.endswith("/app-conversations"):
                return self._send({
                    "id": "conv-int-001",
                    "conversation_id": "conv-int-001",
                    "status": "RUNNING",
                })
            return self._send({"error": "not found"}, 404)

    return Handler


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port-file", required=True)
    ap.add_argument("--log-file", default="")
    ap.add_argument("--marker", default="RALPH_ITER_OK")
    args = ap.parse_args()

    httpd = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(args.marker, args.log_file))
    port = httpd.server_address[1]
    with open(args.port_file, "w") as fh:
        fh.write(str(port))
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
