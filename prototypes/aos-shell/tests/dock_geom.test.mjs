// Where a docked website's window goes (extension/afos-hands/geom.js, CFG-1328 Q-1328-9), as a table: Chrome's own zoom
// (chrome.tabs.getZoom) × the OS scale × the frame offsets Windows reports for a maximized window, against the screen spot
// the slot really occupies. The DEV on the first live try: "the window sits left of the chat window and covers the top rows with
// title and tab switching buttons, and the bottom as well". node --test prototypes/aos-shell/tests/dock_geom.test.mjs
// (tests/test_dock_geom_js.py runs it inside pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const G = createRequire(import.meta.url)("../extension/afos-hands/geom.js");
const TASKBAR = 48, CHROME = 130;   // DIPs: Windows' taskbar; the tab strip + address bar + bookmarks bar above the page

// A 32:9 screen, 5120×1440 physical; at OS scale s the screen is 5120/s × 1440/s DIPs. Chrome maximized: its bounds overhang
// every screen edge by the invisible frame f (−8/−7 as Windows reports them); the page starts CHROME DIPs below the screen
// top. innerWidth/innerHeight are whole CSS pixels, as Chrome reports them.
function maximized(s, z, f) {
  const W = 5120 / s, Hw = 1440 / s - TASKBAR;
  const win = { left: -f, top: -f, width: W + 2 * f, height: Hw + 2 * f };
  const inner = { width: Math.round(W / z), height: Math.round((Hw - CHROME) / z) };
  const want = { left: Math.round(1700 / s), top: CHROME + Math.round(150 / s), width: Math.round(1700 / s), height: Math.round(900 / s) };
  const slot = { left: want.left / z, top: (want.top - CHROME) / z, width: want.width / z, height: want.height / z };   // what the page measures
  return { win, inner, slot, want };
}
// CFG-1409: the pseudo-maximized window's place is the same arithmetic with AFOS's area between its bars as the "slot"
test("the pseudo-maximize area lands between AFOS's top and bottom bar like any slot", () => {
  const { win, inner } = maximized(1, 1, 8);
  const area = { left: 0, top: 44, width: inner.width, height: inner.height - 44 - 48 };
  const got = G.target({ win, zoom: 1, inner, slot: area, insets: [7, 0, 7, 7] });
  assert.deepEqual(got, { left: -7, top: CHROME + 44, width: inner.width + 14, height: inner.height - 92 + 7 });
});

test("the table: zoom 0.67/0.8/0.9/1/1.25 × OS scale 1/1.25/1.5 × frame −8/−7 — the window lands on the slot", () => {
  const rows = [];
  for (const s of [1, 1.25, 1.5]) for (const z of [0.67, 0.8, 0.9, 1, 1.25]) for (const f of [8, 7]) {
    const { win, inner, slot, want } = maximized(s, z, f);
    const got = G.target({ win, zoom: z, inner, slot });
    rows.push(`s=${s} z=${z} f=${f}: ${JSON.stringify(got)} want ${JSON.stringify(want)}`);
    // the position within one DIP (innerWidth/Height are whole CSS px, so the frame is known to half a pixel); the size exact
    assert.ok(Math.abs(got.left - want.left) <= 1 && Math.abs(got.top - want.top) <= 1, rows.at(-1));
    assert.equal(got.width, want.width, rows.at(-1)); assert.equal(got.height, want.height, rows.at(-1));
  }
  console.log(rows.length, "rows, e.g.", rows[0], "|", rows.at(-1));
  assert.equal(rows.length, 30);
});

