"use strict";
// Care, loop, AFK and DND made intuitive (CFG-1259, UN-111) and the usage (CFG-1269, UN-118) — the DOM half; the words and
// rules are night.js, the state and the typing the server's (GET /api/fleet-state, POST /api/night, POST
// /api/session/<p>/loop). The DEV: "make this whole care loop afk dnd stuff intuitive on the afos UI ASAP".
// - The moon (Q-AFOS-NIGHT): one click = good night (`dnd`, then `care`, typed into the Coordinator session as whole
//   messages — the user's click is the order), yellow while DND is on; a click then = good morning. Its ▾: the parts as switches
//   (DND, AFK, care with its scope and limit) and every parked decision with their count.
// - The account chip (UN-115) left of it: the user's name, one status symbol (DND, AFK, care, none), a thin weekly-window bar
//   (CFG-1269); a click opens the account panel (profile things live with the account, Settings keeps the system's).
// - Each session tab (Q-AFOS-TABSTATE): ↻▾ the loop control, ☾ under care, the parked-decisions badge, the CRI ring.
// - The top bar's Jobs (UN-118, CFG-1402): the long-running tasks the console's statusline shows, in place of "Now: …"
//   (Settings › Audit log) — a title, up to three bars, the details in its dropdown.
// - The automatic cls (CFG-1242 S2) rides on the same poll: its tab mark (tabState → acMark), the chat's button and the notice
//   spot (renderNight → renderAc) are autocls-ui.js.
// Uses app.js's el, api, toast, getJSON, openPanel, openTab, setRow, bar, nyi, glyph, S — all there by the time anything here runs.
let FS = null, fsSig = "", fsJob = "", bgSig = "";
const fsTabs = () => document.querySelectorAll(".area.chat .tabs .tab[data-tab] .tst, .area.chatw .chatw-tabs .tab[data-tab] .tst");   // the chat's row and every chat widget's (CFG-1494)

async function loadFS() {
  const fs = await getJSON("/api/fleet-state", null);
  if (!fs) return FS;
  // a session's background work (CFG-1270, bg-ui.js) changes with every step of an agent: it redraws only its own strip and
  // the tabs' counts, never the moon, the account chip or the tabs' other marks (their tooltips would close every 5 s);
  // the top row's glance (UN-121, glance-ui.js: the VRAM moves with every poll) redraws only its own indicators
  // what a session opened for him (CFG-1474, opens-ui.js) is taken below and never part of the signature either
  // the scratchpads' file versions (CFG-1214, pad-ui.js) move with every save: their own sync below, never the signature
  const { background, glance, opens, pads, ...rest } = fs, sig = JSON.stringify(rest), bsig = JSON.stringify(background || {});
  FS = fs;
  if (typeof opensApply === "function") opensApply(opens);   // a session's open for him: shown where its session is (CFG-1474)
  if (typeof padsApply === "function") padsApply(pads);   // the open scratchpads: an outside save reaches its tab, a conflict is shown (CFG-1214)
  buildCheck(fs.build);   // a server updated since this page loaded: "AFOS was updated — Reload" (CFG-1342, build-ui.js)
  handsCheck(fs.hands_ext);   // the browser runs an older afos-hands than ships: the notice spot says so, once (CFG-1443, build-ui.js)
  hereCheck(fs.here);   // another machine answers at this address (the Z8 fell silent → the local AFOS, or back): reload; the fallback's note (CFG-1302 S2, here-ui.js)
  jobDone(fs.sending);
  if (typeof webPhSync === "function") webPhSync();   // the web-tab boxes name where their line goes: care on or off (CFG-1751, app.js)
  sessWarn(fs);   // too many sessions at once, counted over every machine (CFG-1321 Q-1321-10, CFG-1326)
  if (typeof renderAutoTabs === "function") renderAutoTabs();   // a tab for every live session and running job (CFG-1333, app.js) — before the marks below are drawn
  if (typeof endSweep === "function") endSweep();   // a session AFOS ended has exited: its tab goes; a failed or interrupted end is said once (CFG-1451, app.js)
  if (sig !== fsSig) { fsSig = sig; bgSig = bsig; renderNight(); } else if (bsig !== bgSig) { bgSig = bsig; renderBg(); }
  renderGlance();
  if (typeof busySync === "function") busySync();   // the chats' working dots and the consoles' blinker follow the sessions' state (CFG-1717)
  return FS;
}
let fsSoon = 0;
function fsPollSoon() {   // after a switch: the Coordinator's lines take a few seconds; look more often meanwhile
  clearTimeout(fsSoon);
  let n = 0;
  const tick = async () => { await loadFS(); if (++n < 12 && (FS?.sending && !FS.sending.done || n < 3)) fsSoon = setTimeout(tick, 1500); };
  fsSoon = setTimeout(tick, 800);
}
let warnSig = null;
function sessWarn(fs) {   // once per crossing: "6 sessions run at once (2 on WSL, 4 on Z8) — more than 5 is …" (machines.js)
  const w = typeof Machines !== "undefined" ? Machines.warn(fs) : null, sig = w ? fs.live_total : null;
  if (sig === warnSig) return;
  warnSig = sig;
  if (w) toast(w, 9000);
}
function jobDone(job) {   // a toast once the Coordinator's lines are typed, or one was refused
  const key = job ? `${job.started}:${job.done}` : "";
  if (!job || !job.done || key === fsJob) { fsJob = key; return; }
  const first = !fsJob;
  fsJob = key;
  if (first) return;   // a job that ended before this page looked
  const bad = job.lines.find((l) => l.state === "failed");
  if (!bad) return toast(`Typed into the Coordinator: ${job.lines.map((l) => `“${l.line}”`).join(", then ")}`, 4500);
  toast(bad.why === "dialog" ? `The Coordinator waits at a question, so “${bad.line}” was not typed — answer it in its tab, then click again`
    : `The Coordinator did not take “${bad.line}”: ${bad.detail || bad.why}`, 7000);
}

