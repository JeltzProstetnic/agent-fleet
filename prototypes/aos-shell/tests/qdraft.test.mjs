// CFG-1746 (the user: "never close a question box with unsent text in it; keep a draft of typed text across a box closing"):
// static/qdraft.js is the pure half of the card-draft rescue — what a round's card holds typed and unsent (every question's text
// field, the "Chat about this" line), how it is appended to the session's input-box draft (never doubled, never sent), and the
// one note that says the question closed and where the text is. node --test prototypes/aos-shell/tests/qdraft.test.mjs
// (tests/test_qdraft_js.py runs it in pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const D = createRequire(import.meta.url)("../static/qdraft.js");
const st = (answers, extra = {}) => ({ id: "toolu_1", answers, busy: false, done: null, failed: false, ...extra });

test("unsent: every text field's words in question order, the chat line last, trimmed — nothing when nothing was typed", () => {
  assert.equal(D.unsent(st([{ picks: new Set([1]), text: "" }, { picks: new Set(), text: "  the second field  " }, { picks: new Set(), text: "third" }])), "the second field third");
  assert.equal(D.unsent(st([{ picks: new Set(), text: "a field" }], { chat: " chat about it instead " })), "a field chat about it instead");
  assert.equal(D.unsent(st([{ picks: new Set(), text: "" }], { chat: "only the chat line" })), "only the chat line");
  assert.equal(D.unsent(st([{ picks: new Set([2]), text: "   " }])), "", "picks alone are no text");
  assert.equal(D.unsent(null), "");
});

test("unsent: a round that went out (answered, declined, chatted) holds nothing to rescue", () => {
  for (const done of ["answered", "declined", "chat"]) assert.equal(D.unsent(st([{ picks: new Set(), text: "typed" }], { done })), "");
});

test("merge: into an empty draft as it is; appended to a draft with one space; never doubled; an empty text changes nothing", () => {
  assert.equal(D.merge("", "typed into the card"), "typed into the card");
  assert.equal(D.merge("   ", "typed into the card"), "typed into the card");
  assert.equal(D.merge("keep this draft", "typed into the card"), "keep this draft typed into the card");
  assert.equal(D.merge("keep this draft  ", "typed into the card"), "keep this draft typed into the card", "no double space");
  assert.equal(D.merge("keep this draft typed into the card", "typed into the card"), "keep this draft typed into the card", "a second rescue of the same text");
  assert.equal(D.merge("keep this draft", "  "), "keep this draft");
  assert.equal(D.merge(undefined, "x"), "x");
});

test("note: says the question closed, why, where the text is, and that nothing was sent", () => {
  const here = D.note("waity", false, true), there = D.note("waity", false, false), failed = D.note("waity", true, true);
  assert.match(here, /^waity's question closed/);
  assert.match(here, /in the input box below/);
  assert.match(there, /in waity's input box/);
  assert.match(failed, /before your answer got through/);
  assert.doesNotMatch(here, /answer got through/);
  for (const n of [here, there, failed]) assert.match(n, /nothing was sent/);
});
