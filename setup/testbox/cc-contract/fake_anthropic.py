#!/usr/bin/env python3
"""fake_anthropic.py — a fake Anthropic Messages API on loopback, scripted turns, no model (CFG-1542 S3; plan
docs/plans/2026-12-16-cfg1542-update-proof-answering.md §2(b)). A real Claude Code binary pointed at it with
ANTHROPIC_BASE_URL=http://127.0.0.1:<port> and ANTHROPIC_AUTH_TOKEN=fake (ANTHROPIC_API_KEY unset, as
setup/scripts/afleet-local-model.sh does for a local model) gets, per POST /v1/messages of its main agent loop, the next
scripted assistant turn as the Messages API streams it (SSE: message_start, ping, content_block_start / content_block_delta
(text_delta, input_json_delta) / content_block_stop, message_delta, message_stop) — or the whole message when the request
has no "stream": true. Every request body it receives is recorded, so a test can read the tool_result the binary sent
back after a tool_use.

  fake_anthropic.py serve --scenario <json> --record <dir> [--port N]
      prints `LISTENING http://127.0.0.1:<port>` and serves until SIGTERM/SIGINT.
  fake_anthropic.py frame --turn <json>
      prints the SSE text of one turn (tests of the framing without a socket).

Scenario JSON (the turns part; the runner's keys are documented in turns_probe.py): {"turns": [{"content": [<assistant
content blocks: {"type": "text", "text"} | {"type": "tool_use", "name", "input", ["id"]}>], "stop_reason": "end_turn" |
"tool_use"}, ...], "main_tool": "AskUserQuestion"}. The MAIN loop is told from side requests (title summaries,
suggestions, classifiers — the binary makes them against the same endpoint) by its `tools`: a request whose tools include
`main_tool` takes the next turn; a side request gets a one-word text answer. Past the last turn the main loop gets a text
turn "SCENARIO_EXHAUSTED" with end_turn, so a runaway loop ends.

Records, one JSON file per request in --record: main-NNN.json {"turn": <index served>, "method", "path", "headers",
"body"}, side-NNN.json, other-NNN.json (every other path: count_tokens, models, pings — answered minimally: count_tokens
{"input_tokens": 1}, GET /v1/models one model, anything else 404; the record is how an unknown startup call is found).
Tool_use ids are deterministic: toolu_fake_<turn>_<block> unless the block carries "id". Loopback only, standard library
only. Tests: setup/tests/test-cc-contract-turns.sh.
"""
import argparse
import json
import os
import signal
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODEL_FALLBACK = "claude-fake-0"
SIDE_TEXT = "ok"
EXHAUSTED = {"content": [{"type": "text", "text": "SCENARIO_EXHAUSTED"}], "stop_reason": "end_turn"}
CHUNK = 24   # characters per text_delta / input_json_delta: several deltas per block, as the real stream has


def sse(event, data):
    """One SSE frame: `event: <name>\\ndata: <json>\\n\\n`."""
    return "event: %s\ndata: %s\n\n" % (event, json.dumps(data, separators=(",", ":")))


def chunks(s):
    return [s[i:i + CHUNK] for i in range(0, len(s), CHUNK)] or [""]


def block_id(turn_index, block_index, block):
    return block.get("id") or "toolu_fake_%d_%d" % (turn_index, block_index)


def block_frames(i, block, turn_index):
    """The frames of one content block: start, its deltas, stop."""
    if block.get("type") == "tool_use":
        bid = block_id(turn_index, i, block)
        out = [sse("content_block_start", {"type": "content_block_start", "index": i,
                                           "content_block": {"type": "tool_use", "id": bid, "name": block["name"], "input": {}}})]
        for part in chunks(json.dumps(block.get("input") or {}, separators=(",", ":"))):
            out.append(sse("content_block_delta", {"type": "content_block_delta", "index": i,
                                                   "delta": {"type": "input_json_delta", "partial_json": part}}))
    else:
        out = [sse("content_block_start", {"type": "content_block_start", "index": i, "content_block": {"type": "text", "text": ""}})]
        for part in chunks(block.get("text", "")):
            out.append(sse("content_block_delta", {"type": "content_block_delta", "index": i, "delta": {"type": "text_delta", "text": part}}))
    out.append(sse("content_block_stop", {"type": "content_block_stop", "index": i}))
    return out


def stream_frames(turn, model, turn_index=0, msg_id="msg_fake"):
    """The whole SSE text for one assistant turn, in the order the Messages API streams it."""
    message = {"id": msg_id, "type": "message", "role": "assistant", "model": model, "content": [],
               "stop_reason": None, "stop_sequence": None, "usage": {"input_tokens": 10, "output_tokens": 1}}
    out = [sse("message_start", {"type": "message_start", "message": message}), sse("ping", {"type": "ping"})]
    for i, block in enumerate(turn.get("content") or []):
        out.extend(block_frames(i, block, turn_index))
    out.append(sse("message_delta", {"type": "message_delta", "delta": {"stop_reason": turn.get("stop_reason", "end_turn"),
                                                                        "stop_sequence": None}, "usage": {"output_tokens": 20}}))
    out.append(sse("message_stop", {"type": "message_stop"}))
    return "".join(out)


