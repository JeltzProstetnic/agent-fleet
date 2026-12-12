"use strict";
// AFOS's automatic cls (CFG-1242 S2) — the DOM half; the words are autocls.js, the rules and the flag the server's (GET
// /api/fleet-state: `autocls` the switch, each session's `autocls` and `idle_s`; POST /api/autocls/settings; POST
// /api/session/<p>/autocls {op: "postpone"}). Nothing here types into a session: the session's own hooks read the flag
// (global/hooks/lib-autocls.sh) and the session runs its own cls.
// - A session tab's mark (Q-1242-WARN): "cls" from 50 % in the band's colour; during the 80 % countdown the tab button ticks
//   "cls 7" (the session in the background) and a click postpones (Q-1242-CANCEL); "cls ↷" postponed; "cls…" while it runs.
// - The chat (the session in the foreground): an animated button above the input while its session counts down, its bar
//   shrinking with the seconds; a click postpones.
// - The notice spot above the taskbar, topmost (the DEV ~02:3x: "this should also be where the 10sec countdown goes", "but
//   topmost, not behind taskbar"): the soonest countdown of any session; a click postpones that one.
// - Settings › Automatic cls: the switch (off by default, Q-1242-WHO) and care's restart limit (the DEV ~23:3x: "that number goes
//   under settings in afos"), which the fleet's `care` and `loop` read from ~/.afd-care-default.
// Uses app.js's el, api, toast, refreshPanel, $ and night-ui.js's FS, loadFS, fsPollSoon — all there by the time anything
// here runs (the first poll, the first click).
const AC_SEEN = {};   // per session: the countdown as this page last received it, and when — it ticks locally between polls
const acOf = (p) => FS?.sessions?.[p];
const acOn = () => !!FS?.autocls?.on;
function acNote(p) {
  const ac = acOf(p)?.autocls, prev = AC_SEEN[p];
  if (!ac) { delete AC_SEEN[p]; return null; }
  if (!prev || prev.ac.state !== ac.state || prev.ac.ends_in !== ac.ends_in) AC_SEEN[p] = { ac, at: Date.now() };
  return AC_SEEN[p];
}
const acLeft = (p) => { const n = acNote(p); return n ? Autocls.secondsLeft(n.ac, n.at, Date.now()) : 0; };

// ---------- the tab's mark (drawn by night-ui.js tabState) ----------
function acMark(p) {
  const s = acOf(p);
  if (!s?.live) return null;
  const m = Autocls.mark(s, acOn(), acLeft(p));
  if (!m) return null;
  return el(m.click ? "button" : "span", { class: "tcls", "data-kind": m.kind, "data-tab": p, text: m.text, title: m.title,
    onclick: m.click ? (e) => { e.stopPropagation(); acPostpone(p); } : null });
}
async function acPostpone(p) {   // the click: the cls moves to the end of that session's next turn, once
  const r = await api(`/api/session/${encodeURIComponent(p)}/autocls`, { op: "postpone" });
  toast(r.ok ? `${p}: automatic cls postponed to the end of its next turn` : `${p}: ${r.error || "not postponed"}`, 5000);
  fsPollSoon();
}

// ---------- the chat's animated button (the session in the foreground) ----------
function acBar(p) {
  const s = acOf(p), c = s?.autocls ? Autocls.chat(p, s.autocls, acLeft(p)) : null;
  if (!c) return el("div", { class: "acbar", "data-tab": p, hidden: true });
  return el("div", { class: `acbar ${s.autocls.state}`, "data-tab": p },
    el("button", { class: "ac-go", disabled: !c.click, title: c.click ? `${p}: postpone the automatic cls to the end of its next turn` : c.sub,
      onclick: () => { if (c.click) acPostpone(p); } },
      el("b", { class: "ac-text", text: c.text }), el("small", { class: "ac-sub", text: c.sub }),
      el("i", { style: { width: `${Math.round(100 * c.share)}%` } })));
}

