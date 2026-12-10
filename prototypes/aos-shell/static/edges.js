"use strict";
// Auto-collapse panels (UN-133, CFG-1346) — the pure half; static/edges-ui.js draws them, aos/edges.py keeps which widget
// sits on which edge. The DEV 2026-12-08, the easier of two variants: "a whole length of window border edge strip for a single
// hover panel"; the look agreed ~06:4x: a THIN strip, no title, no icon; hovering opens the panel after 300 ms over the
// content, styled like the person panel; it closes 600 ms after the pointer leaves strip and panel unless pinned (a pin icon
// in its header); a click on the strip pins it open at once; Esc closes an unpinned one. The timing is pure functions of a
// state and the time (the clock is passed in), and controller() drives one panel with an injectable clock. No DOM; loaded
// as a classic script (global `Edges`) and required by node for tests/edges.test.mjs.
const Edges = (() => {
  const EDGES = ["left", "right", "top", "bottom"];
  const NAMES = { left: "Left edge", right: "Right edge", top: "Top edge", bottom: "Bottom edge" };
  const OPEN_MS = 300, CLOSE_MS = 600;

  // ---- one panel's timing: open, pinned, the pointer over strip or panel, and when the pending open/close falls due ----
  const idle = () => ({ open: false, pinned: false, over: false, due: null });
  const enter = (s, now) => ({ ...s, over: true, due: s.open ? null : s.due ?? now + OPEN_MS });   // coming back cancels a close
  const leave = (s, now) => ({ ...s, over: false, due: s.open && !s.pinned ? now + CLOSE_MS : null });   // leaving early cancels an open
  const tick = (s, now) => (s.due == null || now < s.due ? s : { ...s, open: s.over, due: null });
  const pin = (s) => ({ ...s, open: true, pinned: true, due: null });
  const unpin = (s, now) => ({ ...s, pinned: false, due: s.open && !s.over ? now + CLOSE_MS : null });
  const escape = (s) => (s.pinned ? s : { ...s, open: false, due: null });
  const wait = (s, now) => (s.due == null ? null : Math.max(0, s.due - now));

  // one panel with its timer; onChange(state) whenever it opens, closes, is pinned or unpinned
  const REAL = { now: () => Date.now(), set: (fn, ms) => setTimeout(fn, ms), clear: (t) => clearTimeout(t) };
  function controller(onChange, clock = REAL) {
    let s = idle(), timer = null;
    const apply = (next) => {
      const was = s;
      s = next;
      if (timer != null) { clock.clear(timer); timer = null; }
      const ms = wait(s, clock.now());
      if (ms != null) timer = clock.set(() => { timer = null; apply(tick(s, clock.now())); }, ms);
      if (was.open !== s.open || was.pinned !== s.pinned) onChange?.(s);
    };
    return {
      state: () => s,
      enter: () => apply(enter(s, clock.now())),
      leave: () => apply(leave(s, clock.now())),
      click: () => apply(pin(s)),
      togglePin: () => apply(s.pinned ? unpin(s, clock.now()) : pin(s)),
      escape: () => apply(escape(s)),
      stop: () => { if (timer != null) { clock.clear(timer); timer = null; } },   // its widget left the edge: nothing fires later
    };
  }

  // ---- the edge menu: every edge, free, the widget's own, or whom it holds (one panel per edge) ----
  const edgeOf = (edges, widget) => Object.keys(edges || {}).find((e) => edges[e] === widget) || null;
  const choices = (edges, widget, titleOf) => EDGES.map((edge) => {
    const by = (edges || {})[edge] || null, here = by === widget;
    return { edge, by, here, ok: !by, label: NAMES[edge] + (here ? " — it is here" : by ? ` — ${titleOf(by)} is there` : "") };
  });

  return { EDGES, NAMES, OPEN_MS, CLOSE_MS, idle, enter, leave, tick, pin, unpin, escape, wait, controller, edgeOf, choices };
})();
if (typeof module !== "undefined") module.exports = Edges;
