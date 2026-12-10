// CFG-1324 (UN-129 — the DEV: "i need font size IN the console to be the size of the font in the textbox i am writing into and some
// controls/settings like colors, font sizes, background opacity and color"): static/conprefs.js is the pure half — what the
// console's look is from the server's console settings (GET /api/console, aos/console.py): the CSS variables the .console
// element gets, the values the controls show, what a change means.
// node --test prototypes/aos-shell/tests/conprefs.test.mjs (tests/test_conprefs_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const C = createRequire(import.meta.url)("../static/conprefs.js");
const THEME = { user: "#e8ecf2", assistant: "#c9d3e2", tool: "#6fc3c9", result: "#7c879a", bg: "#0a0c10", opacity: 1 };
const none = (o = {}) => ({ size: null, user: null, assistant: null, tool: null, result: null, bg: null, opacity: null, theme: THEME, ...o });

test("the theme untouched: no text size of its own (the input box's), the theme's colours, an opaque theme background", () => {
  const v = C.vars(none());
  console.log("vars(theme):", JSON.stringify(v));
  assert.equal(v["--con-size"], null, "no size: the console inherits the input box's");
  assert.deepEqual([v["--con-user"], v["--con-assistant"], v["--con-tool"], v["--con-result"]], [THEME.user, THEME.assistant, THEME.tool, THEME.result]);
  assert.equal(v["--con-bg"], "rgba(10, 12, 16, 1)");
  assert.equal(C.isTheme(none()), true);
});

test("each setting applies on its own: a size in px, a colour per line kind, the background with its opacity", () => {
  const v = C.vars(none({ size: 18, user: "#ff8800", tool: "#00ff00", bg: "#000000", opacity: 0.4 }));
  console.log("vars(custom):", JSON.stringify(v));
  assert.equal(v["--con-size"], "18px");
  assert.equal(v["--con-user"], "#ff8800"); assert.equal(v["--con-tool"], "#00ff00");
  assert.equal(v["--con-assistant"], THEME.assistant, "an unset kind keeps the theme's colour");
  assert.equal(v["--con-bg"], "rgba(0, 0, 0, 0.4)");
  assert.equal(C.vars(none({ opacity: 0 }))["--con-bg"], "rgba(10, 12, 16, 0)", "opacity alone: the theme's background, see-through");
  assert.equal(C.vars(none({ size: 12.5 }))["--con-size"], "12.5px");
  assert.equal(C.isTheme(none({ opacity: 0.9 })), false);
});

test("what the controls show: the theme's value where nothing is set, the input box's size as the default size", () => {
  const e = C.effective(none(), 16);
  console.log("effective(theme, 16):", JSON.stringify(e));
  assert.deepEqual(e, { size: 16, sizeIsDefault: true, user: THEME.user, assistant: THEME.assistant, tool: THEME.tool, result: THEME.result, bg: THEME.bg, opacity: 1 });
  const f = C.effective(none({ size: 20, bg: "#101820", opacity: 0.5 }), 16);
  assert.equal(f.size, 20); assert.equal(f.sizeIsDefault, false); assert.equal(f.bg, "#101820"); assert.equal(f.opacity, 0.5);
  assert.equal(C.sizeNote(none(), 16), "same as the input box (16 px)");
  assert.equal(C.sizeNote(none({ size: 20 }), 16), "the input box has 16 px");
});

test("a change from a control becomes the body of POST /api/console: clamped sizes, normalised colours, an opacity in 0..1", () => {
  assert.deepEqual(C.change("size", "20"), { size: 20 });
  assert.deepEqual(C.change("size", "4"), { size: 8 }, "below the smallest readable size: the smallest");
  assert.deepEqual(C.change("size", "99"), { size: 40 });
  assert.deepEqual(C.change("size", "12.5"), { size: 12.5 });
  assert.deepEqual(C.change("size", ""), { size: null }, "emptied: back to the input box's size");
  assert.deepEqual(C.change("size", "abc"), null, "not a number: no change");
  assert.deepEqual(C.change("user", "#FFAA00"), { user: "#ffaa00" });
  assert.deepEqual(C.change("bg", "#101820"), { bg: "#101820" });
  assert.deepEqual(C.change("opacity", "55"), { opacity: 0.55 }, "the slider runs 0..100 %");
  assert.deepEqual(C.change("opacity", "100"), { opacity: 1 });
  assert.deepEqual(C.change("status", "#000000"), null, "the status line is the theme's");
  assert.deepEqual(C.step(16, +1), 17); assert.deepEqual(C.step(8, -1), 8); assert.deepEqual(C.step(12.5, +1), 13.5);
});