function renderNight() {
  renderBar(); renderAccount(); renderMoon(); decorateTabs(); decorateQuestionTiles(); renderBg(); renderAc();
  renderPinned();   // another session's open question, pinned above the input box in this tab (CFG-1329, qpin-ui.js) — the same list as the "?"
  decoratePersonas(); renderBadge();   // each persona's session dots and "?" on the faces and the badge (CFG-1289, pstate-ui.js)
  acTickSync();   // the automatic cls's 1-s tick: on while a countdown is shown, off otherwise (CFG-1392, autocls-ui.js)
  const m = $("#nightmenu");   // an open ▾ follows the state — unless the user is in one of its fields
  if (m && !m.hidden && !m.contains(document.activeElement)) fillNightMenu();
}

// ---------- the top bar's Jobs: the long-running tasks (UN-118, CFG-1402) ----------
// They replaced "Now: <project> · last change …" (Settings › Audit log, UN-118). CFG-1402, the DEV 2026-12-09: "to save space and
// sensory overload in the top afos bar …", then "they should appear right of infrastructure under the title Jobs, with up to
// three bars below, and the dropdown show the details" and "home should be first, then infrastructure, then performance,
// then jobs and then settings": #focus in the row (index.html), its title with "+n" beyond three, a bar for each of the first
// three; a click opens #jobsmenu with every entry's words and bar. Night.jobs decides all of it; a poll redraws only what
// changed (CFG-1392) — the open dropdown included, which never takes the focus.
const GPU_SVG = '<svg viewBox="0 0 16 16" width="13" height="13" aria-hidden="true"><rect x="1.5" y="4" width="13" height="8" rx="1.5" fill="none" stroke="currentColor" stroke-width="1.4"/>' +
  '<circle cx="10.5" cy="8" r="2" fill="none" stroke="currentColor" stroke-width="1.2"/><path d="M4 6.5v3M6 6.5v3" stroke="currentColor" stroke-width="1.2"/></svg>';
const jobBar = (v) => el("span", { class: `jbar ${v.kind} ${v.state}`, "data-state": v.state }, v.fill ? el("i", { style: { width: v.fill + "%" } }) : null);
function renderBar() {
  const f = $("#focus"), h = f?.querySelector(".jh"), bars = f?.querySelector(".jbars");
  if (!h || !bars) return;
  const v = Night.jobs(FS?.tasks), q = Quiet;   // every value set only when it differs (CFG-1392)
  q.kids(h, "Jobs", v.more ? el("b", { class: "jn", text: `+${v.more}` }) : null);
  q.kids(bars, v.bars.map(jobBar));
  q.attr(f, "data-empty", v.empty);
  q.attr(f, "title", v.title);
  if ($("#jobsmenu")?.hidden === false) fillJobsMenu(v);   // the open dropdown follows, in place
}
function fillJobsMenu(v = Night.jobs(FS?.tasks)) {
  Quiet.kids($("#jobsmenu"), el("div", { class: "dm-hd", text: v.menuHead }), v.rows.length
    ? v.rows.map((r) => el("div", { class: `dm jm ${r.kind} ${r.state}`, "data-state": r.state }, r.gpu ? glyph(GPU_SVG) : null, el("span", { class: "tx", text: r.text }), jobBar(r)))
    : el("div", { class: "dm-none", text: v.none }));
}
function jobsMenu(open) {   // open / close the dropdown under the block (Esc and a click elsewhere close it too)
  const m = $("#jobsmenu"), f = $("#focus");
  if (!m || !f || open === !m.hidden) return;
  if (open) fillJobsMenu();
  m.hidden = !open;
  f.setAttribute("aria-expanded", String(open));
  if (!open) return;
  const r = f.getBoundingClientRect();
  m.style.left = `${Math.max(8, Math.min(r.left, innerWidth - m.offsetWidth - 8))}px`;
  m.style.top = `${r.bottom + 6}px`;
}

