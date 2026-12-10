// The docked browser on the page (CFG-1328 Q-1328-9; fix round 2026-12-07) — the pure half (static/dock.js): when the docked
// Chrome window is on the screen, the chat's website buttons that mirror the docked windows, and how many of them fit ("open
// tabs show up to a certain number"). Since CFG-1401 every website AFOS opens is a tab of its own in the chat, never merged by
// site — and since its part 2 (the DEV Q-1401-WINDOWS "One window per AFOS tab") a Chrome window of its own, whose tab strip holds
// what that site opened itself. CFG-1409: where a pseudo-maximized window goes.
// node --test prototypes/aos-shell/tests/dock.test.mjs (tests/test_dock_js.py runs it inside pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const D = createRequire(import.meta.url)("../static/dock.js");
const SLOT = { left: 1700, top: 200, width: 1700, height: 900 };

test("the docked browser's place in the chat: one tab key; the first build's per-site keys are leftovers", () => {
  assert.ok(D.isDock(D.TAB) && D.TAB === "web:dock");
  for (const k of ["web-1", "site-1", "persona:companion", "cfg-agent-fleet", null, undefined]) assert.ok(!D.isDock(k), String(k));
  for (const k of ["site-1", "site-42"]) assert.ok(D.isLegacy(k), k);
  for (const k of ["site-", "site:1", "web:dock", "cfg-agent-fleet"]) assert.ok(!D.isLegacy(k), k);
});

test("plan: on the screen while the browser is the chat's tab, the page visible and the slot free — else minimized", () => {
  const go = { active: D.TAB, visible: true, slot: SLOT, covered: false, shown: false };
  assert.deepEqual(D.plan(go), { show: true, hide: false });
  assert.deepEqual(D.plan({ ...go, shown: true }), { show: true, hide: false });
  assert.deepEqual(D.plan({ ...go, active: "cfg-agent-fleet", shown: true }), { show: false, hide: true });   // a session tab
  assert.deepEqual(D.plan({ ...go, visible: false, shown: true }), { show: false, hide: true });             // AFOS minimized
  assert.deepEqual(D.plan({ ...go, covered: true, shown: true }), { show: false, hide: true });              // an AFOS menu over it
  assert.deepEqual(D.plan({ ...go, slot: null, shown: true }), { show: false, hide: true });                 // the chat is not on the desk
  assert.deepEqual(D.plan({ ...go, slot: { left: 0, top: 0, width: 30, height: 900 } }), { show: false, hide: false });
  assert.deepEqual(D.plan({ ...go, active: "cfg-agent-fleet" }), { show: false, hide: false });
});

test("docked LibreOffice documents (CFG-1348): their tab keys, and which window shows — one at a time, the rest hidden", () => {
  assert.ok(D.isDoc("office:lo-1") && D.isDoc("office:lo-12"));
  for (const k of ["office:", "lo-1", "office:x", D.TAB, "site-1", null]) assert.ok(!D.isDoc(k), String(k));
  assert.equal(D.docKey("office:lo-3"), "lo-3");
  const go = { active: "office:lo-2", visible: true, slot: SLOT, covered: false, shown: null };
  assert.deepEqual(D.planDoc(go), { show: "lo-2", hide: [] });
  assert.deepEqual(D.planDoc({ ...go, shown: "lo-1" }), { show: "lo-2", hide: ["lo-1"] });            // another document picked
  assert.deepEqual(D.planDoc({ ...go, active: D.TAB, shown: "lo-2" }), { show: null, hide: ["lo-2"] });   // the browser instead
  assert.deepEqual(D.planDoc({ ...go, visible: false, shown: "lo-2" }), { show: null, hide: ["lo-2"] });
  assert.deepEqual(D.planDoc({ ...go, covered: true, shown: "lo-2" }), { show: null, hide: ["lo-2"] });
  assert.deepEqual(D.planDoc({ ...go, active: "cfg-agent-fleet" }), { show: null, hide: [] });
  // the browser's own plan: a document tab is not the browser — its window steps aside
  assert.deepEqual(D.plan({ active: "office:lo-2", visible: true, slot: SLOT, covered: false, shown: true }), { show: false, hide: true });
});

