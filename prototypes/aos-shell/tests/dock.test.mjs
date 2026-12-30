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

// CFG-1449 (the user: "having two or more websites open side by side is something every user will expect to work"; "web pages should
// NOT move between layout elements except if dragged by the user"; "we need to keep track of which website was opened in which
// widget ... and on a fresh start we need to reconstruct what was open where it was open"): every docked window has a home — a
// desktop and a place there (the chat, or a browser widget's pane key) — and every place shows its own website at the same time
test("CFG-1449 places(): each window where it lives on this desktop — the chat or a browser widget; another desktop's or a gone widget's nowhere", () => {
  const a = { id: 3, tabs: [{ id: 1 }], home: { desk: "default", place: "chat" } }, b = { id: 4, tabs: [{ id: 2 }], home: { desk: "default", place: "pane-1" } };
  const c = { id: 5, tabs: [{ id: 3 }], home: { desk: "work", place: "chat" } }, d = { id: 6, tabs: [{ id: 4 }], home: { desk: "default", place: "pane-9" } };
  const old = { id: 7, tabs: [{ id: 5 }] }, one = { id: null, tabs: [{ id: 6 }] };
  assert.deepEqual(D.places([a, b, c, d], "default", ["chat", "pane-1"]), { chat: [a], "pane-1": [b] });
  assert.deepEqual(D.places([a, b, c, d], "work", ["chat"]), { chat: [c] }, "another desktop: its own websites only");
  assert.deepEqual(D.places([old, one], "default", ["chat", "pane-1"]), { chat: [old, one], "pane-1": [] }, "no home (an older server, the one-window mirror): the chat");
  assert.deepEqual(D.places([{ id: 9, tabs: [] }, "x", null], "default", ["chat"]), { chat: [] });
  assert.deepEqual(D.places(undefined, "default", ["chat", "pane-2"]), { chat: [], "pane-2": [] });
});

test("CFG-1449 pick(): which a place shows — his click there; else its front (a live one, or a sleeping one to reopen); else its newest", () => {
  const a = { id: 3, tabs: [{ id: 1 }] }, b = { id: 4, tabs: [{ id: 2 }], front: true }, c = { id: 5, tabs: [{ id: 3 }] };
  const z = { key: "z1", title: "Z", url: "https://z.example/", front: true, ready: true }, y = { key: "z2", front: false, ready: true };
  assert.deepEqual(D.pick([a, b, c], 3, []), { win: a }, "his click there wins over a mirror from before it");
  assert.deepEqual(D.pick([a, b, c], 9, []), { win: b }, "the one he clicked is closed: the place's front");
  assert.deepEqual(D.pick([a, c], null, []), { win: c }, "no front: its newest — never nothing while it has one");
  assert.deepEqual(D.pick([a, c], null, [y, z]), { sleeper: z }, "its front sleeps (a fresh start): that one is reopened");
  assert.deepEqual(D.pick([], null, [y]), { sleeper: y }, "only sleeping ones: the newest of them");
  assert.deepEqual(D.pick([], null, []), null, "none: the place shows its launcher");
  assert.deepEqual(D.pick(undefined, 3, undefined), null);
});

test("CFG-1753 pick(): a background website a session parked (bg) is never picked — only his click on its button opens it", () => {
  // the user 2026-12-24: "open your tabs withoput focusing them, not disturbing youtube" (Q-1753-BG)
  const yt = { id: 3, tabs: [{ id: 1 }], front: true };
  const bg = { key: "z7", url: "http://127.0.0.1:8431/open/ab/report.pdf", front: false, ready: true, bg: true };
  const old = { key: "z2", front: false, ready: true };
  assert.deepEqual(D.pick([yt], null, [bg]), { win: yt }, "YouTube stays what the widget shows");
  assert.deepEqual(D.pick([yt], 3, [bg]), { win: yt });
  assert.deepEqual(D.pick([], null, [bg]), null, "an empty widget stays empty: nothing reopens by itself, nothing takes focus");
  assert.deepEqual(D.pick([], null, [old, bg]), { sleeper: old }, "a sleeping website of a fresh start comes back as before");
  assert.deepEqual(D.pick([], null, [{ ...bg, front: true }]), null, "even marked front, a background one waits for his click");
  const P = (key, room, pick) => ({ key, room, pick });
  assert.deepEqual(D.planAll({ places: [P("pane-1", true, { sleeper: bg })], shown: [] }).restore, [], "never reopened by the plan");
});

