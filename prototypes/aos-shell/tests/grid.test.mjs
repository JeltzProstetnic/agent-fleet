// CFG-1373 (UN-138) — the layout model's pure operations (static/grid.js): node --test prototypes/aos-shell/tests/grid.test.mjs
// (tests/test_grid_js.py runs it inside the pytest suite). A desk is columns, each a parent container with a stable id holding
// rows top to bottom; a row is one widget (in the mosaic also a side-by-side pair). Every check prints the measured value.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const G = createRequire(import.meta.url)("../static/grid.js");
const show = (m) => m.cols.map((c) => `${c.id}[${c.rows.map((r) => r.join("+")).join(",")}]`).join(" ");
// The Columns default: Projects and People left, the chat's column, What's next, Documents and Entertainment right
const desk = () => G.fromColumns(["left", "center", "right"], { left: ["projects", "people"], center: [], right: ["next", "topics", "entertainment"] });
const COLS = { prefix: "c", keep: G.BASE, solid: ["center"] };

test("fromColumns: every column a container with its id, its widgets as rows top to bottom", () => {
  const m = desk();
  console.log(`  ${show(m)}`);
  assert.deepEqual(m.cols.map((c) => c.id), ["left", "center", "right"]);
  assert.deepEqual(m.cols[0].rows, [["projects"], ["people"]]);
  assert.deepEqual(G.find(m, "topics"), { col: "right", row: 1, i: 0 });
  assert.equal(G.find(m, "nobody"), null);
});

test("insert column: a widget dragged into the gap between two columns spawns a new column there", () => {
  const { model, id } = G.insertColumn(desk(), "people", "center", COLS);
  console.log(`  people into the gap before the chat's column: ${show(model)} (new id ${id})`);
  assert.equal(id, "c1");
  assert.deepEqual(model.cols.map((c) => c.id), ["left", "c1", "center", "right"]);
  assert.deepEqual(model.cols[1].rows, [["people"]]);
  assert.deepEqual(model.cols[0].rows, [["projects"]]);
  const far = G.insertColumn(model, "topics", null, COLS);   // the gap right of the last column
  console.log(`  topics right of everything: ${show(far.model)} (new id ${far.id})`);
  assert.equal(far.id, "c2");
  assert.deepEqual(far.model.cols.map((c) => c.id), ["left", "c1", "center", "right", "c2"]);
});

test("insert column next to an empty column fills that column instead of making another; the chat's column never counts as empty", () => {
  const m = G.fromColumns(["left", "center", "right"], { left: [], center: [], right: ["next", "topics"] });
  const a = G.insertColumn(m, "next", "center", COLS);   // the gap between the empty left column and the chat's column
  console.log(`  next into the gap after the empty left column: ${show(a.model)} (id ${a.id})`);
  assert.equal(a.id, "left");
  assert.deepEqual(a.model.cols.map((c) => c.id), ["left", "center", "right"]);
  const b = G.insertColumn(G.fromColumns(["left", "center", "right"], { left: ["projects"], center: [], right: ["next"] }), "next", "right", COLS);
  console.log(`  next into the gap before its own column (the chat's column is empty of widgets but holds the chat): ${show(b.model)} (id ${b.id})`);
  assert.equal(b.id, "right", "its own column, emptied by the move, is the empty column right there");
  assert.deepEqual(b.model.cols.find((c) => c.id === "center").rows, []);
});

test("insert row: a widget dropped between two widgets of a column lands exactly there", () => {
  const m = G.insertRow(desk(), "people", "right", "topics", COLS);
  console.log(`  people between What's next and Documents: ${show(m)}`);
  assert.deepEqual(m.cols.find((c) => c.id === "right").rows, [["next"], ["people"], ["topics"], ["entertainment"]]);
  assert.deepEqual(m.cols.find((c) => c.id === "left").rows, [["projects"]]);
  const top = G.insertRow(desk(), "entertainment", "right", "next", COLS), end = G.insertRow(desk(), "next", "right", null, COLS);
  console.log(`  entertainment to the top of its column: ${show(top)}; next to the bottom: ${show(end)}`);
  assert.deepEqual(top.cols[2].rows.flat(), ["entertainment", "next", "topics"]);
  assert.deepEqual(end.cols[2].rows.flat(), ["topics", "entertainment", "next"]);
  assert.equal(G.insertRow(desk(), "people", "nowhere", null, COLS), null, "an unknown column");
});

