// CFG-1717 (the user 2026-12-23: "the afos console is missing a "thinking or Whatchamaliting" blinker / progress indicator and
// the chat a "working or thinking" blinking dots"): static/busy.js is the pure half — whether a tab's session runs a turn now
// (the chat's dots, the console's blinker) and the word they carry. A question is never work; the fleet state (every 5 s) wins
// over the view's own record; a persona's chat works while her answer is pending, unless her engine's own word is shown.
// node --test prototypes/aos-shell/tests/busy.test.mjs (tests/test_busy_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const B = createRequire(import.meta.url)("../static/busy.js");
const view = (live, extra = {}) => ({ live, messages: [], ...extra });

test("a session works while the fleet state says working, whatever its record says", () => {
  assert.equal(B.on({ fs: { live: true, state: "working" }, view: view({ status: "idle" }) }), true);
  assert.equal(B.on({ fs: { live: true, state: "idle" }, view: view({ status: "busy" }) }), false, "the fleet state is newer: idle");
  for (const st of ["question", "error", "gpu", "restarting", "idle"]) assert.equal(B.on({ fs: { live: true, state: st }, view: view({ status: "busy" }) }), false, st);
});

test("without a live fleet entry the view's record decides: its state, else busy", () => {
  assert.equal(B.on({ fs: null, view: view({ status: "busy" }) }), true);
  // CFG-1736: "shell" = the turn is over, a background shell / Monitor / agent runs — Claude Code shows its idle prompt
  assert.equal(B.on({ fs: { live: false }, view: view({ status: "shell" }) }), false, "shell is idle");
  assert.equal(B.on({ fs: null, view: view({ status: "shell" }) }), false, "shell is idle");
  assert.equal(B.on({ fs: null, view: view({ status: "idle" }) }), false);
  assert.equal(B.on({ fs: null, view: view({ status: "busy", state: "question" }) }), false, "its state says question");
  assert.equal(B.on({ fs: null, view: view({ status: "idle", state: "working" }) }), true);
});

test("a question is never work; nothing live, a confidential session or no view: no indicator", () => {
  assert.equal(B.on({ fs: { live: true, state: "working" }, view: view({ status: "busy" }, { dialog: { kind: "ask" } }) }), false);
  assert.equal(B.on({ fs: { live: true, state: "working" }, view: view(null) }), false);
  assert.equal(B.on({ fs: { live: true, state: "working" }, view: view({ status: "busy" }, { confidential: true }) }), false);
  assert.equal(B.on({ fs: { live: true, state: "working" }, view: null }), false);
  assert.equal(B.on({}), false);
});

test("a persona's chat: while her answer is pending — unless her engine's own word (the GPU, loading) is shown", () => {
  assert.equal(B.on({ persona: true, view: { pending: true, messages: [] } }), true);
  assert.equal(B.on({ persona: true, view: { pending: true, status: { state: "ready" }, messages: [] } }), true);
  assert.equal(B.on({ persona: true, view: { pending: true, status: { state: "queued", detail: "waiting for the GPU" }, messages: [] } }), false);
  assert.equal(B.on({ persona: true, view: { pending: false, messages: [] } }), false);
  assert.equal(B.on({ persona: true, fs: { live: true, state: "working" }, view: { messages: [] } }), false, "a persona's tab has no fleet entry of its own");
});

// The console's line mirrors Claude Code 2.1.280's own working line (the user 2026-12-23 17:5x: "the console usually shows a
// specific invented claude word like Whatchamalliting and i think one indented line and some ascii animation"): its spinner
// frames, its verbs and its elapsed-time format, read from its linux-x64 binary (busy.js names where).
test("the console line's state: working, idle (the user's 'idle indicator'), or none — a question, an error, not live", () => {
  assert.equal(B.line({ fs: { live: true, state: "working" }, view: view({ status: "busy" }) }), "working");
  assert.equal(B.line({ fs: { live: true, state: "idle" }, view: view({ status: "busy" }) }), "idle");
  assert.equal(B.line({ fs: null, view: view({ status: "idle", state: null }) }), "idle");
  assert.equal(B.line({ fs: null, view: view({ status: "idle", state: "idle" }) }), "idle");
  assert.equal(B.line({ fs: null, view: view({ status: "shell" }) }), "idle", "CFG-1736: a background shell leaves the session idle");
  assert.equal(B.line({ fs: { live: false }, view: view({ status: "shell", state: null }) }), "idle");
  for (const st of ["question", "error", "gpu", "restarting"]) assert.equal(B.line({ fs: { live: true, state: st }, view: view({ status: "busy" }) }), null, st);
  assert.equal(B.line({ fs: { live: true, state: "idle" }, view: view({ status: "idle" }, { dialog: { kind: "ask" } }) }), null, "at a question: the question");
  assert.equal(B.line({ fs: { live: true, state: "idle" }, view: view(null) }), null);
  assert.equal(B.line({ fs: { live: true, state: "idle" }, view: view({ status: "idle" }, { confidential: true }) }), null);
  assert.equal(B.line({}), null);
});

