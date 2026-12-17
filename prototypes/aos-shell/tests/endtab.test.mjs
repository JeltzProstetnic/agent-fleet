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

test("a chat widget's ✕ asks once for all its live sessions — one session asks the tab's own question (CFG-1494, Q-1494-X)", () => {
  assert.equal(E.endManyQ(1), E.END_Q);
  assert.equal(E.endManyQ(2), "Do you want to end these 2 sessions?");
  assert.equal(E.endManyQ(3), "Do you want to end these 3 sessions?");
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

// CFG-1477 (the user 2026-12-12 ~18:26: "the x blinking red and "this session is shutting down" is wrong for a session that is
// clearing and restarting, should be yellow loop circle blinking, "this session is restarting for fresh context" and the x stays
// gray"; 18:30: "not A yellow loop circle. THE loop circle thats already in the tab button should blink"): the server's
// `restart` on the session's ending splits a clear-and-restart from an end
test("a session that clears and restarts is not ending — it is restarting; the × stays as it is", () => {
  const fs = { sessions: { alpha: { live: true, ending: { by: "driver", since: 1, action: "cls-restart", restart: true } },
    beta: { live: true, ending: { by: "console", since: 1, words: "end", restart: false } }, gamma: { live: true, ending: null },
    delta: { live: true, ending: { by: "console", since: 1, words: "cls", restart: true } } },
  ending: { delta: { state: "interrupting" } } };
  assert.equal(E.ending(fs, "alpha"), false, "a care cls-restart: no red ×");
  assert.equal(E.restarting(fs, "alpha"), true, "its ↻ blinks yellow instead");
  assert.equal(E.ending(fs, "beta"), true, "a real end stays red");
  assert.equal(E.restarting(fs, "beta"), false);
  assert.equal(E.restarting(fs, "gamma"), false, "nothing running");
  assert.equal(E.restarting(fs, "delta"), false, "AFOS's own job runs on it: that is an end, red");
  assert.equal(E.ending(fs, "delta"), true);
  assert.equal(E.restarting(fs, "alpha", { alpha: T - 1000 }, T), false, "his Yes to end a second ago: the end wins");
  assert.equal(E.restarting(null, "alpha"), false, "no fleet state yet");
});

test("the restart's words are the user's; the × and the ↻ say what a click does meanwhile", () => {
  assert.equal(E.RESTART_T, "This session is restarting for fresh context");
  assert.ok(E.xTitle(false, true).startsWith(E.RESTART_T), E.xTitle(false, true));
  assert.doesNotMatch(E.xTitle(false, true), /shutting down/);
  assert.match(E.xTitle(true, true), /shutting down/, "an end outranks a restart");
  assert.match(E.xTitle(false), /end this session/, "unchanged without a restart");
  assert.match(E.restartToast("alpha"), /^alpha is restarting for fresh context/);
  assert.doesNotMatch(E.restartToast("alpha"), /shutting down/);
  assert.match(E.loopToast("alpha"), /^alpha is restarting for fresh context/);
});

// CFG-1472 (the user 2026-12-12: "after a session no longer exists for a chat tab, it should be removed, unless it has running
// background processes. clicking x should then ask if the background processes should be killed or if the user just wants to
// hide the tab or cancel"): a tab whose session is gone while its jobs run on — the × asks three ways
test("jobsLeft: the running jobs of a project with NO live session; a live session, a finished job, a project without jobs: none", () => {
  const fs = { sessions: { alpha: { live: true }, beta: { live: false }, gamma: { live: false } },
    background: { alpha: { jobs: [{ key: "voice@1", state: "running" }] }, beta: { jobs: [{ key: "scan@2", state: "running" }, { key: "old@3", state: "done" }, { key: "x@4", state: "running" }] },
      delta: { jobs: [{ key: "lane@5", state: "running" }] }, gamma: { jobs: [{ key: "done@6", state: "failed" }] } } };
  assert.deepEqual(E.jobsLeft(fs, "alpha"), [], "its session lives: the × ends the session, never asks about jobs");
  assert.deepEqual(E.jobsLeft(fs, "beta"), ["scan@2", "x@4"], "the running ones, in the server's order");
  assert.deepEqual(E.jobsLeft(fs, "delta"), ["lane@5"], "a project the session list does not name at all");
  assert.deepEqual(E.jobsLeft(fs, "gamma"), []);
  assert.deepEqual(E.jobsLeft(fs, "nobody"), []);
  assert.deepEqual(E.jobsLeft(null, "beta"), []);
});

test("the three answers and the question name the project and count its processes", () => {
  assert.deepEqual([E.KILL, E.HIDE, E.CANCEL], ["Kill the background processes", "Just hide the tab", "Cancel"]);
  assert.equal(E.jobsQ("beta", 1), "beta's session has ended, but a background process is still running.");
  assert.equal(E.jobsQ("beta", 3), "beta's session has ended, but 3 background processes are still running.");
  assert.equal(E.killToast("beta", { ok: true, stopped: [{ job: "scan", how: "term" }, { job: "x", how: "kill" }] }), "beta: 2 background processes stopped");
  assert.equal(E.killToast("beta", { ok: true, stopped: [{ job: "scan", how: "gone" }] }), "beta: 1 background process stopped");
  assert.equal(E.killToast("beta", { ok: false, stopped: [{ job: "scan", ok: true }, { job: "x", ok: false, detail: "pid 7 is still there" }] }), "beta: x could not be stopped — pid 7 is still there");
  assert.equal(E.killToast("beta", { ok: false, error: "test copy: no" }), "beta: test copy: no");
});
