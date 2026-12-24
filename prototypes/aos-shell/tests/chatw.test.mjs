// CFG-1455 (UN-045; the user 2026-12-11, verbatim: "strictly i dont need a mirror of the coordinator, i need a mirror of the chat
// widget, so i can have two consoles ore chats of different projects side by side"; "it is nice that it supports mirroring the
// coordinator chat, but this should be an exception with a warning: are you sure you want to open \"project xy\" in a second
// window? it is already open in \"position\", tab nr. x."): static/chatw.js is the pure half of the chat widgets — their names, their
// tab lists, where a tab is already open and the question asked before it opens a second time.
// node --test prototypes/aos-shell/tests/chatw.test.mjs (tests/test_chatw_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const C = createRequire(import.meta.url)("../static/chatw.js");

test("a chat widget's id, and its name: the main chat is the first, so the widgets are Chat 2, Chat 3 … in their order", () => {
  assert.ok(C.isId("chatw-1") && C.isId("chatw-12"));
  for (const bad of ["chatw-", "chat", "pane-1", "chatw-x", null, 3]) assert.equal(C.isId(bad), false, String(bad));
  const W = { "chatw-3": { tabs: [] }, "chatw-1": { tabs: [] }, "chatw-10": { tabs: [] } };
  assert.deepEqual(C.ids(W), ["chatw-1", "chatw-3", "chatw-10"], "by number, not by text");
  assert.deepEqual([C.name(W, "chatw-1"), C.name(W, "chatw-3"), C.name(W, "chatw-10")], ["Chat 2", "Chat 3", "Chat 4"]);
  assert.deepEqual(C.ids(null), []);
});

test("opening a tab adds it once and shows it; closing shows its neighbour", () => {
  let r = { tabs: [], active: null };
  r = C.open(r, "waity");
  assert.deepEqual(r, { tabs: ["waity"], active: "waity" });
  r = C.open(C.open(r, "alpha"), "waity");
  assert.deepEqual(r, { tabs: ["waity", "alpha"], active: "waity" }, "already there: shown, not added twice");
  r = C.open(r, "beta");
  assert.deepEqual(C.close(r, "alpha"), { tabs: ["waity", "beta"], active: "beta" }, "not the shown one: the shown one stays");
  assert.deepEqual(C.close({ tabs: ["waity", "alpha", "beta"], active: "alpha" }, "alpha"), { tabs: ["waity", "beta"], active: "beta" }, "the one to its right");
  assert.deepEqual(C.close({ tabs: ["waity", "alpha"], active: "alpha" }, "alpha"), { tabs: ["waity"], active: "waity" }, "the last: the one to its left");
  assert.deepEqual(C.close({ tabs: ["alpha"], active: "alpha" }, "alpha"), { tabs: [], active: null });
  assert.deepEqual(C.close({ tabs: ["alpha"], active: "web:dock" }, "alpha"), { tabs: [], active: "web:dock" }, "its website still shows");
});

test("CFG-1720 (Q-HOME-DRAG: Home moves freely): a widget holding Home falls back to Home when its shown tab closes", () => {
  const r = { tabs: ["coord", "alpha", "beta"], active: "alpha" };
  assert.deepEqual(C.close(r, "alpha", "coord"), { tabs: ["coord", "beta"], active: "coord" }, "Home, not the neighbour");
  assert.deepEqual(C.close(r, "beta", "coord"), { tabs: ["coord", "alpha"], active: "alpha" }, "not the shown one: the shown one stays");
  assert.deepEqual(C.close({ tabs: ["coord", "alpha"], active: "coord" }, "coord", "coord"), { tabs: ["alpha"], active: "alpha" }, "Home itself gone: its neighbour");
  assert.deepEqual(C.close({ tabs: ["alpha", "beta"], active: "beta" }, "beta", "coord"), { tabs: ["alpha"], active: "alpha" }, "no Home here: the neighbour");
});

test("where a tab is already open: the first place that holds it, its tab number counted from 1 as drawn", () => {
  const places = [{ place: "chat", name: "the main chat", tabs: ["cfg-agent-fleet", "alpha", "waity"] },
    { place: "chatw-1", name: "Chat 2", tabs: ["beta", "waity"] }, { place: "pane-2", name: "the pane \"gamma\"", tabs: ["gamma"] }];
  assert.deepEqual(C.findOpen("waity", places), { place: "chat", name: "the main chat", nr: 3 });
  assert.deepEqual(C.findOpen("beta", places), { place: "chatw-1", name: "Chat 2", nr: 1 });
  assert.deepEqual(C.findOpen("gamma", places), { place: "pane-2", name: "the pane \"gamma\"", nr: 1 });
  assert.equal(C.findOpen("delta", places), null);
  assert.equal(C.findOpen("waity", []), null);
});

test("the question, in the user's words: the project, the place with its position, the tab number", () => {
  assert.equal(C.position({ col: 2, cols: 4, row: 1, rows: 1 }), "column 2 of 4");
  assert.equal(C.position({ col: 3, cols: 4, row: 2, rows: 3 }), "column 3 of 4, row 2 of 3");
  assert.equal(C.position({ edge: "left" }), "the left edge panel");
  assert.equal(C.position(null), "");
  assert.equal(C.question("alpha", { name: "the main chat", nr: 2 }, "column 2 of 4"),
    "Are you sure you want to open \"alpha\" in a second window? It is already open in the main chat (column 2 of 4), tab nr. 2.");
  assert.equal(C.question("alpha", { name: "Chat 2", nr: 1 }, ""),
    "Are you sure you want to open \"alpha\" in a second window? It is already open in Chat 2, tab nr. 1.");
});

test("which copy of a tab shown twice carries its question card: the one he worked in last, else the main chat, else the first", () => {
  assert.equal(C.qHost(["chat"], []), "chat");
  assert.equal(C.qHost(["chat", "chatw-1"], []), "chat", "nothing touched yet: the main chat");
  assert.equal(C.qHost(["chat", "chatw-1"], ["chatw-1", "chat"]), "chatw-1", "he worked in the widget last");
  assert.equal(C.qHost(["chat", "chatw-1"], ["projects", "chat", "chatw-1"]), "chat", "the main chat touched after the widget");
  assert.equal(C.qHost(["chatw-2", "chatw-1"], ["people"]), "chatw-2");
  assert.equal(C.qHost([], ["chat"]), null);
});