// ---------- the account chip (UN-115) with the weekly window (CFG-1269) ----------
const STATUS_SVG = {
  dnd: '<svg viewBox="0 0 16 16" width="15" height="15" aria-hidden="true"><circle cx="8" cy="8" r="6.6" fill="#e5534b"/><rect x="4" y="7" width="8" height="2" rx="1" fill="#fff"/></svg>',
  afk: '<svg viewBox="0 0 16 16" width="15" height="15" aria-hidden="true"><path d="M1.6 7.4 14.4 2.2 11.2 14 7.6 9.4z" fill="none" stroke="#6fc3c9" stroke-width="1.4" stroke-linejoin="round"/><path d="M7.6 9.4 14.4 2.2" stroke="#6fc3c9" stroke-width="1.2"/></svg>',
  care: '<svg viewBox="0 0 16 16" width="15" height="15" aria-hidden="true"><path d="M12.6 10.6A6 6 0 1 1 6.2 2.4a4.7 4.7 0 0 0 6.4 8.2z" fill="#f2b84b"/></svg>',
  none: '<svg viewBox="0 0 16 16" width="15" height="15" aria-hidden="true"><circle cx="8" cy="8" r="4.2" fill="#3fb950"/></svg>',
};
function renderAccount() {
  const a = $("#acct");
  if (!a) return;
  // every value set only when it differs (CFG-1392): the fleet-state poll calls this every time anything changed
  const st = Night.status(FS), u = FS?.usage, w = a.querySelector(".acct-week"), q = Quiet;
  q.attr(a, "data-status", st.key);
  q.html(a.querySelector(".acct-sym"), STATUS_SVG[st.key]);   // constants only
  q.text(a.querySelector(".acct-name"), FS?.user?.name || "");
  q.attr(w, "hidden", !u);
  q.attr(w, "data-band", u ? Night.weekBand(u.pct) : "");
  q.style(w.querySelector("i"), "width", `${Math.max(0, Math.min(100, u?.pct || 0))}%`);
  const tick = w.querySelector("b");
  q.attr(tick, "hidden", u?.expected == null);
  q.style(tick, "left", `${Math.max(0, Math.min(100, u?.expected || 0))}%`);
  const f = u?.five, fv = a.querySelector(".acct-five");   // CFG-1291: the 5-hour window beside the weekly one
  a.classList.toggle("has-five", !!f);
  q.attr(fv, "hidden", !f);
  q.attr(fv, "data-band", f ? Night.weekBand(f.pct) : "");
  q.style(fv.querySelector("i"), "width", `${Math.max(0, Math.min(100, f?.pct || 0))}%`);
  q.attr(a, "title", `${FS?.user?.name || "You"} — ${st.title}\n${Night.weekTitle(u)}${f ? "\n" + Night.fiveTitle(f) : ""}\nClick: your account (profile, what I know about you, onboarding)`);
}
async function accountPanel() {   // the account panel (UN-115, CFG-1263): profile things live with the account
  const fs = FS || await loadFS(), st = Night.status(fs);
  const sym = el("span", { class: "acct-sym" });
  sym.innerHTML = STATUS_SVG[st.key];
  return [el("div", { class: "isec account" }, el("h4", { text: fs?.user?.name || "You" }),
    el("div", { class: "acct-state" }, sym, el("span", { text: st.title })),
    el("div", { class: "w", text: fs?.user?.from === "profile" ? "Your name comes from your profile (the fleet's user profile)." : "Your name comes from the account this shell runs as — your profile does not name you." })),
  el("div", { class: "isec" }, el("h4", { text: "Weekly and 5-hour windows per account" }), (fs?.accounts || []).length
    ? fs.accounts.map((x) => el("div", { class: "irow acct-row" }, el("span", { text: `${x.active ? "● " : ""}${Night.weekTitle(x)}${x.plan ? " · " + x.plan : ""}${x.five ? "\n" + Night.fiveTitle(x.five) : ""}` }),
      el("div", { class: "acct-bars" + (x.five ? " two" : "") }, bar(x.pct || 0, "w-" + Night.weekBand(x.pct)),
        x.five ? bar(x.five.pct || 0, "w-" + Night.weekBand(x.five.pct)) : null)))   // CFG-1291: weekly | 5 h, side by side
    : el("div", { class: "w", text: "no account known (cswap's status is missing)" })),
  el("div", { class: "isec" }, el("h4", { text: "About you" }),   // moved here from Settings (the DEV: profile things live with the account)
    setRow("What I know about you", "the sources I may read to know you better — each one your call, changeable any time", () => onboarding(1, true)),
    // the first run again (CFG-1327 S2, UN-091): the chat alone, the Coordinator, what I may read, the desk and its priorities
    setRow("Run onboarding again", "the first run again: the chat alone, your Coordinator, what I may read, your desk and what comes first",
      async () => { closePanel(); await api("/api/firstrun", { op: "restart" }); await load(); })),
  el("div", { class: "isec" }, el("h4", { text: "Coming" }), el("div", { class: "row acct-coming" }, Nyi.GROUPS.account.map((k) => nyi(k, { class: "soft" }))))];
}
function auditPanel() {   // Settings › Audit log (UN-118): today the old "Now:" line of this desktop; the full log is CFG-1272
  const recent = (S?.items.projects || []).filter((p) => p.last).sort((a, b) => b.last - a.last)[0];
  return [el("div", { class: "isec settings audit" }, el("h4", { text: "Audit log" }),
    recent ? el("div", { class: "audit-now" }, "Now:", el("img", { src: art(recent.id), alt: "" }), el("b", { text: recent.name }), el("span", { text: `· last change ${ago(recent.last)}` }))
      : el("div", { class: "w", text: "Nothing changed in this desktop's projects in the last 60 days." }),
    el("div", { class: "w", text: "The project of this desktop that changed last. The full log — what changed where and when, for each desktop — comes later." }),
    nyi("audit-full", { class: "soft" })),
  el("div", { class: "isec" }, el("h4", { text: "Moved" }), el("div", { class: "w",
    text: "“What I know about you” and “Run onboarding again” are in your account now — the chip with your name at the top right." }))];
}

