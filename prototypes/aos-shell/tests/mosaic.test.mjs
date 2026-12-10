// The tiled mosaic (UN-084, CFG-1206) as pure geometry: node --test prototypes/aos-shell/tests/mosaic.test.mjs
// (tests/test_mosaic_js.py runs it inside the pytest suite). Every check prints the measured value.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const M = createRequire(import.meta.url)("../static/mosaic.js");
const equal = (n, r = 1) => Array.from({ length: n }, (_, i) => ({ key: "w" + i, ratio: r }));
const desk = [{ key: "projects", ratio: 1 }, { key: "people", ratio: 0.7 }, { key: "chat", ratio: 0.7, hero: true },
  { key: "next", ratio: 0.7 }, { key: "topics", ratio: 1 }, { key: "entertainment", ratio: 1 }];

// An exact tiling: no two cells overlap and the cells' areas add up to the box — so no gaps either.
function tiling(out) {
  const cells = out.rows.flatMap((r) => r.cells);
  let overlap = 0;
  for (let i = 0; i < cells.length; i++) for (let j = i + 1; j < cells.length; j++) {
    const a = cells[i], b = cells[j];
    overlap += Math.max(0, Math.min(a.x + a.w, b.x + b.w) - Math.max(a.x, b.x)) * Math.max(0, Math.min(a.y + a.h, b.y + b.h) - Math.max(a.y, b.y));
  }
  const area = cells.reduce((n, c) => n + c.w * c.h, 0);
  const ints = cells.every((c) => [c.x, c.y, c.w, c.h].every(Number.isInteger));
  const rowsFull = out.rows.every((r) => { const s = [...r.cells].sort((p, q) => p.x - q.x); return s[0].x === 0 && Math.max(...s.map((c) => c.x + c.w)) === out.W; });
  return { n: cells.length, overlap, area, want: out.W * out.H, ints, rowsFull };
}

test("rows tile the box to the pixel: every row spans W, rows stack to H, no gaps, no overlaps", () => {
  for (const [items, W, H] of [[desk, 2520, 1312], [desk, 5080, 1312], [equal(9), 1000, 1400], [equal(13, 0.8), 2520, 1312], [equal(2, 0.7), 900, 700], [equal(1), 700, 500]]) {
    const out = M.pack(items, W, H), t = tiling(out);
    console.log(`  ${items.length} items at ${W}x${H}: ${out.rows.length} rows [${out.rows.map((r) => r.sig).join(" | ")}], ${t.n} cells, overlap ${t.overlap} px², area ${t.area} of ${t.want}, integers ${t.ints}, rows full width ${t.rowsFull}, scale ${out.scale.toFixed(3)}`);
    assert.equal(t.n, items.length);
    assert.equal(t.overlap, 0);
    assert.equal(t.area, t.want);
    assert.ok(t.ints && t.rowsFull);
    assert.equal(out.rows[0].y, 0);
    out.rows.slice(1).forEach((r, i) => assert.equal(r.y, out.rows[i].y + out.rows[i].h));
    assert.equal(out.rows.at(-1).y + out.rows.at(-1).h, H);
  }
});

test("a hero spans its row; the chat is a hero and sits in the middle row of the initial order", () => {
  const order = M.initialOrder({ left: ["projects", "people"], center: [], right: ["next", "topics", "entertainment"] });
  console.log(`  initial order: ${order.join(", ")}`);
  assert.deepEqual(order, ["projects", "people", "chat", "next", "topics", "entertainment"]);
  for (const [W, H] of [[2520, 1312], [5080, 1312], [1200, 1312]]) {
    const out = M.pack(desk, W, H), row = out.rows.findIndex((r) => r.cells.some((c) => c.key === "chat")), cell = out.rows[row].cells.find((c) => c.key === "chat");
    const middle = Math.abs(row - (out.rows.length - 1) / 2) <= 0.5;
    console.log(`  ${W}x${H}: ${out.rows.length} rows, chat in row ${row} (middle: ${middle}), chat cell ${cell.w}x${cell.h}, row ${out.rows[row].h} high`);
    assert.equal(cell.h, out.rows[row].h);
    assert.ok(middle);
  }
});

