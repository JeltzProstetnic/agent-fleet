"use strict";
// The console's status line and its diffs (CFG-1271, UN-129 — the DEV: "the current afos console has no colors for diffs, its
// status line is not showing most of the info we show here (project name is shown, then model is missing, exact session token
// use (gpi) is missing, exact account weekly token use is missing, … exact 5h window numbers and bar and reset time is
// missing"). The pure half: from the server's `statusline` (GET /api/session/<p>; aos/constatus.py) the segments the line
// shows, in the real statusline's order and words — project [model] bar used/size (pct%) status · ⇄ account 7d% ↻ reset ·
// 5h bar pct% ↻ reset — each with its colour band (statusline-command.sh: CRI for the context, the usage bands for the
// windows); and the class a diff line's op gets. An unknown number is a dash in its place, the label stays; a window nobody
// reports has no segment. No DOM; loaded as a classic script (global `ConStatus`) and required by node for
// tests/constatus.test.mjs.
const ConStatus = (() => {
  const DASH = "—", BAR_W = 10;
  const CRI = [[80, "red"], [60, "orange"], [50, "yellow"], [0, "green"]];                 // ctx_colour: the automatic cls's bands
  const USAGE = [[80, "red"], [70, "yellow"], [60, "orange"], [50, "cyan"], [0, "green"]];   // band_colour: the 5h and 7d segments
  const bandOf = (table, pct) => table.find(([lo]) => (pct || 0) >= lo)[1];
  const round = (p) => Math.max(0, Math.min(100, Math.floor((Number(p) || 0) + 0.5)));   // half-up, as the statusline rounds
  function bar(pct) {   // ten cells, filled from the rounded percentage as the statusline fills its bars
    const f = Math.min(BAR_W, Math.floor((round(pct) * BAR_W + 50) / 100));
    return "▓".repeat(f) + "░".repeat(BAR_W - f);
  }
  const k = (n) => (n == null ? DASH + "k" : Math.round(n / 1000) + "k");
  const num = (n) => (n == null ? DASH : Number(n).toLocaleString("en-US"));
  const arrow = (reset) => (reset ? `↻ ${reset}` : "");
  function segments(st) {
    const c = st.context || {}, pct = round(c.pct), out = [];
    out.push({ key: "project", text: st.project || DASH, title: "the project" });
    out.push({ key: "model", text: `[${st.model || DASH}]`,
      title: st.model ? `the model: ${st.model}` : "model unknown: this session's statusline sidecar does not carry it yet (a statusline from before CFG-1271, or none)" });
    out.push({ key: "context", bar: bar(pct), text: `${c.used_k == null ? DASH + "k" : c.used_k + "k"}/${k(c.size)} (${pct}%)`, band: bandOf(CRI, pct),
      title: c.used_tokens != null ? `context: ${num(c.used_tokens)} tokens of ${num(c.size)} (${pct} %)`
        : c.used_k != null ? `context: ${c.used_k}k tokens of ${k(c.size)} (${pct} %)`
        : `context ${pct} % (the session list's figure; the exact tokens come with the statusline sidecar)` });
    out.push({ key: "status", text: st.status || DASH, title: "the session's state" });
    // CFG-1380: the marks statusline-command.sh shows after the context bar, in its order (aos/constatus.py marks)
    if (st.persona && st.persona.name) out.push({ key: "persona", text: String(st.persona.name), fg: st.persona.fg ?? 6, title: "the active persona" });
    if (st.afk === true) out.push({ key: "afk", text: "[AFK]", fg: 9, title: "AFK is on: questions go to Telegram — afk off in a console, or the moon's ▾" });
    const w = st.week;
    if (!w) out.push({ key: "week", text: `7d ${DASH}`, reset: "", band: null,
      title: "weekly use unknown: no cswap status on this machine and no rate limit from Claude Code in the sidecar" });
    else {
      const p = w.pct == null ? null : round(w.pct), pt = p == null ? DASH : p + "%";
      out.push({ key: "week", text: w.account ? `⇄ ${w.account} ${pt}` : `7d ${pt}`, reset: arrow(w.reset), band: p == null ? null : bandOf(USAGE, p),
        pending: st.pending ? `→ ${st.pending}?` : null,   // cswap's proposal to switch the default account (cswap confirm)
        title: [`${w.account || "this account"}: weekly window ${p == null ? "unknown" : p + " % used"}`, w.reset ? `resets ${w.reset}` : null,
          w.countdown ? `in ${w.countdown}` : null,
          w.expected != null ? `pace: ${w.expected} % expected${w.ahead === true ? ", ahead of pace" : w.ahead === false ? ", behind pace" : ""}` : null]
          .filter(Boolean).join(" · ") });
    }
    if (st.gpi && st.gpi.text) out.push({ key: "gpi", text: String(st.gpi.text), fg: st.gpi.done ? 2 : 6, dim: !!st.gpi.stale,
      title: st.gpi.stale ? "the background job (GPI) — quiet for over 5 minutes" : "the background job (GPI)" });
    const f = st.five;
    if (f) {
      const p = round(f.pct);
      out.push({ key: "five", label: "5h", bar: bar(p), text: `${p}%`, reset: arrow(f.reset), band: bandOf(USAGE, p),
        title: [`5-hour window ${p} % used`, f.reset ? `resets ${f.reset}` : null, f.countdown ? `in ${f.countdown}` : null].filter(Boolean).join(" · ") });
    }
    return out;
  }
  const diffClass = (op) => (op === "+" ? "add" : op === "-" ? "del" : "ctx");
  return { DASH, BAR_W, bar, segments, diffClass };
})();
if (typeof module !== "undefined") module.exports = ConStatus;
