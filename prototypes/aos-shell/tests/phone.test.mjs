// CFG-1310 (UN-126 — the DEV: "on mobile phones i want afos to show only the main chat widget and the relevant top bar elements, not
// the other widgets and not the bottom bar"): static/phone.js is the pure half — whether this viewport is a phone. The one
// answer comes from the viewport, never from touch alone (a touch laptop or the G9 with a touch layer is a desk): the width
// breakpoint, a sideways phone by its short height plus a coarse pointer, and the ?mobile=1 / ?mobile=0 override for testing
// (or a wrong guess). node --test prototypes/aos-shell/tests/phone.test.mjs (tests/test_phone_js.py runs it in the suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const Phone = createRequire(import.meta.url)("../static/phone.js");

test("the breakpoint is 820 px: a phone in portrait and a tablet in portrait are phones, a laptop or the G9 is a desk", () => {
  assert.equal(Phone.BREAK, 820);
  assert.equal(Phone.detect({ width: 412, height: 915 }), true);      // Pixel 8a portrait
  assert.equal(Phone.detect({ width: 820, height: 1180 }), true);     // an iPad in portrait, at the line
  assert.equal(Phone.detect({ width: 821, height: 1180 }), false);
  assert.equal(Phone.detect({ width: 1280, height: 800 }), false);    // a laptop
  assert.equal(Phone.detect({ width: 5120, height: 1440 }), false);   // the G9
});

test("touch alone is never enough: a wide touch screen is a desk", () => {
  assert.equal(Phone.detect({ width: 1366, height: 768, coarse: true }), false);
  assert.equal(Phone.detect({ width: 2560, height: 1440, coarse: true }), false);
});

test("a phone turned sideways is still a phone: a short viewport with a coarse pointer — a short desk window without one is not", () => {
  assert.equal(Phone.detect({ width: 915, height: 412, coarse: true }), true);
  assert.equal(Phone.detect({ width: 915, height: 412, coarse: false }), false);
  assert.equal(Phone.detect({ width: 915, height: 412 }), false);
  assert.equal(Phone.detect({ width: 1366, height: 520, coarse: true }), true);    // the line
  assert.equal(Phone.detect({ width: 1366, height: 521, coarse: true }), false);
});

test("?mobile=1 forces the phone layout on any desk, ?mobile=0 forces the desk on any phone; anything else is ignored", () => {
  assert.equal(Phone.detect({ width: 2560, height: 1200, search: "?mobile=1" }), true);
  assert.equal(Phone.detect({ width: 412, height: 915, search: "?mobile=0" }), false);
  assert.equal(Phone.detect({ width: 412, height: 915, search: "?mobile=yes" }), true);
  assert.equal(Phone.detect({ width: 2560, height: 1200, search: "?x=1&mobile=1&y=2" }), true);
  assert.equal(Phone.detect({ width: 2560, height: 1200, search: "" }), false);
});

test("no numbers at all: a desk (nothing hides by accident)", () => {
  assert.equal(Phone.detect({}), false);
  assert.equal(Phone.detect(), false);
  assert.equal(Phone.detect({ width: NaN, height: NaN, coarse: true }), false);
});

test("the keyboard: only the height changed on a phone — the desk is not redrawn for that", () => {
  assert.equal(Phone.keyboardOnly({ w: 412, h: 915 }, { w: 412, h: 480 }, true), true);
  assert.equal(Phone.keyboardOnly({ w: 412, h: 480 }, { w: 412, h: 915 }, true), true);
  assert.equal(Phone.keyboardOnly({ w: 412, h: 915 }, { w: 915, h: 412 }, true), false);   // a turn: redraw
  assert.equal(Phone.keyboardOnly({ w: 1280, h: 800 }, { w: 1280, h: 600 }, false), false); // a desk window: as before
  assert.equal(Phone.keyboardOnly(null, { w: 412, h: 480 }, true), false);
});
