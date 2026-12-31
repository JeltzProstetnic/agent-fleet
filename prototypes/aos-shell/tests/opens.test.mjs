// What a session opens for the user lands in AFOS (CFG-1474) — the page's pure half (static/opens.js): where a pending open
// goes when its place is gone meanwhile, the address a docked window gets for a file AFOS serves itself, which opens this page
// still has to take. node --test prototypes/aos-shell/tests/opens.test.mjs (tests/test_opens_js.py runs it inside pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const O = createRequire(import.meta.url)("../static/opens.js");
const D = createRequire(import.meta.url)("../static/dock.js");

test("placeOn: the server's place while it is on the desk, else the primary chat widget", () => {
  const places = ["chat", "chatw-1", "chatw-3"];
  assert.equal(O.placeOn("chatw-1", places), "chatw-1");
  assert.equal(O.placeOn("chat", places), "chat");
  assert.equal(O.placeOn("chatw-2", places), "chat");   // the widget he closed meanwhile
  assert.equal(O.placeOn("pane-4", places), "chat");    // never a browser widget: the chat widget showing the session, else the chat
  for (const p of [null, undefined, "", 7]) assert.equal(O.placeOn(p, places), "chat", String(p));
  assert.equal(O.placeOn("chatw-1", null), "chat");
});

test("paneOf (CFG-1563): a website the server sent to a browser pane's window stays in that pane while it is on the desk", () => {
  const panes = ["pane-4", "pane-6"];
  assert.equal(O.paneOf({ kind: "web", place: "pane-4", win: 4 }, panes), "pane-4");   // that pane's window comes forward: nothing docked
  assert.equal(O.paneOf({ kind: "web", place: "pane-9", win: 4 }, panes), null);   // the pane left the desk meanwhile: today's way
  assert.equal(O.paneOf({ kind: "web", place: "chat", win: 4 }, panes), null);   // never the chat or a chat widget
  assert.equal(O.paneOf({ kind: "web", place: "chatw-1", win: 4 }, [...panes, "chatw-1"]), null);
  assert.equal(O.paneOf({ kind: "web", place: "pane-4" }, panes), null);   // no window named: the server navigated nothing
  assert.equal(O.paneOf({ kind: "office", place: "pane-4", win: 4 }, panes), null);
  for (const o of [null, undefined, {}, { kind: "web", place: "pane-4", win: "4" }]) assert.equal(O.paneOf(o, panes), null, JSON.stringify(o));
  assert.equal(O.paneOf({ kind: "web", place: "pane-4", win: 4 }, null), null);
});

test("href: a file AFOS serves gets this page's origin; an http(s) address stays; anything else is nothing", () => {
  assert.equal(O.href("/open/ab12/report%20one.pdf", "http://127.0.0.1:8431"), "http://127.0.0.1:8431/open/ab12/report%20one.pdf");
  assert.equal(O.href("https://example.org/paper?x=1", "http://127.0.0.1:8431"), "https://example.org/paper?x=1");
  assert.equal(O.href("http://localhost:8431/open/x/y", "http://127.0.0.1:8431"), "http://localhost:8431/open/x/y");
  for (const h of ["javascript:alert(1)", "file:///C:/x.pdf", "//evil.example/x", "open/x", "", null, undefined, 3])
    assert.equal(O.href(h, "http://127.0.0.1:8431"), null, String(h));
  assert.equal(O.href("/open/ab12/x.pdf", null), null);
});

test("target (CFG-1689): web content goes to the desktop's browser widget the page picks; office and a desk without one as before", () => {
  // the user 2026-12-22: "make sure you atempt to open pdfs and all review content in the central website/bhrowser widget"
  const on = { chatws: ["chatw-1"], panes: ["pane-4", "pane-6"], central: "pane-6" };
  assert.equal(O.target({ kind: "web", place: "chatw-1" }, on), "pane-6");   // whichever chat widget shows the session
  assert.equal(O.target({ kind: "web", place: "pane-4" }, on), "pane-6");    // the server named the first: the page's pick wins
  assert.equal(O.target({ kind: "web", place: "chat" }, on), "pane-6");
  assert.equal(O.target({ kind: "office", place: "chatw-1", key: "lo-1" }, on), "chatw-1");   // a document: its chat widget
  const none = { chatws: ["chatw-1"], panes: [], central: null };
  assert.equal(O.target({ kind: "web", place: "chatw-1" }, none), "chatw-1");   // no browser widget: today's place
  assert.equal(O.target({ kind: "web", place: "pane-4" }, none), "chat");      // the widget left the desk meanwhile
  assert.equal(O.target({ kind: "web", place: "chatw-2" }, none), "chat");
  assert.equal(O.target(null, on), "chat");
});