test("Claude Code's spinner: · ✢ * ✶ ✻ ✽ and back, 120 ms a frame", () => {
  assert.deepEqual(B.FRAMES, ["·", "✢", "*", "✶", "✻", "✽", "✽", "✻", "✶", "*", "✢", "·"]);
  assert.equal(B.FRAME_MS, 120);
});

test("Claude Code's own verbs; one per turn, the same on every poll and every page", () => {
  assert.equal(B.VERBS.length, 187);
  assert.equal(B.VERBS[0], "Accomplishing"); assert.equal(B.VERBS.at(-1), "Zigzagging");
  assert.ok(B.VERBS.includes("Whatchamacalliting") && B.VERBS.includes("Sautéing") && B.VERBS.includes("Beboppin'"));
  const a = B.verb("user:row-17"), b = B.verb("user:row-18");
  assert.ok(B.VERBS.includes(a) && B.VERBS.includes(b));
  assert.equal(B.verb("user:row-17"), a, "stable");
  assert.ok(new Set(Array.from({ length: 40 }, (_, i) => B.verb("t" + i))).size > 10, "spread over the list");
});

test("the turn: his last line in the view (console kind or chat role), its id and start", () => {
  const msgs = [{ kind: "user", id: "u1", ts: "2026-12-23T16:00:00Z" }, { kind: "assistant", id: "a1", ts: "2026-12-23T16:00:05Z" },
    { kind: "user", id: "u2", ts: "2026-12-23T16:10:00.500Z" }, { kind: "tool", id: "t1", ts: "2026-12-23T16:10:03Z" }];
  assert.deepEqual(B.turn(msgs), { id: "u2", start: Date.parse("2026-12-23T16:10:00.500Z") });
  assert.deepEqual(B.turn([{ role: "user", id: "x", ts: "2026-12-23T16:00:00Z" }]), { id: "x", start: Date.parse("2026-12-23T16:00:00Z") });
  assert.deepEqual(B.turn([{ kind: "user", id: "y" }]), { id: "y", start: null });
  assert.equal(B.turn([{ kind: "assistant", id: "a" }]), null); assert.equal(B.turn(null), null);
});

// CFG-1736: the clock counts from the CURRENT turn. A background job's notification (or another session's message, an agent's
// report) that wakes an idle session starts a new turn of its own, as in Claude Code — never the old line that started the job
test("the turn a background notification or a peer's message starts is the current one; hooks and command output are not", () => {
  const msgs = [{ kind: "user", id: "u1", ts: "2026-12-23T19:47:00Z" }, { kind: "tool", id: "t1", ts: "2026-12-23T19:47:05Z" },
    { kind: "assistant", id: "a1", ts: "2026-12-23T19:47:09Z" }, { kind: "event", id: "e1", text: "Monitor event", ts: "2026-12-24T02:30:00Z" },
    { kind: "assistant", id: "a2", ts: "2026-12-24T02:30:04Z" }];
  assert.deepEqual(B.turn(msgs), { id: "e1", start: Date.parse("2026-12-24T02:30:00Z") });
  for (const label of ["background task", "agent report", "message from another session", "message from cfg-agent-fleet"])
    assert.equal(B.turn([...msgs.slice(0, 3), { kind: "notice", label, id: "n1", ts: "2026-12-24T03:00:00Z" }]).id, "n1", label);
  for (const label of ["hook", "system", "command output"])
    assert.equal(B.turn([...msgs.slice(0, 3), { kind: "notice", label, id: "n1", ts: "2026-12-24T03:00:00Z" }]).id, "u1", label);
  assert.equal(B.turn([...msgs, { kind: "user", id: "u2", ts: "2026-12-24T03:01:00Z" }]).id, "u2", "his newer line wins");
});

