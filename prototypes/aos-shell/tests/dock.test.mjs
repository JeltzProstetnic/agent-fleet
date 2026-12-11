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
  // CFG-1440: a mirror that lists tabs but no window (an empty windows list beside them — an older server's, laid over a newer
  // one) is the one-window mirror too: the page showed the browser from those tabs before, and still does
  assert.deepEqual(D.windows({ ...old, windows: [] }), [{ id: null, tabs: old.tabs }]);
  assert.deepEqual(D.windows({ windows: [], tabs: [] }), []);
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

// CFG-1440 (the user: "trying to open a new website in THIS (coordinator) tab, opens it in the stranded web browser widget instead ...
// no more browser tabs can be opened in the chat tab, and the browsers in the web widget get no tab buttons"): every docked window
// lives in the chat's tab row or in the browser's pane, each drawn where it lives
test("CFG-1440 split(): a window lives in the chat's tab row, or — flagged pane — in the browser's pane while there is one", () => {
  const a = { id: 3, tabs: [{ id: 1 }] }, b = { id: 4, tabs: [{ id: 2 }], pane: true }, one = { id: null, tabs: [{ id: 5 }] };
  assert.deepEqual(D.split([a, b], true), { chat: [a], pane: [b] });
  assert.deepEqual(D.split([a, b], false), { chat: [a, b], pane: [] }, "no browser pane on this desktop: every window is the chat's");
  assert.deepEqual(D.split([one], true), { chat: [], pane: [one] }, "the one-window mirror (before 0.10): where the browser is");
  assert.deepEqual(D.split([one], false), { chat: [one], pane: [] });
  assert.deepEqual(D.split([{ id: 9, tabs: [] }, "x", null, { id: 4, tabs: [{ id: 2 }], pane: "yes" }], true),
    { chat: [{ id: 4, tabs: [{ id: 2 }], pane: "yes" }], pane: [] });
  assert.deepEqual(D.split(undefined, true), { chat: [], pane: [] });
});

test("CFG-1440 host(): where the docked website shows — where it opens; the pane after his click there; else the chat on the browser; else the pane", () => {
  const H = (o) => D.host({ focus: "chat", chatOn: false, chat: 0, pane: 0, paned: false, opening: null, ...o });
  assert.equal(H({ opening: "pane", paned: true }), "pane");
  assert.equal(H({ opening: "pane", paned: false }), "chat", "asked for the pane while there is none: the chat");
  assert.equal(H({ opening: "chat", paned: true, pane: 2, focus: "pane" }), "chat");
  assert.equal(H({ chatOn: true, chat: 1 }), "chat");
  assert.equal(H({ chatOn: true, chat: 1, paned: true, pane: 1 }), "chat");
  assert.equal(H({ chatOn: true, chat: 1, paned: true, pane: 1, focus: "pane" }), "pane", "his last click was in the pane");
  assert.equal(H({ chatOn: true, chat: 1, paned: true, pane: 0, focus: "pane" }), "chat", "nothing in the pane: the chat's");
  assert.equal(H({ chatOn: false, paned: true, pane: 1 }), "pane", "the chat on another tab: the pane's");
  assert.equal(H({ chatOn: false, paned: true, pane: 0 }), "pane", "…its launcher, when it has none");
  assert.equal(H({ chatOn: false }), null);
  assert.equal(H({ chatOn: true, chat: 0 }), null);
});

test("CFG-1440 choose(): which of a place's websites it shows — the one shown there last, else the one AFOS shows, else its newest", () => {
  const a = { id: 3, tabs: [{ id: 1 }] }, b = { id: 4, tabs: [{ id: 2 }] }, one = { id: null, tabs: [{ id: 5 }] };
  assert.equal(D.choose([a, b], 3, 4), a, "his click there wins over a mirror from before it");
  assert.equal(D.choose([a, b], 9, 3), a, "the one shown there last is closed: the one AFOS shows, when it is this place's");
  assert.equal(D.choose([a, b], 9, 8), b, "…else its newest — never nothing while it has one");
  assert.equal(D.choose([a, b], null, null), b);
  assert.equal(D.choose([], 3, 3), null, "none: the place shows its launcher");
  assert.equal(D.choose([one], null, null), one);
  assert.equal(D.choose(undefined, 3, 3), null);
});

test("fit(): as many buttons as the row has room for, in order; the rest go to the overflow ▾", () => {
  assert.equal(D.fit([60, 60, 60, 60], 250), 4);
  assert.equal(D.fit([60, 60, 60, 60], 200, 40), 2);    // with the ▾'s own 40 px taken off when not all fit
  assert.equal(D.fit([60, 60, 60, 60], 240, 40), 4);    // exactly fits: no ▾ needed
  assert.equal(D.fit([60, 60], 30, 40), 0);
  assert.equal(D.fit([], 100, 40), 0);
});
