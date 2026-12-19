"use strict";
// The Z8 browser's stream in the page (CFG-1302 S3, design §2.2): a small client of neko v3's signalling — the page holds no
// credential; it opens AFOS's /browser/ws, which AFOS splices to neko with AFOS's own token (aos/browserproxy.py). Messages are
// {event, payload} JSON. The flow: neko says system/init (its session, the screen size, who controls) → we ask for the stream
// (signal/request) → neko offers (signal/provide: its SDP, the ICE servers) → we answer (signal/answer) → candidates both ways
// (signal/candidate) → the video and audio tracks reach onTrack; media then goes straight between the page and neko's UDP mux on the
// LAN (design: "media direct on the LAN"), never through AFOS. neko's heartbeat is answered. Input goes over the same socket
// (neko's keyboard/mouse fallback: control/move, control/buttondown|up, control/keydown|up, control/scroll) — and only once this
// session holds control: the first input asks for it (control/request), and "control goes to the device that typed last"
// (design §2.2). WebSocket and RTCPeerConnection are injected: tests/neko.test.mjs drives it with fakes.
// Loaded as a classic script (global `NekoClient`) and required by node.
const NekoClient = (() => {
  const HEARTBEAT = "client/heartbeat";
  class Client {
    constructor({ url, WebSocket: WS, RTCPeerConnection: PC, onTrack, onState, onScreen } = {}) {
      this.url = url; this.WS = WS; this.PC = PC;
      this.onTrack = onTrack || (() => {}); this.onState = onState || (() => {}); this.onScreen = onScreen || (() => {});
      this.ws = null; this.pc = null; this.id = null; this.host = null; this.screen = null; this.asked = false; this.queue = [];
      this.state = "idle";
    }
    get hosting() { return !!this.id && this.host === this.id; }
    set_(state, detail = "") { this.state = state; this.onState(state, detail); }
    start() {
      if (this.ws) return;
      const ws = new this.WS(this.url);
      this.ws = ws;
      this.set_("connecting");
      ws.onmessage = (e) => { let m; try { m = JSON.parse(e.data); } catch { return; } this.on(m).catch((err) => this.set_("error", String(err && err.message || err))); };
      ws.onclose = (e) => { if (this.ws !== ws) return; this.ws = null; this.closePc(); this.set_("closed", (e && e.reason) || ""); };
      ws.onerror = () => {};
    }
    stop() {
      const ws = this.ws;
      this.ws = null; this.closePc();
      if (ws) { try { ws.close(1000, "viewer closed"); } catch {} }
      this.set_("idle");
    }
    closePc() { if (this.pc) { try { this.pc.close(); } catch {} this.pc = null; } }
    send(event, payload) {
      if (!this.ws || this.ws.readyState !== 1) return false;
      this.ws.send(JSON.stringify(payload === undefined ? { event } : { event, payload }));
      return true;
    }
    async on(m) {
      const p = m && m.payload;
      switch (m && m.event) {
        case "system/init":
          this.id = p && p.session_id || null;
          this.host = p && p.control_host && p.control_host.has_host ? p.control_host.host_id || null : null;
          if (p && p.screen_size) { this.screen = { width: p.screen_size.width, height: p.screen_size.height }; this.onScreen(this.screen); }
          this.send("signal/request", { video: {}, audio: {} });
          this.set_("negotiating");
          return;
        case "system/heartbeat": this.send(HEARTBEAT); return;
        case "system/disconnect": this.set_("closed", p && p.message || ""); return;
        case "signal/provide": return this.offer(p, true);
        case "signal/offer": return this.offer(p, false);
        case "signal/candidate": if (this.pc && p) await this.pc.addIceCandidate(p); return;
        case "signal/close": this.closePc(); this.set_("closed", "the stream ended"); return;
        case "control/host":
          this.host = p && p.has_host ? p.host_id || null : null;
          if (this.hosting) this.flush();
          return;
        case "screen/updated":
          if (p && p.width > 0 && p.height > 0) { this.screen = { width: p.width, height: p.height }; this.onScreen(this.screen); }
          return;
        default: return;
      }
    }
    async offer(p, fresh) {
      if (!p || typeof p.sdp !== "string") return;
      if (fresh || !this.pc) {
        this.closePc();
        const iceServers = (Array.isArray(p.iceservers) ? p.iceservers : []).map((s) => ({ urls: s.urls, ...(s.username ? { username: s.username } : {}),
          ...(s.credential ? { credential: s.credential } : {}) }));
        const pc = new this.PC({ iceServers });
        this.pc = pc;
        pc.onicecandidate = (e) => { if (e && e.candidate) this.send("signal/candidate", typeof e.candidate.toJSON === "function" ? e.candidate.toJSON() : e.candidate); };
        pc.ontrack = (e) => this.onTrack(e.track, e.streams && e.streams[0]);
        pc.onconnectionstatechange = () => { if (pc.connectionState === "connected") this.set_("playing"); else if (pc.connectionState === "failed") this.set_("error", "the stream's connection failed"); };
      }
      await this.pc.setRemoteDescription({ type: "offer", sdp: p.sdp });
      const answer = await this.pc.createAnswer();
      await this.pc.setLocalDescription(answer);
      this.send("signal/answer", { sdp: answer.sdp });
    }
    // input: sent at once while this session controls; otherwise control is asked for once and the input waits (at most 64)
    input(event, payload) {
      if (this.hosting) return this.send(event, payload);
      if (this.queue.length < 64) this.queue.push([event, payload]);
      if (!this.asked) { this.asked = true; this.send("control/request"); }
      return false;
    }
    flush() { this.asked = false; const q = this.queue; this.queue = []; for (const [e, p] of q) this.send(e, p); }
    move(x, y) { return this.input("control/move", { x, y }); }
    down(code, x, y) { return this.input("control/buttondown", { code, x, y }); }
    up(code, x, y) { return this.input("control/buttonup", { code, x, y }); }
    key(keysym, pressed) { return this.input(pressed ? "control/keydown" : "control/keyup", { keysym }); }
    scroll(dx, dy, x, y, ctrl = false) { return this.input("control/scroll", { x, y, delta_x: dx, delta_y: dy, control_key: !!ctrl }); }
  }
  return { Client };
})();
if (typeof module !== "undefined") module.exports = NekoClient;