// ---------- the moon and its ▾ (Q-AFOS-NIGHT) ----------
// Its shape says care, its colour AFK and DND (CFG-1383, Night.symbol): a sun while care is off, the moon while care watches
// every live session, a sun at the horizon while it watches only some; the .disc is filled while the symbol is coloured (CSS)
const NIGHT_SVG = {
  sun: '<svg viewBox="0 0 24 24" width="17" height="17" aria-hidden="true" data-shape="sun"><circle class="disc" cx="12" cy="12" r="4.4" fill="none" stroke="currentColor" stroke-width="2"/>' +
    '<path d="M12 1.8v2.6M12 19.6v2.6M1.8 12h2.6M19.6 12h2.6M4.8 4.8l1.83 1.83M17.37 17.37l1.83 1.83M4.8 19.2l1.83-1.83M17.37 6.63l1.83-1.83" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>',
  moon: '<svg viewBox="0 0 24 24" width="17" height="17" aria-hidden="true" data-shape="moon"><path class="disc" d="M20.5 14.2A8.5 8.5 0 1 1 9.8 3.5a6.8 6.8 0 0 0 10.7 10.7z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/></svg>',
  dusk: '<svg viewBox="0 0 24 24" width="17" height="17" aria-hidden="true" data-shape="dusk"><path class="disc" d="M6.5 15a5.5 5.5 0 0 1 11 0z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/>' +
    '<path d="M2 15h20M7 19h10M12 4.6v2.6M4.65 7.65l1.83 1.83M19.35 7.65l-1.83 1.83" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>',
};
const moonBtn = () => document.querySelector("#bar [data-tr='moon']");
function renderMoon() {
  const b = moonBtn(), m = Night.moon(FS), sym = Night.symbol(FS);
  if (!b) return;
  if (b.dataset.icon !== sym.icon) { b.innerHTML = NIGHT_SVG[sym.icon]; b.dataset.icon = sym.icon; }   // constants only
  Quiet.attr(b, "data-tone", sym.tone);   // set only when it differs (CFG-1392)
  b.classList.toggle("night-on", m.on);
  b.classList.toggle("sending", m.busy);
  Quiet.attr(b, "title", m.title);
  Quiet.attr(b, "aria-label", m.on ? "Good morning" : "Good night");
  const more = document.querySelector("#bar [data-tr='moon-more']");
  if (more) Quiet.attr(more, "title", `Do not disturb, AFK, care — one by one; parked decisions: ${FS?.parked_total || 0}`);
}
async function nightPost(body, what) {
  const r = await api("/api/night", body);
  if (!r.ok) { toast(r.error || "nothing switched", 6000); return r; }
  if (r.lines) { FS = { ...(FS || {}), sending: { done: false, started: 0, lines: r.lines.map((line) => ({ line, state: "waiting" })) } }; renderMoon(); }
  toast(what(r), 6000);
  fsPollSoon();
  return r;
}
const typed = (lines) => lines.map((l) => `“${l}”`).join(", then ");
async function moonClick(e) {
  e?.stopPropagation();
  const morning = !!FS?.night;
  await nightPost({ op: morning ? "off" : "on" }, (r) => morning
    ? `Good morning — typing ${typed(r.lines)} into the Coordinator: DND and care end, AFK goes back to what it was`
    : `Good night — typing ${typed(r.lines)} into the Coordinator: do not disturb (AFK comes with it) and care for every live session`);
}
function nightMenu(anchor) {
  const m = $("#nightmenu");
  if (!m.hidden && m._anchor === anchor) { m.hidden = true; return; }
  m._anchor = anchor;
  fillNightMenu();
  m.hidden = false;
  const r = anchor.getBoundingClientRect();
  m.style.left = `${Math.max(8, Math.min(r.right - m.offsetWidth, innerWidth - m.offsetWidth - 8))}px`;
  m.style.top = `${r.bottom + 6}px`;
}
function fillNightMenu() {
  const m = $("#nightmenu"), fs = FS || {}, care = fs.care, careOn = care?.state === "active" || care?.state === "armed";
  const live = Object.entries(fs.sessions || {}).filter(([n, s]) => s.live && n !== fs.coordinator).map(([n]) => n);
  const sw = (k, on, label, small, act) => el("button", { class: "nm-sw" + (on ? " on" : ""), "data-sw": k, title: on ? `switch ${label} off` : `switch ${label} on`,
    onclick: async (e) => { e.stopPropagation(); await act(!on); fillNightMenu(); } }, el("span", { class: "tg" }), el("b", { text: label }), el("small", { text: small }));
  const scoped = new Set(care?.scope || []);
  const every = el("input", { type: "radio", name: "nm-scope", checked: !careOn || !scoped.size, onchange: () => boxes.forEach((b) => { b.disabled = true; }) });
  const chosen = el("input", { type: "radio", name: "nm-scope", checked: careOn && !!scoped.size, onchange: () => boxes.forEach((b) => { b.disabled = false; }) });
  const boxes = live.map((n) => el("input", { type: "checkbox", "data-project": n, checked: scoped.has(n), disabled: !careOn || !scoped.size }));
  const limit = el("input", { type: "number", min: "50", max: "90", step: "5", value: careOn ? String(care.threshold) : "",
    placeholder: fs.care_default ? String(fs.care_default) : "default" });
  const careWords = () => ({ projects: chosen.checked ? boxes.filter((b) => b.checked).map((b) => b.dataset.project) : [], threshold: limit.value.trim() });
  const careSend = async (on) => {
    const w = careWords();
    if (on && Night.careLine(true, w.projects, w.threshold) === null) return toast("A restart limit from 50 to 90 %, please");
    // CFG-1751: the caretaker is the session care runs in (FS.care.project, e.g. fleet-care) — not necessarily the Coordinator
    return nightPost({ op: "care", on, ...w }, (r) => `Typing ${typed(r.lines)} into the Coordinator` +
      (on ? " — the session care runs in is the caretaker; lines typed below web pages go to it while care is on" : ""));
  };
  const parked = fs.parked || [];
  m.replaceChildren(el("div", { class: "dm-hd", text: "Good night — the parts one by one" }),
    sw("dnd", !!fs.dnd?.on, "Do not disturb", "messages held for one digest, decisions parked; AFK comes with it",
      (on) => nightPost({ op: "dnd", on }, (r) => `Typing ${typed(r.lines)} into the Coordinator`)),
    sw("afk", !!fs.afk?.on, "AFK (Telegram)", "questions and permissions go to Telegram",
      async (on) => { const r = await api("/api/night", { op: "afk", on }); toast(r.ok ? `AFK is ${on ? "on" : "off"}` : r.error || "AFK unchanged"); await loadFS(); }),
    sw("care", careOn, "Care", careOn ? `${care.project || "the caretaker"} cares for ${scoped.size ? [...scoped].join(", ") : "every live session"}, restarting at ${care.threshold} %`
      : "the caretaker restarts sessions that run out of context", careSend),
    el("div", { class: "nm-care" },
      el("label", { class: "nm-every" }, every, "every live session"),
      el("label", { class: "nm-chosen" }, chosen, "only:"),
      el("div", { class: "nm-scope" }, live.length ? live.map((n, i) => el("label", {}, boxes[i], n)) : el("span", { class: "w", text: "no other live session" })),
      el("label", { class: "nm-limit", title: "care's restart limit: a session restarts at this context share (50–90 %); empty = this machine's default" }, "restart at", limit, "%"),
      el("button", { class: "soft nm-apply", text: careOn ? "Apply" : "Start care", onclick: async (e) => { e.stopPropagation(); $("#nightmenu").hidden = true; await careSend(true); } })),
    el("div", { class: "dm-hd nm-parked-hd", text: `Parked decisions (${parked.length})` }),
    ...(parked.length ? parked.map((d) => el("button", { class: "dm nm-pk", "data-project": d.project, title: `open ${d.project}: its session asks it when DND ends or the user is back`,
      onclick: () => { $("#nightmenu").hidden = true; openTab(d.project); } }, el("b", { text: d.project }), el("span", { text: d.id || d.text ? [d.id, d.text].filter(Boolean).join(" ") : "(confidential)" })))
      : [el("div", { class: "dm-none", text: "none — under DND the sessions park what only you can decide, and ask it when DND ends" })]));
}

