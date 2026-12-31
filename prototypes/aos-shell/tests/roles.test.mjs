// CFG-1715 S2/S3, CFG-1741 (the owner 2026-12-24: "documents and programs should open in the centrt widget … we need a flag …
// new agent windows open in the less crowded chat tab of any agents tabs"; Q-1715-ROLE "Widget ▾ menu"): static/roles.js — the
// presentation widget (his flag, else the page's guess), where a new agent chat opens, and the ▾'s role rows.
// node --test prototypes/aos-shell/tests/roles.test.mjs (tests/test_roles_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const R = createRequire(import.meta.url)("../static/roles.js");
const DESK = ["chat", "chatw-1", "chatw-2", "pane-3"];

test("the presentation widget: his flag while on the desk, else the guess, else none", () => {
  assert.equal(R.presentation("chatw-2", DESK, "pane-3"), "chatw-2");
  assert.equal(R.presentation("chatw-9", DESK, "pane-3"), "pane-3", "a flagged widget that went: the guess");
  assert.equal(R.presentation(null, DESK, "pane-3"), "pane-3");
  assert.equal(R.presentation(null, DESK, null), null, "no browser widget, no flag: today's places");
  assert.equal(R.presentation(null, DESK, "pane-8"), null, "a guess off the desk is none");
  assert.equal(R.presentation("chat", DESK, "pane-3"), "chat", "the main chat is a widget like any other");
});

test("a new agent chat opens in the agents widget with the fewest tabs", () => {
  const c = [{ id: "chat", n: 3, left: 900 }, { id: "chatw-1", n: 1, left: 0 }, { id: "chatw-2", n: 0, left: 1400 }];
  assert.equal(R.agentsTarget(c, "pane-3"), "chatw-2");
  assert.equal(R.agentsTarget(c, "chatw-2"), "chatw-1", "never the presentation widget, even when it is the emptiest");
});

test("a tie goes to the leftmost; the right widget is no longer special", () => {
  const c = [{ id: "chat", n: 1, left: 1400 }, { id: "chatw-2", n: 1, left: 0 }, { id: "chatw-1", n: 1, left: 700 }];
  assert.equal(R.agentsTarget(c, null), "chatw-2");
  assert.equal(R.agentsTarget([{ id: "chatw-1", n: 0, left: null }, { id: "chat", n: 0, left: 50 }], null), "chat", "measured before unmeasured");
  assert.equal(R.agentsTarget([{ id: "chatw-1", n: 0 }, { id: "chat", n: 0 }], null), "chatw-1", "nothing measured: the given order");
});

test("no agents widget: null, the caller keeps today's place", () => {
  assert.equal(R.agentsTarget([{ id: "chat", n: 0, left: 0 }], "chat"), null);
  assert.equal(R.agentsTarget([], null), null);
  assert.equal(R.agentsTarget(null, null), null);
});

test("the header mark (Q-1715-MARK): only on the presentation widget, the guessed one too", () => {
  assert.deepEqual(R.mark("pane-3", "pane-3"), { text: "🖥", title: "Presentation widget — documents and programs open here" });
  assert.equal(R.mark("chatw-1", "pane-3"), null);
  assert.equal(R.mark("chat", null), null, "no presentation widget: no mark anywhere");
});

test("the ▾'s role rows: its role checked, Agents greyed on the presentation widget", () => {
  assert.deepEqual(R.menu("pane-3", "pane-3"), [{ role: "presentation", on: true, disabled: false }, { role: "agents", on: false, disabled: true }]);
  assert.deepEqual(R.menu("chatw-1", "pane-3"), [{ role: "presentation", on: false, disabled: false }, { role: "agents", on: true, disabled: false }]);
  assert.deepEqual(R.menu("chat", null).map((r) => r.on), [false, true], "no presentation widget: every widget is an agents widget");
});