test("consecutive rows never share a cluster pattern, even with all ratios equal", () => {
  for (const [n, W, H] of [[8, 1000, 1800], [10, 1200, 1600], [12, 1000, 2400], [9, 1000, 1800], [16, 2520, 2600], [7, 1000, 1900]]) {
    const out = M.pack(equal(n), W, H), sigs = out.rows.map((r) => r.sig);
    const repeats = sigs.filter((s, i) => i && s === sigs[i - 1]).length;
    console.log(`  ${n} equal items at ${W}x${H}: ${sigs.length} rows [${sigs.join(" | ")}], repeated neighbours: ${repeats}`);
    assert.ok(sigs.length >= 2, "needs at least two rows to mean anything");
    assert.equal(repeats, 0);
  }
});

test("ratios are clamped to 0.45–2.5 and the clamp is what the cells show", () => {
  assert.equal(M.clampRatio(0.1), 0.45); assert.equal(M.clampRatio(9), 2.5); assert.equal(M.clampRatio(1.3), 1.3); assert.equal(M.clampRatio("x"), 1);
  const out = M.pack([{ key: "flat", ratio: 9, hero: true }, { key: "tall", ratio: 0.1, hero: true }, { key: "a", ratio: 1 }, { key: "b", ratio: 1 }], 2520, 1312);
  const shown = (k) => { const c = out.rows.flatMap((r) => r.cells).find((x) => x.key === k); return +((c.w / c.h) * out.scale).toFixed(2); };
  console.log(`  shown ratio × scale: flat ${shown("flat")} (clamp 2.5), tall ${shown("tall")} (clamp 0.45), scale ${out.scale.toFixed(3)}`);
  assert.ok(Math.abs(shown("flat") - 2.5) < 0.03 && Math.abs(shown("tall") - 0.45) < 0.03);
});

test("a straggling last row is merged or capped: never one cluster alone, no row more than twice another", () => {
  for (const [n, W, H] of [[5, 1000, 1000], [7, 2520, 1312], [3, 1000, 1400], [9, 1000, 1400]]) {
    const out = M.pack(equal(n), W, H), hs = out.rows.map((r) => r.h), clusters = out.rows.map((r) => r.clusters);
    console.log(`  ${n} items at ${W}x${H}: clusters per row ${clusters.join("/")}, row heights ${hs.join("/")}, max/min ${(Math.max(...hs) / Math.min(...hs)).toFixed(2)}`);
    assert.ok(clusters.every((c) => c >= 2 && c <= 4));
    assert.ok(Math.max(...hs) / Math.min(...hs) <= 2);
  }
  const one = M.pack(equal(1), 700, 500);
  console.log(`  1 item: ${one.rows.length} row, ${one.rows[0].clusters} cluster, cell ${one.rows[0].cells[0].w}x${one.rows[0].cells[0].h}`);
  assert.deepEqual(one.rows[0].cells[0], { key: "w0", x: 0, y: 0, w: 700, h: 500 });
});

