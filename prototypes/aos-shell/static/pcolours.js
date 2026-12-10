"use strict";
// Each persona's chat colours (CFG-1396). The DEV 2026-12-09: "i want configurable chat colors per persona and (later, p3) per
// real person. <the companion> goes dark pink like the <companion> persona lable in the statusline …", then "<the local
// coordinator> gets black on white background, we need background color also configurable per persona and person". His answers: a reply's name label and text
// carry her text colour; her background colour, where one is set, is her reply's bubble; one setting, in Settings › Personas
// and in her ▾; a persona without a colour keeps today's look. The pure half: whose reply an entry is (a session reply opens
// with her bold name, as aos/pstate.py reads it), the stylesheet that colours every reply of hers at once (one rule per persona
// on [data-pc="<key>"], read by style.css), what a swatch shows and what its change means. The colours themselves are the
// server's (aos/chatcolours.py, /api/state `chat_colours`). No DOM; loaded as a classic script (global `PColours`) and
// required by node for tests/pcolours.test.mjs.
const PColours = (() => {
  const BOLD = /^\s*\*\*([^*\n]{1,40}?)\*\*/;   // aos/pstate.py _BOLD: "**Companion** — …"
  const KEY = /^[a-z0-9][a-z0-9-]{0,39}$/;      // aos/chatcolours.py _KEY: safe inside a CSS attribute selector
  const FIELDS = ["text", "bg"];
  const THEME = { text: "#e8ecf2", bg: "#1c2330" };   // a reply today: var(--ink) on var(--bg2)
  const hex = (v) => (typeof v === "string" && /^#[0-9a-f]{6}$/i.test(v) ? v.toLowerCase() : null);
  function speaker(text, view) {   // the persona key of a session reply that opens with her bold name, else null
    const m = typeof text === "string" ? BOLD.exec(text) : null;
    return (m && view?.speakers?.[m[1].trim().toLowerCase()]) || null;
  }
  function rgb(h) { const n = parseInt(h.slice(1), 16); return [n >> 16, (n >> 8) & 255, n & 255]; }
  function luminance(h) {
    const [r, g, b] = rgb(h).map((c) => { c /= 255; return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; });
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
  }
  function contrast(a, b) { const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x); return (hi + 0.05) / (lo + 0.05); }
  const rgba = (h, a) => `rgba(${rgb(h).join(", ")}, ${a})`;
  function rule(key, p) {   // one persona's variables; a bubble of her own also gets her code, table lines and links
    const text = hex(p.text), bg = hex(p.bg), vars = [];
    if (text) vars.push(`--pc-text: ${text};`);
    if (bg) {
      const ink = text || THEME.text;
      vars.push(`--pc-bg: ${bg};`, `--pc-code: ${rgba(ink, 0.1)};`, `--pc-rule: ${rgba(ink, 0.25)};`, `--pc-link: ${ink};`, `--pc-muted: ${ink};`);
    }
    return vars.length ? `[data-pc="${key}"] { ${vars.join(" ")} }` : "";
  }
  function css(view) {   // the stylesheet: one rule per persona with colours; none for a persona that draws as today
    const ps = view?.personas || {};
    return Object.entries(ps).filter(([k, p]) => KEY.test(k) && p && typeof p === "object").map(([k, p]) => rule(k, p)).filter(Boolean).join("\n");
  }
  function swatch(view, key, field) {   // what the swatch shows: her colour now, else today's
    return hex(view?.personas?.[key]?.[field]) || (view?.theme && hex(view.theme[field])) || THEME[field];
  }
  function change(key, field, value) {   // a swatch's value → the POST body, or null when it is no colour
    const h = hex(value);
    return KEY.test(key || "") && FIELDS.includes(field) && h ? { persona: key, [field]: h } : null;
  }
  function preview(view, key, body) {   // the colours while a swatch moves (or after reset): a new view, the stored one untouched
    const p = view?.personas?.[key];
    if (!p) return view;
    const next = body.reset ? { ...p, text: p.default?.text ?? null, bg: p.default?.bg ?? null, custom: false } : { ...p, ...body };
    return { ...view, personas: { ...view.personas, [key]: next } };
  }
  const rows = (view) => Object.entries(view?.personas || {}).map(([key, p]) => ({ key, name: p.name, role: p.role, custom: !!p.custom }));
  return { THEME, hex, speaker, contrast, css, swatch, change, preview, rows };
})();
if (typeof module !== "undefined") module.exports = PColours;
