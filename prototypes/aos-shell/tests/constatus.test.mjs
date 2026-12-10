// CFG-1271 (UN-129 — the DEV: "the current afos console has no colors for diffs, its status line is not showing most of the info we
// show here"): static/constatus.js is the pure half of the console's status line and its diffs — from the server's
// `statusline` (aos/constatus.py) the segments the line shows, in the real statusline's order and words, with the bar and the
// colour band of each; and the class a diff line's op gets. node --test prototypes/aos-shell/tests/constatus.test.mjs
// (tests/test_constatus_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const C = createRequire(import.meta.url)("../static/constatus.js");
const FULL = { project: "cfg-agent-fleet", status: "busy", model: "Opus 4.7 (1M context)",
  context: { pct: 29, used_k: 299, size: 1000000, used_tokens: 299123 },
  week: { account: "ultra", pct: 57, reset: "Oct 29 19:59", countdown: "4d 18h", expected: 32, ahead: true },
  five: { pct: 42, reset: "07:33", resets_at: 1793000000, countdown: "3h 58m" } };
const byKey = (st) => Object.fromEntries(C.segments(st).map((s) => [s.key, s]));

test("the full line: project, model, context bar with the exact tokens, status, the account's weekly use, the 5-h window", () => {
  const segs = C.segments(FULL);
  console.log("segments(full):", JSON.stringify(segs));
  assert.deepEqual(segs.map((s) => s.key), ["project", "model", "context", "status", "week", "five"]);
  const s = byKey(FULL);
  assert.equal(s.project.text, "cfg-agent-fleet");
  assert.equal(s.model.text, "[Opus 4.7 (1M context)]");
  assert.equal(s.context.bar, "▓▓▓░░░░░░░"); assert.equal(s.context.text, "299k/1000k (29%)"); assert.equal(s.context.band, "green");
  assert.match(s.context.title, /299,123 tokens/); assert.match(s.context.title, /1,000,000/);
  assert.equal(s.status.text, "busy");
  assert.equal(s.week.text, "⇄ ultra 57%"); assert.equal(s.week.reset, "↻ Oct 29 19:59"); assert.equal(s.week.band, "cyan");
  assert.match(s.week.title, /4d 18h/); assert.match(s.week.title, /32 %/); assert.match(s.week.title, /ahead of pace/);
  assert.equal(s.five.label, "5h"); assert.equal(s.five.bar, "▓▓▓▓░░░░░░"); assert.equal(s.five.text, "42%");
  assert.equal(s.five.reset, "↻ 07:33"); assert.equal(s.five.band, "green"); assert.match(s.five.title, /3h 58m/);
});

test("unknown numbers: a dim dash in the number's place, the label stays; a window nobody reports is absent, never 0", () => {
  const st = { project: "p", status: "idle", model: null, context: { pct: 30, used_k: null, size: null, used_tokens: null }, week: null, five: null };
  const segs = C.segments(st), s = byKey(st);
  console.log("segments(unknown):", JSON.stringify(segs));
  assert.deepEqual(segs.map((x) => x.key), ["project", "model", "context", "status", "week"], "no 5-h segment");
  assert.equal(s.model.text, `[${C.DASH}]`); assert.match(s.model.title, /sidecar/);
  assert.equal(s.context.text, `${C.DASH}k/${C.DASH}k (30%)`); assert.equal(s.context.bar, "▓▓▓░░░░░░░"); assert.equal(s.context.band, "green");
  assert.equal(s.week.text, `7d ${C.DASH}`); assert.equal(s.week.reset, ""); assert.equal(s.week.band, null);
  // a 5-h window without a reset time: the bar and the number, no arrow
  const s2 = byKey({ ...FULL, five: { pct: 42, reset: null, resets_at: null, countdown: null } });
  assert.equal(s2.five.reset, ""); assert.equal(s2.five.text, "42%");
  // a weekly figure from cswap with no reset clock
  const s3 = byKey({ ...FULL, week: { account: "ultra", pct: 52, reset: null, countdown: null, expected: null, ahead: null } });
  assert.equal(s3.week.text, "⇄ ultra 52%"); assert.equal(s3.week.reset, "");
  // a weekly figure without an account alias (no cswap on the machine, CC's own rate limit)
  const s4 = byKey({ ...FULL, week: { account: null, pct: 52, reset: null, countdown: null, expected: null, ahead: null } });
  assert.equal(s4.week.text, "7d 52%");
});

