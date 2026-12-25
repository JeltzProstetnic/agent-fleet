"use strict";
// Each persona's sessions, accumulated (CFG-1289, UN-122) — the DOM half; the rules are static/pstate.js, the dots the
// server's (GET /api/fleet-state `personas`, aos/pstate.py). The DEV: "the accumulated session state of each persona must be
// reflected in the ui. when one of <the coordinator's> sessions has a question, or <the companion> has a question in any of
// the active sessions, a
// question mark symbol should appear and when clicking on it the chat switches to that session. colored dots mark the number
// of sessions with them active, with color coded states".
// - Every face in the chat's team strip and in the persona overlay carries its persona's dots (6 at most, the most urgent
//   first, then "+N"; hover lists every session) and an amber "?" while any of her sessions waits at a question — a click on
//   it switches the chat to the session that has waited longest, each further click to the next (Q-1289-WHERE, -OVERFLOW,
//   -MULTIQ). A session's face is the persona answering there now (Q-1289, the face question; the server reads the transcript).
// - The badge top left (CFG-1225's, with the user's AFOS logo in place of the face): the accumulated state of ALL personas —
//   up to 6 dots across every session, "+N", a "?" whose click goes to the oldest waiting question across all personas; a
//   click elsewhere shows the team (as before). A double click collapses it to one dot in the most urgent state; the badge is
//   on every layout and starts as the dot where the team is visible, as the badge where it is not (Q-1289-BADGEFACE,
//   -ONEDOT, -LAYOUTS). Where it sits: top left, or for either taskbar choice the left end of AFOS's own bottom bar, beside
//   the desktop chip (Q-1289-WEBTASK) — picked with the logo in onboarding and in Settings › Appearance (Q-1289-LOGO).
// Uses app.js's el, api, toast, getJSON, openTab, chatOnDesk, byId, S, activeTab and night-ui.js's FS — all defined by the time
// anything here runs (app.js loads last; nothing here runs before the first render or poll).
const PQ_CURSOR = {};   // per persona id (the badge: "*"): the project whose question a click opened last (Q-1289-MULTIQ)
const nowS = () => Date.now() / 1000;
const teamVisible = () => chatOnDesk() && !S?.areas?.team?.hidden && !phoneOn();   // the strip is drawn inside the chat widget (UN-056); on a phone it is behind the top bar's button (CFG-1310)
const badgeExpanded = () => PState.expanded(teamVisible(), localStorage);
const personaDots = (id) => FS?.personas?.[id]?.dots || [];

function dotsRow(dots, max = 6) {   // the most urgent first, then +N; the hover lists every session with its state
  const { shown, more } = PState.cut(dots, max);
  return el("span", { class: "pdots", title: PState.title(dots, nowS()) },
    shown.map((d) => el("span", { class: "sdot", "data-state": d.state, "data-wait": d.wait || null, title: PState.line(d, nowS()) })),   // CFG-1756: a workflow wait's ring
    more ? el("span", { class: "pmore", text: `+${more}` }) : null);
}
function qButton(dots, who, key) {   // the amber "?": a click opens the question waited on longest, the next click the next
  const n = PState.questions(dots).length;
  if (!n) return null;
  // the click reads the dots as they are then: a "?" that looks the same is kept across polls (CFG-1392)
  return el("button", { class: "pq", text: "?", "data-n": n,
    title: `${who}: ${n} question${n > 1 ? "s" : ""} waiting — click: the one waited on longest, then the next`,
    onclick: (e) => { e.stopPropagation(); openQuestion(key, key === "*" ? PState.all(FS?.personas) : personaDots(key)); }, ondblclick: (e) => e.stopPropagation() });
}
function openQuestion(key, dots) {
  const p = PState.next(dots, PQ_CURSOR[key] ?? null);
  if (!p) return;
  PQ_CURSOR[key] = p;
  $("#personamenu").hidden = true;
  openTab(p);   // the tab opens scrolled to its question card (Q-1283-SIGNAL)
  if (!chatOnDesk()) toast(`${p}'s question is in its tab, but the chat is not on this desk — say "show chat"`);
}
function pstateRow(id) {   // a face's row: built with the strip (so the team's fit measures it) and refreshed on every poll
  const dots = personaDots(id), name = byId(id)?.name || id.split(":")[1];
  return el("div", { class: "pstate" }, dotsRow(dots), qButton(dots, name, id));
}
function decoratePersonas() {   // every face in the strip and in the overlay: its row made to look as it should now, in place
  // (CFG-1392: a dot redrawn restarted its pulse; its hover's "asked 4 min ago" changes once a minute and is only written);
  // the row's one listener, the "?", reads the dots when clicked
  for (const node of document.querySelectorAll(".persona[data-id]")) {
    const fresh = pstateRow(node.dataset.id), old = node.querySelector(":scope > .pstate");
    if (old) Quiet.morph(old, fresh); else (node.querySelector(".pface") || node).after(fresh);
  }
}

