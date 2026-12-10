// CFG-1238: static/voices.js is the pure half of the personas' cloned voices on the page — the words Settings › Voices shows
// for each persona's voice state and for the engine, the fallback switch's texts, the note a 503 becomes. The speaking
// itself (fetch, <audio>, the glowing face) is app.js's speak(); the states come from GET /api/voice/status.
// node --test prototypes/aos-shell/tests/voices.test.mjs (tests/test_voices_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const V = createRequire(import.meta.url)("../static/voices.js");
const AWAY = "voices are away: lab (lab-overnight) is waiting for the Z8 card";

test("a persona's row: ready, loading (with the queue), away with who, failed, none, off", () => {
  assert.equal(V.personaText({ name: "Coordinator", state: "ready", why: null, line_cached: true }), "ready");
  assert.equal(V.personaText({ name: "Iris", state: "loading", why: "Iris's voice is loading on the Z8 — try again in a moment", line_cached: false }), "loading on the Z8");
  assert.equal(V.personaText({ name: "Iris", state: "loading", why: "Iris's voice is waiting for the Z8 card (queue #2) — try again in a moment", line_cached: false }),
    "waiting for the Z8 card (queue #2)");
  const away = V.personaText({ name: "Coordinator", state: "away", why: AWAY, line_cached: true });
  console.log("away:", away);
  assert.equal(away, "away — lab (lab-overnight) is waiting for the Z8 card · the fixed line plays from the cache");
  assert.equal(V.personaText({ name: "Companion", state: "away", why: AWAY, line_cached: false }), "away — lab (lab-overnight) is waiting for the Z8 card");
  assert.equal(V.personaText({ name: "Coordinator", state: "error", why: "the voices' worker failed: Traceback: the card went away — retrying in 30 s", line_cached: false }),
    "failed — Traceback: the card went away — retrying in 30 s");
  assert.equal(V.personaText({ name: "Legal advisor", state: "none", why: "Legal advisor has no voice yet", line_cached: false }), "no voice yet");
  assert.equal(V.personaText({ name: "Coordinator", state: "off", why: "cloned voices are off on this copy", line_cached: false }), "off on this copy");
  assert.equal(V.personaText({ name: "Coordinator", state: "stopped", why: "cloned voices are stopped", line_cached: false }), "stopped");
});

test("the engine line: ready with its load time, starting with lease-run's phase, away, failed with the retry, off", () => {
  assert.equal(V.workerText({ state: "ready", load_s: 48.2, phase: "granted" }), "Voice engine: ready on the Z8 (loaded in 48.2 s)");
  assert.equal(V.workerText({ state: "ready", load_s: null }), "Voice engine: ready on the Z8");
  assert.equal(V.workerText({ state: "starting", phase: null }), "Voice engine: starting on the Z8");
  assert.equal(V.workerText({ state: "starting", phase: "queued #3" }), "Voice engine: waiting for the Z8 card (queue #3)");
  assert.equal(V.workerText({ state: "starting", phase: "granted" }), "Voice engine: loading on the Z8 (card granted)");
  assert.equal(V.workerText({ state: "away", why: AWAY }), "Voice engine: away — lab (lab-overnight) is waiting for the Z8 card");
  assert.equal(V.workerText({ state: "error", why: "the voices' worker failed: ssh: connect to host z8 port 22: No route to host", retry_in: 120 }),
    "Voice engine: failed — ssh: connect to host z8 port 22: No route to host · retrying in 120 s");
  assert.equal(V.workerText({ state: "off" }), "Voice engine: off on this copy (the live shell runs it on the Z8)");
  assert.equal(V.workerText({ state: "stopped" }), "Voice engine: stopped");
  assert.equal(V.workerText(null), "Voice engine: not reachable");
});

test("the fallback switch's words and the note a refusal becomes", () => {
  const s = V.fallbackText("silent"), b = V.fallbackText("browser");
  console.log(JSON.stringify({ s, b }));
  assert.equal(s.label, "When a cloned voice is unavailable: stay silent");
  assert.match(s.hint, /note says why/);
  assert.equal(b.label, "When a cloned voice is unavailable: use the browser voice");
  assert.match(b.hint, /browser's own computer voice/);
  assert.equal(V.fallbackText("anything").label, s.label);
  assert.equal(V.noteText("Iris", { why: "Iris's voice is loading on the Z8 — try again in a moment" }), "Iris's voice is loading on the Z8 — try again in a moment");
  assert.equal(V.noteText("Iris", { error: "unknown persona" }), "unknown persona");
  assert.equal(V.noteText("Iris", {}), "Iris cannot speak right now");
});

test("a persona's ▾ Voice section: her choices with the one on, nothing for a persona with one voice (UN-125)", () => {
  const iris = { name: "Iris", state: "ready", voices: [{ id: "alto", label: "Alto" }, { id: "soprano", label: "Soprano" }], voice: "soprano" };
  assert.deepEqual(V.menuVoices(iris), [{ id: "alto", label: "Alto", on: false }, { id: "soprano", label: "Soprano", on: true }]);
  assert.deepEqual(V.menuVoices({ ...iris, voice: undefined }), [{ id: "alto", label: "Alto", on: true }, { id: "soprano", label: "Soprano", on: false }]);
  assert.deepEqual(V.menuVoices({ name: "Coordinator", state: "ready" }), []);
  assert.deepEqual(V.menuVoices({ name: "X", voices: [{ id: "a", label: "a" }] }), []);
  assert.deepEqual(V.menuVoices(null), []);
  assert.equal(V.switchedText("Iris", "Soprano"), "Iris speaks as Soprano now");
});

test("the voice assistant's hush for a cloned line: its length + 1 s, one decimal, never above 120, 120 when the length is unknown (CFG-1318)", () => {
  const got = [3.21, 0, 200, NaN, Infinity, -2, undefined].map((d) => V.hushFor(d));
  console.log("hushFor:", JSON.stringify(got));
  assert.deepEqual(got, [4.2, 1, 120, 120, 120, 120, 120]);
});

test("the voice assistant's hush for the browser voice: ~2.5 words a second + 1 s, at least 2 s, at most 120 (CFG-1318)", () => {
  const got = ["Hi, I'm Iris.", "word ".repeat(25), "", "word ".repeat(1000)].map((t) => V.browserSeconds(t));
  console.log("browserSeconds:", JSON.stringify(got));
  assert.deepEqual(got, [2.2, 11, 2, 120]);
});
