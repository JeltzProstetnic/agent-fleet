"use strict";
// Layout by drag and drop (CFG-1373, UN-138) — the pure half: the desk as columns, each a parent container with a stable id
// holding its rows top to bottom (a row is one widget; in the mosaic also a side-by-side pair). The DEV 2026-12-08, verbatim: "each
// column in our layout should have its children in a parent container (so there should be a parent container around project,
// people and entertainment in my mixed desktop for example) tabs should be draggable onto a column or into a column, so users
// can have: two chats or webpages side by side, or their webpage with chat next to their session with chat. and when dragging
// widgets or tabs, placeholders should appear that when dragged into and released, spawn new columns or rows, and also drop
// targets on the hover panels should appear so widgets and tabs can be put into these."
//
// Operations on a model { cols: [{ id, rows: [[key, …], …] }] }: insert a column, insert a row, move a widget, a chat tab
// becomes a pane (its own widget, "pane-<n>") and goes back, empty columns go; adapters to and from what the server keeps
// (Columns: the columns' order, the widgets' order and their sides; the mosaic: its columns and its sequence); the drop
// placeholders' rectangles from the columns as drawn, and which one the pointer is over. No DOM; loaded as a classic script
// (global `Grid`) and required by node for tests/grid.test.mjs.
const Grid = (() => {
  const BASE = ["left", "center", "right"];   // the Columns layout's three: always there, hidden while empty
  const isPane = (k) => typeof k === "string" && /^pane-\d+$/.test(k);
  const copy = (m) => ({ cols: ((m && m.cols) || []).map((c) => ({ id: c.id, rows: c.rows.map((r) => [...r]) })) });
  const keys = (m) => m.cols.flatMap((c) => c.rows.flat());
  const clamp = (v, lo, hi) => Math.max(lo, Math.min(hi, v));
  function find(m, key) {
    for (const c of m.cols) for (let r = 0; r < c.rows.length; r++) { const i = c.rows[r].indexOf(key); if (i >= 0) return { col: c.id, row: r, i }; }
    return null;
  }
  function nextId(taken, prefix) { const s = new Set(taken); let n = 1; while (s.has(prefix + n)) n++; return prefix + n; }
  // the model without that widget: a pair keeps its partner, an emptied row goes, every column stays (removeEmpty prunes)
  function without(m, key) {
    const out = copy(m);
    for (const c of out.cols) c.rows = c.rows.map((r) => r.filter((k) => k !== key)).filter((r) => r.length);
    return out;
  }
  const removeEmpty = (m, keep = BASE) => ({ cols: copy(m).cols.filter((c) => c.rows.length || keep.includes(c.id)) });
  const gapOf = (m, before) => { const i = before == null ? -1 : m.cols.findIndex((c) => c.id === before); return i < 0 ? m.cols.length : i; };

  // A new column in the gap before column `before` (null: after the last). An empty column right beside that gap takes the
  // widget instead of a new one (a hidden base column comes back; the widget's own column, emptied by the move, keeps it);
  // a `solid` column (the chat's in Columns, which holds the chat) never counts as empty. → { model, id }
  function insertColumn(m0, key, before, { prefix = "c", keep = BASE, solid = [], ids = [] } = {}) {
    const m = without(m0, key), gap = gapOf(m, before);
    const empty = [m.cols[gap - 1], m.cols[gap]].find((c) => c && !c.rows.length && !solid.includes(c.id));
    let id;
    if (empty) { empty.rows.push([key]); id = empty.id; } else {
      id = nextId([...m0.cols.map((c) => c.id), ...ids], prefix);
      m.cols.splice(gap, 0, { id, rows: [[key]] });
    }
    return { model: removeEmpty(m, [...keep, id]), id };
  }
  // The widget as a row of column `col`, above the row holding `before` (null: at the bottom — a drop onto the column).
  // → the model, or null for an unknown column
  function insertRow(m0, key, col, before, { keep = BASE } = {}) {
    if (!m0) return null;
    const m = without(m0, key), c = m.cols.find((x) => x.id === col);
    if (!c) return null;
    const at = before == null || before === key ? -1 : c.rows.findIndex((r) => r.includes(before));
    c.rows.splice(at < 0 ? c.rows.length : at, 0, [key]);
    return removeEmpty(m, keep);
  }
  const moveWidget = insertRow;
  // target: { kind: "col", before } a new column · { kind: "row", col, before } into a column · { kind: "edge" } on no column
  function place(m, key, target, opts = {}) {
    if (target.kind === "col") return insertColumn(m, key, target.before, opts).model;
    if (target.kind === "row") return insertRow(m, key, target.col, target.before, opts);
    return m;   // an edge panel keeps the desk as it is (a widget on an edge keeps its place for its return)
  }

  // ---- panes: a chat tab dragged out of the chat's tab row is its own widget, "pane-<n>", with {tab} ----
  const paneOf = (panes, tab) => Object.keys(panes || {}).find((id) => panes[id] && panes[id].tab === tab) || null;
  function tabToPane({ model, panes }, tab, target, opts = {}) {   // → { model, panes, id }; a tab already in a pane moves it
    const id = paneOf(panes, tab) || nextId(Object.keys(panes || {}), "pane-");
    const P = { ...(panes || {}), [id]: { tab } };
    return { model: place(model, id, target, opts) || model, panes: P, id };
  }
  function paneToTab({ model, panes }, id, { keep = BASE } = {}) {   // → { model, panes, tab }, or null for no such pane
    const rec = (panes || {})[id];
    if (!rec) return null;
    const rest = { ...panes };
    delete rest[id];
    return { model: removeEmpty(without(model, id), keep), panes: rest, tab: rec.tab };
  }

  // ---- what the server keeps ----
  // Columns: the columns in their order, and plan = { col: [widgets top to bottom] } (the chat and the stage not among them)
  const fromColumns = (cols, plan) => ({ cols: cols.map((id) => ({ id, rows: ((plan || {})[id] || []).map((k) => [k]) })) });
  // → { cols, order, sides }: sides only for the widgets that changed column — a widget moved to another column leaves its
  // dragged height behind (the server's place), one that did not keeps it
  function toColumns(m, before) {
    const was = {};
    for (const c of (before && before.cols) || []) for (const k of c.rows.flat()) was[k] = c.id;
    const sides = {};
    for (const c of m.cols) for (const k of c.rows.flat()) if (was[k] !== c.id) sides[k] = c.id;
    return { cols: m.cols.map((c) => c.id), order: keys(m), sides };
  }
  const fromMosaic = (cols) => copy({ cols: cols || [] });
  const toMosaic = (m) => ({ cols: copy(m).cols, order: keys(m) });

  // ---- persistence: a model and its panes as text and back; anything damaged is left out, never a broken desk ----
  const dump = (m, panes) => JSON.stringify({ cols: copy(m).cols, panes: panes || {} });
  function load(text) {
    let d = null;
    try { d = JSON.parse(text); } catch { d = null; }
    const seen = new Set(), ids = new Set(), cols = [];
    for (const c of Array.isArray(d && d.cols) ? d.cols : []) {
      if (!c || typeof c.id !== "string" || !c.id || ids.has(c.id) || !Array.isArray(c.rows)) continue;
      ids.add(c.id);
      const rows = c.rows.map((r) => (Array.isArray(r) ? r.filter((k) => typeof k === "string" && k && !seen.has(k) && seen.add(k)) : []))
        .filter((r) => r.length);
      cols.push({ id: c.id, rows });
    }
    const panes = {};
    const raw = d && typeof d.panes === "object" && d.panes && !Array.isArray(d.panes) ? d.panes : {};
    for (const [id, rec] of Object.entries(raw)) if (isPane(id) && rec && typeof rec.tab === "string" && rec.tab) panes[id] = { tab: rec.tab };
    return { model: { cols }, panes };
  }

  // ---- the drop placeholders, from the columns as drawn ----
  // rows: the desk's rows (Columns: one; the mosaic: one per row of tiles), each { cols: [{ id, x, y, w, h, into, items:
  // [{ key, x, y, w, h }] }], next: the first column of the next desk row }. → [{ kind: "col", before, x, y, w, h },
  // { kind: "row", col, before, x, y, w, h }]: a thin bar of `band` px inside the first and the last column and centred on
  // every gap between columns (a new column there), and in every column that takes rows inside its top and bottom widget and
  // centred on every gap between widgets (a new row there)
  function placeholders(rows, { band = 12 } = {}) {
    const out = [], half = band / 2, r2 = (v) => Math.round(v);
    for (const row of rows || []) {
      const cs = row.cols || [];
      cs.forEach((c, i) => {
        const x = i === 0 ? c.x : (cs[i - 1].x + cs[i - 1].w + c.x) / 2 - half;
        out.push({ kind: "col", before: c.id, x: r2(x), y: r2(c.y), w: band, h: r2(c.h) });
      });
      const last = cs[cs.length - 1];
      if (last) out.push({ kind: "col", before: row.next == null ? null : row.next, x: r2(last.x + last.w - band), y: r2(last.y), w: band, h: r2(last.h) });
      for (const c of cs) {
        if (!c.into) continue;
        const it = c.items || [];
        it.forEach((w, i) => {
          const y = i === 0 ? w.y : (it[i - 1].y + it[i - 1].h + w.y) / 2 - half;
          out.push({ kind: "row", col: c.id, before: w.key, x: r2(c.x), y: r2(y), w: r2(c.w), h: band });
        });
        const end = it[it.length - 1];
        out.push({ kind: "row", col: c.id, before: null, x: r2(c.x), y: r2(end ? end.y + end.h - band : c.y), w: r2(c.w), h: band });
      }
    }
    return out;
  }
  // CFG-1495 (the user: "each layout size change handle needs also a (+) button for adding layout rows or columns in place"):
  // the INNER gaps only — between two neighbouring columns of a desk row (a new column there, before the right-hand one) and
  // between two stacked widgets of a column that takes rows (a new row there, before the lower one) — each a `band`-square
  // centred on the gap, where the resize handle sits: [{ kind: "col", before, x, y, w, h }, { kind: "row", col, before, … }]
  function gaps(rows, { band = 18 } = {}) {
    const out = [], r2 = (v) => Math.round(v);
    for (const row of rows || []) {
      const cs = row.cols || [];
      cs.forEach((c, i) => {
        if (!i) return;
        const p = cs[i - 1], x = (p.x + p.w + c.x) / 2, y = (Math.max(p.y, c.y) + Math.min(p.y + p.h, c.y + c.h)) / 2;
        out.push({ kind: "col", before: c.id, x: r2(x - band / 2), y: r2(y - band / 2), w: band, h: band });
      });
      for (const c of cs) {
        if (!c.into) continue;
        const it = c.items || [];
        it.forEach((w, i) => {
          if (!i) return;
          const p = it[i - 1], y = (p.y + p.h + w.y) / 2, x = c.x + c.w / 2;
          out.push({ kind: "row", col: c.id, before: w.key, x: r2(x - band / 2), y: r2(y - band / 2), w: band, h: band });
        });
      }
    }
    return out;
  }
  // the placeholder under the pointer: inside its rect grown by pad on every side; of several, the one whose centre line is
  // nearest (a column bar and a row bar meet at a column's corners)
  function hit(list, x, y, pad = 10) {
    let best = null, bd = Infinity;
    for (const p of list || []) {
      if (x < p.x - pad || x > p.x + p.w + pad || y < p.y - pad || y > p.y + p.h + pad) continue;
      const d = p.kind === "col" ? Math.abs(x - (p.x + p.w / 2)) : Math.abs(y - (p.y + p.h / 2));
      if (d < bd) { bd = d; best = p; }
    }
    return best;
  }

  return { BASE, isPane, keys, find, nextId, without, removeEmpty, insertColumn, insertRow, moveWidget, place, paneOf, tabToPane,
    paneToTab, fromColumns, toColumns, fromMosaic, toMosaic, dump, load, placeholders, gaps, hit, clamp };
})();
if (typeof module !== "undefined") module.exports = Grid;
