"use strict";
// The chat view's look (CFG-1357 — the user 2026-12-11: "the noprmal chat view is still missing its settings menu"; Q-1324-BUILDER
// 2026-12-08: "1 plus settings for chat window Styling later."), as the console view has its own (CFG-1324, conprefs.js) and kept
// the same way: on each device, in the page's localStorage (CFG-1362: "stored per machine, not global"). The pure half: from the
// settings — the messages' text size, his bubbles' text and colour, the replies' text and colour (a persona with colours of her
// own keeps hers, CFG-1396), the chat's background colour and opacity — the CSS variables a chat log gets, what the controls show,
// what a control's change means and does to the settings. Nothing set is today's look: every variable is removed and the
// stylesheet's own values (THEME) show. No DOM; loaded as a classic script (global `ChatPrefs`) and required by node for
// tests/chatprefs.test.mjs; the DOM half is chatprefs-ui.js.
const ChatPrefs = (() => {
  // the stylesheet's today (style.css .msg, .msg.me, .msg.ai — var(--ink) on var(--bg2) — and the log, which has no background)
  const THEME = { size: 14, me: "#e8ecf2", meBg: "#2b3a52", ai: "#e8ecf2", aiBg: "#1c2330", bg: "#0e1116", opacity: 0 };
  const COLOURS = { me: "Your text", meBg: "Your bubbles", ai: "Replies' text", aiBg: "Replies' bubbles" };
  const SIZE = { min: 8, max: 40 };   // px, as the console's
  const VAR = { me: "--chat-me", meBg: "--chat-me-bg", ai: "--chat-ai", aiBg: "--chat-ai-bg" };
  const EMPTY = { size: null, me: null, meBg: null, ai: null, aiBg: null, bg: null, opacity: null };
  const hex = (v) => (typeof v === "string" && /^#[0-9a-f]{6}$/i.test(v) ? v.toLowerCase() : null);
  const num = (v) => typeof v === "number" && Number.isFinite(v);
  const clamp = (n, lo, hi) => Math.min(hi, Math.max(lo, n));
  const isObj = (o) => !!o && typeof o === "object" && !Array.isArray(o);
  const okSize = (v) => (num(v) && v >= SIZE.min && v <= SIZE.max ? Math.round(v * 10) / 10 : null);
  const okOpacity = (v) => (num(v) && v >= 0 && v <= 1 ? Math.round(v * 100) / 100 : null);
  function rgba(h, a) {
    const n = parseInt(h.slice(1), 16);
    return `rgba(${n >> 16}, ${(n >> 8) & 255}, ${n & 255}, ${a})`;
  }
  // a background colour of his own without an opacity of his own is shown opaque — the theme's 0 % would hide it
  const opacityOf = (q) => (q.opacity != null ? q.opacity : q.bg ? 1 : THEME.opacity);
  function effective(p) {   // what the controls show: the set value, else the theme's
    const q = p || {};
    const out = { size: q.size == null ? THEME.size : q.size };
    for (const k of Object.keys(COLOURS)) out[k] = hex(q[k]) || THEME[k];
    return { ...out, bg: hex(q.bg) || THEME.bg, opacity: opacityOf(q), sizeIsDefault: q.size == null };
  }
  function vars(p) {   // the CSS custom properties for a chat log (null: removed → the stylesheet's own)
    const q = p || {}, out = { "--chat-size": q.size == null ? null : `${q.size}px` };
    for (const [k, v] of Object.entries(VAR)) out[v] = hex(q[k]);
    out["--chat-bg"] = q.bg == null && q.opacity == null ? null : rgba(hex(q.bg) || THEME.bg, opacityOf(q));
    return out;
  }
  const isTheme = (p) => !p || Object.keys(EMPTY).every((k) => p[k] == null);
  const px = (n) => String(n).replace(/\.0$/, "");
  const sizeNote = (p) => (!p || p.size == null ? `the chat's own size (${THEME.size} px)` : `set here — the chat's own is ${THEME.size} px`);
  function change(key, value, now) {   // a control's value → the change, or null when it is none; now: the settings it changes
    if (key === "size") {
      if (String(value).trim() === "") return { size: null };
      const n = parseFloat(value);
      return Number.isFinite(n) ? { size: Math.round(clamp(n, SIZE.min, SIZE.max) * 2) / 2 } : null;
    }
    if (key in COLOURS) { const h = hex(value); return h ? { [key]: h } : null; }
    if (key === "bg") {
      const h = hex(value);
      if (!h) return null;
      return opacityOf({ ...(now || {}), bg: null }) === 0 ? { bg: h, opacity: 1 } : { bg: h };   // see-through: it comes in opaque
    }
    if (key === "opacity") { const n = parseFloat(value); return Number.isFinite(n) ? { opacity: Math.round(clamp(n, 0, 100)) / 100 } : null; }
    return null;
  }
  const step = (size, dir) => clamp(size + dir, SIZE.min, SIZE.max);
  function clean(p) {   // only the known settings, each valid or null (the theme's)
    const q = isObj(p) ? p : {}, out = { ...EMPTY, size: okSize(q.size), opacity: okOpacity(q.opacity), bg: hex(q.bg) };
    for (const k of Object.keys(COLOURS)) out[k] = hex(q[k]);
    return out;
  }
  function apply(p, body) {   // a change (change()'s body, or {reset: true}) on the device's settings → new settings, or null: refused
    if (!isObj(body) || !Object.keys(body).length) return null;
    if ("reset" in body) return Object.keys(body).length === 1 && body.reset === true ? { ...EMPTY } : null;
    const out = clean(p);
    for (const [k, v] of Object.entries(body)) {
      const ok = k === "size" ? okSize(v) : k === "opacity" ? okOpacity(v) : Object.hasOwn(COLOURS, k) || k === "bg" ? hex(v) : undefined;
      if (ok === undefined || (v !== null && ok === null)) return null;   // an unknown setting, or a value out of range
      out[k] = v === null ? null : ok;
    }
    return out;
  }
  function read(raw) {   // the device's stored JSON → its settings, or null (none kept, or unreadable)
    try { const o = raw == null ? null : JSON.parse(raw); return isObj(o) ? clean(o) : null; } catch { return null; }
  }
  return { THEME, COLOURS, SIZE, hex, rgba, effective, vars, isTheme, sizeNote, change, step, px, clean, apply, read };
})();
if (typeof module !== "undefined") module.exports = ChatPrefs;
