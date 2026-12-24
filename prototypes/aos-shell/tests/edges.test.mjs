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

// ---- CFG-1580 (the owner 2026-12-18: "when a side adjacent row is resized below its minimum size it should become a mouse-over
// hover panel"; Q-1580-RESTORE: "Drag the strip inward"): a side column dragged below its minimum folds onto its edge ----
const VIS = ["left", "center", "right"], W0 = { left: 400, center: 800, right: 400 }, MIN = 220;
const fold = (o) => E.sideFold({ vis: VIS, w0: W0, min: MIN, taken: {}, ...o });

test("the leftmost column dragged past its minimum folds onto the left edge; the rightmost onto the right", () => {
  assert.equal(E.FOLD_PX, 24);
  // the left column's own separator moved left: 400 + dx below 220 - 24
  assert.deepEqual(fold({ a: "left", b: "center", dx: -205 }), { col: "left", edge: "left" });
  assert.equal(fold({ a: "left", b: "center", dx: -204 }), null, "at the minimum less 24 px it still stops at the minimum");
  assert.equal(fold({ a: "left", b: "center", dx: -100 }), null, "above the minimum it only resizes");
  assert.deepEqual(fold({ a: "center", b: "right", dx: 205 }), { col: "right", edge: "right" });
  assert.equal(fold({ a: "center", b: "right", dx: 100 }), null);
  // a spawned column at a side folds the same way
  assert.deepEqual(E.sideFold({ vis: ["c1", "left", "center"], w0: { c1: 300, left: 300, center: 900 }, min: MIN, taken: {},
    a: "c1", b: "left", dx: -110 }), { col: "c1", edge: "left" });
});

test("inner columns, the chat's column and a taken edge never fold", () => {
  const four = { vis: ["left", "c1", "center", "right"], w0: { left: 300, c1: 300, center: 800, right: 300 }, min: MIN, taken: {} };
  assert.equal(E.sideFold({ ...four, a: "left", b: "c1", dx: 200 }), null, "the inner column c1 shrinks only to its minimum");
  assert.equal(E.sideFold({ ...four, a: "c1", b: "center", dx: -200 }), null);
  assert.equal(E.sideFold({ vis: ["center", "right"], w0: { center: 900, right: 400 }, min: MIN, taken: {}, a: "center", b: "right", dx: -900 }),
    null, "the chat's column never folds");
  assert.equal(fold({ a: "left", b: "center", dx: -300, taken: { left: "people" } }), null, "an edge holding a panel keeps today's stop");
  assert.equal(fold({ a: "center", b: "right", dx: 300, taken: { right: "c2" } }), null);
  assert.deepEqual(fold({ a: "left", b: "center", dx: -300, taken: { right: "people" } }), { col: "left", edge: "left" });
});

test("the strip: a drag inward past 24 px restores, a press without moving is a click, anything else nothing", () => {
  assert.equal(E.PULL_PX, 24);
  assert.equal(E.stripGesture("left", 30, 2), "restore");
  assert.equal(E.stripGesture("left", 24, 0), "restore");
  assert.equal(E.stripGesture("left", 23, 0), "none");
  assert.equal(E.stripGesture("left", 2, 3), "click");
  assert.equal(E.stripGesture("left", -40, 0), "none", "outward is no restore");
  assert.equal(E.stripGesture("left", 0, 80), "none", "along the strip is no restore");
  assert.equal(E.stripGesture("right", -30, 0), "restore");
  assert.equal(E.stripGesture("right", 30, 0), "none");
  assert.equal(E.stripGesture("right", 0, 0), "click");
});

test("a restored column comes back at its minimum width; the others give that width in proportion", () => {
  const f = E.restoreWidths({ center: 800, right: 400 }, "left", MIN);
  assert.deepEqual(Object.keys(f).sort(), ["center", "left", "right"]);
  assert.equal(f.left, +(220 / 1200).toFixed(4));
  assert.ok(Math.abs(f.center + f.right + f.left - 1) < 1e-3);
  assert.ok(Math.abs(f.center / f.right - 2) < 1e-3, "the others keep their ratio");
  // one more column, one more gap between columns: the shares are of the desk less that gap, so it is drawn at 220 px
  const g = E.restoreWidths({ center: 800, right: 400 }, "left", MIN, 16);
  assert.equal(g.left, +(220 / 1184).toFixed(4));
  assert.ok(Math.abs(g.center + g.right + g.left - 1) < 1e-3);
});

test("the edge menu: an edge holding a folded column is taken", () => {
  const m = E.choices({}, "topics", (k) => k, { left: "left" });
  assert.deepEqual(m.map((x) => x.ok), [false, true, true, true]);
  assert.equal(m[0].label, "Left edge — a column is there");
});

test("CFG-1714: show() opens at once (keyboard focus on the auto-hidden taskbar) and leaving closes it 600 ms later", () => {
  const c = fakeClock(), seen = [];
  const ctl = E.controller((s) => seen.push(s.open), c);
  ctl.show();
  assert.equal(ctl.state().open, true, "no 300 ms wait");
  assert.equal(ctl.state().pinned, false);
  ctl.leave(); c.advance(599);
  assert.equal(ctl.state().open, true);
  c.advance(1);
  assert.equal(ctl.state().open, false);
  assert.deepEqual(seen, [true, false]);
  // pure: show cancels a pending close
  let s = E.leave(E.show(E.idle()), 0);
  assert.equal(E.wait(s, 0), 600);
  s = E.show(s);
  assert.equal(s.open, true); assert.equal(s.due, null);
});