test("Claude Code's elapsed format: 12s, 1m 5s, 1m, 1h 2m 3s; never negative", () => {
  assert.equal(B.fmt(0), "0s"); assert.equal(B.fmt(12.4), "12s"); assert.equal(B.fmt(65), "1m 5s"); assert.equal(B.fmt(60), "1m");
  assert.equal(B.fmt(3723), "1h 2m 3s"); assert.equal(B.fmt(-5), "0s");
  assert.equal(B.since(Date.parse("2026-12-23T16:10:00Z"), Date.parse("2026-12-23T16:10:12.6Z")), 13);
  assert.equal(B.since(null, 5), null); assert.equal(B.since(Date.parse("2026-12-23T16:10:00Z"), Date.parse("2026-12-23T16:09:00Z")), 0, "clock skew: 0");
});

// CFG-1736: the send queue's "session busy" (app.js queueFresh / renderSendQ) reads the record's status the same way
test("works(status): busy only — shell (a background job), idle, waiting and none are not work", () => {
  assert.equal(B.works("busy"), true);
  for (const s of ["shell", "idle", "waiting", undefined, null, ""]) assert.equal(B.works(s), false, String(s));
});

test("the word: working for a session, thinking for a persona", () => {
  assert.equal(B.word(false), "working");
  assert.equal(B.word(true), "thinking");
});

// CFG-1756 (the user 2026-12-24 19:1x: "in the real console this is recognizable, in afos console mode it looks too similar to
// idling"): a session that waits on a Workflow ("shell" by its status, idle by its state) has its own line, label and dot.
const WAIT = { kind: "workflow", name: "nightly-sweep-1", phase: 1, phases: 2, runtime: "55m50s", label: "waiting on workflow nightly-sweep-1 · 1/2 · 55m50s" };

test("a workflow wait: its own console line, never the idle one; the fleet state's wait wins over the view's", () => {
  assert.equal(B.line({ fs: { live: true, state: "idle", wait: WAIT }, view: view({ status: "shell" }) }), "workflow");
  assert.equal(B.line({ fs: null, view: view({ status: "shell", wait: WAIT }) }), "workflow", "the view's own read");
  assert.equal(B.line({ fs: { live: true, state: "idle", wait: null }, view: view({ status: "shell", wait: WAIT }) }), "idle", "the fleet state is newer: over");
  assert.equal(B.line({ fs: { live: true, state: "working", wait: WAIT }, view: view({ status: "busy" }) }), "working", "work wins");
  assert.equal(B.line({ fs: null, view: view({ status: "shell", wait: WAIT }, { dialog: { kind: "ask" } }) }), null, "a question wins");
  assert.equal(B.line({ fs: null, view: view({ status: "shell", wait: WAIT }, { confidential: true }) }), null);
  assert.equal(B.line({ fs: null, view: view({ status: "shell" }) }), "idle", "a background shell alone: idle as before");
  assert.equal(B.on({ fs: { live: true, state: "idle", wait: WAIT }, view: view({ status: "shell" }) }), false, "not work: no working dots");
});

test("the wait's label and the send hint", () => {
  assert.deepEqual(B.wait({ fs: { live: true, state: "idle", wait: WAIT }, view: view({ status: "shell" }) }), WAIT);
  assert.equal(B.wait({ fs: null, view: view({ status: "idle" }) }), null);
  assert.equal(B.wait({ fs: null, view: view({ status: "shell", wait: { kind: "other" } }) }), null, "only a workflow");
  assert.equal(B.waitLabel(WAIT), "waiting on workflow nightly-sweep-1 · 1/2 · 55m50s");
  assert.equal(B.waitLabel({ kind: "workflow" }), "waiting on a workflow", "no label from the server: the plain words");
  assert.equal(B.WAIT_HINT, "it reads your line now; the workflow keeps running");
});

// CFG-1768 (the user 2026-12-25: "afos commands must be on same level as direct console commands"): the auto-mode classifier
// refused a call during the turn — Claude Code's console shows `bash blocked by auto mode · /permissions · Auto mode: [<reason>]`
// above the input box while the spinner runs. The server reads it off the busy session's screen (`deny`); the page shows the same
// line under the working indicator. Only while the session works: a refusal read on a turn that is over is stale.
const DENY = { kind: "autodeny", where: "turn", tool: "bash", reason: "Destructive or Unwanted Act…", detail: null, what: null,
  line: "bash blocked by auto mode · /permissions · Auto mode: [Destructive or Unwanted Act…]" };