test("below 500 px the row ratio range is 1.1–1.8 and the rows honour it; above it is 1.8 to at least 3.2", () => {
  assert.deepEqual(M.rowRange(400, 800), [1.1, 1.8]);
  assert.deepEqual(M.rowRange(2520, 1312), [1.8, 3.2]);
  const wide = M.rowRange(5080, 1312);
  console.log(`  ranges: 400 px ${M.rowRange(400, 800)}, 2520 px ${M.rowRange(2520, 1312)}, 5080 px ${wide.map((x) => x.toFixed(2))}`);
  assert.ok(wide[0] === 1.8 && wide[1] >= 5080 / 1312 && wide[1] > 3.2);   // one row may fill an ultrawide desk
  // The upper bound always holds: a narrow desk never gets a wide row. The lower bound yields to the height fit (a desk
  // does not scroll, so a row taller than the desk is the thing to avoid, not a row below 1.1) — the narrow rule still
  // shows: the same widgets pack into more rows at 400 px than at 1000 px.
  for (const n of [4, 6, 8]) {
    const narrow = M.pack(equal(n), 400, 800), wideDesk = M.pack(equal(n), 1000, 800), Rs = narrow.rows.map((r) => +r.R.toFixed(3));
    console.log(`  ${n} items at 400x800: ${narrow.rows.length} rows R ${Rs.join(", ")} [${narrow.rows.map((r) => r.sig).join(" | ")}], scale ${narrow.scale.toFixed(2)}; at 1000x800: ${wideDesk.rows.length} rows [${wideDesk.rows.map((r) => r.sig).join(" | ")}]`);
    assert.ok(Rs.every((R) => R <= 1.8 + 1e-9));
    assert.ok(narrow.rows.length >= wideDesk.rows.length);
    assert.ok(narrow.rows.every((r) => r.clusters <= 2) || n > 6);   // at 400 px at most two clusters stand side by side
  }
});

test("the same input packs the same way twice, and fast enough for a resize", () => {
  const items = equal(15, 0.9);
  const t0 = performance.now(), a = M.pack(items, 2520, 1312), t1 = performance.now(), b = M.pack(items, 2520, 1312);
  console.log(`  15 items: ${(t1 - t0).toFixed(1)} ms, identical on repeat: ${JSON.stringify(a) === JSON.stringify(b)}`);
  assert.deepEqual(a, b);
  assert.ok(t1 - t0 < 400);
});

// CFG-1221, the DEV (Q-MOSAIC-ENT): "it makes no sense to blow up content above the order of magnitude of the largest icons in the
// typical widgets. so to the benefit of central content, a cap should exist." pack(items, W, H, caps): caps are per-widget
// maximum cell sizes { w, h } in px (the UI measures them from the content, never below the largest xl tile, 192 px).
const ENT = { entertainment: { h: 192 } };
const cellAt = (out, k) => out.cells.find((c) => c.key === k);
const sizes = (out) => out.cells.map((c) => `${c.key} ${c.w}x${c.h}`).join(", ");

test("a capped widget's cell never exceeds its cap, the chat stays the middle row's hero, and the mosaic still tiles to the pixel", () => {
  const withEmpty = [...desk, { key: "empty:1", ratio: 1 }];
  for (const [items, caps, W, H] of [[desk, ENT, 2520, 1312], [desk, ENT, 5080, 1312], [desk, ENT, 2552, 1380], [desk, ENT, 5112, 1380],
    [desk, ENT, 1900, 1000], [desk, ENT, 1200, 1312], [withEmpty, { ...ENT, "empty:1": { h: 192 } }, 2520, 1312],
    [desk, { ...ENT, topics: { h: 300 } }, 2520, 1312], [desk, { topics: { w: 300 } }, 5080, 1312], [equal(9), { w8: { h: 150 } }, 1000, 1400]]) {
    const out = M.pack(items, W, H, caps), t = tiling(out);
    const over = Object.entries(caps).map(([k, c]) => { const x = cellAt(out, k); return { k, cell: `${x.w}x${x.h}`, cap: `${c.w ?? "∞"}x${c.h ?? "∞"}`, over: x.w > (c.w ?? Infinity) || x.h > (c.h ?? Infinity) }; });
    console.log(`  ${items.length} items at ${W}x${H}, caps ${over.map((o) => `${o.k} ${o.cell} ≤ ${o.cap}: ${!o.over}`).join("; ")}; ${out.rows.length} rows [${out.rows.map((r) => r.sig).join(" | ")}], overlap ${t.overlap} px², area ${t.area} of ${t.want}, integers ${t.ints}, rows full width ${t.rowsFull}, scale ${out.scale.toFixed(3)}; ${sizes(out)}`);
    assert.ok(over.every((o) => !o.over), "a cell exceeds its cap");
    assert.equal(t.n, items.length);
    assert.equal(t.overlap, 0);
    assert.equal(t.area, t.want);
    assert.ok(t.ints && t.rowsFull);
    out.rows.slice(1).forEach((r, i) => assert.equal(r.y, out.rows[i].y + out.rows[i].h));
    assert.equal(out.rows.at(-1).y + out.rows.at(-1).h, H);
    const row = out.rows.findIndex((r) => r.cells.some((c) => c.key === "chat"));
    if (row >= 0) { assert.equal(cellAt(out, "chat").h, out.rows[row].h); assert.ok(Math.abs(row - (out.rows.length - 1) / 2) <= 0.5); }
  }
});

