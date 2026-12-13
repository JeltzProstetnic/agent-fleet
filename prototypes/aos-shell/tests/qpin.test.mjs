// CFG-1329 (UN-130): static/qpin.js is the pure half of the pinned question card — which of the fleet's waiting questions a
// tab pins (every one but its own), which one is shown (the user's pick while it waits, else the oldest), the title line
// per kind, '1 of N', the switch row, the project's colour, and the just-answered suppression.
// node --test prototypes/aos-shell/tests/qpin.test.mjs (tests/test_qpin_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const Q = createRequire(import.meta.url)("../static/qpin.js");
const ask = (project, id, since, hue = 200) => ({ project, kind: "ask", since, hue, dialog: { kind: "ask", id, questions: [{ question: "x?", options: [{ label: "a" }] }] } });
const LIST = [ask("waity2", "toolu_w2", 100), ask("waity", "toolu_w", 200), { project: "secret", kind: "confidential", since: 300, hue: null, dialog: { kind: "confidential" } },
  { project: "stuck", kind: "console-only", since: 400, hue: 10, dialog: { kind: "console-only" } }];

test("a tab pins every waiting question but its own, in the server's oldest-first order", () => {
  assert.deepEqual(Q.queue(LIST, "cfg-agent-fleet").map((q) => q.project), ["waity2", "waity", "secret", "stuck"]);
  assert.deepEqual(Q.queue(LIST, "waity2").map((q) => q.project), ["waity", "secret", "stuck"], "its own card is in its log already — no duplicate");
  assert.deepEqual(Q.queue(null, "x"), []); assert.deepEqual(Q.queue([], "x"), []);
});

test("one at a time: the user's pick while it still waits, else the oldest; '1 of N' and the others' row", () => {
  const q = Q.queue(LIST, "cfg-agent-fleet");
  const oldest = Q.pick(q, null);
  console.log("oldest:", oldest.entry.project, Q.count(oldest), Q.others(q, oldest).join(","));
  assert.equal(oldest.entry.project, "waity2"); assert.equal(oldest.index, 0); assert.equal(oldest.n, 4);
  assert.equal(Q.count(oldest), "1 of 4"); assert.deepEqual(Q.others(q, oldest), ["waity", "secret", "stuck"]);
  const picked = Q.pick(q, "secret");
  assert.equal(picked.entry.project, "secret"); assert.equal(Q.count(picked), "3 of 4"); assert.deepEqual(Q.others(q, picked), ["waity2", "waity", "stuck"]);
  assert.equal(Q.pick(q, "gone").entry.project, "waity2", "a pick that was answered meanwhile falls back to the oldest");
  assert.equal(Q.pick([], "x"), null);
  assert.equal(Q.count(Q.pick(q.slice(0, 1), null)), "", "one waiting question carries no count");
});

test("the title names the project: '<project> asks'; a confidential session only says it waits at its console", () => {
  assert.equal(Q.title(LIST[0]), "waity2 asks");
  assert.equal(Q.title({ project: "alpha", kind: "approval" }), "alpha asks");
  assert.equal(Q.title({ project: "alpha", kind: "ask-single" }), "alpha asks");
  assert.equal(Q.title({ project: "alpha", kind: "ask-console" }), "alpha asks in its console", "CFG-1503: a question no hook holds is answered there, not here");
  assert.equal(Q.title(LIST[2]), "secret waits for you at its console");
  assert.equal(Q.title(LIST[3]), "stuck waits at a question");
});

test("the project's colour where AFOS has one: its tile's hue, lightened for text; else null (the accent)", () => {
  assert.equal(Q.colour(200), "hsl(200,70%,68%)"); assert.equal(Q.colour(0), "hsl(0,70%,68%)"); assert.equal(Q.colour(365), "hsl(5,70%,68%)");
  assert.equal(Q.colour(null), null); assert.equal(Q.colour(undefined), null);
});

test("the block's signature changes only with what is shown, so a poll that changed nothing leaves the card alone", () => {
  const q = Q.queue(LIST, "cfg-agent-fleet"), a = Q.sig(q, Q.pick(q, null)), b = Q.sig(q, Q.pick(q, null));
  assert.equal(a, b); assert.notEqual(a, Q.sig(q, Q.pick(q, "waity")));
  assert.notEqual(a, Q.sig(q.slice(1), Q.pick(q.slice(1), null)), "an answered question changes it");
  assert.equal(Q.sig([], null), "");
});

test("a question just answered from the card stays hidden until the server stops listing it", () => {
  const now = 1_000_000, done = { project: "waity", id: "toolu_w", at: now };
  assert.equal(Q.hidden(LIST[1], done, now + 100), true, "the same round");
  assert.equal(Q.hidden(LIST[1], done, now + 61000), false, "a minute later the same round is shown again: the console did not take the answer");
  assert.equal(Q.hidden({ project: "waity", kind: "console-only", dialog: { kind: "console-only" } }, done, now + 2000), true,
    "the moment after: the record still says waiting and nothing is readable — not a new question");
  assert.equal(Q.hidden({ project: "waity", kind: "console-only", dialog: { kind: "console-only" } }, done, now + 9000), false, "8 s later it is a question again");
  assert.equal(Q.hidden(ask("waity", "toolu_new", 500), done, now + 100), false, "a new round of the same session shows at once");
  assert.equal(Q.hidden(LIST[0], done, now + 100), false, "another project is untouched");
  assert.equal(Q.hidden(LIST[1], null, now), false);
});
