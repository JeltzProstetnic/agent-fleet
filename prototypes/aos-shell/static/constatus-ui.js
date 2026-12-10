"use strict";
// The console's status line (CFG-1271, UN-129): the DOM half, on static/constatus.js. A session's console view (app.js
// fillLog) ends in the status line — the real statusline's segments, sticky at the console's bottom while the log scrolls.
// (An Edit's diff is drawn by static/conview.js since CFG-1380, as Claude Code draws it: numbered, on red and green.) Uses
// app.js's el at call time only (app.js loads last).
function conStatusEl(st) {   // the status line under a session's console, from the server's `statusline` (aos/constatus.py)
  const segs = ConStatus.segments(st || {});
  // a mark's colour (CFG-1380): a terminal colour as the console's output classes (a-f<n>), an exact one inline; quiet = dim
  const fg = (s) => (typeof s.fg === "number" ? ` a-f${s.fg}` : "") + (s.dim ? " a-d" : "");
  return el("div", { class: "cl status", role: "status" }, segs.map((s) =>
    el("span", { class: "ss " + s.key + fg(s), "data-seg": s.key, "data-band": s.band || null, title: s.title || null,
      style: typeof s.fg === "string" && /^#[0-9a-f]{6}$/i.test(s.fg) ? { color: s.fg } : null },
      s.label ? [s.label, " "] : null, s.bar ? [el("span", { class: "sbar", text: s.bar }), " "] : null, s.text,
      s.pending ? [" ", el("span", { class: "spend a-f11", text: s.pending })] : null,
      s.reset ? [" ", el("span", { class: "sreset", text: s.reset })] : null)));
}
