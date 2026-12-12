// CFG-1451 (the user 2026-12-11: "click on close on a session tab should end the session, not kill the window. and the user should
// be asked: do you want to end this session yes no"; "on yes the x should go red and blink and on repeated click a messagebox
// telling user "session is already shutting down, interrupt shutdown yes no"."): static/endtab.js, the pure half of the × on a
// session tab — which tabs it ends, when the × is red, which outcome is said once.
// node --test prototypes/aos-shell/tests/endtab.test.mjs (tests/test_endtab_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const E = createRequire(import.meta.url)("../static/endtab.js");
const T = 1_800_000_000_000;

test("the two questions are the user's, word for word", () => {
  assert.equal(E.END_Q, "Do you want to end this session?");
  assert.equal(E.INTERRUPT_Q, "Session is already shutting down. Interrupt the shutdown?");
});

test("the × ends a live session's tab only; a persona's chat, a window, a document, a dead project: the tab alone goes", () => {
  assert.equal(E.endable(true, false, false), true);
  assert.equal(E.endable(false, false, false), false, "no live session: nothing to end");
  assert.equal(E.endable(true, true, false), false, "a persona's chat is no session");
  assert.equal(E.endable(true, false, true), false, "a docked window / document / the messages");
  assert.equal(E.endable(true, false, false, true), false, "the Coordinator's session (Home) is never ended from a tab — a widget's Home tab only leaves that widget");
});

test("ending: the server's view of the session, an active job, or his own Yes a moment ago", () => {
  const fs = { sessions: { alpha: { live: true, ending: { by: "driver", since: 1, action: "end-exit" } }, beta: { live: true, ending: null } },
    ending: { gamma: { state: "running" }, delta: { state: "interrupting" }, eps: { state: "done", at: 5 } } };
  assert.equal(E.ending(fs, "alpha"), true, "a live driver's shutdown — seen after a reload too");
  assert.equal(E.ending(fs, "beta"), false);
  assert.equal(E.ending(fs, "gamma"), true, "AFOS's own job runs");
  assert.equal(E.ending(fs, "delta"), true, "being interrupted: still shutting down until the driver says otherwise");
  assert.equal(E.ending(fs, "eps"), false, "done: the session is gone, nothing shuts down any more");
  assert.equal(E.ending(fs, "beta", { beta: T - 1000 }, T), true, "his Yes a second ago marks it before the next poll");
  assert.equal(E.ending(fs, "beta", { beta: T - E.LOCAL_MS - 1 }, T), false, "a Yes the polls never confirmed falls away");
  assert.equal(E.ending(null, "beta"), false, "no fleet state yet");
});

test("finished: each outcome once — done, failed, interrupted; a running job is no outcome", () => {
  const fs = { ending: { a: { state: "done", at: 10, detail: "" }, b: { state: "failed", at: 11, detail: "pid 21 has no transcript" },
    c: { state: "interrupted", at: 12, detail: "pid 21 stays" }, d: { state: "running", at: null }, e: { state: "interrupting", at: null } } };
  assert.deepEqual(E.finished(fs, "a"), { state: "done", detail: "", at: 10 });
  assert.deepEqual(E.finished(fs, "b"), { state: "failed", detail: "pid 21 has no transcript", at: 11 });
  assert.deepEqual(E.finished(fs, "c"), { state: "interrupted", detail: "pid 21 stays", at: 12 });
  assert.equal(E.finished(fs, "d"), null);
  assert.equal(E.finished(fs, "e"), null);
  assert.equal(E.finished(fs, "a", { a: 10 }), null, "already said");
  assert.deepEqual(E.finished(fs, "a", { a: 9 }), { state: "done", detail: "", at: 10 }, "a later outcome is new");
  assert.equal(E.finished({}, "a"), null);
});

test("an interrupt that failed while the shutdown goes on is said once", () => {
  const fs = { ending: { a: { state: "running", interrupt: { state: "failed", detail: "pid 21 shows a dialog" } },
    b: { state: "interrupting", interrupt: { state: "running", detail: "" } }, c: { state: "running", interrupt: null } } };
  assert.deepEqual(E.interruptFailed(fs, "a"), { detail: "pid 21 shows a dialog", key: "pid 21 shows a dialog" });
  assert.equal(E.interruptFailed(fs, "a", { a: "pid 21 shows a dialog" }), null, "said");
  assert.equal(E.interruptFailed(fs, "b"), null);
  assert.equal(E.interruptFailed(fs, "c"), null);
});

test("the toast and the × title name what happens", () => {
  assert.equal(E.toast("alpha", { state: "done" }), "alpha ended — the session has exited");
  assert.equal(E.toast("alpha", { state: "interrupted" }), "alpha: the shutdown was interrupted — the session stays");
  assert.equal(E.toast("alpha", { state: "failed", detail: "pid 21 has no transcript" }), "alpha could not be ended: pid 21 has no transcript");
  assert.equal(E.toast("alpha", { state: "failed", detail: "" }), "alpha could not be ended: the driver gave no reason");
  assert.match(E.xTitle(true), /shutting down.*interrupt/);
  assert.match(E.xTitle(false), /end this session/);
});