test("CFG-1449 planAll(): every place with room shows its pick at once; a window shown nowhere any more is hidden; a ready sleeper reopens", () => {
  const P = (key, room, pick) => ({ key, room, pick });
  const plan = D.planAll({ places: [P("chat", true, { win: { id: 3 } }), P("pane-1", true, { win: { id: 4 } }), P("pane-2", false, { win: { id: 5 } })],
    shown: [3, 5, 8] });
  assert.deepEqual(plan, { show: [{ win: 3, place: "chat" }, { win: 4, place: "pane-1" }], hide: [5, 8], restore: [] });
  const r = D.planAll({ places: [P("chat", true, { sleeper: { key: "z1", ready: true } }), P("pane-1", true, { sleeper: { key: "z2", ready: false } })], shown: [] });
  assert.deepEqual(r, { show: [], hide: [], restore: [{ key: "z1", place: "chat" }] }, "not ready yet (Chrome may still bring it back): wait");
  assert.deepEqual(D.planAll({ places: [], shown: [3] }), { show: [], hide: [3], restore: [] });
  assert.deepEqual(D.planAll({ places: [P("chat", true, null)], shown: undefined }), { show: [], hide: [], restore: [] });
});

// CFG-1808 (the owner 2026-12-29: "take back it's old windows after a crash or new windows started from the already pseudo-embedded
// browser, just not hide them"; "Always inside it's source widget"): the windows the server took back carry `taken` (a number that
// grows); the page shows each in its widget at once, as his click there would — the newest last, so of several taken into one
// widget the last one taken is what it shows
test("CFG-1808 takenBack(): the windows taken back that this page has not shown yet, in the order taken, each with its widget", () => {
  const W = (id, place, taken, desk = "d") => ({ id, tabs: [{ id: id * 10, url: "https://a.example/", title: "A", active: true }], ...(place ? { home: { desk, place } } : {}), ...(taken ? { taken } : {}) });
  const wins = [W(1, "chat"), W(2, "pane-1", 5), W(3, "chat", 7), W(4, "chat", 6), W(5, "pane-1", 8, "other"), W(6, "pane-9", 9), W(7, null, 4)];
  assert.deepEqual(D.takenBack(wins, new Map(), "d", ["chat", "pane-1"]),
    [{ win: 7, place: "chat", taken: 4 }, { win: 2, place: "pane-1", taken: 5 }, { win: 4, place: "chat", taken: 6 }, { win: 3, place: "chat", taken: 7 }],
    "another desktop's (5) and a widget not on the desk (6) are not this page's; no home (7): the chat");
  assert.deepEqual(D.takenBack(wins, new Map([[2, 5], [3, 7], [7, 4]]), "d", ["chat", "pane-1"]), [{ win: 4, place: "chat", taken: 6 }],
    "each only once: the ones already shown are not taken again");
  assert.deepEqual(D.takenBack(wins, new Map([[4, 6]]), "d", ["chat"]).map((t) => t.win), [7, 3]);
  assert.deepEqual(D.takenBack(undefined, undefined, "d", undefined), []);
});

test("CFG-1449 hasRoom(): a slot big enough for a browser, on a visible page, nothing of AFOS over it", () => {
  assert.equal(D.hasRoom({ slot: SLOT, visible: true, covered: false }), true);
  assert.equal(D.hasRoom({ slot: SLOT, visible: false, covered: false }), false);
  assert.equal(D.hasRoom({ slot: SLOT, visible: true, covered: true }), false);
  assert.equal(D.hasRoom({ slot: null, visible: true, covered: false }), false);
  assert.equal(D.hasRoom({ slot: { left: 0, top: 0, width: 30, height: 900 }, visible: true, covered: false }), false);
});

// CFG-1469 (the user 2026-12-12: "plus must have a menu item 'office document' with calc and writer etc as submenu entries" — docked in
// the chat widget whose "+" was clicked): the documents in EVERY place at once — the chat and each chat widget whose tab is a document
test("planDocs: each place shows its own document; one shown before that no place shows now, or whose place has no room, is hidden", () => {
  const places = [{ key: "chat", active: "office:lo-1", slot: SLOT, covered: false }, { key: "chatw-1", active: "office:lo-2", slot: SLOT, covered: false },
    { key: "chatw-2", active: "alpha", slot: SLOT, covered: false }];
  assert.deepEqual(D.planDocs({ places, visible: true, shown: {} }), { show: [{ doc: "lo-1", place: "chat" }, { doc: "lo-2", place: "chatw-1" }], hide: [] });
  assert.deepEqual(D.planDocs({ places, visible: true, shown: { "lo-3": "chat", "lo-2": "chatw-1" } }),
    { show: [{ doc: "lo-1", place: "chat" }, { doc: "lo-2", place: "chatw-1" }], hide: ["lo-3"] }, "lo-3 is shown nowhere any more");
  assert.deepEqual(D.planDocs({ places: [{ ...places[0], covered: true }, places[1]], visible: true, shown: { "lo-1": "chat" } }),
    { show: [{ doc: "lo-2", place: "chatw-1" }], hide: ["lo-1"] }, "an AFOS menu over the chat's slot: its document steps aside, the widget's stays");
  assert.deepEqual(D.planDocs({ places, visible: false, shown: { "lo-1": "chat", "lo-2": "chatw-1" } }), { show: [], hide: ["lo-1", "lo-2"] }, "AFOS hidden");
  assert.deepEqual(D.planDocs({ places: [places[2]], visible: true, shown: {} }), { show: [], hide: [] });
  assert.deepEqual(D.planDocs({ places: [{ key: "chat", active: D.TAB, slot: SLOT, covered: false }, { key: "chatw-1", active: "office:lo-2", slot: null, covered: false }],
    visible: true, shown: { "lo-2": "chatw-1" } }), { show: [], hide: ["lo-2"] }, "a widget folded away: no slot, its document hidden");
  // the same document active in two places shows in the first (the chat) only
  assert.deepEqual(D.planDocs({ places: [places[0], { ...places[1], active: "office:lo-1" }], visible: true, shown: {} }), { show: [{ doc: "lo-1", place: "chat" }], hide: [] });
});

