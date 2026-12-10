// CFG-1346 (UN-133): static/edges.js is the pure half of the auto-collapse panels — the open/close timing as pure functions
// with the clock passed in (hover opens after 300 ms, leaving closes after 600 ms unless pinned, a click on the strip pins it
// open at once, Esc closes an unpinned one), a controller that drives one panel with an injectable clock, and the edge menu
// (one panel per edge: a taken edge says by whom).
// node --test prototypes/aos-shell/tests/edges.test.mjs (tests/test_edges_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const E = createRequire(import.meta.url)("../static/edges.js");

function fakeClock() {   // setTimeout/clearTimeout/now under the test's control
  const c = { t: 0, next: 1, timers: new Map() };
  c.now = () => c.t;
  c.set = (fn, ms) => { const id = c.next++; c.timers.set(id, { at: c.t + ms, fn }); return id; };
  c.clear = (id) => c.timers.delete(id);
  c.advance = (ms) => {
    const end = c.t + ms;
    for (;;) {
      const due = [...c.timers.entries()].filter(([, x]) => x.at <= end).sort((a, b) => a[1].at - b[1].at)[0];
      if (!due) break;
      c.t = due[1].at; c.timers.delete(due[0]); due[1].fn();
    }
    c.t = end;
  };
  return c;
}

test("the agreed timings: 300 ms to open, 600 ms to close", () => {
  assert.equal(E.OPEN_MS, 300);
  assert.equal(E.CLOSE_MS, 600);
  assert.deepEqual(E.EDGES, ["left", "right", "top", "bottom"]);
});

test("pure: hovering opens after 300 ms, not before", () => {
  let s = E.enter(E.idle(), 1000);
  assert.equal(s.open, false); assert.equal(E.wait(s, 1000), 300);
  assert.equal(E.tick(s, 1299).open, false);
  s = E.tick(s, 1300);
  assert.equal(s.open, true); assert.equal(E.wait(s, 1300), null);
});

test("pure: leaving before the 300 ms are up never opens it", () => {
  let s = E.enter(E.idle(), 0);
  s = E.leave(s, 200);
  assert.equal(E.wait(s, 200), null);
  assert.equal(E.tick(s, 10000).open, false);
});

test("pure: leaving an open panel closes it 600 ms later; coming back in time keeps it", () => {
  let s = E.tick(E.enter(E.idle(), 0), 300);
  s = E.leave(s, 1000);
  assert.equal(E.wait(s, 1000), 600);
  assert.equal(E.tick(s, 1599).open, true);
  assert.equal(E.tick(s, 1600).open, false);
  const back = E.enter(s, 1400);   // the pointer moves from the strip onto the panel, across the gap
  assert.equal(E.wait(back, 1400), null);
  assert.equal(E.tick(back, 5000).open, true);
});

test("pure: a pinned panel stays open when the pointer leaves; unpinned, it closes 600 ms after leaving", () => {
  let s = E.pin(E.tick(E.enter(E.idle(), 0), 300));
  assert.deepEqual([s.open, s.pinned], [true, true]);
  s = E.leave(s, 1000);
  assert.equal(E.wait(s, 1000), null);
  assert.equal(E.tick(s, 99999).open, true);
  // unpinned from away (no pointer on it): it goes 600 ms later
  const away = E.unpin(s, 2000);
  assert.equal(away.pinned, false); assert.equal(E.wait(away, 2000), 600);
  assert.equal(E.tick(away, 2600).open, false);
  // unpinned with the pointer on it (the pin icon is in its header): it stays until the pointer leaves, then 600 ms
  let over = E.unpin(E.enter(s, 3000), 3100);
  assert.equal(E.wait(over, 3100), null); assert.equal(E.tick(over, 9000).open, true);
  over = E.leave(over, 9000);
  assert.equal(E.tick(over, 9599).open, true); assert.equal(E.tick(over, 9600).open, false);
});

test("pure: a click on the strip pins it open at once, without the 300 ms", () => {
  const s = E.pin(E.enter(E.idle(), 0));
  assert.deepEqual([s.open, s.pinned], [true, true]);
  assert.equal(E.wait(s, 0), null, "nothing pending: the pending open is done");
});

test("pure: Esc closes an unpinned open panel at once, never a pinned one, and cancels a pending open", () => {
  const open = E.tick(E.enter(E.idle(), 0), 300);
  assert.equal(E.escape(open).open, false);
  const pinned = E.pin(open);
  assert.equal(E.escape(pinned), pinned);
  const pending = E.enter(E.idle(), 0);
  const esc = E.escape(pending);
  assert.equal(esc.open, false); assert.equal(E.wait(esc, 0), null); assert.equal(E.tick(esc, 1000).open, false);
});

test("the controller drives one panel with an injectable clock and reports each change once", () => {
  const clock = fakeClock(), seen = [];
  const c = E.controller((s) => seen.push(`${s.open ? "open" : "closed"}${s.pinned ? "+pinned" : ""}`), clock);
  c.enter(); clock.advance(299);
  assert.equal(c.state().open, false);
  clock.advance(1);
  assert.equal(c.state().open, true);
  c.leave(); clock.advance(599);
  assert.equal(c.state().open, true);
  clock.advance(1);
  assert.equal(c.state().open, false);
  c.enter(); clock.advance(100); c.leave(); clock.advance(5000);   // a brush past the strip opens nothing
  assert.equal(c.state().open, false);
  c.enter(); c.click();   // a click pins it open at once
  assert.deepEqual([c.state().open, c.state().pinned], [true, true]);
  c.leave(); clock.advance(10000);
  assert.equal(c.state().open, true);
  c.escape();
  assert.equal(c.state().open, true, "Esc leaves a pinned panel open");
  c.togglePin(); clock.advance(599);
  assert.equal(c.state().open, true);
  clock.advance(1);
  assert.equal(c.state().open, false);
  c.enter(); clock.advance(300); c.escape();
  assert.equal(c.state().open, false);
  assert.equal(clock.timers.size, 0, "no timer left running");
  assert.deepEqual(seen, ["open", "closed", "open+pinned", "open", "closed", "open", "closed"]);
  c.enter(); c.stop(); clock.advance(5000);   // its widget left the edge mid-hover: nothing fires later
  assert.equal(c.state().open, false); assert.equal(clock.timers.size, 0);
});

test("the edge menu: every edge, free or whom it holds; one panel per edge", () => {
  const title = (k) => ({ people: "People", topics: "Documents" }[k] || k);
  const m = E.choices({ left: "people", bottom: "topics" }, "topics", title);
  assert.deepEqual(m.map((x) => x.edge), ["left", "right", "top", "bottom"]);
  assert.deepEqual(m.map((x) => x.ok), [false, true, true, false]);
  assert.equal(m[0].label, "Left edge — People is there");
  assert.equal(m[1].label, "Right edge");
  assert.equal(m[3].label, "Bottom edge — it is here");
  assert.equal(m[3].here, true);
  assert.deepEqual(E.choices({}, "people", title).map((x) => x.label), ["Left edge", "Right edge", "Top edge", "Bottom edge"]);
  assert.equal(E.edgeOf({ left: "people" }, "people"), "left");
  assert.equal(E.edgeOf({ left: "people" }, "topics"), null);
  assert.equal(E.edgeOf(null, "topics"), null);
});
