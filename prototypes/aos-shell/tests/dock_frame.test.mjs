// CFG-1676 (the user 2026-12-22: "screenshot only the browser, not the page within. the page within becomes a symbol or something
// on widget background color, the browser controls and title bar etc appear to stay"; Q-1676-FRAME "Drawn frame") — the pure half
// (static/dock.js Dock.frame): what AFOS draws in a docked website's place while its real window steps aside ONLY because
// something of AFOS covers it. Drawn from the mirror the page already has: the window's tabs, the active one, its address with
// the host emphasised. Nothing when the window is not covered, not live (asleep, being opened), or the place has no room.
// node --test prototypes/aos-shell/tests/dock_frame.test.mjs (tests/test_dock_frame_js.py runs it inside pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const D = createRequire(import.meta.url)("../static/dock.js");
const SLOT = { left: 400, top: 120, width: 1200, height: 700 };
const WIN = { id: 7, max: false, tabs: [
  { id: 11, url: "https://mail.example.org/inbox?x=1#top", title: "Inbox — Mail", active: false },
  { id: 12, url: "https://www.example.co.uk/a/b", title: "  Example UK ", active: true },
  { id: 13, url: "", title: "", active: false }] };
const GO = { win: WIN, covered: true, visible: true, slot: SLOT };

test("covered: the frame lists every tab of the window, in order, the active one marked", () => {
  const f = D.frame(GO);
  assert.ok(f, "a covered live window must get its drawn frame");
  assert.deepEqual(f.tabs.map((t) => t.id), [11, 12, 13]);
  assert.deepEqual(f.tabs.map((t) => t.active), [false, true, false]);
  assert.deepEqual(f.tabs.map((t) => t.title), ["Inbox — Mail", "Example UK", "New Tab"]);   // trimmed; a blank page as Chrome names it
  assert.deepEqual(f.tabs.map((t) => t.url), [WIN.tabs[0].url, WIN.tabs[1].url, ""]);
  assert.equal(f.win, 7);
  assert.equal(f.max, false);
});

test("the address row: the active tab's address, its host apart so it can be emphasised", () => {
  const f = D.frame(GO);
  assert.equal(f.url, "https://www.example.co.uk/a/b");
  assert.deepEqual({ pre: f.pre, host: f.host, rest: f.rest }, { pre: "", host: "www.example.co.uk", rest: "/a/b" });
  // http shows its scheme (Chrome's "Not secure" case); a bare "/" path is dropped; the query and the fragment stay
  const one = (url) => D.frame({ ...GO, win: { id: 1, tabs: [{ id: 1, url, title: "t", active: true }] } });
  assert.deepEqual((({ pre, host, rest }) => ({ pre, host, rest }))(one("http://192.168.1.5:8080/")), { pre: "http://", host: "192.168.1.5:8080", rest: "" });
  assert.deepEqual((({ pre, host, rest }) => ({ pre, host, rest }))(one("https://mail.example.org/inbox?x=1#top")), { pre: "", host: "mail.example.org", rest: "/inbox?x=1#top" });
  // the new-tab page: no address at all
  assert.deepEqual((({ url, pre, host, rest }) => ({ url, pre, host, rest }))(one("")), { url: "", pre: "", host: "", rest: "" });
  // a non-web address (chrome://, file:) whole, nothing emphasised
  assert.deepEqual((({ pre, host, rest }) => ({ pre, host, rest }))(one("chrome://settings/")), { pre: "", host: "", rest: "chrome://settings/" });
});

test("no active tab in the mirror: the first one is in front, as Dock.buttons picks", () => {
  const f = D.frame({ ...GO, win: { id: 3, tabs: [{ id: 1, url: "https://a.example/", title: "A" }, { id: 2, url: "https://b.example/", title: "B" }] } });
  assert.deepEqual(f.tabs.map((t) => t.active), [true, false]);
  assert.equal(f.host, "a.example");
});

test("only while covered: shown, not covered, the page hidden, no room, no live window — no frame", () => {
  assert.equal(D.frame({ ...GO, covered: false }), null);                                 // the real window is on the screen
  assert.equal(D.frame({ ...GO, visible: false }), null);                                 // AFOS minimized or on another tab
  assert.equal(D.frame({ ...GO, slot: null }), null);                                     // its place is not on the screen
  assert.equal(D.frame({ ...GO, slot: { ...SLOT, width: 40 } }), null);                   // no room for a browser at all
  assert.equal(D.frame({ ...GO, win: null }), null);                                      // asleep, being opened, none
  assert.equal(D.frame({ ...GO, win: { id: 9, tabs: [] } }), null);                       // a window with no tab is no window
  assert.equal(D.frame({}), null);
  assert.equal(D.frame(), null);
});

test("a pseudo-maximized window says so: its frame goes where it lies, AFOS's area", () => {
  assert.equal(D.frame({ ...GO, win: { ...WIN, max: true } }).max, true);
});

test("the one-window mirror (no window id) still gets its frame", () => {
  const f = D.frame({ ...GO, win: { id: null, tabs: [{ id: 5, url: "https://x.example/", title: "X", active: true }] } });
  assert.ok(f && f.win === null && f.host === "x.example");
});