test("fit(): as many buttons as the row has room for, in order; the rest go to the overflow ▾", () => {
  assert.equal(D.fit([60, 60, 60, 60], 250), 4);
  assert.equal(D.fit([60, 60, 60, 60], 200, 40), 2);    // with the ▾'s own 40 px taken off when not all fit
  assert.equal(D.fit([60, 60, 60, 60], 240, 40), 4);    // exactly fits: no ▾ needed
  assert.equal(D.fit([60, 60], 30, 40), 0);
  assert.equal(D.fit([], 100, 40), 0);
});

// ---- the Z8 browser's viewer (CFG-1302 S3, design §2.3–2.4; static/viewer.js) ------------------------------------------------
const V = createRequire(import.meta.url)("../static/viewer.js");

test("viewer: its own chat tab, never the docked browser's; the plan plays only on that tab, visible, with room and a stream", () => {
  assert.ok(V.isViewer(V.TAB) && V.TAB === "web:z8" && !D.isDock(V.TAB) && !V.isViewer(D.TAB));
  const on = { active: V.TAB, visible: true, slot: SLOT, covered: false, stream: true, paired: true };
  assert.deepEqual(V.plan(on), { play: true, note: "" });
  assert.equal(V.plan({ ...on, active: "cfg-agent-fleet" }).play, false, "another chat tab: the video pauses (dock.hide does nothing)");
  assert.equal(V.plan({ ...on, active: "cfg-agent-fleet" }).note, "");
  assert.equal(V.plan({ ...on, visible: false }).play, false, "a hidden page");
  assert.equal(V.plan({ ...on, covered: true }).play, false, "a menu over it");
  assert.equal(V.plan({ ...on, slot: { ...SLOT, height: 40 } }).play, false, "no room");
  assert.match(V.plan({ ...on, stream: false }).note, /not set up/);
  assert.match(V.plan({ ...on, paired: false }).note, /starting/);
});

test("viewer: one website button per Z8 tab, its site as label, the one in front lit only while the viewer shows, the hands' stops", () => {
  const view = { tabs: [{ id: 21, url: "https://web.whatsapp.com/", title: "WhatsApp" }, { id: 22, url: "", title: "New Tab" },
    { id: 23, url: "https://www.example.org/x", title: "" }, { id: "x" }], active: 22, stopped: [23] };
  const b = V.buttons(view, true);
  assert.deepEqual(b.map((x) => [x.tab, x.label, x.on, x.stopped]), [[21, "web.whatsapp.com", false, false], [22, "New Tab", true, false], [23, "example.org", false, true]]);
  assert.equal(V.buttons(view, false).some((x) => x.on), false, "another tab in the chat: none lit");
  assert.deepEqual(V.buttons(null, true), []);
});

test("viewer: where a new website opens — the switch at the PC (his Chrome by default), always the Z8 browser elsewhere", () => {
  for (const o of ["http://127.0.0.1:8431", "http://127.0.0.1:8433", "http://localhost:8431"]) {
    assert.equal(V.opensIn(undefined, o, true), "pc", o);
    assert.equal(V.opensIn("pc", o, true), "pc");
    assert.equal(V.opensIn("z8", o, true), "z8", "his switch");
    assert.equal(V.opensIn("z8", o, false), "pc", "the Z8 browser not paired: his Chrome");
  }
  assert.equal(V.opensIn("pc", "https://afos.example.org", true), "z8", "the phone or a Deck has no docked Chrome");
  assert.equal(V.opensIn(undefined, "https://afos.example.org", false), "z8");
});

