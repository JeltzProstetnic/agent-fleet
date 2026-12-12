// CFG-1242 S2: static/autocls.js is the pure half of AFOS's automatic cls — the tab mark from 50 % (Q-1242-WARN), the
// countdown's words on the tab, in the chat and in the notice spot, the seconds left between two polls, and the Settings
// texts. node --test prototypes/aos-shell/tests/autocls.test.mjs (tests/test_autocls_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const A = createRequire(import.meta.url)("../static/autocls.js");
const ctx = (pct) => ({ pct, band: pct >= 80 ? "red" : pct >= 60 ? "orange" : pct >= 50 ? "yellow" : "green" });

test("the tab mark: nothing below 50 %, 'cls' from 50 % (due at the next stop), what the switch and the idle rule add", () => {
  assert.equal(A.mark({ ctx: ctx(49), autocls: null }, false), null);
  const warn = A.mark({ ctx: ctx(54), autocls: null }, false);
  console.log("54 % off:", JSON.stringify(warn));
  assert.equal(warn.kind, "warn"); assert.equal(warn.text, "cls"); assert.match(warn.title, /54 %.*next natural stop/); assert.match(warn.title, /automatic cls is off/);
  assert.equal(warn.click, false);
  const on64 = A.mark({ ctx: ctx(64), autocls: null, idle_s: 420 }, true);
  console.log("64 % on, idle 7 min:", JSON.stringify(on64));
  assert.equal(on64.kind, "idle"); assert.match(on64.title, /automatic cls once idle 15 min/); assert.match(on64.title, /idle 7 min/);
  assert.equal(A.mark({ ctx: ctx(55), autocls: null }, true).kind, "warn", "50–60 with the switch on: the plain mark");
  const cared = A.mark({ ctx: ctx(84), autocls: null, care: true }, true);
  console.log("84 % under care:", JSON.stringify(cared));
  assert.equal(cared.kind, "warn"); assert.match(cared.title, /under care/);
  assert.match(A.mark({ ctx: ctx(84), autocls: null, loop: { on: true } }, true).title, /looping/);
});

test("the tab mark during a countdown, postponed, and while the cls runs", () => {
  const cd = A.mark({ ctx: ctx(83), autocls: { state: "countdown", pct: 83, ends_in: 7, postponed: 0 } }, true, 7);
  console.log("countdown:", JSON.stringify(cd));
  assert.deepEqual([cd.kind, cd.text, cd.click], ["countdown", "cls 7", true]);
  assert.match(cd.title, /automatic cls in 7 s/); assert.match(cd.title, /click.*postpone.*next turn/);
  const pp = A.mark({ ctx: ctx(83), autocls: { state: "postponed", pct: 83, postponed: 1 } }, true);
  assert.deepEqual([pp.kind, pp.text, pp.click], ["postponed", "cls ↷", false]); assert.match(pp.title, /end of .*next turn/);
  for (const st of ["due", "woken", "running"]) {
    const r = A.mark({ ctx: ctx(85), autocls: { state: st, pct: 85, reason: "idle", postponed: 0 } }, true);
    assert.deepEqual([r.kind, r.text, r.click], ["running", "cls…", false], st); assert.match(r.title, /idle more than 15 min/);
  }
  assert.equal(A.reasonText("countdown"), "the 10-second countdown ran out");
  assert.equal(A.reasonText("immediate"), "90 % reached");
  assert.equal(A.reasonText("postponed"), "postponed once, the turn is over");
});

test("the seconds left tick down between two polls and never below zero", () => {
  const got = [0, 2500, 6999, 7000, 9000].map((ms) => A.secondsLeft({ ends_in: 7 }, 1000, 1000 + ms));
  console.log("ends_in 7 after 0 / 2.5 / 6.999 / 7 / 9 s:", got.join(", "));
  assert.deepEqual(got, [7, 5, 1, 0, 0]);
  assert.equal(A.secondsLeft(null, 0, 0), 0);
});

test("the chat button and the notice spot say the same thing in their own words", () => {
  const c = A.chat("alpha", { state: "countdown", pct: 83, postponed: 0 }, 6);
  console.log(JSON.stringify(c));
  assert.equal(c.text, "Automatic cls in 6 s"); assert.match(c.sub, /click.*postpone.*end of the next turn/); assert.equal(c.click, true); assert.equal(c.share, 0.6);
  const r = A.chat("alpha", { state: "running", pct: 85, reason: "countdown", postponed: 1 }, 0);
  assert.equal(r.text, "Automatic cls is running"); assert.match(r.sub, /countdown ran out.*postponed once/); assert.equal(r.click, false);
  const p = A.chat("alpha", { state: "postponed", pct: 83, postponed: 1 }, 0);
  assert.match(p.text, /postponed/); assert.match(p.sub, /end of the next turn/);
  assert.equal(A.toastText("alpha", 6), "alpha: automatic cls in 6 s — click to postpone it to the end of its next turn");
  assert.equal(A.chat("alpha", null, 0), null);
});

test("which session's countdown the notice spot shows: the soonest", () => {
  const fs = { sessions: { a: { autocls: { state: "countdown", ends_in: 9 } }, b: { autocls: { state: "countdown", ends_in: 3 } }, c: { autocls: { state: "running" } }, d: { autocls: null } } };
  assert.equal(A.soonest(fs), "b");
  assert.equal(A.soonest({ sessions: { c: { autocls: { state: "running" } } } }), null);
  assert.equal(A.soonest(null), null);
});

test("the Settings texts name the DEV's numbers and care's default", () => {
  const s = A.settingsText({ on: false, care_threshold: null }, 80);
  console.log(JSON.stringify(s));
  assert.match(s.auto, /60 %.*15 min.*80 %.*10.second.*90 %/s); assert.match(s.auto, /care.*loop/i);
  assert.equal(s.care, "care's restart limit: a session under care restarts at this context share (50–90 %); the fleet's `care` and `loop` read it — this machine's default is 80 %");   // CFG-1458
  assert.match(A.settingsText({ on: true, care_threshold: 85 }, null).care, /no machine default/);
});
