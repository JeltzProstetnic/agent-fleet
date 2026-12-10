// CFG-1392 (the DEV 2026-12-09: "is there a way to save on compute while afos window is minimized or tab in background"):
// static/quiet.js's ticker — every periodic timer of the page does nothing while the page is hidden, and when it is shown
// again each one that skipped a tick runs once, at once, so nothing on screen looks stale; a timer marked as an exception
// keeps running. The environment (the interval, whether the page is hidden, the "shown again" event) is passed in.
// node --test prototypes/aos-shell/tests/quiet.test.mjs (tests/test_quiet_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const Q = createRequire(import.meta.url)("../static/quiet.js");

function fakeEnv() {   // intervals under the test's control, a page that can be hidden and shown
  const e = { t: 0, hidden: false, timers: [], shows: [], hides: [], fired: 0 };
  e.env = {
    every: (fn, ms) => { const x = { fn, ms, at: e.t + ms, on: true }; e.timers.push(x); return x; },
    stop: (x) => { x.on = false; },
    hidden: () => e.hidden,
    now: () => e.t,
    onShow: (fn) => e.shows.push(fn),
    onHide: (fn) => e.hides.push(fn),
  };
  e.advance = (ms) => {
    const end = e.t + ms;
    for (;;) {
      const due = e.timers.filter((x) => x.on && x.at <= end).sort((a, b) => a.at - b.at)[0];
      if (!due) break;
      e.t = due.at; due.at += due.ms; e.fired++; due.fn();
    }
    e.t = end;
  };
  e.hide = () => { e.hidden = true; e.hides.forEach((f) => f()); };
  e.show = () => { e.hidden = false; e.shows.forEach((f) => f()); };
  return e;
}

test("hidden: the timers themselves are stopped — not one callback fires in a hidden minute", () => {
  const e = fakeEnv(), T = Q.ticker(e.env);
  T.every(250, () => {}); T.every(5000, () => {}); T.every(60000, () => {});
  e.advance(1000);
  const before = e.fired;
  e.hide();
  e.advance(60000);
  assert.equal(e.fired, before, "no interval fired while hidden");
  e.show();
  e.advance(1000);
  assert.equal(e.fired - before, 4, "shown: the 250-ms one ticks again (the catch-ups are no interval callbacks)");
});

test("a timer runs every period while the page is shown", () => {
  const e = fakeEnv(), T = Q.ticker(e.env), calls = [];
  T.every(1000, () => calls.push(e.t));
  e.advance(3500);
  assert.deepEqual(calls, [1000, 2000, 3000]);
});

test("hidden: no work at all; shown again: each timer that skipped a tick runs once, at once", () => {
  const e = fakeEnv(), T = Q.ticker(e.env), fast = [], slow = [], idle = [];
  T.every(250, () => fast.push(e.t));
  T.every(5000, () => slow.push(e.t));
  T.every(120000, () => idle.push(e.t));
  e.advance(1000);
  assert.equal(fast.length, 4);
  e.hide();
  e.advance(60000);   // a minute minimized
  assert.equal(fast.length, 4, "the 250-ms timer did nothing while hidden");
  assert.deepEqual(slow, [], "the 5-s timer did nothing while hidden");
  e.show();
  assert.equal(fast.length, 5, "shown: the 250-ms timer once");
  assert.deepEqual(slow, [61000], "shown: the 5-s timer once, at once");
  assert.deepEqual(idle, [], "the 2-min timer never fell due while hidden: nothing to catch up");
  e.show();   // shown again without a hidden tick in between: nothing more
  assert.equal(fast.length, 5);
  assert.equal(slow.length, 1);
  e.advance(5000);   // and the timers go on as before
  assert.equal(slow.length, 2);
  assert.equal(fast.length, 25);
});

test("an exception keeps running while hidden, and is not run twice when shown", () => {
  const e = fakeEnv(), T = Q.ticker(e.env), calls = [];
  T.every(1000, () => calls.push(e.t), { hidden: true });
  e.hide();
  e.advance(3000);
  assert.deepEqual(calls, [1000, 2000, 3000]);
  e.show();
  assert.deepEqual(calls, [1000, 2000, 3000]);
});

test("stop ends a timer; a stopped one is not caught up either", () => {
  const e = fakeEnv(), T = Q.ticker(e.env), calls = [];
  const h = T.every(1000, () => calls.push(e.t));
  e.hide();
  e.advance(2000);
  h.stop();
  e.show();
  e.advance(3000);
  assert.deepEqual(calls, []);
});

test("active() lists the periods of the timers running now", () => {
  const e = fakeEnv(), T = Q.ticker(e.env);
  const a = T.every(5000, () => {}), b = T.every(250, () => {});
  T.every(60000, () => {});
  assert.deepEqual(T.active(), [250, 5000, 60000]);
  b.stop(); a.stop();
  assert.deepEqual(T.active(), [60000]);
});

test("a timer whose work throws does not stop the others being caught up", () => {
  const e = fakeEnv(), T = Q.ticker(e.env), calls = [];
  T.every(1000, () => { throw new Error("boom"); });
  T.every(1000, () => calls.push(e.t));
  e.hide();
  e.advance(1000);
  assert.doesNotThrow(() => e.show());
  assert.deepEqual(calls, [1000]);
});