// ---- CFG-1716 (UN-140): the folded left column's strip becomes side buttons, one per widget; the pinned panels stack ----
test("CFG-1716: a set of widgets is one key whatever their order", () => {
  assert.equal(E.sideKey(["people", "projects"]), "people|projects");
  assert.equal(E.sideKey(["projects", "people"]), "people|projects");
  assert.equal(E.sideKey(["entertainment", "projects", "people"]), "entertainment|people|projects");
});

test("CFG-1716: two pinned share 50:50, three equally, unless that set has a persisted ratio", () => {
  assert.deepEqual(E.sideShares(["projects", "people"], {}), [0.5, 0.5]);
  assert.deepEqual(E.sideShares(["projects"], {}), [1]);
  assert.deepEqual(E.sideShares([], {}), []);
  const third = E.sideShares(["a", "b", "c"], undefined);
  assert.ok(third.every((x) => Math.abs(x - 1 / 3) < 1e-9));
  // persisted in the set's sorted order (people, projects): shown in the drawn order (projects above people)
  const R = { "people|projects": [0.3, 0.7] };
  assert.deepEqual(E.sideShares(["projects", "people"], R), [0.7, 0.3]);
  assert.deepEqual(E.sideShares(["people", "projects"], R), [0.3, 0.7]);
  // a different pair starts at 50:50
  assert.deepEqual(E.sideShares(["projects", "entertainment"], R), [0.5, 0.5]);
  // a broken entry (wrong length, a zero, not numbers) is ignored; a valid one is normalised
  assert.deepEqual(E.sideShares(["projects", "people"], { "people|projects": [1] }), [0.5, 0.5]);
  assert.deepEqual(E.sideShares(["projects", "people"], { "people|projects": [0, 1] }), [0.5, 0.5]);
  assert.deepEqual(E.sideShares(["projects", "people"], { "people|projects": ["x", 1] }), [0.5, 0.5]);
  assert.deepEqual(E.sideShares(["projects", "people"], { "people|projects": [1, 3] }), [0.75, 0.25]);
});

test("CFG-1716: what is stored for a set is its shares in the set's sorted order", () => {
  assert.deepEqual(E.sideStore(["projects", "people"], [0.7, 0.3]), { key: "people|projects", shares: [0.3, 0.7] });
  const s = E.sideStore(["c", "a", "b"], [0.2, 0.5, 0.3]);
  assert.equal(s.key, "a|b|c"); assert.deepEqual(s.shares, [0.5, 0.3, 0.2]);
  // round trip
  assert.deepEqual(E.sideShares(["projects", "people"], { [s.key]: s.shares, "people|projects": [0.3, 0.7] }), [0.7, 0.3]);
});

test("CFG-1716: the divider between two panels trades their height, each keeping its minimum", () => {
  // 1000 px of panels: 50:50, divider 0 dragged down 100 px → 60:40
  let s = E.dragShares([0.5, 0.5], 0, 100, 1000, 80);
  assert.ok(Math.abs(s[0] - 0.6) < 1e-9 && Math.abs(s[1] - 0.4) < 1e-9, String(s));
  // dragged far: stops at the other's 80 px
  s = E.dragShares([0.5, 0.5], 0, 900, 1000, 80);
  assert.ok(Math.abs(s[1] - 0.08) < 1e-9 && Math.abs(s[0] - 0.92) < 1e-9, String(s));
  s = E.dragShares([0.5, 0.5], 0, -900, 1000, 80);
  assert.ok(Math.abs(s[0] - 0.08) < 1e-9, String(s));
  // three: only the two beside divider 1 change
  s = E.dragShares([0.4, 0.3, 0.3], 1, -50, 1000, 80);
  assert.ok(Math.abs(s[0] - 0.4) < 1e-9 && Math.abs(s[1] - 0.25) < 1e-9 && Math.abs(s[2] - 0.35) < 1e-9, String(s));
  // a divider that does not exist changes nothing
  assert.deepEqual(E.dragShares([0.5, 0.5], 1, 50, 1000, 80), [0.5, 0.5]);
});

test("CFG-1716: the stacked panels' rectangles fill the height less the gaps", () => {
  const r = E.stackRects([0.5, 0.5], 1000, 10);
  assert.deepEqual(r, [{ top: 0, h: 495 }, { top: 505, h: 495 }]);
  const one = E.stackRects([1], 800, 10);
  assert.deepEqual(one, [{ top: 0, h: 800 }]);
  const t = E.stackRects([0.25, 0.25, 0.5], 1020, 10);
  assert.deepEqual(t.map((x) => x.h), [250, 250, 500]);
  assert.equal(t[2].top + t[2].h, 1020);
});

test("CFG-1716: the pinned panels in the column's order; toggling one leaves the others", () => {
  const order = ["projects", "people", "entertainment"];
  assert.deepEqual(E.sidePinned(order, ["entertainment", "projects", "gone"]), ["projects", "entertainment"]);
  assert.deepEqual(E.sideToggle(order, ["projects"], "people"), ["projects", "people"]);
  assert.deepEqual(E.sideToggle(order, ["projects", "people"], "projects"), ["people"]);
  assert.deepEqual(E.sideToggle(order, [], "entertainment"), ["entertainment"]);
});