// ---------- the notice spot, topmost ----------
function renderAcToast() {
  // every value set, the button replaced only when it differs (CFG-1392): this runs on every fleet-state change
  const t = $("#clstoast"), p = Autocls.soonest(FS);
  if (!t) return;
  if (!p) { Quiet.attr(t, "hidden", true); noticeStack(); return; }   // toggles in noticeStack: no write when nothing changes
  Quiet.attr(t, "data-tab", p);
  Quiet.kids(t, el("button", { class: "ac-toast", "data-tab": p, text: Autocls.toastText(p, acLeft(p)),
    title: `${p}: a click postpones the automatic cls to the end of its next turn`, onclick: () => acPostpone(p) }));
  Quiet.attr(t, "hidden", false);
  noticeStack();   // the extension's notice (CFG-1443) and an ordinary notice sit above the countdown meanwhile (build-ui.js)
}
function renderAc() {   // after a change of the fleet state: the open tab's bar and the notice spot (the tabs' marks: tabState)
  const old = document.querySelector(".area.chat .acbar");
  if (old) Quiet.swap(old, acBar(old.dataset.tab));   // only when it looks different (CFG-1392)
  renderAcToast();
}
function acTick() {   // the seconds, in place, once a second — no redraw, so an open tooltip stays
  if (typeof $ !== "function") return;   // app.js (the last script, which defines $) is still loading — on a slow load the
                                          // first ticks come before it ran: "$ is not defined" (tests/loadorder.check.mjs)
  for (const m of document.querySelectorAll(".tab .tcls[data-kind='countdown']")) {
    const p = m.dataset.tab, left = acLeft(p), w = Autocls.mark(acOf(p), acOn(), left);
    if (w) { Quiet.text(m, w.text); Quiet.attr(m, "title", w.title); }
  }
  const b = document.querySelector(".area.chat .acbar.countdown");
  if (b) {   // the bar slides between the ticks by itself (a 1-s CSS transition on its width)
    const p = b.dataset.tab, left = acLeft(p), c = Autocls.chat(p, acOf(p)?.autocls, left);
    if (c) { Quiet.text(b.querySelector(".ac-text"), c.text); Quiet.style(b.querySelector("i"), "width", `${Math.round(100 * c.share)}%`); }
  }
  const t = $("#clstoast"), btn = t && !t.hidden && t.querySelector(".ac-toast");
  if (btn) Quiet.text(btn, Autocls.toastText(t.dataset.tab, acLeft(t.dataset.tab)));
}
// CFG-1392 (the DEV 2026-12-09: '"250 ms auto-cls tick" WHAT? you check if cls is needed 4 times per second???'): the tick only
// counts the seconds of a countdown on screen — it runs once a second while one is shown (a tab's "cls 7", the chat's bar,
// the notice) and not at all otherwise; nothing here decides a cls (the session's own hooks read the flag), so a hidden
// page does nothing (Quiet.every). acTickSync runs after every redraw that can show or drop a countdown.
let acTimer = null;
const AC_SHOWN = ".tab .tcls[data-kind='countdown'], .area.chat .acbar.countdown, #clstoast:not([hidden]) .ac-toast";
function acTickSync() {
  const on = !!document.querySelector(AC_SHOWN);
  if (on && !acTimer) acTimer = Quiet.every(1000, acTick);
  else if (!on && acTimer) { acTimer.stop(); acTimer = null; }
}

// ---------- Settings › Automatic cls ----------
function autoclsPanel() {
  const st = FS?.autocls || { on: false, care_threshold: null }, t = Autocls.settingsText(st, FS?.care_default);
  const post = async (body, said) => { const r = await api("/api/autocls/settings", body); toast(r.ok ? said(r.settings) : r.error || "unchanged", 4500); await loadFS(); refreshPanel(); };
  const sw = el("button", { class: "nm-sw ac-sw" + (st.on ? " on" : ""), "data-sw": "autocls", title: st.on ? "switch the automatic cls off" : "switch the automatic cls on",
    onclick: () => post({ auto_cls: !st.on }, (s) => `Automatic cls is ${s.auto_cls ? "on" : "off"}`) },
    el("span", { class: "tg" }), el("b", { text: `Automatic cls — ${st.on ? "on" : "off"}` }), el("small", { text: t.auto }));
  const limit = el("input", { class: "ac-limit", type: "number", min: "50", max: "90", step: "5", value: st.care_threshold ?? "",
    placeholder: FS?.care_default ? String(FS.care_default) : "75" });
  const apply = () => { const v = limit.value.trim(); post({ care_threshold: v === "" ? null : +v },
    (s) => s.care_threshold ? `care restarts a session at ${s.care_threshold} % by default` : "care's default limit: this machine's again"); };
  limit.addEventListener("keydown", (e) => { if (e.key === "Enter") apply(); });
  return [el("div", { class: "isec settings autocls" }, el("h4", { text: "Automatic cls" }), sw,
    el("div", { class: "ac-care" }, el("label", { title: t.care }, "care's restart limit", limit, "%"),
      el("button", { class: "soft ac-apply", text: "Apply", onclick: apply }), el("span", { class: "w", text: t.care })))];
}
