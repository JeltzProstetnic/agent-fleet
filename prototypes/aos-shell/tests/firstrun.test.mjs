// CFG-1327 S2 (UN-091): static/firstrun.js is the pure half of the first run — whether the page is in it, whether it must ask
// the server again (it waits for the Coordinator's session or for the fleet's own setup), what each step's card says and
// offers, the widgets unticked in the desk proposal, and when the step moved. The server's view comes from aos/firstrun.py
// (GET /api/firstrun, /api/state's `firstrun`). node --test prototypes/aos-shell/tests/firstrun.test.mjs
// (tests/test_firstrun_js.py runs it in the suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const FirstRun = createRequire(import.meta.url)("../static/firstrun.js");
const view = (step, more = {}) => ({ active: true, step, live: false, technical: "pending", sources: [], desk: [], ...more });

test("the page is in the first run while the server says so, and only then", () => {
  assert.equal(FirstRun.on({ first_run: true, firstrun: view("coordinator") }), true);
  assert.equal(FirstRun.on({ first_run: false, firstrun: { active: false } }), false);
  assert.equal(FirstRun.on({ first_run: true, firstrun: { active: false } }), false, "every step behind: the desk");
  assert.equal(FirstRun.on({ first_run: true }), false, "an older server without the first run: the desk, never a blank page");
  assert.equal(FirstRun.on(null), false);
});

test("it asks again while it waits for the session or the fleet's setup — not while the user answers", () => {
  assert.equal(FirstRun.waits(view("coordinator")), true);
  assert.equal(FirstRun.waits(view("technical")), true);
  assert.equal(FirstRun.waits(view("read")), false);
  assert.equal(FirstRun.waits(view("desk")), false);
  assert.equal(FirstRun.waits({ active: false }), false);
  assert.equal(FirstRun.POLL_MS, 4000);
});

test("the step moved: the page draws the full state again", () => {
  assert.equal(FirstRun.moved(view("coordinator"), view("technical")), true);
  assert.equal(FirstRun.moved(view("technical"), view("technical", { live: true })), true, "the session came up meanwhile");
  assert.equal(FirstRun.moved(view("technical"), view("technical")), false);
  assert.equal(FirstRun.moved(view("desk"), { active: false }), true);
  assert.equal(FirstRun.moved(null, view("read")), true);
});

test("the Coordinator's card: start it, or go on without it", () => {
  const c = FirstRun.card(view("coordinator"), "Coordinator");
  assert.match(c.title, /Coordinator/);
  assert.match(c.lead, /chat/);
  assert.deepEqual(c.actions.map((a) => a.id), ["start", "skip"]);
  assert.equal(c.actions[0].label, "Start the Coordinator");
  assert.equal(c.actions[0].kind, "solid");
  // a name the user gave the Coordinator is what the card says
  assert.match(FirstRun.card(view("coordinator"), "Ada").lead, /Ada/);
});

test("the technical part runs in the chat below and moves on by itself", () => {
  const c = FirstRun.card(view("technical", { live: true }), "Coordinator");
  assert.match(c.title, /setting up|Setting up/);
  assert.match(c.lead, /below/);
  assert.deepEqual(c.actions.map((a) => a.id), ["skip"]);
  // the session is not running (the step was skipped, or it ended): the card says where to start it
  assert.match(FirstRun.card(view("technical", { live: false }), "Coordinator").lead, /Start it/);
});

test("what may I read: the sources the server found, or that there are none yet", () => {
  const c = FirstRun.card(view("read", { sources: [{ id: "profile" }] }), "Coordinator");
  assert.match(c.title, /read/);
  assert.deepEqual(c.actions.map((a) => a.id), ["read"]);
  assert.match(FirstRun.card(view("read"), "Coordinator").lead, /[Nn]othing/);
});

test("the desk proposal and the priorities: carved by use", () => {
  const c = FirstRun.card(view("desk"), "Coordinator");
  assert.match(c.title, /desk/);
  assert.match(c.advice, /little by little/);
  assert.match(c.advice, /real work/);
  // Q-1327-12: one desktop to start with; separate ones when work and private mix (UN-091: make the user aware of desktops)
  assert.match(c.desktops, /desktop/);
  assert.match(c.desktops, /mix/);
  assert.deepEqual(c.actions.map((a) => a.id), ["desk"]);
  assert.equal(c.actions[0].kind, "solid");
});

// CFG-1444: a tester learns here how to load the two browser extensions — in Chrome, or in Edge where a corporate device's
// policy removed Chrome. Optional: nothing to tick or skip, the desk step goes on as before
test("the desk step tells how to load AFOS's two browser extensions — optional, in Chrome or in Edge", () => {
  const c = FirstRun.card(view("desk"), "Coordinator"), x = c.extensions;
  assert.match(x.title, /[Oo]ptional/);
  assert.match(x.title, /Chrome/);
  assert.match(x.title, /Edge/);
  const all = x.steps.join("\n");
  for (const w of ["afos-hands", "afos-frames", "prototypes/aos-shell/extension", "C:\\AFOS", "chrome://extensions", "edge://extensions",
    "Developer mode", "Load unpacked", "pairing token", "tools/hands.py pair"]) assert.ok(all.includes(w), `the steps name ${w}: ${all}`);
  assert.ok(x.steps.length <= 4, "kept short");
  assert.deepEqual(c.actions.map((a) => a.id), ["desk"], "nothing to do to go on: it is optional");
  for (const s of ["coordinator", "technical", "read"]) assert.equal(FirstRun.card(view(s), "Coordinator").extensions, undefined, s);
});

test("the unticked widgets are the ones to hide — never one the proposal does not hold", () => {
  const desk = [{ key: "projects" }, { key: "next" }, { key: "people" }, { key: "topics" }, { key: "entertainment" }];
  assert.deepEqual(FirstRun.hideList(desk, new Set(["projects", "next", "people", "topics"])), ["entertainment"]);
  assert.deepEqual(FirstRun.hideList(desk, new Set(desk.map((w) => w.key))), []);
  assert.deepEqual(FirstRun.hideList(desk, new Set(["chat"])), ["projects", "next", "people", "topics", "entertainment"]);
  assert.deepEqual(FirstRun.hideList([], new Set()), []);
});

test("the steps' dots: done, skipped, now and next as the server says", () => {
  const steps = [{ id: "coordinator", state: "done" }, { id: "technical", state: "skipped" }, { id: "read", state: "now" }, { id: "desk", state: "next" }];
  assert.deepEqual(FirstRun.dots(steps), ["done", "skipped", "now", "next"]);
  assert.deepEqual(FirstRun.dots(undefined), []);
});