test("a window that is not maximized, one in full screen (F11), and the docked window's own invisible frame", () => {
  // restored at (300, 200), 1600×1000 with a 7-DIP frame; 90 DIPs of tab strip and toolbars above the page
  const win = { left: 300, top: 200, width: 1600, height: 1000 }, inner = { width: 1586, height: 903 };
  assert.deepEqual(G.target({ win, zoom: 1, inner, slot: { left: 10, top: 20, width: 300, height: 200 } }), { left: 317, top: 310, width: 300, height: 200 });
  const full = { left: 0, top: 0, width: 5120, height: 1440 };
  assert.deepEqual(G.target({ win: full, zoom: 1, inner: { width: 5120, height: 1440 }, slot: { left: 1700, top: 200, width: 1700, height: 900 } }),
    { left: 1700, top: 200, width: 1700, height: 900 });
  // the docked window's invisible frame (7 left, 0 top, 7 right, 7 bottom) goes around the slot, so its visible edge is the slot's
  assert.deepEqual(G.target({ win: full, zoom: 1, inner: { width: 5120, height: 1440 }, slot: { left: 1700, top: 200, width: 1700, height: 900 }, insets: [7, 0, 7, 7] }),
    { left: 1693, top: 200, width: 1714, height: 907 });
  // no zoom known: 1
  assert.deepEqual(G.target({ win: full, zoom: 0, inner: { width: 5120, height: 1440 }, slot: { left: 1, top: 2, width: 3, height: 4 } }), { left: 1, top: 2, width: 3, height: 4 });
});

test("MEASURED content origin wins over any inference — the DEV's live numbers (test 2, 2026-12-07) as a table", () => {
  // his dock-geom line: the AFOS window 1273,0 2574×1399; inner 2318×1307 at zoom 1; the slot at CSS 520.64,151 1025.72×1081;
  // the docked window's frame [7,0,7,7]. outer − inner = 256 × 92: NOT an even frame (a side panel), and 92 px of tab strip,
  // toolbar and bookmarks bar on top — the inference put the window at 1915,151: ~100 px left and ~90 px high on his screen.
  const win = { left: 1273, top: 0, width: 2574, height: 1399 }, inner = { width: 2318, height: 1307 };
  const slot = { left: 520.64, top: 151, width: 1025.72, height: 1081 }, insets = [7, 0, 7, 7];
  const guessed = G.target({ win, zoom: 1, inner, slot, insets });
  assert.deepEqual([guessed.left, guessed.top], [1915, 151], "what the inference did live");
  const rows = [
    // the helper's measurement: the page's own window (Chrome_RenderWidgetHostHWND) relative to the AFOS window, in DIPs
    { content: { dx: 7, dy: 85 }, zoom: 1, slot },                                   // side panel on the right
    { content: { dx: 263, dy: 85 }, zoom: 1, slot },                                 // side panel on the left
    { content: { dx: 7, dy: 85 }, zoom: 0.8, slot: { left: 650.8, top: 188.75, width: 1282.15, height: 1351.25 } },   // the same spot at 80 %
  ];
  for (const r of rows) {
    const got = G.target({ win, zoom: r.zoom, inner, slot: r.slot, insets, content: r.content });
    const want = { left: Math.round(win.left + r.content.dx + r.slot.left * r.zoom - 7), top: Math.round(win.top + r.content.dy + r.slot.top * r.zoom),
      width: Math.round(r.slot.width * r.zoom + 14), height: Math.round(r.slot.height * r.zoom + 7) };
    console.log(JSON.stringify(r.content), r.zoom, "→", JSON.stringify(got));
    assert.deepEqual(got, want);
  }
  // content.left + 520.64 (minus the docked window's own 7-DIP invisible frame): the window's visible edge is the slot's
  assert.equal(G.target({ win, zoom: 1, inner, slot, insets, content: { dx: 7, dy: 85 } }).left, Math.round(1273 + 7 + 520.64 - 7));
  assert.equal(G.target({ win, zoom: 1, inner, slot, insets, content: { dx: 7, dy: 85 } }).top, 85 + 151);
  // a junk measurement is ignored (the inference stands in), never half-used
  assert.deepEqual(G.target({ win, zoom: 1, inner, slot, insets, content: { dx: "7", dy: 85 } }), guessed);
});

