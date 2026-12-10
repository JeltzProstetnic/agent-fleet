"use strict";
// The console view's look (CFG-1324, UN-129 — the DEV: "i need font size IN the console to be the size of the font in the textbox
// i am writing into and some controls/settings like colors, font sizes, background opacity and color"). The pure half: from
// the console settings — this device's since CFG-1362, first taken from the server's (/api/state `console`; aos/console.py)
// — the CSS variables the .console element gets, what the controls show, what a control's change means and does to the
// settings. No DOM; loaded as a classic script (global `ConPrefs`) and required by node for tests/conprefs.test.mjs.
const ConPrefs = (() => {
  const THEME = { user: "#e8ecf2", assistant: "#c9d3e2", tool: "#6fc3c9", result: "#7c879a", bg: "#0a0c10", opacity: 1 };   // the stylesheet's today
  const KINDS = { user: "Your lines", assistant: "The assistant", tool: "Tool calls", result: "Tool results" };   // Q-1324-COLOURS
  const SIZE = { min: 8, max: 40 };   // px, as aos/console.py
  const hex = (v) => (typeof v === "string" && /^#[0-9a-f]{6}$/i.test(v) ? v.toLowerCase() : null);
  const theme = (p) => ({ ...THEME, ...((p && p.theme) || {}) });
  function rgba(h, a) {   // "#rrggbb" + 0..1 → "rgba(r, g, b, a)" (the console's background: colour and opacity in one)
    const n = parseInt(h.slice(1), 16);
    return `rgba(${n >> 16}, ${(n >> 8) & 255}, ${n & 255}, ${a})`;
  }
  function effective(p, inputPx) {   // what the controls show: the set value, else the theme's; the size: the input box's
    const t = theme(p), q = p || {}, size = q.size == null ? inputPx : q.size;
    return { size, sizeIsDefault: q.size == null, user: hex(q.user) || t.user, assistant: hex(q.assistant) || t.assistant, tool: hex(q.tool) || t.tool,
      result: hex(q.result) || t.result, bg: hex(q.bg) || t.bg, opacity: q.opacity == null ? t.opacity : q.opacity };
  }
  function vars(p) {   // the CSS custom properties for the .console element (null: the property is removed → inherit)
    const e = effective(p, null);
    return { "--con-size": e.size == null ? null : `${e.size}px`, "--con-user": e.user, "--con-assistant": e.assistant, "--con-tool": e.tool,
      "--con-result": e.result, "--con-bg": rgba(e.bg, e.opacity) };
  }
  const isTheme = (p) => !p || ["size", "user", "assistant", "tool", "result", "bg", "opacity"].every((k) => p[k] == null);
  const px = (n) => String(n).replace(/\.0$/, "");
  const sizeNote = (p, inputPx) => (!p || p.size == null ? `same as the input box (${px(inputPx)} px)` : `the input box has ${px(inputPx)} px`);
  const clamp = (n, lo, hi) => Math.min(hi, Math.max(lo, n));
  function change(key, value) {   // a control's value → the POST body, or null when it is no change
    if (key === "size") {
      if (String(value).trim() === "") return { size: null };
      const n = parseFloat(value);
      return Number.isFinite(n) ? { size: Math.round(clamp(n, SIZE.min, SIZE.max) * 2) / 2 } : null;
    }
    if (key in KINDS || key === "bg") { const h = hex(value); return h ? { [key]: h } : null; }
    if (key === "opacity") { const n = parseFloat(value); return Number.isFinite(n) ? { opacity: Math.round(clamp(n, 0, 100)) / 100 } : null; }
    return null;
  }
  const step = (size, dir) => clamp(size + dir, SIZE.min, SIZE.max);
  // CFG-1362 (the DEV 2026-12-08: "font size settings in console view should be stored per machine, not global"): the settings are
  // kept on each device (the page's localStorage); a device without its own takes the server's console.json — the value kept
  // before — once as its starting point. The values are checked as aos/console.py checks a body.
  const EMPTY = { size: null, user: null, assistant: null, tool: null, result: null, bg: null, opacity: null };
  const num = (v) => typeof v === "number" && Number.isFinite(v);
  const okSize = (v) => (num(v) && v >= SIZE.min && v <= SIZE.max ? Math.round(v * 10) / 10 : null);
  const okOpacity = (v) => (num(v) && v >= 0 && v <= 1 ? Math.round(v * 100) / 100 : null);
  const isObj = (o) => !!o && typeof o === "object" && !Array.isArray(o);
  function clean(p) {   // only the known settings, each valid or null (the theme's)
    const q = isObj(p) ? p : {}, out = { ...EMPTY, size: okSize(q.size), opacity: okOpacity(q.opacity) };
    for (const k of [...Object.keys(KINDS), "bg"]) out[k] = hex(q[k]);
    return out;
  }
  function apply(p, body) {   // a control's change (change()'s body, or {reset: true}) on the device's settings → new settings, or null: refused
    if (!isObj(body) || !Object.keys(body).length) return null;
    if ("reset" in body) return Object.keys(body).length === 1 && body.reset === true ? { ...EMPTY } : null;
    const out = clean(p);
    for (const [k, v] of Object.entries(body)) {
      const ok = k === "size" ? okSize(v) : k === "opacity" ? okOpacity(v) : Object.hasOwn(KINDS, k) || k === "bg" ? hex(v) : undefined;
      if (ok === undefined || (v !== null && ok === null)) return null;   // an unknown setting, or a value out of range
      out[k] = v === null ? null : ok;
    }
    return out;
  }
  function device(raw, server) {   // raw: the device's stored JSON (or null); server: the state's `console` → { prefs, migrate }
    let own = null;
    try { own = raw == null ? null : JSON.parse(raw); } catch { own = null; }
    if (isObj(own)) return { prefs: clean(own), migrate: false };
    if (isObj(server)) return { prefs: clean(server), migrate: true };   // its starting point, to be kept on the device
    return { prefs: null, migrate: false };   // the state not loaded yet: the theme, nothing kept
  }
  return { THEME, KINDS, SIZE, hex, rgba, effective, vars, isTheme, sizeNote, change, step, px, clean, apply, device };
})();
if (typeof module !== "undefined") module.exports = ConPrefs;