test("move widget: across columns, an emptied extra column is removed, the base columns stay (hidden while empty)", () => {
  const { model } = G.insertColumn(desk(), "entertainment", null, COLS);
  const back = G.moveWidget(model, "entertainment", "left", "people", COLS);
  console.log(`  ${show(model)} → entertainment above People: ${show(back)}`);
  assert.deepEqual(back.cols.map((c) => c.id), ["left", "center", "right"]);
  assert.deepEqual(back.cols[0].rows.flat(), ["projects", "entertainment", "people"]);
  const empty = G.moveWidget(G.moveWidget(desk(), "projects", "right", null, COLS), "people", "right", null, COLS);
  console.log(`  both left widgets moved right: ${show(empty)}`);
  assert.deepEqual(empty.cols.map((c) => c.id), ["left", "center", "right"], "the left column stays, empty");
  assert.deepEqual(empty.cols[0].rows, []);
});

test("remove an empty column: extra columns go, the kept ones stay; in the mosaic every empty column goes", () => {
  const m = { cols: [{ id: "left", rows: [] }, { id: "c3", rows: [] }, { id: "center", rows: [["x"]] }, { id: "c4", rows: [["y"]] }] };
  const out = G.removeEmpty(m, G.BASE);
  console.log(`  ${show(m)} → ${show(out)}`);
  assert.deepEqual(out.cols.map((c) => c.id), ["left", "center", "c4"]);
  const mos = { cols: [{ id: "m1", rows: [] }, { id: "m2", rows: [["chat"]] }] };
  assert.deepEqual(G.removeEmpty(mos, []).cols.map((c) => c.id), ["m2"]);
});

test("the mosaic: a pair row keeps its partner when one leaves; a new column gets an m-id", () => {
  const m = G.fromMosaic([{ id: "m1", rows: [["projects", "people"], ["entertainment"]] }, { id: "m2", rows: [["chat"]] }, { id: "m3", rows: [["next"], ["topics"]] }]);
  const a = G.insertColumn(m, "people", "m3", { prefix: "m", keep: [] });
  console.log(`  people out of its pair into a new column before m3: ${show(a.model)} (id ${a.id})`);
  assert.equal(a.id, "m4");
  assert.deepEqual(a.model.cols.map((c) => c.id), ["m1", "m2", "m4", "m3"]);
  assert.deepEqual(a.model.cols[0].rows, [["projects"], ["entertainment"]]);
  const st = G.toMosaic(a.model);
  console.log(`  stored: ${JSON.stringify(st)}`);
  assert.deepEqual(st.order, ["projects", "entertainment", "chat", "people", "next", "topics"]);
  const b = G.insertRow(st.cols ? G.fromMosaic(st.cols) : null, "topics", "m1", "entertainment", { keep: [] });
  console.log(`  topics into m1 above Entertainment: ${show(b)}`);
  assert.deepEqual(b.cols.map((c) => c.id), ["m1", "m2", "m4", "m3"]);
  assert.deepEqual(b.cols[0].rows, [["projects"], ["topics"], ["entertainment"]]);
});

test("toColumns: the columns' order, the widgets' order, and sides only for the widgets that changed column", () => {
  const before = desk(), { model } = G.insertColumn(before, "people", "right", COLS);
  const st = G.toColumns(model, before);
  console.log(`  ${JSON.stringify(st)}`);
  assert.deepEqual(st, { cols: ["left", "center", "c1", "right"], order: ["projects", "people", "next", "topics", "entertainment"], sides: { people: "c1" } });
  assert.deepEqual(G.toColumns(before, before).sides, {}, "nothing moved: no side posted, no dragged height forgotten");
});

test("tab → pane: the tab becomes its own pane in a new column; a second tab beside it — two chats side by side", () => {
  const s0 = { model: desk(), panes: {} };
  const s1 = G.tabToPane(s0, "cfg-agent-fleet", { kind: "col", before: "right" }, COLS);
  const s2 = G.tabToPane(s1, "persona:companion", { kind: "col", before: "right" }, COLS);
  console.log(`  ${show(s2.model)} panes ${JSON.stringify(s2.panes)}`);
  assert.equal(s1.id, "pane-1");
  assert.equal(s2.id, "pane-2");
  assert.deepEqual(s2.panes, { "pane-1": { tab: "cfg-agent-fleet" }, "pane-2": { tab: "persona:companion" } });
  assert.deepEqual(s2.model.cols.map((c) => c.id), ["left", "center", "c1", "c2", "right"]);
  assert.deepEqual(s2.model.cols.slice(2, 4).map((c) => c.rows), [[["pane-1"]], [["pane-2"]]]);
  const into = G.tabToPane(s0, "web:dock", { kind: "row", col: "left", before: "people" }, COLS);
  console.log(`  the docked browser into the left column above People: ${show(into.model)}`);
  assert.deepEqual(into.model.cols[0].rows.flat(), ["projects", "pane-1", "people"]);
  assert.equal(G.paneOf(s2.panes, "persona:companion"), "pane-2");
  assert.equal(G.paneOf(s2.panes, "alpha"), null);
});

