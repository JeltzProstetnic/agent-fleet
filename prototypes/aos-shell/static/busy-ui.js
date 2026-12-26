"use strict";
// CFG-1717: the working / thinking indicator, the DOM half on static/busy.js. While a tab's session runs a turn, its chat (the
// Coordinator's Home chat, every session tab, every pane and chat widget) ends in a row of three animated dots and the word
// ("working", a persona's "thinking"). Its console view mirrors Claude Code's own working line right above the status line —
// the spinner cycling through Claude Code's frames, one of its invented verbs per turn, the seconds since his line — and, while
// the session waits for him, an idle line in the same place: the prompt's ❯ and a blinking cursor (the user 2026-12-23 17:58:
// "we need an idle inicator … an empty line in the console with a idling animation glyph"); at a question neither. The spinner
// and the seconds run in CSS alone (style.css: no timer, nothing for the quiet ticker to wake). Every line is
// one node per log (or console box), made once and kept: a poll only inserts or removes that node — never a redraw of the
// log or the widget (CFG-1697: rebuilt widgets re-created their images and blinked). One line high, at the end, so nothing
// above it moves and the input box stays where it is. Drawn by fillLog / fillPaneLog / consoleBox (app.js, panes-ui.js) with
// the view they draw, and kept up with the fleet state on its 5-s poll (busySync, from night-ui.js loadFS) — which the quiet
// ticker stops while the page is hidden. prefers-reduced-motion: the dots and the glyph stand still (style.css). Uses app.js's
// el, FS, viewIn, placeView and isPersonaTab at call time only (app.js loads last).
function busyOn(p, v) { return Busy.on({ fs: (typeof FS !== "undefined" && FS && FS.sessions && FS.sessions[p]) || null, view: v, persona: isPersonaTab(p) }); }
// CFG-1756: a session waiting on a Workflow — one line, the same node every time, in the chat (at the log's end, right above
// the input) and in the console (above the status line): Claude Code's ◯ of the progress row, the label ("waiting on workflow
// <name> · 1/2 · 55m50s", the server's from the screen) and what a send does now. CFG-1775: the same line for a turn Claude Code
// holds for its background agents ("waiting for 2 background agents · 17m"), its hint and title per kind (Busy.waitHint / waitTitle)
function wfNode(host, p, v, kind) {
  const fs = (typeof FS !== "undefined" && FS && FS.sessions && FS.sessions[p]) || null, w = Busy.wait({ fs, view: v });
  if (!w) return null;
  const lab = Busy.waitLabel(w), hint = Busy.waitHint(w), all = `${lab} — ${hint}`;
  const n = (host._wf ||= el("div", { class: kind, role: "status" }, el("span", { class: "wglyph", text: "◯" }), " ",
    el("span", { class: "wlabel" }), el("span", { class: "whint" })));
  Quiet.text(n.querySelector(".wlabel"), lab);
  Quiet.text(n.querySelector(".whint"), " — " + hint);
  Quiet.attr(n, "aria-label", all);
  Quiet.attr(n, "title", `${all}: ${Busy.waitTitle(w)}`);
  return n;
}
const WAIT_LINES = new Set(["workflow", "agents"]);   // Busy.line's words that draw the wait line (CFG-1756, CFG-1775)
// CFG-1768 (the user 2026-12-25: "afos commands must be on same level as direct console commands"): the auto-mode classifier's
// refusal while the turn runs — Claude Code's own row (`bash blocked by auto mode · /permissions · Auto mode: [<reason>]`) right
// above its input box — as one line UNDER the working indicator: the chat's dots, the console's working line. The same node every
// time (host._deny); gone with the refusal or the turn (busySync, and every redraw of the log). Nothing to click: the console's
// /permissions is named in the row itself, and the approval prompt that may follow is a card (autoDenyCard).
function denyNode(host, p, v, kind) {
  const fs = (typeof FS !== "undefined" && FS && FS.sessions && FS.sessions[p]) || null, d = !isPersonaTab(p) && Busy.deny({ fs, view: v });
  if (!d) return null;
  const lab = Busy.denyLabel(d);
  const n = (host._deny ||= el("div", { class: kind, role: "status" }, el("span", { class: "dglyph", text: "⚠" }), " ", el("span", { class: "dlabel" })));
  Quiet.attr(n, "class", kind);
  Quiet.text(n.querySelector(".dlabel"), lab);
  Quiet.attr(n, "aria-label", lab);
  Quiet.attr(n, "title", `${lab}: Claude Code's auto-mode classifier refused this call during the turn; the session was told and goes on — /permissions in its console allows it`);
  return n;
}
// a chat log's indicator, or null while its session does not work; the same node every time
function busyNode(host, p, v) {
  if (!isPersonaTab(p) && WAIT_LINES.has(Busy.line({ fs: (typeof FS !== "undefined" && FS && FS.sessions && FS.sessions[p]) || null, view: v })))
    return wfNode(host, p, v, "busy-wf");   // CFG-1756 / CFG-1775
  if (!busyOn(p, v)) return null;
  const w = Busy.word(isPersonaTab(p));
  const n = (host._busy ||= el("div", { class: "busy-dots", role: "status" }, el("span", { class: "bd" }), el("span", { class: "bd" }), el("span", { class: "bd" }), el("span", { class: "bword" })));
  Quiet.text(n.querySelector(".bword"), w);   // the same log may show another tab later: a persona's word
  Quiet.attr(n, "aria-label", w);
  return n;
}
// a console box's line: Claude Code's working line while the session works, the idle line while it waits for him, else null.
// The working line: the glyph (its frames drawn by CSS), the turn's verb, "(<elapsed>)" counted by CSS from the turn's start —
// set only when the line comes on the page or the turn changes, so a poll that finds it in place touches nothing
function conLine(box, p, v) {
  const fs = (typeof FS !== "undefined" && FS && FS.sessions && FS.sessions[p]) || null, st = Busy.line({ fs, view: v });
  if (WAIT_LINES.has(st)) return wfNode(box, p, v, "cl wfwait");   // CFG-1756: not the idle cursor; CFG-1775: not the working verb
  if (st === "idle") return (box._idle ||= el("div", { class: "cl idle", role: "status", "aria-label": "idle — waiting for you", title: "idle — waiting for you" },
    el("span", { class: "iglyph", text: "❯" }), " ", el("span", { class: "icur", text: "█" })));
  if (st !== "working") return null;
  const bel = () => el("span", { class: "bel" }, " (", el("span", { class: "bmin" }), el("span", { class: "bsp", text: " " }), el("span", { class: "bsec" }), ")");
  const n = (box._busy ||= el("div", { class: "cl busy", role: "status" }, el("span", { class: "bglyph" }), " ", el("span", { class: "bverb" }), bel()));
  const t = Busy.turn(v.messages), key = t ? String(t.id) : "";
  if (n.isConnected && n._turn === key) return n;
  // CFG-1736: a new turn while the line stays on the page — the counter's CSS animation started with the old turn, and a new
  // delay alone does not restart it (it would count on from the old start): a fresh counter, started now
  if (n.isConnected && n._turn !== undefined) n.querySelector(".bel").replaceWith(bel());
  n._turn = key;
  const verb = Busy.verb(key || p) + "…", el_ = Busy.since(t ? t.start : null, Date.now());
  Quiet.text(n.querySelector(".bverb"), verb);
  Quiet.attr(n.querySelector(".bel"), "hidden", el_ == null);   // no start known: no time rather than an invented one
  Quiet.attr(n.querySelector(".bel"), "style", el_ == null ? null : `--since: ${el_}`);
  Quiet.attr(n, "aria-label", el_ == null ? verb : `${verb} (${Busy.fmt(el_)})`);
  return n;
}
// on the fleet state's poll: every chat log and console on the page gets its indicator, or loses it — in place, touching
// nothing when it already shows the right one; a log that followed its end keeps following it
function busySync() {
  // the tabs' dots (the chat's row, the chat widgets' rows): their class in place — an idle one blinks (style.css), never a
  // redraw of the row
  for (const d of document.querySelectorAll(".tabs > .tab[data-tab] > .dot, .chatw-tabs > .tab[data-tab] > .dot")) Quiet.attr(d, "class", "dot " + tabDotOf(d.parentElement.dataset.tab));
  for (const log of document.querySelectorAll("#chat-log, .pane-log")) {
    const p = log.dataset.tab;
    if (!p) continue;
    const v = viewIn(p, placeView(log.id === "chat-log" ? "chat" : log.dataset.place || ""));
    if (!v) continue;
    const box = v.view === "console" ? log.querySelector(":scope > .console") : null;
    if (v.view === "console" && (!box || box.dataset.tab !== p)) continue;
    const host = box || log, n = box ? conLine(box, p, v) : busyNode(log, p, v);
    // CFG-1768: the auto-mode refusal's line, under the working line only (a working line is what it qualifies)
    const dn = n && (box ? n.classList.contains("busy") : n.classList.contains("busy-dots")) ? denyNode(host, p, v, box ? "cl autodeny" : "busy-deny") : null;
    const stick = log.scrollHeight - log.scrollTop - log.clientHeight < 80;
    let moved = false;
    for (const o of [host._busy, host._idle, host._wf, host._deny]) if (o && o !== n && o !== dn && o.parentNode === host) { o.remove(); moved = true; }   // the other state's line
    if (n) {
      const before = box ? box.querySelector(":scope > .cl.status") : null;   // the console: right above its status line
      if (box ? n.parentNode !== box || n.nextSibling !== before : n.parentNode !== log || log.lastChild !== n) { host.insertBefore(n, before); moved = true; }
      if (dn && (dn.parentNode !== host || n.nextSibling !== dn)) { host.insertBefore(dn, n.nextSibling); moved = true; }   // right under the working line
    }
    if (moved && stick) log.scrollTop = log.scrollHeight;
  }
}
