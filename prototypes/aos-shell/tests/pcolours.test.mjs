// CFG-1396 (the DEV 2026-12-09: "i want configurable chat colors per persona … <the companion> goes dark pink like <her> persona
// label in the statusline …", then "<a sub-persona> gets black on white background, we need background color also configurable
// per persona and person"): static/pcolours.js is the pure half — whose reply an entry is, the stylesheet that colours every
// reply of a persona at once, what a swatch shows, what a swatch's change means, the colours while a swatch moves.
// node --test prototypes/aos-shell/tests/pcolours.test.mjs (tests/test_pcolours_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const P = createRequire(import.meta.url)("../static/pcolours.js");
const THEME = { text: "#e8ecf2", bg: "#1c2330" };
const one = (name, text, bg, custom = false, dflt = { text, bg }) => ({ name, role: "r", text, bg, default: dflt, custom });
// a sub-persona ("coordinator-local": the Coordinator on a local model) with a light bubble of its own
const view = () => ({
  theme: THEME, people: {},
  personas: { coordinator: one("Coordinator", "#f9f1a5", null), "coordinator-local": one("Coordinator", "#000000", "#ffffff"),
    companion: one("Companion", "#ff00e1", null), coder: one("Hans", "#bd8c62", null), scout: one("Scout", null, null) },
  speakers: { coordinator: "coordinator", companion: "companion", hans: "coder", scout: "scout" },
});

test("a session reply is the persona's whose bold name it opens with — the names the user gave them, any case; else nobody's", () => {
  const v = view();
  assert.equal(P.speaker("**Companion** — then rest a while.", v), "companion");
  assert.equal(P.speaker("  **HANS** — built it", v), "coder", "the user's name for the coder, any case, leading blanks");
  assert.equal(P.speaker("**Coordinator** — planned.", v), "coordinator", "the Coordinator — never the sub-persona, which is no session's voice");
  assert.equal(P.speaker("**Note:** nothing", v), null, "a bold word that is no persona");
  assert.equal(P.speaker("Companion says **Coordinator** is right", v), null, "only the name the reply opens with");
  assert.equal(P.speaker("plain reply", v), null);
  assert.equal(P.speaker("**Companion** hi", null), null, "no colours loaded yet");
  assert.equal(P.speaker(undefined, v), null);
});

test("the stylesheet: a text colour per persona, a background only where one is set, and the inside of a light bubble readable", () => {
  const css = P.css(view());
  console.log(css);
  assert.match(css, /\[data-pc="companion"\]\s*\{\s*--pc-text:\s*#ff00e1;\s*\}/);
  assert.match(css, /\[data-pc="coordinator"\]\s*\{\s*--pc-text:\s*#f9f1a5;\s*\}/);
  assert.match(css, /\[data-pc="coordinator-local"\]\s*\{[^}]*--pc-text:\s*#000000;[^}]*--pc-bg:\s*#ffffff;/);
  const local = css.match(/\[data-pc="coordinator-local"\]\s*\{([^}]*)\}/)[1];
  for (const v of ["--pc-code", "--pc-rule", "--pc-link", "--pc-muted"]) assert.ok(local.includes(v), `${v}: code, table lines and links follow her bubble`);
  assert.ok(!/data-pc="scout"/.test(css), "a persona without colours draws as today: no rule at all");
  assert.ok(!/--pc-bg/.test(css.match(/\[data-pc="companion"\]\s*\{([^}]*)\}/)[1]), "her bubble stays today's");
});

test("the stylesheet takes only well-formed keys and colours — nothing of a broken store reaches the page", () => {
  const v = view();
  v.personas['x"] body{color:red} ['] = one("X", "#123456", null);
  v.personas.companion = one("Companion", "red;}", null);
  const css = P.css(v);
  assert.ok(!css.includes("body") && !css.includes("red;"), css);
  assert.equal(P.css(null), "", "no colours loaded: no rules");
});

test("what a swatch shows: her colour now, else today's look", () => {
  const v = view();
  assert.equal(P.swatch(v, "companion", "text"), "#ff00e1");
  assert.equal(P.swatch(v, "companion", "bg"), THEME.bg, "no background of her own: today's bubble");
  assert.equal(P.swatch(v, "coordinator-local", "bg"), "#ffffff");
  assert.equal(P.swatch(v, "scout", "text"), THEME.text);
  assert.equal(P.swatch(null, "companion", "text"), THEME.text, "before the state arrived: the theme");
});

test("a swatch's change → the POST body, or null when it is no colour", () => {
  assert.deepEqual(P.change("companion", "text", "#AA0088"), { persona: "companion", text: "#aa0088" });
  assert.deepEqual(P.change("companion", "bg", "#101010"), { persona: "companion", bg: "#101010" });
  assert.equal(P.change("companion", "bg", "red"), null);
  assert.equal(P.change("companion", "size", "#101010"), null);
  assert.equal(P.change("", "text", "#101010"), null);
});

test("while a swatch moves: the colours with that one changed, the stored view untouched; reset is her defaults", () => {
  const v = view(), p = P.preview(v, "companion", { text: "#00ff00" });
  assert.equal(p.personas.companion.text, "#00ff00");
  assert.equal(v.personas.companion.text, "#ff00e1", "the stored view is not changed");
  assert.equal(p.personas.coordinator.text, "#f9f1a5");
  const b = P.preview(v, "coder", { bg: "#ffffff" });
  assert.equal(b.personas.coder.bg, "#ffffff");
  assert.match(P.css(b), /\[data-pc="coder"\]\s*\{[^}]*--pc-bg:\s*#ffffff;/);
  const set = { ...v, personas: { ...v.personas, companion: one("Companion", "#111111", "#eeeeee", true, { text: "#ff00e1", bg: null }) } };
  const r = P.preview(set, "companion", { reset: true });
  assert.deepEqual([r.personas.companion.text, r.personas.companion.bg, r.personas.companion.custom], ["#ff00e1", null, false]);
  assert.equal(P.preview(v, "nobody", { text: "#000000" }), v, "an unknown persona: unchanged");
});

test("the rows Settings › Personas draws: every persona in the team's order, with whether anything is set", () => {
  const rows = P.rows(view());
  assert.deepEqual(rows.map((r) => [r.key, r.name]), [["coordinator", "Coordinator"], ["coordinator-local", "Coordinator"], ["companion", "Companion"],
    ["coder", "Hans"], ["scout", "Scout"]]);
  assert.equal(rows[0].custom, false);
  assert.deepEqual(P.rows(null), []);
});

test("contrast is WCAG's ratio — the hint a pick shows", () => {
  assert.equal(Math.round(P.contrast("#000000", "#ffffff") * 100) / 100, 21);
  assert.equal(Math.round(P.contrast("#767676", "#ffffff") * 100) / 100, 4.54);
  assert.equal(P.contrast("#e8ecf2", "#1c2330"), P.contrast("#1c2330", "#e8ecf2"));
});
