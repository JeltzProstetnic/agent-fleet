"use strict";
// The console view's look (CFG-1324, UN-129 — the DEV: "i need font size IN the console to be the size of the font in the textbox
// i am writing into and some controls/settings like colors, font sizes, background opacity and color"). The DOM half, on
// static/conprefs.js: every .console the page draws is styled from this device's settings (conPrefs). CFG-1362 (the DEV 2026-12-08:
// "font size settings in console view should be stored per machine, not global"): they are kept in this browser's
// localStorage ("aos.console"), so the PC, a Steam Deck and the phone each keep their own when one AFOS serves them all; a
// device without its own takes the server's console.json (S.console, the value kept before) once as its starting point, and
// the page no longer writes the server's copy. The gear beside chat | console in the console's header opens the controls in
// a popover (Q-1324-WHERE, #conpop at the body level like the other menus, so no tab row clips it); the same controls sit
// under Settings › Console (consolePanel). A colour or the slider shows its effect while it moves and is saved when let go;
// the size is saved on Enter or blur and by the − + steps; "Reset to theme" puts everything back (Q-1324-COLOURS). Uses
// app.js's el / toast / S at call time only (app.js loads last).
const CON_GEAR_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="3.2" fill="none" stroke="currentColor" stroke-width="2"/>'
  + '<path d="M12 2.5v3M12 18.5v3M2.5 12h3M18.5 12h3M5.3 5.3l2.1 2.1M16.6 16.6l2.1 2.1M5.3 18.7l2.1-2.1M16.6 7.4l2.1-2.1" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>';