// ---------- the badge top left (or in the taskbar): the logo with every persona's dots, or the one accumulated dot ----------
// Q-1289-FACE (the DEV 2026-12-05, "Face as default logo"): the "persona" choice — first and default — is the active persona's
// portrait, so the badge follows Coordinator → Companion; a mark or an upload has its own url
const logoSrc = (active, url) => (!active || active === "persona" || !url ? art(activePersona()) : url);
function placeBadge(m) {   // Q-1289-WEBTASK: either taskbar choice = the left end of AFOS's bottom bar, beside the desktop chip
  // on a phone the taskbar is not shown (CFG-1310): the badge stays in the top bar whatever the user's taskbar choice
  const slot = $("#tb-badge"), brand = $("#bar .brand"), inTb = PState.inTaskbar(S?.logo?.place) && !phoneOn();
  if (inTb && m.parentElement !== slot) slot.prepend(m);
  else if (!inTb && m.parentElement !== brand) brand.prepend(m);
  Quiet.attr(slot, "hidden", !inTb);
  $("#taskbar").classList.toggle("has-badge", inTb);
}
function renderBadge() {
  const m = $("#brand-mark"), wrap = m?.querySelector(".bwrap"), img = wrap?.querySelector("img.logo");
  if (!wrap || !S) return;
  placeBadge(m);
  const dots = PState.all(FS?.personas), worst = PState.worst(dots), on = badgeExpanded(), url = logoSrc(S.logo?.active, S.logo?.url);
  // every value set, every row replaced only when it differs (CFG-1392): this runs on every fleet-state change and every 3 s
  m.classList.toggle("badge", on);
  if (typeof personaTicks === "function") personaTicks(on);   // its 3-s poll only while it is the badge (CFG-1392, app.js)
  m.classList.toggle("working", on && worst === "working");   // UN-092: it grows while work is going on, shrinks into the bar idle
  Quiet.attr(m, "data-state", worst);
  Quiet.style(m, "--badge-work", TEAM_PX[1] / 2 + "px");
  Quiet.attr(m.querySelector(":scope > .dot"), "data-state", worst);
  if (img.getAttribute("src") !== url) img.src = url;
  [...wrap.childNodes].filter((n) => n.nodeType === 3).forEach((n) => n.remove());   // stray text (the "null" the DEV saw)
  const row = wrap.querySelector(":scope > .pdots"), q = wrap.querySelector(":scope > .pq"), freshQ = qButton(dots, "Your team", "*");
  if (row) Quiet.morph(row, dotsRow(dots)); else wrap.append(dotsRow(dots));   // the dots keep pulsing, a changed hover is only written
  if (q && freshQ) Quiet.morph(q, freshQ); else if (q) q.remove(); else if (freshQ) wrap.append(freshQ);   // no question: no "?" (never "null")
  const n = dots.length, sum = `${n} session${n === 1 ? "" : "s"} · ${PState.word(worst)}`;
  Quiet.attr(m, "title", on ? `Your team — ${sum}\n${PState.title(dots, nowS())}\nClick: your team; double-click: only the one status dot`
    : `Your team — ${sum}. Double-click: the badge with your AFOS logo and every session's dot`);
}
function toggleBadge() {   // a double click on the badge or on the dot: switched, remembered for this kind of layout (Q-1289-LAYOUTS)
  localStorage.setItem(PState.badgeKey(teamVisible()), badgeExpanded() ? "off" : "on");
  $("#personamenu").hidden = true;
  renderBadge();
}

// ---------- the logo picker (Q-1289-LOGO): built-in marks, "Upload your own", the badge's place — onboarding and Settings ----------
function logoPicker() {
  const box = el("div", { class: "logo-pick" }, el("div", { class: "w", text: "Reading …" }));
  const apply = (lg) => { S.logo = { active: lg.active, url: lg.url, place: lg.place }; renderBadge(); };
  const pick = async (body) => {
    const r = await api("/api/logo", body);
    if (!r.ok) { toast(r.error || "not saved"); return; }
    apply(r.logo); fill(r.logo);
  };
  const upload = async (f) => {
    if (!f) return;
    const r = await (await fetch("/api/logo/upload", { method: "POST", headers: { "Content-Type": f.type || "application/octet-stream" }, body: f })).json();
    if (!r.ok) { toast(r.error || "not uploaded"); return; }
    apply(r.logo); fill(r.logo); toast("Your logo is on the badge");
  };
  const fill = (lg) => {
    const file = el("input", { type: "file", accept: "image/png,image/gif,image/svg+xml", hidden: true, onchange: (e) => upload(e.target.files[0]) });
    const opt = (id, label, url, on) => el("button", { class: "logo-opt" + (on ? " on" : ""), "data-logo": id, title: on ? `${label} — your AFOS logo` : `make ${label} your AFOS logo`,
      onclick: () => pick({ logo: id }) }, el("img", { src: url, alt: "" }), el("span", { text: label }));
    box.replaceChildren(
      el("div", { class: "logo-grid" }, lg.logos.map((l) => opt(l.id, l.label, logoSrc(l.id, l.url), lg.active === l.id)),
        lg.upload ? opt("upload", "Your own", lg.upload + "?v=" + Date.now(), lg.active === "upload") : null,
        el("button", { class: "logo-opt logo-upload", title: "a PNG, SVG or GIF of your own, shown cropped round", onclick: () => file.click() }, el("span", { class: "plus", text: "+" }), "Upload your own"), file),
      el("div", { class: "logo-place" }, el("b", { text: "Where the badge sits" }), lg.places.map((p) => el("label", { title: p.how },
        el("input", { type: "radio", name: "logo-place", value: p.id, checked: lg.place === p.id, onchange: () => pick({ place: p.id }) }), el("span", { text: p.label })))),
      el("div", { class: "w", text: "The badge shows your logo with one dot per session across your whole team — a click on it shows the team, a double click leaves only the one status dot." }));
  };
  getJSON("/api/logo", null).then((lg) => (lg ? fill(lg) : box.replaceChildren(el("div", { class: "w", text: "the logo settings could not be read" }))));
  return box;
}
function appearancePanel() {   // Settings › Appearance
  return [el("div", { class: "isec appearance" }, el("h4", { text: "Appearance" }),
    el("div", { class: "w", text: "Your AFOS logo: the badge top left (or in the taskbar) shows it with every persona's session dots." }), logoPicker())];
}
