// The Z8 browser's stream client in the page (CFG-1302 S3, static/neko.js) against a fake WebSocket (neko behind AFOS's /browser/ws)
// and a fake RTCPeerConnection: the signalling in order, the heartbeat, a renegotiation, and input that waits for control.
// node --test prototypes/aos-shell/tests/neko.test.mjs (tests/test_neko_js.py runs it inside pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const N = createRequire(import.meta.url)("../static/neko.js");
const tick = () => new Promise((r) => setTimeout(r, 0));

function fakes() {
  const box = { sockets: [], pcs: [] };
  class WS {
    constructor(url) { this.url = url; this.readyState = 1; this.sent = []; box.sockets.push(this); }
    send(s) { this.sent.push(JSON.parse(s)); }
    close() { this.readyState = 3; this.onclose && this.onclose({ reason: "" }); }
    push(m) { this.onmessage({ data: JSON.stringify(m) }); }
  }
  class PC {
    constructor(cfg) { this.cfg = cfg; this.calls = []; this.closed = false; box.pcs.push(this); }
    async setRemoteDescription(d) { this.calls.push(["remote", d]); }
    async createAnswer() { return { type: "answer", sdp: "v=0 answer" }; }
    async setLocalDescription(d) { this.calls.push(["local", d]); }
    async addIceCandidate(c) { this.calls.push(["cand", c]); }
    close() { this.closed = true; }
  }
  return { box, WS, PC };
}
const events = (ws) => ws.sent.map((m) => m.event);

test("the page's stream: init → request, provide → answer with the ICE servers, candidates both ways, tracks out, heartbeat answered", async () => {
  const { box, WS, PC } = fakes(), tracks = [], states = [], screens = [];
  const c = new N.Client({ url: "ws://127.0.0.1:8431/browser/ws", WebSocket: WS, RTCPeerConnection: PC,
    onTrack: (t) => tracks.push(t), onState: (s) => states.push(s), onScreen: (s) => screens.push(s) });
  c.start(); c.start();
  assert.equal(box.sockets.length, 1, "one socket");
  const ws = box.sockets[0];
  assert.equal(ws.url, "ws://127.0.0.1:8431/browser/ws", "AFOS's own door: the page never talks to neko itself");
  ws.push({ event: "system/init", payload: { session_id: "me", control_host: { has_host: false }, screen_size: { width: 1920, height: 1080, rate: 30 } } });
  await tick();
  assert.deepEqual(ws.sent[0], { event: "signal/request", payload: { video: {}, audio: {} } });
  assert.deepEqual(screens, [{ width: 1920, height: 1080 }]);
  ws.push({ event: "signal/provide", payload: { sdp: "v=0 offer", iceservers: [{ urls: ["turn:vps:3478"], username: "u", credential: "c" }, { urls: ["stun:x"] }] } });
  await tick(); await tick();
  const pc = box.pcs[0];
  assert.deepEqual(pc.cfg, { iceServers: [{ urls: ["turn:vps:3478"], username: "u", credential: "c" }, { urls: ["stun:x"] }] });
  assert.deepEqual(pc.calls.slice(0, 2), [["remote", { type: "offer", sdp: "v=0 offer" }], ["local", { type: "answer", sdp: "v=0 answer" }]]);
  assert.deepEqual(ws.sent.at(-1), { event: "signal/answer", payload: { sdp: "v=0 answer" } });
  pc.onicecandidate({ candidate: { toJSON: () => ({ candidate: "candidate:1 1 udp 1 192.0.2.10 5000 typ host", sdpMid: "0", sdpMLineIndex: 0 }) } });
  assert.deepEqual(ws.sent.at(-1).event, "signal/candidate");
  assert.equal(ws.sent.at(-1).payload.sdpMid, "0");
  ws.push({ event: "signal/candidate", payload: { candidate: "candidate:2", sdpMid: "0", sdpMLineIndex: 0 } });
  await tick();
  assert.deepEqual(pc.calls.at(-1), ["cand", { candidate: "candidate:2", sdpMid: "0", sdpMLineIndex: 0 }]);
  pc.ontrack({ track: "video-track", streams: ["s"] });
  assert.deepEqual(tracks, ["video-track"]);
  pc.connectionState = "connected"; pc.onconnectionstatechange();
  assert.equal(c.state, "playing");
  ws.push({ event: "system/heartbeat" });
  await tick();
  assert.deepEqual(ws.sent.at(-1), { event: "client/heartbeat" });
  ws.push({ event: "signal/offer", payload: { sdp: "v=0 renegotiated" } });   // a renegotiation keeps the connection
  await tick(); await tick();
  assert.equal(box.pcs.length, 1);
  assert.deepEqual(pc.calls.at(-2), ["remote", { type: "offer", sdp: "v=0 renegotiated" }]);
  ws.push({ event: "screen/updated", payload: { id: "x", width: 1280, height: 720, rate: 30 } });
  await tick();
  assert.deepEqual(c.screen, { width: 1280, height: 720 });
  c.stop();
  assert.equal(pc.closed, true); assert.equal(ws.readyState, 3); assert.equal(c.state, "idle");
  assert.ok(states.includes("negotiating"));
});

test("input waits for control: the first asks for it once; once he is the host it goes out in order; another device taking it over asks again", async () => {
  const { box, WS, PC } = fakes();
  const c = new N.Client({ url: "ws://x/browser/ws", WebSocket: WS, RTCPeerConnection: PC });
  c.start();
  const ws = box.sockets[0];
  ws.push({ event: "system/init", payload: { session_id: "me", control_host: { has_host: true, host_id: "phone" }, screen_size: { width: 1920, height: 1080 } } });
  await tick();
  assert.equal(c.move(10, 20), false);
  c.down(1, 10, 20); c.up(1, 10, 20); c.key(0x61, true); c.key(0x61, false);
  assert.deepEqual(events(ws).filter((e) => e.startsWith("control/")), ["control/request"], "asked once, nothing else yet");
  ws.push({ event: "control/host", payload: { has_host: true, host_id: "me" } });
  await tick();
  assert.deepEqual(events(ws).filter((e) => e.startsWith("control/")),
    ["control/request", "control/move", "control/buttondown", "control/buttonup", "control/keydown", "control/keyup"]);
  assert.deepEqual(ws.sent.find((m) => m.event === "control/buttondown").payload, { code: 1, x: 10, y: 20 });
  assert.deepEqual(ws.sent.find((m) => m.event === "control/keydown").payload, { keysym: 0x61 });
  c.scroll(0, 120, 5, 6);
  assert.deepEqual(ws.sent.at(-1), { event: "control/scroll", payload: { x: 5, y: 6, delta_x: 0, delta_y: 120, control_key: false } });
  ws.push({ event: "control/host", payload: { has_host: true, host_id: "phone" } });   // he typed on the phone
  await tick();
  c.move(1, 1);
  assert.equal(ws.sent.at(-1).event, "control/request", "back at the PC: control asked for again");
});

test("a closed socket ends the stream; garbage is ignored", async () => {
  const { box, WS, PC } = fakes(), states = [];
  const c = new N.Client({ url: "ws://x/browser/ws", WebSocket: WS, RTCPeerConnection: PC, onState: (s) => states.push(s) });
  c.start();
  const ws = box.sockets[0];
  ws.onmessage({ data: "{not json" });
  ws.push({ event: "signal/provide", payload: { sdp: 42 } });
  await tick();
  assert.equal(box.pcs.length, 0);
  ws.close();
  assert.equal(c.state, "closed"); assert.equal(c.ws, null);
});