// ---------- a session tab: ↻▾ ☾ badge ring (Q-AFOS-TABSTATE, CFG-1269) ----------
function ringEl(x) {
  const g = Night.ring(x.pct), s = el("span", { class: "tring", "data-band": x.band, title: Night.ringTitle(x) });
  s.innerHTML = `<svg viewBox="0 0 12 12" width="12" height="12" aria-hidden="true"><circle class="trk" cx="6" cy="6" r="${g.r}"/>` +
    `<circle class="arc" cx="6" cy="6" r="${g.r}" stroke-dasharray="${g.dash[0].toFixed(2)} ${g.dash[1].toFixed(2)}" transform="rotate(-90 6 6)"/></svg>`;   // numbers only
  return s;
}
function tabState(p) {
  // no mark for its agents and jobs running in the background (CFG-1392, the DEV 2026-12-09: "the background jobs with their
  // spinners dont need to be shown in the tab button at all, we have the bottom bar showing them in each session tab
  // anyways. the tab being there tells me sth is happening in it, if i want to know what i can open it") — the open tab's
  // strip above its input lists them (CFG-1270, bg-ui.js)
  const s = FS?.sessions?.[p], kids = [];
  if (!s) return kids;
  if (s.live) {
    const lp = s.loop;
    // CFG-1477 (the user 2026-12-12: "should be yellow loop circle blinking, "this session is restarting for fresh context" and
    // the x stays gray"; "THE loop circle thats already in the tab button should blink"): while the session clears and restarts
    // this very ↻ blinks yellow with his sentence as its title, and a click types nothing (a `loop` line now would void the
    // restart's shutdown) — it says why; the × beside it stays gray (app.js endPaint)
    const rs = typeof tabRestarting === "function" && tabRestarting(p);
    kids.push(el("button", { class: "tloop" + (lp?.on ? " on" : lp?.state === "ended" ? " ended" : "") + (rs ? " restarting" : ""), text: "↻",
      title: rs ? EndTab.RESTART_T : Night.loopTitle(lp),
      onclick: (e) => { e.stopPropagation(); if (tabRestarting(p)) return toast(EndTab.loopToast(p), 6000); loopSend(p, { mode: lp?.on ? "off" : "on" }); } }),
    el("button", { class: "tloop-more", text: "▾", title: `${p}: loop until no work, N restarts, a time, items — or off`,
      onclick: (e) => { e.stopPropagation(); loopMenu(p, e.currentTarget); } }));
  }
  if (s.question) kids.unshift(qBadge(p));   // it asks: the ? first, until the round is answered (Q-1283-SIGNAL)
  const sb = staleBadge(s);   // CFG-1766: its status is not known — the list probe failed
  if (sb) kids.unshift(sb);
  if (s.care) kids.push(el("span", { class: "tcare", text: "☾", title: `under care: ${FS.care?.project || "the caretaker"} watches ${p} and restarts it at ${FS.care?.threshold} % context` }));
  if (s.parked?.length) kids.push(el("span", { class: "tpark", text: String(s.parked.length), title: Night.parkedTitle(s.parked) }));
  if (s.ctx) kids.push(ringEl(s.ctx));
  const wt = wtBadge(s);   // CFG-1531: it runs in a worktree of its project
  if (wt) kids.push(wt);
  const cls = acMark(p);   // the automatic cls's mark from 50 % (CFG-1242 S2, autocls-ui.js): warn, idle, countdown, postponed, running
  if (cls) kids.push(cls);
  return kids;
}
// the marks beside a session tab's name — ONE function for the chat's row and every chat widget's row (CFG-1494, the user: the
// tab in the widget "doesn't show the loop symbol", "and also not the context fill symbol"): ↻▾ the loop control, ☾ under care,
// the parked-decisions badge, the CRI context ring, the ? of a question, the automatic cls's mark; decorateTabs refreshes them
// in every row on each fleet-state change
const tabMarks = (p) => el("span", { class: "tst", "data-tab": p }, tabState(p));
// CFG-1531: "worktree: <name>" while the session runs in a worktree of its project (Night.worktree) — on its tab (tabState) and
// in its pane's head (panes-ui.js paneArea, refreshed with the marks below); nothing otherwise
const wtBadge = (s) => { const w = s?.live ? Night.worktree(s.worktree) : null; return w ? el("span", { class: "twt", text: w.text, title: w.title }) : null; };
// CFG-1766: the list probe failed — the session is kept from the last good list, "status unknown" on its tab (the whole label its
// hover), the whole label in its pane's head; nothing while the probe answers (probe.js)
const staleBadge = (s, full) => { const l = s?.live && typeof Probe !== "undefined" ? Probe.of(s) : null;
  return l ? el("span", { class: "tstale", text: full ? l : Probe.SHORT, title: `${l} — the session list did not answer, so AFOS shows the last one it got; a session goes only when a list that answered does not have it` }) : null; };