test("the auto-mode refusal: carried while the session works, the fleet state first; its label is the console's own row", () => {
  assert.deepEqual(B.deny({ fs: { live: true, state: "working", deny: DENY }, view: view({ status: "busy" }) }), DENY);
  assert.deepEqual(B.deny({ fs: null, view: view({ status: "busy", deny: DENY }) }), DENY, "the view's own record without a fleet entry");
  assert.equal(B.deny({ fs: { live: true, state: "working", deny: DENY }, view: view({ status: "busy" }, { dialog: { kind: "ask" } }) }), null, "a question is what he sees");
  assert.equal(B.deny({ fs: { live: true, state: "idle", deny: DENY }, view: view({ status: "idle" }) }), null, "idle: a stale refusal is not shown");
  assert.equal(B.deny({ fs: { live: true, state: "working" }, view: view({ status: "busy", deny: DENY }) }), null, "the fleet state is newer and carries none");
  assert.equal(B.deny({ fs: null, view: view({ status: "busy", deny: { kind: "other" } }) }), null, "only an autodeny record");
  assert.equal(B.deny({ fs: null, view: view({ status: "busy", deny: DENY }, { confidential: true }) }), null);
  assert.equal(B.deny({}), null);
  assert.equal(B.denyLabel(DENY), DENY.line);
  assert.equal(B.denyLabel({ kind: "autodeny", tool: "Bash", reason: "Prompt Injection" }), "Bash blocked by auto mode · /permissions · Auto mode: [Prompt Injection]");
  assert.equal(B.denyLabel(null), "");
});

test("the dot: a workflow wait is its own dot, not idle; a question, an error or work wins", () => {
  assert.equal(B.dot("idle", WAIT), "workflow");
  assert.equal(B.dot("idle", null), "idle");
  for (const d of ["busy", "waiting", "error", "gpu", "restarting"]) assert.equal(B.dot(d, WAIT), d, d);
});

// CFG-1775 (a session, 2026-12-25: a turn ended with a background agent still running — Claude Code held it, "✻ Waiting for 1 background
// agent to finish"): the server's wait {kind: "agents"} labels it; the chat and console show the wait's line.
const AWAIT = { kind: "agents", count: 2, since: 1000, launched: 1000, oldest: null, label: "waiting for 2 background agents · 17m" };

// CFG-1796 (fleet-care 2026-12-27: the user's line to a project sat queued while its screen showed that wait over an EMPTY prompt): Claude Code
// takes a typed line during it, so the server sends the agents wait with status "shell" / state idle — the wait's line in place of the
// idle glyph, the hint says the line goes in now, the tab's dot the waiting ring (not the idle blink, not the busy pulse).
test("an agent wait: its own line while the session is free; label, hint and title per kind; the dot is the waiting ring", () => {
  assert.equal(B.line({ fs: { live: true, state: "idle", wait: AWAIT }, view: view({ status: "shell" }) }), "agents");
  assert.equal(B.line({ fs: null, view: view({ status: "shell", wait: AWAIT }) }), "agents", "the view's own read");
  assert.equal(B.line({ fs: { live: true, state: "working", wait: null }, view: view({ status: "shell", wait: AWAIT }) }), "working", "the fleet state is newer: a turn runs");
  assert.equal(B.line({ fs: { live: true, state: "idle", wait: null }, view: view({ status: "shell", wait: AWAIT }) }), "idle", "the fleet state is newer: the agents ended");
  assert.equal(B.line({ fs: null, view: view({ status: "shell", wait: AWAIT }, { dialog: { kind: "ask" } }) }), null, "a question wins");
  assert.equal(B.on({ fs: { live: true, state: "idle", wait: AWAIT }, view: view({ status: "shell" }) }), false, "it is NOT work: the send queue types his line");
  assert.deepEqual(B.wait({ fs: null, view: view({ status: "shell", wait: AWAIT }) }), AWAIT);
  assert.equal(B.waitLabel(AWAIT), AWAIT.label);
  assert.equal(B.waitLabel({ kind: "agents" }), "waiting for background agents", "no label from the server: the plain words");
  assert.equal(B.waitHint(AWAIT), "it reads your line now; its agents keep running");
  assert.equal(B.waitHint(WAIT), B.WAIT_HINT, "the workflow's hint as before");
  assert.ok(B.waitTitle(AWAIT).includes("as when idle") && !B.waitTitle(AWAIT).includes("outbox"), "the title says the line is taken now");
  assert.equal(B.waitHint({ kind: "other" }), "", "an unknown kind: nothing");
  assert.equal(B.dot("idle", AWAIT), "workflow", "the waiting ring, as for a workflow: free, but not idling");
  assert.equal(B.dot("busy", AWAIT), "busy");
});