test("covered(): an AFOS menu or panel that overlaps the slot — touching edges do not count", () => {
  assert.equal(D.covered(SLOT, [{ left: 1800, top: 150, width: 200, height: 100 }]), true);
  assert.equal(D.covered(SLOT, [{ left: 0, top: 0, width: 1700, height: 1440 }]), false);
  assert.equal(D.covered(SLOT, []), false);
  assert.equal(D.covered(SLOT, [{ left: 1800, top: 300, width: 0, height: 0 }]), false);
});

test("site(): the registrable domain — youtube.com for every YouTube host; IPs and localhost whole; his new-tab page none", () => {
  const want = { "https://www.youtube.com/watch?v=a": "youtube.com", "https://m.youtube.com/": "youtube.com", "https://youtube.com": "youtube.com",
    "https://www.oesterreich.gv.at/x": "oesterreich.gv.at", "https://news.bbc.co.uk/": "bbc.co.uk", "https://orf.at/": "orf.at",
    "http://127.0.0.1:8123/lovelace": "127.0.0.1", "http://localhost:3000/": "localhost", "": "", "chrome://newtab/": "" };
  for (const [u, s] of Object.entries(want)) assert.equal(D.site(u), s, u);
});

// CFG-1401 (the DEV 2026-12-09: "the plus website in the top row of the coordinator menu should open a new tab, not merge websites
// into the same chrome pseudo tab. the favorites also. chrome has its own control for sub-tabs"; Q-1401-WINDOWS "One window per
// AFOS tab"): every website AFOS opens is a Chrome window of its own — one AFOS tab each; its tab strip holds the pages that
// site opened itself, its sub-tabs
const WINS = [
  { id: 100, tabs: [{ id: 1, url: "https://www.youtube.com/watch?v=a", title: "A – YouTube", active: false },
    { id: 2, url: "https://accounts.google.com/x", title: "Sign in", active: true }] },   // YouTube opened it: its sub-tab
  { id: 101, tabs: [{ id: 3, url: "https://m.youtube.com/watch?v=b", title: "B – YouTube", active: true }] },   // a favourite of the same site
  { id: 102, tabs: [{ id: 4, url: "", title: "New Tab", active: true }] }, { id: 103, tabs: [{ id: 5, url: "", title: "New Tab", active: true }], max: true }];
test("buttons(): one AFOS tab per docked window — never merged by site; its own tabs are its sub-tabs; the lit one is the shown window", () => {
  const g = D.buttons(WINS, 101);
  console.log(JSON.stringify(g.map((x) => [x.key, x.site, x.tabs.map((t) => t.id), x.pick, x.active, x.label, x.max])));
  assert.deepEqual(g.map((x) => x.key), [100, 101, 102, 103]);         // every website he opened is its own AFOS tab, same site or not
  assert.deepEqual(g.map((x) => x.site), ["youtube.com", "youtube.com", "", ""]);
  assert.deepEqual(g[0].tabs.map((t) => t.id), [1, 2]);                // the page YouTube opened: Chrome's sub-tab, in its own window
  assert.deepEqual(g.map((x) => x.label), ["youtube.com", "youtube.com", "New tab", "New tab"]);   // named after the page AFOS opened
  assert.deepEqual(g.map((x) => x.active), [false, true, false, false]);   // the window AFOS shows in the chat
  assert.equal(g[0].pick, 2, "its window's own active tab: Chrome's strip decides which sub-tab is in front");
  assert.deepEqual(g.map((x) => x.max), [false, false, false, true]);
  assert.deepEqual(D.buttons(WINS, null).map((x) => x.active), [false, false, false, false]);
  assert.deepEqual(D.buttons([], 1), []); assert.deepEqual(D.buttons(undefined, undefined), []);
  assert.deepEqual(D.buttons([{ id: 9, tabs: [] }, { id: "x", tabs: [{ id: 1 }] }, null], 9), [], "a window without tabs, or odd: no button");
});

