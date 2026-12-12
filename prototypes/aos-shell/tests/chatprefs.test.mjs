// CFG-1357 (the user 2026-12-11: "the noprmal chat view is still missing its settings menu"; Q-1324-BUILDER 2026-12-08: "1 plus
// settings for chat window Styling later."): static/chatprefs.js is the pure half of the chat view's look, as conprefs.js is the
// console's (CFG-1324) — kept on each device (CFG-1362's rule): the CSS variables a chat log gets, what the controls show, what a
// control's change means and does to the settings.
// node --test prototypes/aos-shell/tests/chatprefs.test.mjs (tests/test_chatprefs_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const C = createRequire(import.meta.url)("../static/chatprefs.js");
const EMPTY = { size: null, me: null, meBg: null, ai: null, aiBg: null, bg: null, opacity: null };

test("untouched it is today's chat: 14 px text, the theme's bubbles, no background of its own", () => {
  assert.deepEqual(C.THEME, { size: 14, me: "#e8ecf2", meBg: "#2b3a52", ai: "#e8ecf2", aiBg: "#1c2330", bg: "#0e1116", opacity: 0 });
  const v = C.vars(null);
  console.log("vars(theme):", JSON.stringify(v));
  assert.deepEqual(v, { "--chat-size": null, "--chat-me": null, "--chat-me-bg": null, "--chat-ai": null, "--chat-ai-bg": null, "--chat-bg": null },
    "nothing set: every variable removed, the stylesheet's own look");
  assert.equal(C.isTheme(null), true);
  assert.equal(C.isTheme(EMPTY), true);
});

test("each setting applies on its own: the text size, his bubbles, the replies' bubbles, the background with its opacity", () => {
  const v = C.vars({ ...EMPTY, size: 17, me: "#000000", meBg: "#ffd166", aiBg: "#ffffff", bg: "#102030", opacity: 0.5 });
  console.log("vars(custom):", JSON.stringify(v));
  assert.equal(v["--chat-size"], "17px");
  assert.equal(v["--chat-me"], "#000000"); assert.equal(v["--chat-me-bg"], "#ffd166");
  assert.equal(v["--chat-ai"], null, "an unset colour stays the stylesheet's");
  assert.equal(v["--chat-ai-bg"], "#ffffff");
  assert.equal(v["--chat-bg"], "rgba(16, 32, 48, 0.5)");
  assert.equal(C.vars({ ...EMPTY, opacity: 0.3 })["--chat-bg"], "rgba(14, 17, 22, 0.3)", "opacity alone: the theme's background colour");
  assert.equal(C.vars({ ...EMPTY, bg: "#102030" })["--chat-bg"], "rgba(16, 32, 48, 1)", "a colour alone: shown, opaque");
  assert.equal(C.isTheme({ ...EMPTY, aiBg: "#ffffff" }), false);
});

test("what the controls show: the set value, else the theme's", () => {
  assert.deepEqual(C.effective(null), { ...C.THEME, sizeIsDefault: true });
  const e = C.effective({ ...EMPTY, size: 20, meBg: "#112233", opacity: 0.25 });
  assert.equal(e.size, 20); assert.equal(e.sizeIsDefault, false); assert.equal(e.meBg, "#112233"); assert.equal(e.me, C.THEME.me); assert.equal(e.opacity, 0.25);
  assert.equal(C.sizeNote(null), "the chat's own size (14 px)");
  assert.equal(C.sizeNote({ ...EMPTY, size: 18 }), "set here — the chat's own is 14 px");
});

test("a control's change: sizes clamped to half px, colours only as #rrggbb, opacity in percent; a background colour shows itself", () => {
  assert.deepEqual(C.change("size", "18.26"), { size: 18.5 });
  assert.deepEqual(C.change("size", "3"), { size: C.SIZE.min });
  assert.deepEqual(C.change("size", ""), { size: null }, "emptied: the chat's own size again");
  assert.equal(C.change("size", "big"), null);
  assert.deepEqual(C.change("meBg", "#ABCDEF"), { meBg: "#abcdef" });
  assert.equal(C.change("meBg", "red"), null);
  assert.deepEqual(C.change("opacity", "40"), { opacity: 0.4 });
  assert.equal(C.change("nope", "#000000"), null);
  // a background colour picked while the background is see-through (the theme's 0 %) would show nothing: it comes in opaque
  assert.deepEqual(C.change("bg", "#203040", null), { bg: "#203040", opacity: 1 });
  assert.deepEqual(C.change("bg", "#203040", { ...EMPTY, opacity: 0.6 }), { bg: "#203040" }, "an opacity of his own stays");
  assert.equal(C.step(14, 1), 15);
  assert.equal(C.step(C.SIZE.max, 1), C.SIZE.max);
});

test("the device keeps its own (CFG-1362's rule): a change applied, a reset, junk refused, a stored value read back cleanly", () => {
  const a = C.apply(null, { size: 16 });
  assert.deepEqual(a, { ...EMPTY, size: 16 });
  const b = C.apply(a, { aiBg: "#ffffff", ai: "#111111" });
  assert.deepEqual(b, { ...EMPTY, size: 16, aiBg: "#ffffff", ai: "#111111" });
  assert.deepEqual(C.apply(b, { ai: null }), { ...EMPTY, size: 16, aiBg: "#ffffff" }, "null: back to the theme's");
  assert.deepEqual(C.apply(b, { reset: true }), EMPTY);
  assert.equal(C.apply(b, { reset: true, size: 3 }), null);
  assert.equal(C.apply(b, { size: 99 }), null, "out of range: refused");
  assert.equal(C.apply(b, { colour: "#000000" }), null, "an unknown setting: refused");
  assert.equal(C.apply(b, {}), null);
  assert.deepEqual(C.read(JSON.stringify({ size: 15, me: "#ABCDEF", junk: 1, opacity: 7 })), { ...EMPTY, size: 15, me: "#abcdef" });
  assert.equal(C.read(null), null);
  assert.equal(C.read("{not json"), null);
});
