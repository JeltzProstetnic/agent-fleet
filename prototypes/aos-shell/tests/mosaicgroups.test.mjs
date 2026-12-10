// CFG-1373 (UN-138): the mosaic's columns — groups the user's desk keeps, each a parent container with a stable id — in the
// geometry (static/mosaic.js): node --test prototypes/aos-shell/tests/mosaicgroups.test.mjs (tests/test_grid_js.py runs it in
// the pytest suite). The DEV: "there should be a parent container around project, people and entertainment in my mixed desktop".
// The migration must not move a pixel: columns made from the packer's own clusters pack exactly as before.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const M = createRequire(import.meta.url)("../static/mosaic.js");
const desk = [{ key: "projects", ratio: 1 }, { key: "people", ratio: 0.7 }, { key: "entertainment", ratio: 2.2 }, { key: "chat", ratio: 0.7, hero: true },
  { key: "next", ratio: 0.7 }, { key: "topics", ratio: 1 }];
const many = (n, r = 1) => Array.from({ length: n }, (_, i) => ({ key: "w" + i, ratio: r * (1 + (i % 3) * 0.2) }));
const withChat = (n) => { const a = many(n); a.splice(Math.floor(n / 2), 0, { key: "chat", ratio: 0.7, hero: true }); return a; };
const caps = (items, h) => Object.fromEntries(items.filter((x) => !x.hero).map((x) => [x.key, { w: Infinity, h }]));
const cellSig = (out) => out.cells.map((c) => `${c.key}:${c.x},${c.y},${c.w},${c.h}`).join(" ");
const groupsOf = (out) => out.cols.map((c, i) => ({ id: "m" + (i + 1), rows: c.slots }));

test("every pack reports its columns: one per cluster, its box the bounding box of its cells, its members in its slots", () => {
  const out = M.pack(desk, 5080, 1312);
  console.log(`  ${out.cols.map((c) => `${c.slots.map((s) => s.join("+")).join("/")}@${c.x},${c.y} ${c.w}x${c.h}`).join(" | ")}`);
  assert.equal(out.cols.reduce((n, c) => n + c.keys.length, 0), desk.length);
  for (const c of out.cols) {
    const cs = out.cells.filter((x) => c.keys.includes(x.key));
    assert.equal(c.x, Math.min(...cs.map((x) => x.x)));
    assert.equal(c.y, Math.min(...cs.map((x) => x.y)));
    assert.equal(c.x + c.w, Math.max(...cs.map((x) => x.x + x.w)));
    assert.equal(c.y + c.h, Math.max(...cs.map((x) => x.y + x.h)));
    assert.deepEqual(c.slots.flat(), c.keys);
    assert.equal(c.id, null, "free clusters have no id yet");
  }
});

test("the migration moves nothing: columns made from the pack's own clusters give the identical pack, with and without caps", () => {
  const cases = [[desk, 5080, 1312], [desk, 2520, 1312], [desk, 1200, 1312], [many(9), 1000, 1400], [withChat(8), 2520, 1312],
    [withChat(12), 5080, 1440], [many(2, 0.7), 900, 700], [withChat(5), 1600, 900]];
  for (const [items, W, H] of cases) for (const cp of [undefined, caps(items, 260)]) {
    const free = M.pack(items, W, H, cp), groups = groupsOf(free), kept = M.pack(items, W, H, cp, groups);
    const same = cellSig(free) === cellSig(kept);
    console.log(`  ${items.length} items ${W}x${H}${cp ? " capped" : ""}: ${free.rows.map((r) => r.sig).join(" | ")} → ${kept.rows.map((r) => r.sig).join(" | ")}, identical cells: ${same}`);
    assert.equal(cellSig(kept), cellSig(free));
    assert.deepEqual(kept.cols.map((c) => c.id), groups.map((g) => g.id));
  }
});

test("a column stays together: its members form one cluster stacked in its rows, wherever the packer puts it", () => {
  const groups = [{ id: "m7", rows: [["projects"], ["people"], ["entertainment"], ["topics"]] }, { id: "m2", rows: [["chat"]] }];
  for (const [W, H] of [[5080, 1312], [2520, 1312], [1400, 1000]]) {
    const out = M.pack(desk, W, H, undefined, groups), c = out.cols.find((x) => x.id === "m7");
    const ys = ["projects", "people", "entertainment", "topics"].map((k) => out.cells.find((x) => x.key === k));
    console.log(`  ${W}x${H}: m7 at ${c.x},${c.y} ${c.w}x${c.h}; ${ys.map((x) => `${x.key}@${x.x},${x.y}`).join(" ")}`);
    assert.deepEqual(c.keys, ["projects", "people", "entertainment", "topics"]);
    assert.ok(ys.every((x) => x.x === c.x && x.w === c.w), "one width, one left edge");
    ys.slice(1).forEach((x, i) => assert.equal(x.y, ys[i].y + ys[i].h, "stacked without a gap, in its rows' order"));
    assert.equal(ys[3].y + ys[3].h, c.y + c.h);
    assert.equal(out.cells.length, desk.length);
  }
});

test("a pair row sits side by side inside its column", () => {
  const groups = [{ id: "m1", rows: [["projects", "people"], ["entertainment"]] }, { id: "m2", rows: [["chat"]] }, { id: "m3", rows: [["next"], ["topics"]] }];
  const out = M.pack(desk, 5080, 1312, undefined, groups), at = (k) => out.cells.find((x) => x.key === k);
  console.log(`  projects ${JSON.stringify(at("projects"))} people ${JSON.stringify(at("people"))} entertainment ${JSON.stringify(at("entertainment"))}`);
  assert.equal(at("projects").y, at("people").y);
  assert.equal(at("projects").x + at("projects").w, at("people").x);
  assert.equal(at("entertainment").y, at("projects").y + at("projects").h);
  assert.deepEqual(out.cols.map((c) => c.id).sort(), ["m1", "m2", "m3"]);
});

test("columns the strict rules cannot place still pack: a column of ten, a desk of two columns; the box stays exactly tiled", () => {
  const ten = many(10), all = [...ten, { key: "chat", ratio: 0.7, hero: true }];
  for (const [items, groups] of [[all, [{ id: "m1", rows: ten.map((x) => [x.key]) }, { id: "m2", rows: [["chat"]] }]],
    [desk, [{ id: "m1", rows: desk.filter((x) => !x.hero).map((x) => [x.key]) }, { id: "m2", rows: [["chat"]] }]]]) {
    const out = M.pack(items, 2520, 1312, undefined, groups);
    const area = out.cells.reduce((n, c) => n + c.w * c.h, 0);
    console.log(`  ${items.length} items in ${groups.length} columns: ${out.rows.length} row(s), ${out.cells.length} cells, area ${area} of ${2520 * 1312}`);
    assert.equal(out.cells.length, items.length);
    assert.equal(area, 2520 * 1312);
    assert.deepEqual(out.cols.map((c) => c.id).sort(), ["m1", "m2"]);
  }
});

test("free widgets beside columns: a new widget not in any column is packed freely around the kept ones", () => {
  const groups = [{ id: "m1", rows: [["projects"], ["people"]] }, { id: "m2", rows: [["chat"]] }];
  const out = M.pack(desk, 5080, 1312, undefined, groups);
  console.log(`  ${out.cols.map((c) => `${c.id || "free"}:${c.keys.join("+")}`).join(" | ")}`);
  assert.deepEqual(out.cols.find((c) => c.id === "m1").keys, ["projects", "people"]);
  assert.ok(out.cols.filter((c) => c.id === null).flatMap((c) => c.keys).sort().join() === "entertainment,next,topics");
});
