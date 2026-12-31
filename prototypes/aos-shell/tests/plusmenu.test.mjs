// CFG-1715 (UN-140; the user 2026-12-23, verbatim: "the plus in the browser widget must offer the same items as the plus in the chat
// widgets, meaning probably a full merge/unification of the chat and web widgets"; UN-122: "every content window (web, session chat,
// persona chat, human chat, scratchpad) can be a tab of the main widget or of any other widget"): static/plusmenu.js is the pure
// half of the one "+" menu — the kind of widget a "+" sits in, the items it offers (the same in every widget), and where an item
// opens: here, or — in a browser widget, for anything but a website — in the chat widget the browser widget becomes in its place.
// node --test prototypes/aos-shell/tests/plusmenu.test.mjs (tests/test_plusmenu_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const P = createRequire(import.meta.url)("../static/plusmenu.js");
const PANES = { "pane-1": { tab: "web:dock" }, "pane-2": { tab: "alpha" } };

test("the kind of widget a + sits in: the chat, a chat widget, a browser widget — anything else has no + menu", () => {
  assert.equal(P.kindOf("chat", PANES), "chat");
  assert.equal(P.kindOf("chatw-1", PANES), "chatw");
  assert.equal(P.kindOf("chatw-12", null), "chatw");
  assert.equal(P.kindOf("pane-1", PANES), "browser", "a pane of the docked browser's tab is a browser widget");
  for (const k of ["pane-2", "pane-9", "web-1", "empty-1", "", null, 3]) assert.equal(P.kindOf(k, PANES), null, String(k));
});

test("every widget's + offers the very same items in the same order", () => {
  const chat = P.items("chat"), chatw = P.items("chatw"), browser = P.items("browser");
  assert.deepEqual(chatw, chat);
  assert.deepEqual(browser, chat, "the browser widget's + is the chat widget's +");
  assert.deepEqual(chat, ["website", "office", "session", "nyi", "scratchpad"]);
  assert.deepEqual(P.items(null), [], "no kind, no menu");
  chat.push("x");
  assert.deepEqual(P.items("chat"), ["website", "office", "session", "nyi", "scratchpad"], "a caller's copy never changes the list");
});

test("where an item opens: here — except in a browser widget, where all but a website make it a chat widget first", () => {
  for (const kind of ["chat", "chatw"]) for (const it of P.items(kind)) assert.equal(P.route(it, kind), "here", `${kind} ${it}`);
  assert.equal(P.route("website", "browser"), "here", "a website stays a website of the browser widget, as today");
  assert.equal(P.route("nyi", "browser"), "here", "a not-yet-built item only says so: the widget stays what it is");
  for (const it of ["office", "session", "scratchpad"]) assert.equal(P.route(it, "browser"), "convert", it);
  assert.equal(P.route("session", null), null);
  assert.equal(P.route("nope", "chat"), null, "an unknown item goes nowhere");
});

test("a browser widget's state as the chat widget it becomes: its websites showing, no hand tab yet", () => {
  assert.deepEqual(P.asChat(), { tabs: [], active: "web:dock" });
});