test("live test 3 (2026-12-07, 'a few pixels off'): the docked window's frame measured at steady state, not at its birth", () => {
  // his last dock-geom line: vertical tab strip (241 px) → content dx 248, dy 84; the slot 571.02,151 1539.98×1036; the frame
  // [7,0,7,7] measured when the window was born put the window at 805,235 1554×1043 — and the visible window sat 6 px inside
  // the slot's frame left and right, 2 at the top, 5 at the bottom: its real frame is [13,2,13,12]
  const win = { left: -7, top: 0, width: 3427, height: 1399 }, inner = { width: 3171, height: 1307 };
  const slot = { left: 571.02, top: 151, width: 1539.98, height: 1036 }, content = { dx: 248, dy: 84 };
  const live = G.target({ win, zoom: 1, inner, slot, content, insets: [7, 0, 7, 7] });
  assert.deepEqual(live, { left: 805, top: 235, width: 1554, height: 1043 }, "what ran live");
  const ins = [13, 2, 13, 12], t = G.target({ win, zoom: 1, inner, slot, content, insets: ins });
  const visible = { left: t.left + ins[0], top: t.top + ins[1], width: t.width - ins[0] - ins[2], height: t.height - ins[1] - ins[3] };
  console.log("with the steady frame:", JSON.stringify(t), "visible", JSON.stringify(visible));
  // the visible window is the slot on the screen: content origin + slot (to the pixel)
  assert.deepEqual(visible, { left: Math.round(-7 + 248 + 571.02), top: 84 + 151, width: 1540, height: 1036 });
});

test("pick: the AFOS tab whose window starts where the page says it does", () => {
  const a = { tab: { id: 1 }, win: { left: -8, top: -8 } }, b = { tab: { id: 2 }, win: { left: 2552, top: 0 } };
  assert.equal(G.pick([a, b], { x: 2552, y: 0 }).tab.id, 2);
  assert.equal(G.pick([a, b], { x: -8, y: -8 }).tab.id, 1);
  assert.equal(G.pick([b], null).tab.id, 2);
  assert.equal(G.pick([], { x: 0, y: 0 }), null);
});

// CFG-1409 (the DEV 2026-12-09: "also maximizing (p3) should pseudo maximize the chrome tab (or later also other applications) within
// afos, so that only top and bottom bar remain visible. restoring the window sends it back within the chat widget"): what a
// change of a docked window that is not AFOS's own leads to — pure, for any docked app
test("after(): a maximize toggles AFOS's pseudo-maximize; a minimize or a move only puts it back where AFOS has it", () => {
  const rows = [
    [{ state: "maximized", max: false, area: true }, { max: true, to: "area", toggled: true }],    // maximized: fills AFOS between its bars
    [{ state: "maximized", max: true, area: true }, { max: false, to: "slot", toggled: true }],    // maximized again: back into the chat widget
    [{ state: "minimized", max: true, area: true }, { max: true, to: "area", toggled: false }],    // min stays blocked (CFG-1399)
    [{ state: "normal", max: true, area: true }, { max: true, to: "area", toggled: false }],       // a move: put back where it was
    [{ state: "normal", max: false, area: true }, { max: false, to: "slot", toggled: false }],
    [{ state: "fullscreen", max: false, area: true }, { max: false, to: "slot", toggled: false }], // F11 is no maximize
    [{ state: "maximized", max: false, area: false }, { max: false, to: "slot", toggled: false }], // no area known (an older page): snap back
    [{ state: "maximized", max: true, area: false }, { max: false, to: "slot", toggled: false }],  // the area went: the chat widget
  ];
  for (const [i, want] of rows) assert.deepEqual(G.after(i), want, JSON.stringify(i));
});

test("rect(): four finite numbers", () => {
  assert.equal(G.rect({ left: 1, top: 2.5, width: 3, height: 4 }), true);
  for (const bad of [null, {}, { left: 1, top: 2, width: 3 }, { left: "1", top: 2, width: 3, height: 4 }, { left: NaN, top: 2, width: 3, height: 4 }])
    assert.equal(G.rect(bad), false, JSON.stringify(bad));
});
