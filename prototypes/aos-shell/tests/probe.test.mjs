// CFG-1766: static/probe.js is the pure half of a session whose status is not known — the label a tab, a tile and a pane show
// while the probe behind the session list fails (the server's words, aos/probe.py), null while it answers.
// node --test prototypes/aos-shell/tests/probe.test.mjs (tests/test_probe_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const P = createRequire(import.meta.url)("../static/probe.js");
const SLOW = { since: 1000, why: "no answer within 30 s", fails: 2, label: "status unknown — probe slow (no answer within 30 s)" };
const LONG = { ...SLOW, label: "status unknown for 7 min — probe slow (no answer within 30 s)" };

test("a kept session carries the server's label; one whose probe answered none", () => {
  assert.equal(P.of({ live: true, stale: SLOW }), SLOW.label);
  assert.equal(P.of({ live: true, stale: null }), null);
  assert.equal(P.of({ live: true }), null, "a server from before CFG-1766 sends no mark");
  assert.equal(P.of(null), null);
  assert.equal(P.of({ stale: { label: "" } }), null);
});

test("a tab's label: the fleet state's entry first, else the view's or tile's live", () => {
  const fs = { sessions: { alpha: { live: true, stale: LONG }, beta: { live: true, stale: null } } };
  assert.equal(P.label("alpha", fs, { stale: SLOW }), LONG.label, "the fleet state is polled more often than a view");
  assert.equal(P.label("beta", fs, { stale: SLOW }), SLOW.label);
  assert.equal(P.label("gamma", fs, null), null);
  assert.equal(P.label("alpha", null, null), null);
  assert.equal(P.SHORT, "status unknown");
});