function conInputPx() {   // the input box's computed text size — the console's default (Q-1324-WHERE); the page's when no box is drawn
  const n = document.querySelector("#chat-in") || document.body;
  return parseFloat(getComputedStyle(n).fontSize) || 16;
}
const CON_KEY = "aos.console";   // this device's console settings (CFG-1362)
let CON_LIVE = null;   // a colour or the slider moving: shown at once, kept when let go
function conKeep(p) { try { localStorage.setItem(CON_KEY, JSON.stringify(p)); } catch { /* no storage: shown, not kept */ } }
function conPrefs() {   // this device's settings, with the server's theme; the first time, the server's settings become its own
  let raw = null;
  try { raw = localStorage.getItem(CON_KEY); } catch { /* no storage: the server's, every time */ }
  const srv = typeof S !== "undefined" && S ? S.console : null, d = ConPrefs.device(raw, srv);
  if (d.migrate) conKeep(d.prefs);
  return d.prefs && { ...d.prefs, theme: srv?.theme };
}
const conNow = () => CON_LIVE || conPrefs();
function conStyle(node) {   // a .console element: the colour variables from the device's settings; the size inline, else inherited like the input box's
  if (!node) return node;
  const v = ConPrefs.vars(conNow());
  for (const [k, val] of Object.entries(v)) if (k !== "--con-size") node.style.setProperty(k, val);
  node.style.fontSize = v["--con-size"] || "";
  return node;
}
// CFG-1405 (the DEV 2026-12-09: "the queued messages should appear in same color (incl background) as user text in console when in
// console mode."): the send queue above the input box (app.js renderSendQ) in the console view — class "con" — takes his
// lines' colour and the console's background from the same settings; only those two, never the console's text size
function conQueue(node) {
  if (!node || !node.classList.contains("con")) return node;
  const v = ConPrefs.vars(conNow());
  node.style.setProperty("--con-user", v["--con-user"]);
  node.style.setProperty("--con-bg", v["--con-bg"]);
  return node;
}
const conConsoles = () => document.querySelectorAll(".log .console");   // the chat's, its panes' and the chat widgets' (Q-1455-B1)
const conQueues = () => document.querySelectorAll(".sendq.con");
function conRestyle() {   // the look and every open set of controls follow the device's settings
  conConsoles().forEach(conStyle);
  conQueues().forEach(conQueue);
  document.querySelectorAll(".conset:not(.chatset)").forEach(conFill);   // the chat's controls are chatprefs-ui.js's (CFG-1357)
}
function conPreview(body) {   // while a colour or the slider moves: the console follows at once; kept on change
  if (!body) return;
  CON_LIVE = { ...(conNow() || {}), ...body };
  conConsoles().forEach(conStyle);
  conQueues().forEach(conQueue);
}
function conSave(body) {   // a change kept on this device (CFG-1362) — never on the server, whose copy is a new device's start
  CON_LIVE = null;
  const next = body && ConPrefs.apply(conPrefs(), body);
  if (next) conKeep(next);
  else if (body) toast("not saved");
  conRestyle();   // no change (an unreadable size), or refused: the controls back to what is kept
}
// another tab of this browser changed them: this one follows
addEventListener("storage", (e) => { if (e.key === CON_KEY && typeof S !== "undefined" && S) conRestyle(); });
function conFill(box) {   // the controls' values from the device's settings: the set value, else the theme's — the size: the input box's
  const p = conNow(), e = ConPrefs.effective(p, conInputPx());
  for (const n of box.querySelectorAll("[data-con]")) {
    const k = n.dataset.con;
    if (document.activeElement === n && k === "size") continue;   // not under the user's fingers
    n.value = k === "size" ? ConPrefs.px(e.size) : k === "opacity" ? String(Math.round(e.opacity * 100)) : e[k];
  }
  box.querySelector(".con-sizenote").textContent = ConPrefs.sizeNote(p, conInputPx());
  box.querySelector(".con-opv").textContent = Math.round(e.opacity * 100) + " %";
  box.querySelector(".con-reset").disabled = ConPrefs.isTheme(p);
}
function conControls() {   // the same controls in the gear's popover and under Settings › Console
  const row = (label, ...kids) => el("div", { class: "con-row" + (label === "Text size" ? " size" : "") }, el("span", { class: "con-lab", text: label }), ...kids);
  const sizeIn = el("input", { class: "con-size", type: "number", "data-con": "size", min: String(ConPrefs.SIZE.min), max: String(ConPrefs.SIZE.max), step: "0.5",
    title: "the console's text size in px — emptied, it is the input box's again",
    onchange: () => conSave(ConPrefs.change("size", sizeIn.value)), onkeydown: (e) => { if (e.key === "Enter") sizeIn.blur(); } });
  const stepBtn = (dir) => el("button", { class: "mini con-step", "data-dir": String(dir), text: dir > 0 ? "+" : "−", title: dir > 0 ? "bigger" : "smaller",
    onclick: () => conSave({ size: ConPrefs.step(ConPrefs.effective(conPrefs(), conInputPx()).size, dir) }) });
  const color = (k, title) => el("input", { type: "color", "data-con": k, title,
    oninput: (e) => conPreview(ConPrefs.change(k, e.target.value)), onchange: (e) => conSave(ConPrefs.change(k, e.target.value)) });
  const opv = el("span", { class: "con-opv" });
  const op = el("input", { type: "range", "data-con": "opacity", min: "0", max: "100", step: "5", title: "how much of the desk shows through the console's background",
    oninput: () => { conPreview(ConPrefs.change("opacity", op.value)); opv.textContent = op.value + " %"; }, onchange: () => conSave(ConPrefs.change("opacity", op.value)) });
  const box = el("div", { class: "conset" },
    row("Text size", stepBtn(-1), sizeIn, stepBtn(1), el("span", { class: "con-sizenote" })),
    ...Object.entries(ConPrefs.KINDS).map(([k, label]) => row(label, color(k, `the colour of ${label.toLowerCase()} in the console`))),
    row("Background", color("bg", "the console's background colour")),
    row("Background opacity", op, opv),
    el("div", { class: "con-foot" }, el("button", { class: "soft con-reset", text: "Reset to theme", title: "every setting back to the theme: the input box's size, the theme's colours and background",
      onclick: () => conSave({ reset: true }) })));
  conFill(box);
  return box;
}
// ---- the gear in the console's header and its popover ----
function conGear() {
  const b = el("button", { class: "congear", title: "Console settings: text size, colours, background", "aria-label": "Console settings",
    onclick: (e) => { e.stopPropagation(); conToggle(e.currentTarget); } });
  b.innerHTML = CON_GEAR_SVG;   // a constant, no user text
  return b;
}
function conToggle(anchor) {
  const m = document.querySelector("#conpop");
  if (!m.hidden && !m._chat) return conClose();
  m._chat = false;   // the popover is the chat gear's too (CFG-1357, chatprefs-ui.js)
  m.replaceChildren(el("div", { class: "dm-hd", text: "Console" }), conControls());
  m.hidden = false;
  const r = anchor.getBoundingClientRect(), w = m.offsetWidth;
  m.style.left = `${Math.max(8, Math.min(r.right - w, innerWidth - w - 8))}px`;
  m.style.top = `${r.bottom + 6}px`;
}
function conClose() { const m = document.querySelector("#conpop"); if (m && !m.hidden) { m.hidden = true; m._chat = false; m.replaceChildren(); } }
function consolePanel() {   // Settings › Console
  return [el("div", { class: "isec console-set" }, el("h4", { text: "Console" }),
    el("div", { class: "w", text: "The console view's look on this device — each machine keeps its own. The gear in the console's header opens the same controls. The text is the input box's size unless you set one." }),
    conControls())];
}
document.addEventListener("click", (e) => { const m = document.querySelector("#conpop"); if (m && !m.hidden && !m.contains(e.target) && !e.target.closest(".congear, .chatgear")) conClose(); });
document.addEventListener("keydown", (e) => { if (e.key === "Escape") conClose(); });