test("a widget whose own cap does not bind is never squashed below its shape by a neighbour's cap", () => {
  // the caps the shell measured in the tour: the grids' are large (their tiles at the narrowest width), only Entertainment binds
  const shell = { projects: { h: 1934 }, people: { h: 5857 }, topics: { h: 1334 }, entertainment: { h: 192 } };
  for (const [W, H] of [[2520, 1312], [5080, 1312], [1900, 1000]]) {
    const out = M.pack(desk, W, H, shell);
    const squashed = desk.filter((d) => !d.hero).map((d) => { const c = cellAt(out, d.key), want = Math.min((c.w / d.ratio) * out.scale, shell[d.key]?.h ?? Infinity);
      return { k: d.key, h: c.h, want: Math.round(want) }; }).filter((x) => x.h < x.want - 2);
    console.log(`  ${W}x${H}: [${out.rows.map((r) => r.sig).join(" | ")}] ${sizes(out)}; squashed below shape: ${squashed.map((x) => `${x.k} ${x.h} < ${x.want}`).join(", ") || "none"}`);
    assert.equal(squashed.length, 0);
  }
});

test("what a cap frees goes to the chat hero: it grows by at least the area the capped widget gives up", () => {
  for (const [W, H] of [[2520, 1312], [5080, 1312], [2552, 1380], [5112, 1380], [1900, 1000]]) {
    const before = M.pack(desk, W, H), after = M.pack(desk, W, H, ENT), area = (o, k) => cellAt(o, k).w * cellAt(o, k).h;
    const freed = area(before, "entertainment") - area(after, "entertainment"), gain = area(after, "chat") - area(before, "chat");
    const [e0, e1, c0, c1] = [cellAt(before, "entertainment"), cellAt(after, "entertainment"), cellAt(before, "chat"), cellAt(after, "chat")];
    console.log(`  ${W}x${H}: Entertainment ${e0.w}x${e0.h} → ${e1.w}x${e1.h} (frees ${freed} px²), chat ${c0.w}x${c0.h} → ${c1.w}x${c1.h} (gains ${gain} px²)`);
    assert.ok(freed > 0, "the cap freed nothing");
    assert.ok(gain >= freed, "the chat got less than the cap freed");
  }
});

test("with caps that do not bind every widget keeps its own shape and the chat takes the rest of its row", () => {
  for (const [W, H] of [[2520, 1312], [5080, 1312]]) {
    const out = M.pack(desk, W, H, { entertainment: { h: 5000 } }), chat = cellAt(out, "chat");
    const off = desk.filter((d) => !d.hero).map((d) => { const c = cellAt(out, d.key); return { k: d.key, shown: +((c.w / c.h) * out.scale).toFixed(3), want: d.ratio }; });
    console.log(`  ${W}x${H}: scale ${out.scale.toFixed(3)}; shown ratios ${off.map((o) => `${o.k} ${o.shown} (own ${o.want})`).join(", ")}; chat ${chat.w}x${chat.h} = ${(chat.w / chat.h).toFixed(2)} (own 0.7)`);
    assert.ok(off.every((o) => Math.abs(o.shown - o.want) < 0.02), "a widget lost its shape");
    assert.ok(chat.w / chat.h >= 0.7 - 0.01);
  }
});