def full_message(turn, model, turn_index=0, msg_id="msg_fake"):
    """The non-streaming response body for one turn (the same blocks, ids as the stream would give them)."""
    content = []
    for i, block in enumerate(turn.get("content") or []):
        if block.get("type") == "tool_use":
            content.append({"type": "tool_use", "id": block_id(turn_index, i, block), "name": block["name"], "input": block.get("input") or {}})
        else:
            content.append({"type": "text", "text": block.get("text", "")})
    return {"id": msg_id, "type": "message", "role": "assistant", "model": model, "content": content,
            "stop_reason": turn.get("stop_reason", "end_turn"), "stop_sequence": None, "usage": {"input_tokens": 10, "output_tokens": 20}}


def is_main(body, main_tool):
    """The main agent loop's request: its tools include the scenario's main tool."""
    tools = body.get("tools") if isinstance(body, dict) else None
    return any(isinstance(t, dict) and t.get("name") == main_tool for t in (tools or []))


class Script:
    """The scenario's turns and the request records; one per server, shared by the handler threads."""

    def __init__(self, scenario, record_dir):
        self.turns = scenario.get("turns") or []
        self.main_tool = scenario.get("main_tool", "AskUserQuestion")
        self.record_dir = record_dir
        self.lock = threading.Lock()
        self.counts = {"main": 0, "side": 0, "other": 0}
        os.makedirs(record_dir, exist_ok=True)

    def record(self, kind, rec):
        """Write <kind>-NNN.json; returns the index (main: the turn served)."""
        with self.lock:
            n = self.counts[kind]
            self.counts[kind] = n + 1
        rec = dict(rec, turn=n) if kind == "main" else rec
        path = os.path.join(self.record_dir, "%s-%03d.json" % (kind, n + 1))
        with open(path + ".tmp", "w") as f:
            json.dump(rec, f, indent=1)
        os.replace(path + ".tmp", path)
        return n

    def turn_for(self, body):
        """(kind, turn): the next scripted turn for a main request, the one-word side turn otherwise."""
        if is_main(body, self.main_tool):
            n = self.counts["main"]
            return "main", (self.turns[n] if n < len(self.turns) else EXHAUSTED)
        return "side", {"content": [{"type": "text", "text": SIDE_TEXT}], "stop_reason": "end_turn"}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    script = None   # set by serve()

    def log_message(self, fmt, *args):   # quiet; the records are the log
        pass

    def _read_body(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        try:
            return json.loads(raw.decode("utf-8")) if raw else {}
        except ValueError:
            return {"_raw": raw.decode("utf-8", "replace")}

    def _rec(self, body):
        return {"method": self.command, "path": self.path, "headers": {k: v for k, v in self.headers.items()}, "body": body}

    def _send(self, code, payload, ctype="application/json"):
        data = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        body = self._read_body()
        path = self.path.split("?")[0]
        if path.endswith("/v1/messages"):
            return self._messages(body)
        if path.endswith("/v1/messages/count_tokens"):
            self.script.record("other", self._rec(body))
            return self._send(200, {"input_tokens": 1})
        self.script.record("other", self._rec(body))
        self._send(404, {"type": "error", "error": {"type": "not_found_error", "message": "fake: no such route %s" % path}})

    def do_GET(self):
        path = self.path.split("?")[0]
        self.script.record("other", self._rec(None))
        if path.endswith("/v1/models"):
            return self._send(200, {"data": [{"id": MODEL_FALLBACK, "type": "model", "display_name": "Fake", "created_at": "2026-01-01T00:00:00Z"}],
                                    "has_more": False, "first_id": MODEL_FALLBACK, "last_id": MODEL_FALLBACK})
        self._send(404, {"type": "error", "error": {"type": "not_found_error", "message": "fake: no such route %s" % path}})

    def do_HEAD(self):
        self.script.record("other", self._rec(None))
        self.send_response(404); self.send_header("Content-Length", "0"); self.end_headers()

    def _messages(self, body):
        kind, turn = self.script.turn_for(body)
        n = self.script.record(kind, self._rec(body))
        model = body.get("model") or MODEL_FALLBACK if isinstance(body, dict) else MODEL_FALLBACK
        msg_id = "msg_fake_%s_%d" % (kind, n + 1)
        if isinstance(body, dict) and body.get("stream"):
            data = stream_frames(turn, model, n, msg_id).encode()
            return self._send(200, data, ctype="text/event-stream; charset=utf-8")
        self._send(200, full_message(turn, model, n, msg_id))


def serve(scenario_path, record_dir, port):
    with open(scenario_path) as f:
        scenario = json.load(f)
    Handler.script = Script(scenario, record_dir)
    srv = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    srv.daemon_threads = True
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: threading.Thread(target=srv.shutdown, daemon=True).start())
    print("LISTENING http://127.0.0.1:%d" % srv.server_address[1], flush=True)
    srv.serve_forever()
    srv.server_close()


def start_in_thread(scenario, record_dir):
    """For an in-process runner: (server, base_url); stop with server.shutdown()."""
    Handler.script = Script(scenario, record_dir)
    srv = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    srv.daemon_threads = True
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, "http://127.0.0.1:%d" % srv.server_address[1]


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("serve"); s.add_argument("--scenario", required=True); s.add_argument("--record", required=True)
    s.add_argument("--port", type=int, default=0)
    f = sub.add_parser("frame"); f.add_argument("--turn", required=True, help="one turn as JSON text or @file")
    f.add_argument("--model", default=MODEL_FALLBACK); f.add_argument("--index", type=int, default=0)
    args = ap.parse_args(argv[1:])
    if args.cmd == "frame":
        text = open(args.turn[1:]).read() if args.turn.startswith("@") else args.turn
        sys.stdout.write(stream_frames(json.loads(text), args.model, args.index))
        return 0
    serve(args.scenario, args.record, args.port)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