test("target (CFG-1715 S2, CFG-1741): web content goes to the presentation widget — a chat widget or the chat too", () => {
  // the owner 2026-12-24: "documents and programs should open in the centrt widget"; the flag set in the widget's ▾ (Q-1715-ROLE)
  const on = (central) => ({ chatws: ["chatw-1", "chatw-2"], panes: ["pane-4"], central });
  assert.equal(O.target({ kind: "web", place: "chatw-1" }, on("chatw-2")), "chatw-2");
  assert.equal(O.target({ kind: "web", place: "chatw-1" }, on("chat")), "chat");
  assert.equal(O.target({ kind: "web", place: "chatw-1" }, on("chatw-7")), "chatw-1", "a widget off the desk: today's place");
  assert.equal(O.target({ kind: "office", place: "chatw-2", key: "lo-1" }, on("chatw-1")), "chatw-2", "a document: where the server docked it");
});

test("hrefFor (CFG-1689 B): the PC's Chrome gets this page's origin, the Z8 browser AFOS's own loopback address", () => {
  const o = { href: "/open/ab12/UX-RATIONALE.pdf", zhref: "http://127.0.0.1:8431/open/ab12/UX-RATIONALE.pdf" };
  assert.equal(O.hrefFor(o, "http://127.0.0.1:8433", "pc"), "http://127.0.0.1:8433/open/ab12/UX-RATIONALE.pdf");
  assert.equal(O.hrefFor(o, "http://127.0.0.1:8433", "z8"), "http://127.0.0.1:8431/open/ab12/UX-RATIONALE.pdf");
  assert.equal(O.hrefFor(o, "https://afos.example.org", "z8"), o.zhref);   // the phone's page: the Z8 browser still gets loopback
  const url = { href: "https://example.org/paper" };
  assert.equal(O.hrefFor(url, "http://127.0.0.1:8433", "z8"), "https://example.org/paper");   // an address is the same in both
  assert.equal(O.hrefFor(url, "http://127.0.0.1:8433", "pc"), "https://example.org/paper");
  // a zhref that is not AFOS's loopback address of THIS file is nothing — never another host, never another file
  for (const z of ["https://evil.example/open/ab12/UX-RATIONALE.pdf", "http://127.0.0.1:8431/open/zz/other.pdf", "javascript:1", null])
    assert.equal(O.hrefFor({ ...o, zhref: z }, "http://127.0.0.1:8433", "z8"), null, String(z));
  assert.equal(O.hrefFor(null, "http://127.0.0.1:8433", "pc"), null);
});

test("ordered (CFG-1753): only an open he asked for (open-file.sh --ordered, its words) is shown in front", () => {
  // the user 2026-12-24: "always do it in the background except if told explicitly sth like open xy for me" (Q-1753-BG)
  assert.equal(O.ordered({ kind: "web", words: "open the paper for me" }), true);
  for (const o of [{ kind: "web", words: "" }, { kind: "web", words: "   " }, { kind: "web" }, { kind: "web", words: 7 }, null, undefined])
    assert.equal(O.ordered(o), false, JSON.stringify(o));
});

test("fresh: the pending opens this page has not taken yet, in the server's order, each id once", () => {
  const taken = new Set(["a"]);
  const list = [{ id: "a", kind: "web" }, { id: "b", kind: "web" }, { id: "b", kind: "web" }, { id: 7 }, null, { kind: "office" }];
  assert.deepEqual(O.fresh(list, taken).map((o) => o.id), ["b"]);
  assert.deepEqual(O.fresh(null, taken), []);
  assert.deepEqual(O.fresh([{ id: "c" }], new Set()).map((o) => o.id), ["c"]);
});

test("the website button of a file AFOS serves is labelled by the file's name, not by 127.0.0.1", () => {
  assert.equal(D.site("http://127.0.0.1:8431/open/ab12/report%20one.pdf"), "report one.pdf");
  assert.equal(D.site("http://localhost:8431/open/ab12/Angebot.html"), "Angebot.html");
  assert.equal(D.site("http://127.0.0.1:8431/"), "127.0.0.1");   // AFOS's own page: as before
  assert.equal(D.site("https://www.youtube.com/watch?v=a"), "youtube.com");
  assert.equal(D.site("http://127.0.0.1:8431/open/ab12/%E2%82"), "%E2%82");   // a name that does not decode: as written
  assert.equal(D.site("http://127.0.0.1:8431/open/ab12"), "127.0.0.1");   // not the shape AFOS serves: the host, as before
});
