"use strict";
// A session's background work in its chat window (CFG-1270, UN-118 — the DEV: "the background agents are not visible from the chat
// window") — the DOM half; the words are bg.js, the state the server's (GET /api/fleet-state `background`, polled every 5 s by
// night-ui.js loadFS).
// - The strip above a session tab's input: a head (what runs, how many finished in the last 30 min) and a row per running
//   agent or tmux job — its mark, type, label, runtime (ticking) and what it does now; hover: all of it. "all (n)" lists the
//   finished ones too, "less" the running ones again. Nothing while the session has no background work.
// - The tab button: nothing (CFG-1392, the DEV: "the tab being there tells me sth is happening in it, if i want to know what i
//   can open it"); it was a small spinning count beside its marks.
// Uses app.js's el and night-ui.js's FS — both there by the time anything here runs.
const BG_ALL = {};   // per tab: the strip lists everything (true) or the running rows only — this page only, not stored
const BG_MARK = { done: "✓", failed: "✕", stopped: "■", ended: "○" };   // running: a spinner (CSS)

function bgBar(p) {
  const b = Bg.of(FS, p), r = Bg.rows(b, Date.now() / 1000, !!BG_ALL[p]);
  if (!b || !(r.running + r.finished)) return el("div", { class: "bgwork", "data-tab": p, hidden: true });
  const flip = (e) => { e.stopPropagation(); BG_ALL[p] = !BG_ALL[p]; renderBg(); };
  const more = r.hidden || BG_ALL[p] ? el("button", { class: "bg-more", text: BG_ALL[p] ? "less" : `all (${r.shown.length + r.hidden})`, onclick: flip }) : null;
  return el("div", { class: "bgwork", "data-tab": p },
    el("div", { class: "bg-head", title: `${p}'s background work: its agents (subagents) and its tmux jobs — the same as its console's` },
      el("b", { text: "Background" }), el("span", { class: "bg-sum", text: r.head }), more),
    r.shown.map(bgRow));
}
function bgRow(x) {
  const run = x.state === "running";
  return el("div", { class: `bg-row ${x.kind} ${x.state}${x.nested ? " nested" : ""}`, "data-key": x.key, title: x.title },
    el("span", { class: "bg-st", text: BG_MARK[x.state] || "" }), el("span", { class: "bg-type", text: x.type }),
    x.label ? el("span", { class: "bg-label", text: x.label }) : null,
    el("span", { class: "bg-time", "data-since": run ? x.since : null, text: run ? x.time : `${x.word} · ${x.time}` }),
    x.step ? el("span", { class: "bg-step", text: x.step }) : null,
    x.kind === "job" && run && x.pct != null ? el("i", { style: { width: `${Math.max(0, Math.min(100, x.pct))}%` } }) : null);
}
// CFG-1392 (the DEV 2026-12-09: "the background jobs with their spinners dont need to be shown in the tab button at all"): the tab
// buttons carry no count any more — the strip above the open tab's input is where the background work shows
function renderBg() {   // after a change of the background state: the open tab's strip, only what looks different in it
  // (CFG-1392: a running row's hover says "last active 7 s ago" and changes every poll; the strip and its rows stay). Its one
  // listener, "all (n)" / "less", reads the tab and the switch when clicked, so a kept button is right
  const old = document.querySelector(".area.chat .bgwork");
  if (old) Quiet.morph(old, bgBar(old.dataset.tab));
}
function bgTick() {   // the running rows' runtimes, in place — no redraw, so an open tooltip stays; written only when it moved
  const now = Date.now() / 1000;
  for (const s of document.querySelectorAll(".bgwork .bg-time[data-since]")) Quiet.text(s, Bg.dur(now - Number(s.dataset.since)));
}
Quiet.every(15000, bgTick);   // no work while the page is hidden (CFG-1392)
