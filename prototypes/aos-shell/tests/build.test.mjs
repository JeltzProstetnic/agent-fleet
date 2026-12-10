// CFG-1342 (Q-1342-RELOAD, the DEV: "Show a Reload button"): static/build.js is the pure half of the update notice — which build the
// page runs (the one index.html was stamped with, else the first poll's), whether a poll's build means the server was updated,
// and the notice's words (it sits in the header, Q-1342-POS). node --test prototypes/aos-shell/tests/build.test.mjs (tests/test_build_js.py runs it in pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const B = createRequire(import.meta.url)("../static/build.js");

test("the page keeps the build it was loaded with; without a stamp it takes the first poll's", () => {
  assert.equal(B.adopt("abc", "def"), "abc");
  assert.equal(B.adopt("", "def"), "def");
  assert.equal(B.adopt("", null), "");
  assert.equal(B.adopt(undefined, undefined), "");
});

test("a different build on a poll is an update; the same, a missing or an empty one is not", () => {
  assert.equal(B.updated("abc", "def"), true);
  assert.equal(B.updated("abc", "abc"), false);
  assert.equal(B.updated("abc", undefined), false, "an old server without the field");
  assert.equal(B.updated("abc", ""), false, "a server that could not read its tree");
  assert.equal(B.updated("", "def"), false, "a page that knows no build of its own yet");
});

test("the notice says what the DEV chose, word for word", () => {
  assert.equal(B.TEXT, "AFOS was updated");
  assert.equal(B.BUTTON, "Reload");
});

test("the notice lives in the header (Q-1342-POS): the notice spot's stacking is not this module's any more", () => {
  assert.equal(B.slots, undefined);
});
