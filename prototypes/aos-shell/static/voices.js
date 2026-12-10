"use strict";
// The personas' cloned voices (CFG-1238, UN-100) — the pure half: the words Settings › Voices shows for each persona's voice
// state and for the engine (GET /api/voice/status), the fallback switch's texts (Q-1238-WAIT: the browser voice is a user
// choice, off by default), and the note a refusal becomes (Q-1238-FALLBACK). The speaking itself is app.js's speak(). No DOM;
// loaded as a classic script (global `Voices`) and required by node for tests/voices.test.mjs.
const Voices = (() => {
  const strip = (why, prefix) => (why || "").startsWith(prefix) ? why.slice(prefix.length) : (why || "");
  const AWAY = "voices are away: ", FAILED = "the voices' worker failed: ";
  const queue = (s) => (s || "").match(/queue(?:d)? #(\d+)/);
  function personaText(p) {   // one persona's row
    switch (p.state) {
      case "ready": return "ready";
      case "loading": { const q = queue(p.why); return q ? `waiting for the Z8 card (queue #${q[1]})` : "loading on the Z8"; }
      case "away": return `away — ${strip(p.why, AWAY)}${p.line_cached ? " · the fixed line plays from the cache" : ""}`;
      case "error": return `failed — ${strip(p.why, FAILED)}`;
      case "none": return "no voice yet";
      case "off": return "off on this copy";
      default: return p.state || "unknown";
    }
  }
  function workerText(w) {   // the engine line above the rows
    if (!w) return "Voice engine: not reachable";
    switch (w.state) {
      case "ready": return `Voice engine: ready on the Z8${w.load_s ? ` (loaded in ${w.load_s} s)` : ""}`;
      case "starting": { const q = queue(w.phase); return q ? `Voice engine: waiting for the Z8 card (queue #${q[1]})`
        : w.phase === "granted" ? "Voice engine: loading on the Z8 (card granted)" : "Voice engine: starting on the Z8"; }
      case "away": return `Voice engine: away — ${strip(w.why, AWAY)}`;
      case "error": return `Voice engine: failed — ${strip(w.why, FAILED)}${w.retry_in != null ? ` · retrying in ${w.retry_in} s` : ""}`;
      case "off": return "Voice engine: off on this copy (the live shell runs it on the Z8)";
      default: return `Voice engine: ${w.state}`;
    }
  }
  function fallbackText(fb) {   // the switch: silent (default) or the browser voice
    return fb === "browser"
      ? { label: "When a cloned voice is unavailable: use the browser voice",
          hint: "The browser's own computer voice speaks the line instead — the tin can, only because you chose it here." }
      : { label: "When a cloned voice is unavailable: stay silent",
          hint: "The face pulses while her voice loads; if it cannot play, a short note says why. Each persona's fixed line is kept rendered, so a click on a face plays even while the voices are away." };
  }
  const noteText = (name, body) => body?.why || body?.error || `${name} cannot speak right now`;
  // her ▾ menu's Voice section (UN-125, Q-LINDA-SWITCH): only for a persona with more than one voice; the first is the default
  function menuVoices(p) {
    const vs = Array.isArray(p?.voices) ? p.voices : [];
    if (vs.length < 2) return [];
    const on = vs.some((v) => v.id === p.voice) ? p.voice : vs[0].id;
    return vs.map((v) => ({ id: v.id, label: v.label, on: v.id === on }));
  }
  const switchedText = (name, label) => `${name} speaks as ${label} now`;
  // The voice assistant's hush (CFG-1318, LVA-64): how long the voice assistant ignores its wake word while a line plays — the
  // line's length + 1 s, one decimal, at most 120 (its API's ceiling); a length the <audio> cannot tell gets the full 120, and the
  // line's end or stop ends the hush. The browser voice has no length up front: ~2.5 words a second + 1 s, at least 2 s.
  const tenth = (x) => Math.round(x * 10) / 10;
  const hushFor = (d) => (Number.isFinite(d) && d >= 0 ? Math.min(120, tenth(d + 1)) : 120);
  const browserSeconds = (text) => {
    const words = (text || "").split(/\s+/).filter(Boolean).length;
    return Math.min(120, Math.max(2, tenth(words / 2.5 + 1)));
  };
  return { personaText, workerText, fallbackText, noteText, strip, menuVoices, switchedText, hushFor, browserSeconds };
})();
if (typeof module !== "undefined") module.exports = Voices;