test("tab → pane: a tab already in a pane moves that pane; an edge puts it into no column; onto a column = its bottom", () => {
  const s1 = G.tabToPane({ model: desk(), panes: {} }, "waity", { kind: "col", before: null }, COLS);
  const again = G.tabToPane(s1, "waity", { kind: "row", col: "left", before: null }, COLS);
  console.log(`  ${show(s1.model)} → the same tab onto the left column: ${show(again.model)}`);
  assert.equal(again.id, "pane-1");
  assert.deepEqual(Object.keys(again.panes), ["pane-1"]);
  assert.deepEqual(again.model.cols.map((c) => c.id), ["left", "center", "right"], "its emptied column is gone");
  assert.deepEqual(again.model.cols[0].rows.flat(), ["projects", "people", "pane-1"]);
  const edge = G.tabToPane({ model: desk(), panes: {} }, "waity", { kind: "edge", edge: "left" }, COLS);
  assert.deepEqual(G.keys(edge.model), G.keys(desk()));
  assert.deepEqual(edge.panes, { "pane-1": { tab: "waity" } });
});

test("pane → tab: the pane leaves the desk, its column goes when empty, the tab comes back", () => {
  const s = G.tabToPane({ model: desk(), panes: {} }, "cfg-agent-fleet", { kind: "col", before: "right" }, COLS);
  const back = G.paneToTab(s, s.id, COLS);
  console.log(`  ${show(s.model)} → ${show(back.model)}, tab ${back.tab}, panes ${JSON.stringify(back.panes)}`);
  assert.equal(back.tab, "cfg-agent-fleet");
  assert.deepEqual(back.panes, {});
  assert.deepEqual(back.model, desk());
  assert.equal(G.paneToTab(s, "pane-9", COLS), null);
});

test("persistence round-trip: dump and load give the same model and panes; a damaged dump gives a clean empty one", () => {
  const s = G.tabToPane(G.tabToPane({ model: desk(), panes: {} }, "a", { kind: "col", before: "center" }, COLS), "b", { kind: "row", col: "right", before: "topics" }, COLS);
  const text = G.dump(s.model, s.panes), back = G.load(text);
  console.log(`  ${text}`);
  assert.deepEqual(back.model, s.model);
  assert.deepEqual(back.panes, s.panes);
  for (const bad of ["", "{", "null", '{"cols":"x"}', '{"cols":[{"id":5,"rows":[]}]}', '{"cols":[{"id":"a","rows":[[1]]}]}']) {
    const r = G.load(bad);
    assert.deepEqual(r.model.cols.filter((c) => typeof c.id !== "string" || !Array.isArray(c.rows)), [], bad);
  }
  const dup = G.load('{"cols":[{"id":"a","rows":[["x"],["x"]]},{"id":"a","rows":[["y"]]}],"panes":{"pane-1":{"tab":"t"},"bad":{"tab":1}}}');
  console.log(`  a dump with a widget twice and a column id twice: ${show(dup.model)} ${JSON.stringify(dup.panes)}`);
  assert.deepEqual(dup.model.cols.map((c) => c.id), ["a"]);
  assert.deepEqual(G.keys(dup.model), ["x"]);
  assert.deepEqual(dup.panes, { "pane-1": { tab: "t" } });
});