test("windows(): the mirror's docked windows; a mirror of the one-window extension (before 0.10) is one window", () => {
  assert.deepEqual(D.windows({ windows: WINS, tabs: [] }).map((w) => w.id), [100, 101, 102, 103]);
  const old = { tabs: [{ id: 1, url: "https://orf.at/", active: true }, { id: 2, url: "https://bbc.co.uk/", active: false }], window: true };
  assert.deepEqual(D.windows(old), [{ id: null, tabs: old.tabs }]);
  for (const bad of [undefined, null, {}, { tabs: [] }, { windows: "x" }]) assert.deepEqual(D.windows(bad), [], JSON.stringify(bad));
});

test("activeOf(): the page he looks at — the active tab of the window AFOS shows; maxed(): that window pseudo-maximized", () => {
  assert.equal(D.activeOf(WINS, 100).id, 2);
  assert.equal(D.activeOf(WINS, 101).id, 3);
  assert.equal(D.activeOf(WINS, 999), null); assert.equal(D.activeOf(WINS, null), null);
  assert.equal(D.activeOf([{ id: null, tabs: [{ id: 7, active: true }] }], null).id, 7, "the one-window mirror: its active tab");
  assert.equal(D.maxed(WINS, 103), true); assert.equal(D.maxed(WINS, 101), false); assert.equal(D.maxed(WINS, null), false);
});

// CFG-1409 (the DEV: "maximizing (p3) should pseudo maximize the chrome tab (or later also other applications) within afos, so that
// only top and bottom bar remain visible")
test("area(): where a pseudo-maximized window goes — everything between AFOS's top bar and its bottom bar, full width", () => {
  const inner = { width: 5120, height: 1310 };
  assert.deepEqual(D.area({ bottom: 44 }, { top: 1262 }, inner), { left: 0, top: 44, width: 5120, height: 1218 });
  assert.deepEqual(D.area(null, null, inner), { left: 0, top: 0, width: 5120, height: 1310 }, "no bars shown: the whole page");
  assert.equal(D.area({ bottom: 900 }, { top: 880 }, inner), null, "nothing left between them");
  assert.equal(D.area({ bottom: 44 }, { top: 1262 }, { width: "x", height: 3 }), null);
});

test("stoppedTab(): Q-1328-11 — the tab of a website button the fleet's hands stopped in, its active one first; else none", () => {
  const g = D.buttons([{ id: 100, tabs: [{ id: 1, url: "https://orf.at/a", active: false }, { id: 2, url: "https://orf.at/b", active: true }] },
    { id: 101, tabs: [{ id: 3, url: "https://bbc.co.uk/", active: true }] }], 100);
  assert.equal(D.stoppedTab(g[0], [1, 2]), 2);   // both stopped: the one he looks at
  assert.equal(D.stoppedTab(g[0], [1, 9]), 1);
  assert.equal(D.stoppedTab(g[1], [1, 2]), null);
  for (const bad of [undefined, null, [], ["2"], "2"]) assert.equal(D.stoppedTab(g[0], bad), null, String(bad));
});

test("fit(): as many buttons as the row has room for, in order; the rest go to the overflow ▾", () => {
  assert.equal(D.fit([60, 60, 60, 60], 250), 4);
  assert.equal(D.fit([60, 60, 60, 60], 200, 40), 2);    // with the ▾'s own 40 px taken off when not all fit
  assert.equal(D.fit([60, 60, 60, 60], 240, 40), 4);    // exactly fits: no ▾ needed
  assert.equal(D.fit([60, 60], 30, 40), 0);
  assert.equal(D.fit([], 100, 40), 0);
});