test("viewer: the screen size follows the slot in device pixels, even, within bounds; a pointer maps through the letterbox", () => {
  assert.deepEqual(V.size({ width: 1700, height: 900 }, 1), { width: 1700, height: 900 });
  assert.deepEqual(V.size({ width: 1201, height: 701 }, 1.25), { width: 1502, height: 876 });
  assert.deepEqual(V.size({ width: 5000, height: 3000 }, 1), { width: 3840, height: 2160 });
  assert.equal(V.size({ width: 50, height: 900 }), null);
  const box = { left: 100, top: 50, width: 1000, height: 1000 }, screen = { width: 1920, height: 1080 };   // letterboxed top and bottom
  const scale = 1000 / 1920, oy = (1000 - 1080 * scale) / 2;
  assert.deepEqual(V.point(100, 50 + oy, box, screen), { x: 0, y: 0 });
  assert.deepEqual(V.point(100 + 500, 50 + 500, box, screen), { x: 960, y: 540 });
  assert.equal(V.point(100 + 500, 60, box, screen), null, "the black bar is no pixel of the screen");
});

test("viewer: keys become X11 keysyms (named keys, Latin-1, other Unicode), mouse buttons X11 buttons", () => {
  assert.equal(V.keysym("a"), 0x61); assert.equal(V.keysym("Ä"), 0xc4); assert.equal(V.keysym("€"), 0x010020ac);
  assert.equal(V.keysym("Enter"), 0xff0d); assert.equal(V.keysym("Escape"), 0xff1b); assert.equal(V.keysym("ArrowLeft"), 0xff51);
  assert.equal(V.keysym("Unidentified"), null); assert.equal(V.keysym(""), null);
  assert.equal(V.keysym("😀"), 0x01000000 + 0x1f600);
  assert.deepEqual([0, 1, 2, 7].map(V.button), [1, 2, 3, null]);
});

test("CFG-1628: the request queue never lets a waiting show overtake a hide queued after it — the latest intent runs last", () => {
  const show = (win, h) => ({ path: "/api/dock", body: { op: "show", win, h } });
  const hide = (win) => ({ path: "/api/dock", body: { op: "hide", win } });
  const ops = (q) => q.map((x) => `${x.body.op}:${x.body.win}${x.body.h ? "/" + x.body.h : ""}`);
  // measured in the isolated repro: show(220) waiting, hide queued (a menu opened), show(220) again (the menu closed)
  let q = D.enqueue([], show(7, 220));
  q = D.enqueue(q, hide(7));
  q = D.enqueue(q, show(7, 220));
  assert.deepEqual(ops(q), ["hide:7", "show:7/220"]);   // ends shown, as the page believes — before: ["show:7/220", "hide:7"]
  // a window dragged across the screen: its newer show still replaces the waiting one (one request, the latest slot)
  q = D.enqueue(D.enqueue([], show(7, 100)), show(7, 200));
  assert.deepEqual(ops(q), ["show:7/200"]);
  // another window's requests are never merged nor dropped (CFG-1449: of the SAME window only)
  q = D.enqueue(D.enqueue(D.enqueue([], show(7, 100)), show(8, 100)), show(7, 300));
  assert.deepEqual(ops(q), ["show:8/100", "show:7/300"]);
  // a show for a tab (dock.go), an open, another path: queued as they come, never merged
  const go = { path: "/api/dock", body: { op: "show", win: 7, tab: 3 } }, doc = { path: "/api/office", body: { op: "show", win: 7 } };
  q = D.enqueue(D.enqueue(D.enqueue([], go), doc), show(7, 1));
  assert.equal(q.length, 3);
  assert.ok(!Object.isFrozen(q) && q !== D.enqueue(q, hide(1)));   // a new array each time; the old one untouched
});

test("central (CFG-1689): the browser widget that gets review content and the Z8 browser — the largest on the screen, else the first", () => {
  // the user 2026-12-22: "the central website/bhrowser widget. thats the presentation surface of the mixed desktop"
  assert.equal(D.central(["pane-4", "pane-6"], { "pane-4": 300 * 400, "pane-6": 900 * 800 }), "pane-6");
  assert.equal(D.central(["pane-4", "pane-6"], { "pane-4": 500, "pane-6": 500 }), "pane-4");   // a tie: the first
  assert.equal(D.central(["pane-4", "pane-6"], {}), "pane-4");   // nothing measured yet (the first draw): the first
  assert.equal(D.central(["pane-4", "pane-6"], { "pane-6": 10 }), "pane-6");   // only one on the screen (the other in a closed edge panel)
  assert.equal(D.central([], { "pane-4": 1 }), null);
  assert.equal(D.central(null, null), null);
});