test("placeholders: between and around columns, and between widgets in a column; none inside a column that takes no rows", () => {
  const col = (id, x, keys, into = true) => ({ id, x, y: 10, w: 100, h: 300, into, items: keys.map((k, i) => ({ key: k, x, y: 10 + i * 100, w: 100, h: 90 })) });
  const ph = G.placeholders([{ cols: [col("left", 20, ["a", "b"]), col("center", 136, ["chat"], false), col("right", 252, ["c"])] }], { band: 12 });
  const cs = ph.filter((p) => p.kind === "col"), rs = ph.filter((p) => p.kind === "row");
  console.log(`  columns: ${cs.map((p) => `${p.before}@${p.x}`).join(" ")}; rows: ${rs.map((p) => `${p.col}:${p.before}@${p.y}`).join(" ")}`);
  assert.deepEqual(cs.map((p) => p.before), ["left", "center", "right", null]);
  assert.deepEqual(cs.map((p) => p.x), [20, 122, 238, 340]);   // inside the first, centred on the gaps, inside the last
  assert.ok(cs.every((p) => p.w === 12 && p.h === 300 && p.y === 10));
  assert.deepEqual(rs.map((p) => `${p.col}:${p.before}`), ["left:a", "left:b", "left:null", "right:c", "right:null"]);
  const lb = rs.find((p) => p.col === "left" && p.before === "b");
  assert.deepEqual([lb.x, lb.y, lb.w, lb.h], [20, 99, 100, 12], "centred on the gap between a and b");
  const twoRows = G.placeholders([{ cols: [col("m1", 0, ["a"]), col("m2", 120, ["b"])], next: "m3" }, { cols: [col("m3", 0, ["c"])] }], { band: 12 });
  console.log(`  two desk rows: ${twoRows.filter((p) => p.kind === "col").map((p) => p.before).join(" ")}`);
  assert.deepEqual(twoRows.filter((p) => p.kind === "col").map((p) => p.before), ["m1", "m2", "m3", "m3", null]);
});

// CFG-1495 (the user: "each layout size change handle needs also a (+) button for adding layout rows or columns in place")
test("gaps: a (+) place on every gap between two columns and between two stacked widgets — none at the outer edges", () => {
  const col = (id, x, keys, into = true) => ({ id, x, y: 10, w: 100, h: 300, into, items: keys.map((k, i) => ({ key: k, x, y: 10 + i * 100, w: 100, h: 90 })) });
  const g = G.gaps([{ cols: [col("left", 20, ["a", "b"]), col("center", 136, ["chat"], false), col("right", 252, ["c", "d", "e"])] }], { band: 18 });
  const cs = g.filter((p) => p.kind === "col"), rs = g.filter((p) => p.kind === "row");
  console.log(`  columns: ${cs.map((p) => `${p.before}@${p.x},${p.y}`).join(" ")}; rows: ${rs.map((p) => `${p.col}:${p.before}@${p.x},${p.y}`).join(" ")}`);
  assert.deepEqual(cs.map((p) => p.before), ["center", "right"], "a (+) before each column but the first");
  assert.deepEqual(cs.map((p) => [p.x, p.y, p.w, p.h]), [[119, 151, 18, 18], [235, 151, 18, 18]], "centred on the gap, at half the columns' height");
  assert.deepEqual(rs.map((p) => `${p.col}:${p.before}`), ["left:b", "right:d", "right:e"], "between stacked widgets; none above the first, none below the last, none in the chat's column");
  const lb = rs.find((p) => p.before === "b");
  assert.deepEqual([lb.x, lb.y, lb.w, lb.h], [61, 96, 18, 18], "centred on the gap between a and b, in the column's middle");
  const two = G.gaps([{ cols: [col("m1", 0, ["a"]), col("m2", 120, ["b"])], next: "m3" }, { cols: [col("m3", 0, ["c"])] }]);
  assert.deepEqual(two.map((p) => `${p.kind}:${p.before}`), ["col:m2"], "a desk row of one column has no gap; never one between desk rows");
  assert.deepEqual(G.gaps([]), []);
});

test("hit: the placeholder under the pointer, generous around its thin line; nothing far from every one", () => {
  const ph = [{ kind: "col", before: "a", x: 100, y: 0, w: 12, h: 300 }, { kind: "row", col: "a", before: "x", x: 0, y: 200, w: 90, h: 12 }];
  const at = (x, y) => G.hit(ph, x, y, 10)?.before ?? null;
  console.log(`  (106,50)→${at(106, 50)} (95,50)→${at(95, 50)} (40,205)→${at(40, 205)} (40,194)→${at(40, 194)} (300,300)→${at(300, 300)}`);
  assert.equal(at(106, 50), "a");
  assert.equal(at(95, 50), "a");
  assert.equal(at(40, 205), "x");
  assert.equal(at(40, 194), "x");
  assert.equal(at(300, 300), null);
});