// CFG-1362 (the DEV 2026-12-08: "font size settings in console view should be stored per machine, not global"): each device keeps
// its own settings (the page stores them in localStorage); a device without its own starts from the server's console.json —
// the value kept before CFG-1362 — once, and keeps that copy from then on.
const KEPT = { size: 18, user: "#ff8800", assistant: null, tool: null, result: null, bg: "#101820", opacity: 0.4 };
const EMPTY = { size: null, user: null, assistant: null, tool: null, result: null, bg: null, opacity: null };

test("a device's settings: its own when it has them, else the server's as its starting point (to be kept on the device)", () => {
  const server = { ...KEPT, theme: THEME, custom: true };
  const first = C.device(null, server);
  console.log("device(none, server):", JSON.stringify(first));
  assert.deepEqual(first, { prefs: KEPT, migrate: true }, "no value on the device: the server's, without its theme and flags");
  const own = { ...EMPTY, size: 22 };
  assert.deepEqual(C.device(JSON.stringify(own), server), { prefs: own, migrate: false }, "the device's own wins over the server's");
  assert.deepEqual(C.device(JSON.stringify(EMPTY), server), { prefs: EMPTY, migrate: false }, "a device reset to the theme stays reset");
  assert.deepEqual(C.device("not json", server), { prefs: KEPT, migrate: true }, "an unreadable device value: the server's again");
  assert.deepEqual(C.device("[1, 2]", server), { prefs: KEPT, migrate: true });
  assert.deepEqual(C.device(null, null), { prefs: null, migrate: false }, "the state not loaded yet: nothing to keep");
  assert.deepEqual(C.device(null, { size: null, user: null }), { prefs: EMPTY, migrate: true }, "a server with nothing set: the theme, kept");
});

test("a device's stored value is cleaned as the server cleans a body: out-of-range and unknown values are dropped", () => {
  const raw = JSON.stringify({ size: 99, user: "#FFAA00", tool: "red", bg: "#000000", opacity: 3, theme: { user: "#000000" }, extra: 1 });
  assert.deepEqual(C.device(raw, null).prefs, { ...EMPTY, user: "#ffaa00", bg: "#000000" });
  assert.deepEqual(C.clean({ size: 12.5, opacity: 0.55 }), { ...EMPTY, size: 12.5, opacity: 0.55 });
  assert.deepEqual(C.clean(null), EMPTY);
});

test("a control's change applied to the device's settings: merged, a null back to the theme's, reset clears all", () => {
  assert.deepEqual(C.apply(KEPT, { size: 22 }), { ...KEPT, size: 22 });
  assert.deepEqual(C.apply(KEPT, { user: null, opacity: 1 }), { ...KEPT, user: null, opacity: 1 });
  assert.deepEqual(C.apply(null, { tool: "#00ff00" }), { ...EMPTY, tool: "#00ff00" }, "nothing kept yet: the change alone");
  assert.deepEqual(C.apply({ ...KEPT, theme: THEME }, { size: null }), { ...KEPT, size: null }, "the theme is the server's, never kept");
  assert.deepEqual(C.apply(KEPT, { reset: true }), EMPTY);
  assert.equal(C.apply(KEPT, { size: 99 }), null, "a value the server would refuse: refused");
  assert.equal(C.apply(KEPT, { status: "#000000" }), null, "an unknown setting: refused");
  assert.equal(C.apply(KEPT, null), null);
  for (const [k, v] of [["size", "20"], ["user", "#FFAA00"], ["opacity", "55"], ["size", ""]]) {
    assert.notEqual(C.apply(KEPT, C.change(k, v)), null, `every control's change applies: ${k}=${v}`);
  }
});

test("the server's theme is the fallback when the state carries none (an old server)", () => {
  const v = C.vars({ size: null, user: null, assistant: null, tool: null, result: null, bg: null, opacity: null });
  assert.equal(v["--con-user"], THEME.user); assert.equal(v["--con-bg"], "rgba(10, 12, 16, 1)");
  assert.equal(C.vars(null)["--con-size"], null, "no settings at all: the theme");
  assert.deepEqual(Object.keys(C.KINDS), ["user", "assistant", "tool", "result"]);
  assert.equal(C.KINDS.user, "Your lines"); assert.equal(C.KINDS.tool, "Tool calls");
});
