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
  const show = (s) => ({ ...s, open: true, over: true, due: null });   // open at once, unpinned (CFG-1714: keyboard focus on the taskbar)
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
      show: () => apply(show(s)),
      stop: () => { if (timer != null) { clock.clear(timer); timer = null; } },   // its widget left the edge: nothing fires later
    };
  }

  // ---- the edge menu: every edge, free, the widget's own, or whom it holds (one panel per edge) ----
  const edgeOf = (edges, widget) => Object.keys(edges || {}).find((e) => edges[e] === widget) || null;
  // cols: {edge: column} folded onto an edge (CFG-1580) — such an edge is taken too
  const choices = (edges, widget, titleOf, cols = {}) => EDGES.map((edge) => {
    const by = (edges || {})[edge] || null, here = by === widget, col = !by && !!(cols || {})[edge];
    return { edge, by, here, ok: !by && !col,
      label: NAMES[edge] + (here ? " — it is here" : by ? ` — ${titleOf(by)} is there` : col ? " — a column is there" : "") };
  });

  // ---- CFG-1580 (the owner 2026-12-18: "when a side adjacent row is resized below its minimum size it should become a
  // mouse-over hover panel"; Q-1580-RESTORE: "Drag the strip inward"): a side column folds onto its edge, its strip unfolds it ----
  const FOLD_PX = 24, PULL_PX = 24, CLICK_PX = 4;
  // the separator between columns a and b dragged by dx px (w0: the visible columns' widths at the start, vis: their order):
  // { col, edge } when the leftmost or rightmost column would be more than FOLD_PX narrower than its minimum and its edge is
  // free (taken: {edge: anything} holding a panel); else null — inner columns and the chat's column stop at the minimum
  function sideFold({ vis, a, b, w0, dx, min, taken = {}, never = ["center"], past = FOLD_PX }) {
    const t = taken || {};
    if (a === vis[0] && !never.includes(a) && !t.left && w0[a] + dx < min - past) return { col: a, edge: "left" };
    if (b === vis[vis.length - 1] && !never.includes(b) && !t.right && w0[b] - dx < min - past) return { col: b, edge: "right" };
    return null;
  }
  // a press on an edge strip let go dx, dy px from where it went down: "restore" — dragged inward (towards the desk) by at least
  // PULL_PX; "click" — hardly moved; "none" — anything else (outward, along the strip, not far enough)
  function stripGesture(edge, dx, dy) {
    const inward = { left: dx, right: -dx, top: dy, bottom: -dy }[edge] ?? 0;
    if (inward >= PULL_PX) return "restore";
    return Math.abs(dx) <= CLICK_PX && Math.abs(dy) <= CLICK_PX ? "click" : "none";
  }
  // the widths to post when column col comes back: it at min px, the visible ones (px: {column: width}) giving that in
  // proportion → shares of the desk; gap: the px between two columns, which the one more column takes out of the desk too
  function restoreWidths(px, col, min, gap = 0) {
    const total = Object.values(px).reduce((n, w) => n + w, 0) || 1, free = Math.max(1, total - gap), k = Math.max(0, free - min) / total;
    const out = Object.fromEntries(Object.entries(px).map(([c, w]) => [c, +((w * k) / free).toFixed(4)]));
    out[col] = +(min / free).toFixed(4);
    return out;
  }

  // ---- CFG-1716 (UN-140, the owner 2026-12-23: "the current leftmost columns widgets become separate side buttons that each
  // collapse/uncollapse their respective side panel. when more than one is pinned, they share vertical space by 50:50 by default
  // or the last persisted value for the pairing"): the folded left column's strip is a rail of side buttons, one per widget ----
  const sideKey = (keys) => [...new Set(keys)].sort().join("|");   // a set of widgets, whatever the order they are drawn in
  // the drawn panels' shares of the height: the ratio persisted for exactly this set (kept in the set's sorted order), else equal
  function sideShares(keys, ratios) {
    const n = keys.length, saved = (ratios || {})[sideKey(keys)], sorted = [...keys].sort();
    if (!n) return [];
    if (Array.isArray(saved) && saved.length === n && saved.every((x) => typeof x === "number" && Number.isFinite(x) && x > 0)) {
      const sum = saved.reduce((a, x) => a + x, 0);
      return keys.map((k) => saved[sorted.indexOf(k)] / sum);
    }
    return keys.map(() => 1 / n);
  }
  // what is stored: {key, shares} with the shares in the set's sorted order
  function sideStore(keys, shares) {
    const sorted = [...keys].sort();
    return { key: sideKey(keys), shares: sorted.map((k) => +shares[keys.indexOf(k)].toFixed(4)) };
  }
  // divider i (between panel i and i+1) dragged dy px over panels H px tall: those two trade height, each keeps minPx
  function dragShares(shares, i, dy, H, minPx = 80) {
    if (i < 0 || i >= shares.length - 1 || !(H > 0)) return [...shares];
    const a = shares[i] * H, b = shares[i + 1] * H, lo = Math.min(minPx, (a + b) / 2);
    const na = Math.max(lo, Math.min(a + b - lo, a + dy)), out = [...shares];
    out[i] = na / H; out[i + 1] = (a + b - na) / H;
    return out;
  }
  // the panels' rectangles {top, h} in px within H px, gap px between two
  function stackRects(shares, H, gap = 0) {
    const free = Math.max(0, H - gap * (shares.length - 1));
    let top = 0;
    return shares.map((s, i) => {
      const h = i === shares.length - 1 ? H - top : Math.round(free * s);
      const r = { top, h };
      top += h + gap;
      return r;
    });
  }
  const sidePinned = (order, pinned) => order.filter((k) => (pinned || []).includes(k));   // in the column's order
  const sideToggle = (order, pinned, key) => sidePinned(order, (pinned || []).includes(key)
    ? pinned.filter((k) => k !== key) : [...(pinned || []), key]);

  return { EDGES, NAMES, OPEN_MS, CLOSE_MS, idle, enter, leave, tick, pin, unpin, escape, show, wait, controller, edgeOf, choices,
    FOLD_PX, PULL_PX, CLICK_PX, sideFold, stripGesture, restoreWidths,
    sideKey, sideShares, sideStore, dragShares, stackRects, sidePinned, sideToggle };
})();
if (typeof module !== "undefined") module.exports = Edges;