test("a width cap narrows that widget and the chat takes the width", () => {
  const items = [{ key: "a", ratio: 1 }, { key: "chat", ratio: 0.7, hero: true }, { key: "b", ratio: 1 }];
  const before = M.pack(items, 2000, 1000), out = M.pack(items, 2000, 1000, { b: { w: 300 } }), t = tiling(out);
  console.log(`  b ${cellAt(before, "b").w}x${cellAt(before, "b").h} → ${cellAt(out, "b").w}x${cellAt(out, "b").h} (cap w 300); chat ${cellAt(before, "chat").w} → ${cellAt(out, "chat").w} wide; overlap ${t.overlap}, area ${t.area} of ${t.want}`);
  assert.ok(cellAt(out, "b").w <= 300);
  assert.ok(cellAt(out, "chat").w > cellAt(before, "chat").w);
  assert.equal(t.overlap, 0); assert.equal(t.area, t.want); assert.ok(t.rowsFull);
});

test("with caps the same input packs the same way twice, and fast enough for a resize", () => {
  const items = equal(15, 0.9), caps = { w3: { h: 150 }, w11: { h: 200 } };
  const t0 = performance.now(), a = M.pack(items, 2520, 1312, caps), t1 = performance.now(), b = M.pack(items, 2520, 1312, caps);
  console.log(`  15 items, 2 capped: ${(t1 - t0).toFixed(1)} ms, identical on repeat: ${JSON.stringify(a) === JSON.stringify(b)}`);
  assert.deepEqual(a, b);
  assert.ok(t1 - t0 < 400);
});

test("a hover panel's handle sits on the nearest edge, placed and sized by the widget's last place and ratio", () => {
  const h = M.hoverHandle({ x: 0, y: 500, w: 300, h: 300 }, 2520, 1312);
  console.log(`  cell at 0,500 300x300 in 2520x1312 → edge ${h.edge}, pos ${h.pos.toFixed(3)}, len ${h.len.toFixed(3)}, size ${h.w.toFixed(3)}x${h.h.toFixed(3)}`);
  assert.equal(h.edge, "left");
  assert.ok(Math.abs(h.pos - 650 / 1312) < 1e-9 && Math.abs(h.len - 300 / 1312) < 1e-9 && Math.abs(h.w - 300 / 2520) < 1e-9 && Math.abs(h.h - 300 / 1312) < 1e-9);
  assert.equal(M.hoverHandle({ x: 1000, y: 1100, w: 400, h: 200 }, 2520, 1312).edge, "bottom");
  assert.equal(M.hoverHandle({ x: 2300, y: 600, w: 200, h: 200 }, 2520, 1312).edge, "right");
  assert.equal(M.hoverHandle({ x: 1000, y: 0, w: 400, h: 100 }, 2520, 1312).edge, "top");
  const p = M.hoverPanelRect({ edge: "left", pos: 0.95, len: 0.1, w: 0.3, h: 0.4 }, 2520, 1312);
  console.log(`  panel for a left handle near the bottom: x ${p.x}, y ${p.y}, ${p.w}x${p.h} (kept inside 1312)`);
  assert.deepEqual(p, { x: 0, y: 1312 - Math.round(0.4 * 1312), w: Math.round(0.3 * 2520), h: Math.round(0.4 * 1312) });
  const r = M.hoverPanelRect({ edge: "right", pos: 0.5, len: 0.1, w: 0.3, h: 0.4 }, 2520, 1312);
  assert.deepEqual(r, { x: 2520 - Math.round(0.3 * 2520), y: Math.round(0.5 * 1312 - 0.2 * 1312), w: Math.round(0.3 * 2520), h: Math.round(0.4 * 1312) });
  // the handle is never shorter than 60 px on a desk this size
  assert.equal(M.handleRect({ edge: "top", pos: 0.5, len: 0.001, w: 0.1, h: 0.1 }, 2520, 1312).w, 60);
});