test("the bands are the statusline's: CRI for the context, the usage bands for the windows", () => {
  const ctx = (pct) => byKey({ ...FULL, context: { ...FULL.context, pct } }).context.band;
  assert.deepEqual([0, 29, 49, 50, 59, 60, 79, 80, 100].map(ctx), ["green", "green", "green", "yellow", "yellow", "orange", "orange", "red", "red"]);
  const wk = (pct) => byKey({ ...FULL, week: { ...FULL.week, pct } }).week.band;
  assert.deepEqual([0, 49, 50, 59, 60, 69, 70, 79, 80, 100].map(wk), ["green", "green", "cyan", "cyan", "orange", "orange", "yellow", "yellow", "red", "red"]);
  const fv = (pct) => byKey({ ...FULL, five: { ...FULL.five, pct } }).five.band;
  assert.deepEqual([10, 55, 65, 75, 85].map(fv), ["green", "cyan", "orange", "yellow", "red"]);
});

test("the bar fills as the statusline's: ten cells, rounded half-up from the percentage", () => {
  const cases = { 0: "░░░░░░░░░░", 4: "░░░░░░░░░░", 5: "▓░░░░░░░░░", 14: "▓░░░░░░░░░", 15: "▓▓░░░░░░░░", 42: "▓▓▓▓░░░░░░", 95: "▓▓▓▓▓▓▓▓▓▓", 100: "▓▓▓▓▓▓▓▓▓▓" };
  for (const [pct, want] of Object.entries(cases)) assert.equal(C.bar(Number(pct)), want, `bar(${pct})`);
  assert.equal(C.bar(null), "░░░░░░░░░░"); assert.equal(C.bar(140), "▓▓▓▓▓▓▓▓▓▓");
});

test("a diff line's class from its op: removed, added, unchanged", () => {
  assert.deepEqual(["-", "+", " ", "?"].map(C.diffClass), ["del", "add", "ctx", "ctx"]);
});

// CFG-1380 (the DEV: "the afos console still doesnt show the afk shortcut in its statusline"): the marks statusline-command.sh shows
// after the context bar, in its order — the persona in its colour, [AFK] bright red, the account with cswap's pending proposal
// "→ alias?" (bright yellow), the GPI job — with the 5-h window still last
test("the statusline's marks: persona, [AFK], the pending switch, the GPI job — in the script's order, absent when off", () => {
  const MARKS = { persona: { name: "Coordinator", fg: 11 }, afk: true, pending: "max", gpi: { text: "[restic copy 40% +1]", done: false, stale: true } };
  const segs = C.segments({ ...FULL, ...MARKS }), s = Object.fromEntries(segs.map((x) => [x.key, x]));
  console.log("segments(marks):", JSON.stringify(segs.map((x) => [x.key, x.text, x.fg ?? x.band ?? null])));
  assert.deepEqual(segs.map((x) => x.key), ["project", "model", "context", "status", "persona", "afk", "week", "gpi", "five"]);
  assert.equal(s.persona.text, "Coordinator"); assert.equal(s.persona.fg, 11);
  assert.equal(s.afk.text, "[AFK]"); assert.equal(s.afk.fg, 9, "bright red, as \\033[91m");
  assert.equal(s.week.text, "⇄ ultra 57%"); assert.equal(s.week.pending, "→ max?");
  assert.equal(s.gpi.text, "[restic copy 40% +1]"); assert.equal(s.gpi.fg, 6, "cyan while it runs"); assert.equal(s.gpi.dim, true);
  assert.equal(C.segments({ ...FULL, ...MARKS, gpi: { text: "[x DONE]", done: true, stale: false } }).find((x) => x.key === "gpi").fg, 2, "green when done");
  const off = C.segments({ ...FULL, persona: null, afk: false, pending: null, gpi: null }).map((x) => x.key);
  assert.deepEqual(off, ["project", "model", "context", "status", "week", "five"], "no mark when nothing is on");
  assert.deepEqual(C.segments(FULL).map((x) => x.key), off, "a server from before CFG-1380 sends no marks: the line as it was");
});