function decorateTabs() {   // each tab's marks, replaced only where they changed (CFG-1392)
  if (typeof endPaint === "function") endPaint();   // the × red and blinking while its session shuts down — the chat's row and the widgets' (CFG-1451, app.js)
  for (const t of fsTabs()) {
    Quiet.kids(t, tabState(t.dataset.tab));
    const tab = t.closest(".tab");   // CFG-1321 Q-1321-3: grey while its machine has not answered, back when it does
    if (tab && typeof Machines !== "undefined") { const off = Machines.down(t.dataset.tab, FS); tab.classList.toggle("unreach", !!off); if (off) Quiet.attr(tab, "title", tab.title.replace(/ — \S+ has not answered.*$/, "") + ` — ${Machines.sinceText(off)}`); }
    if (tab && typeof Probe !== "undefined") {   // CFG-1766: kept from the last good list — its hover leads with the label
      const l = Probe.label(t.dataset.tab, FS, null), base = tab.title.replace(/^status unknown[^\n]*\n/, "");
      tab.classList.toggle("stale", !!l);
      Quiet.attr(tab, "title", l ? `${l}\n${base}` : base);
    }
  }
  // CFG-1531: the worktree badge; CFG-1766: the whole "status unknown — probe slow (…)" label
  for (const w of document.querySelectorAll(".pane-hd .pwt[data-tab]")) Quiet.kids(w, [staleBadge(FS?.sessions?.[w.dataset.tab], true), wtBadge(FS?.sessions?.[w.dataset.tab])].filter(Boolean));
}
// ---------- a session that asks (Q-1283-SIGNAL, UN-052) ----------
// the DEV 2026-12-04: a "?" badge on the session's tab and on its project tile until the question is answered. The flag is the
// server's `question` per session (its transcript holds an open AskUserQuestion, or its record says waiting), polled with the
// fleet state; the tab badge rides on tabState, the tiles (and the sub-project cloud) are decorated here and after every render.
const qBadge = (p) => el("span", { class: "tq", text: "?", title: `${p} asks you a question — answer it in the card above the input box, or open its tab` });
function decorateQuestionTiles() {   // runs after every render and every fleet-state change: also the tiles' sub-live mark
  if (!S) return;
  const sub = new Set(Night.subLive(S.items.projects));
  for (const p of S.items.projects) {
    const asks = !!FS?.sessions?.[p.name]?.question;
    for (const t of document.querySelectorAll(`.tile[data-id="${CSS.escape(p.id)}"], .cloud .sub[data-id="${CSS.escape(p.id)}"]`)) {
      const had = t.querySelector(":scope > .tq");
      if (asks && !had) t.append(qBadge(p.name)); else if (!asks && had) had.remove();
      // CFG-1381: a parent whose sub-project has a live session (the DEV: "the same golden border … but dashed line"), style.css
      if (t.classList.contains("tile")) t.classList.toggle("sub-live", sub.has(p.name));
      // CFG-1766: the list probe failed — the tile's line says "status unknown — probe slow (…)" until a list answers again
      const st = t.classList.contains("tile") && typeof Probe !== "undefined" ? t.querySelector(":scope > .txt > .st") : null;
      if (st) {
        const l = Probe.label(p.name, FS, FS ? null : p.live);
        if (l) { if (st.dataset.was === undefined) st.dataset.was = st.textContent; Quiet.text(st, l); }
        else if (st.dataset.was !== undefined) { Quiet.text(st, st.dataset.was); delete st.dataset.was; }
        t.classList.toggle("stale", !!l);
      }
      // CFG-1392 (the DEV: "Animate only while busy"): its GIF while the session works, its still first frame otherwise — the
      // picture's address set only when the state changed (tilePic, app.js)
      const img = p.agif && t.classList.contains("tile") ? t.querySelector(":scope > img") : null;
      if (img) Quiet.attr(img, "src", tilePic(p));
    }
  }
}
async function loopSend(p, body) {
  $("#loopmenu").hidden = true;
  const r = await api(`/api/session/${encodeURIComponent(p)}/loop`, body);
  toast(r.ok ? `${p}: typed “${r.sent}” — ${body.mode === "off" ? "its loop ends" : "it loops: clears and restarts itself until the limit"}`
    : r.why === "dialog" ? `${p} waits at a question, so “${Night.loopLine(body)}” was not typed — answer it first` : `${p}: ${r.error || "not typed"}`, 5000);
  fsPollSoon();
}
async function loopMenu(p, anchor) {
  const m = $("#loopmenu");
  if (!m.hidden && m._anchor === anchor) { m.hidden = true; return; }
  m._anchor = anchor;
  const lp = FS?.sessions?.[p]?.loop;
  const go = (mode, read) => el("button", { class: "lm-go", text: "▸", title: "type it into the session", onclick: (e) => { e.stopPropagation(); send(mode, read()); } });
  const send = (mode, extra) => { const body = { mode, ...extra }; if (!Night.loopLine(body)) return toast(BAD[mode]); loopSend(p, body); };
  const BAD = { count: "A restart count from 1 to 99, please", until: "A time as HH:MM, please (00:00 to 23:59)", items: "Backlog items like CFG-1259, please" };
  const n = el("input", { class: "lm-n", type: "number", min: "1", max: "99", value: "3", onkeydown: (e) => { if (e.key === "Enter") send("count", { n: +n.value }); } });
  const at = el("input", { class: "lm-at", value: "06:00", placeholder: "HH:MM", maxlength: "5", onkeydown: (e) => { if (e.key === "Enter") send("until", { at: at.value.trim() }); } });
  const items = el("input", { class: "lm-items", placeholder: "CFG-1259 CFG-1269", onkeydown: (e) => { if (e.key === "Enter") send("items", { items: Night.parseItems(items.value) }); } });
  const picks = el("div", { class: "lm-picks" });
  const row = (mode, ...kids) => { const d = Night.LOOP_MODES.find((x) => x.mode === mode); return el("div", { class: "dm lm", "data-mode": mode, title: d.hint }, el("b", { text: d.label }), ...kids); };
  m.replaceChildren(el("div", { class: "dm-hd", text: `Loop ${p}${lp?.on ? " — " + lp.left : ""}`, title: lp?.on ? lp.left : `${p} is not looping` }),
    el("button", { class: "dm lm", "data-mode": "on", title: Night.LOOP_MODES[0].hint, onclick: () => send("on") }, el("b", { text: Night.LOOP_MODES[0].label }), el("small", { text: "loop" })),
    row("count", n, go("count", () => ({ n: +n.value }))),
    row("until", at, go("until", () => ({ at: at.value.trim() }))),
    row("items", items, go("items", () => ({ items: Night.parseItems(items.value) })), picks),
    el("button", { class: "dm lm", "data-mode": "off", disabled: !lp?.on, title: Night.LOOP_MODES[4].hint, onclick: () => send("off") }, el("b", { text: "Off" }), el("small", { text: "loop off" })));
  m.hidden = false;
  const r = anchor.getBoundingClientRect();
  m.style.left = `${Math.max(8, Math.min(r.left, innerWidth - m.offsetWidth - 8))}px`;
  m.style.top = `${r.bottom + 4 + m.offsetHeight <= innerHeight - 48 ? r.bottom + 4 : Math.max(8, r.top - m.offsetHeight - 4)}px`;
  // the project's items in progress as quick picks (its backlog's [>]: the Board's "In progress")
  const b = await getJSON(`/api/board?project=${encodeURIComponent(p)}`, { cards: [] });
  const ids = (b.cards || []).filter((c) => c.state === "progress").slice(0, 8);
  picks.replaceChildren(...ids.map((c) => el("button", { class: "chip", text: c.id, title: c.title,
    onclick: (e) => { e.stopPropagation(); items.value = [...new Set([...Night.parseItems(items.value), c.id])].join(" "); } })));
}

// ---------- wiring (the elements are in index.html; app.js — $, el, api … — loads after this file, so nothing here may
// use it before the first click or poll) ----------
moonBtn()?.addEventListener("click", moonClick);
document.querySelector("#bar [data-tr='moon-more']")?.addEventListener("click", (e) => { e.stopPropagation(); nightMenu(e.currentTarget); });
document.querySelector("#acct")?.addEventListener("click", (e) => { e.stopPropagation(); openPanel("account"); });
document.querySelector("#focus")?.addEventListener("click", () => jobsMenu(!!$("#jobsmenu")?.hidden));   // the top bar's Jobs (CFG-1402)
document.addEventListener("click", (e) => {
  for (const [id, keep] of [["nightmenu", "[data-tr='moon-more']"], ["loopmenu", ".tloop-more"]]) {
    const m = document.getElementById(id);
    if (m && !m.hidden && !m.contains(e.target) && !e.target.closest(keep)) m.hidden = true;
  }
  if (!e.target.closest?.("#jobsmenu, #focus")) jobsMenu(false);
});
document.addEventListener("keydown", (e) => { if (e.key === "Escape") jobsMenu(false); });
