"use strict";
// The chat view's look (CFG-1357 — the user 2026-12-11: "the noprmal chat view is still missing its settings menu"; Q-1324-BUILDER
// 2026-12-08: "1 plus settings for chat window Styling later."). The DOM half, on static/chatprefs.js: every log that draws a chat
// view — the chat's, a pane's, a chat widget's, a persona's own chat — is styled from this device's chat settings, kept in this
// browser's localStorage ("aos.chat"), each machine its own, as the console's are (CFG-1362). The gear beside chat | console in a
// chat view opens the controls in the console gear's popover (#conpop, CFG-1324); the same controls sit under Settings › Chat. A
// colour or the slider shows its effect while it moves and is kept when let go; the size on Enter or blur and by the − + steps;
// "Reset to theme" puts everything back. Uses app.js's el / toast / S at call time only (app.js loads last).
const CHAT_KEY = "aos.chat";   // this device's chat settings
let CHAT_LIVE = null;   // a colour or the slider moving: shown at once, kept when let go
function chatPrefs() { try { return ChatPrefs.read(localStorage.getItem(CHAT_KEY)); } catch { return null; } }
function chatKeep(p) { try { localStorage.setItem(CHAT_KEY, JSON.stringify(p)); } catch { /* no storage: shown, not kept */ } }
const chatNow = () => CHAT_LIVE || chatPrefs();
function chatLook(log, on = true) {   // a log: the chat's variables while it draws a chat view; none while it draws a console
  if (!log) return log;
  log.classList.toggle("chatlook", on);
  const v = on ? ChatPrefs.vars(chatNow()) : {};
  for (const k of ["--chat-size", "--chat-me", "--chat-me-bg", "--chat-ai", "--chat-ai-bg", "--chat-bg"]) {
    if (v[k]) { if (log.style.getPropertyValue(k) !== v[k]) log.style.setProperty(k, v[k]); } else if (log.style.getPropertyValue(k)) log.style.removeProperty(k);
  }
  return log;
}
function chatRestyle() {   // the look and every open set of controls follow the device's settings
  document.querySelectorAll(".log.chatlook").forEach((l) => chatLook(l));
  document.querySelectorAll(".chatset").forEach(chatFill);
}
function chatPreview(body) {   // while a colour or the slider moves: the chat follows at once; kept on change
  if (!body) return;
  CHAT_LIVE = { ...(chatNow() || {}), ...body };
  document.querySelectorAll(".log.chatlook").forEach((l) => chatLook(l));
}
function chatSave(body) {   // a change kept on this device
  CHAT_LIVE = null;
  const next = body && ChatPrefs.apply(chatPrefs(), body);
  if (next) chatKeep(next);
  else if (body) toast("not saved");
  chatRestyle();   // no change (an unreadable size), or refused: the controls back to what is kept
}
addEventListener("storage", (e) => { if (e.key === CHAT_KEY && typeof S !== "undefined" && S) chatRestyle(); });   // another tab of this browser
function chatFill(box) {   // the controls' values: the set value, else the theme's
  const p = chatNow(), e = ChatPrefs.effective(p);
  for (const n of box.querySelectorAll("[data-chat]")) {
    const k = n.dataset.chat;
    if (document.activeElement === n && k === "size") continue;   // not under the user's fingers
    n.value = k === "size" ? ChatPrefs.px(e.size) : k === "opacity" ? String(Math.round(e.opacity * 100)) : e[k];
  }
  box.querySelector(".con-sizenote").textContent = ChatPrefs.sizeNote(p);
  box.querySelector(".con-opv").textContent = Math.round(e.opacity * 100) + " %";
  box.querySelector(".con-reset").disabled = ChatPrefs.isTheme(p);
}
function chatControls() {   // the same controls in the gear's popover and under Settings › Chat
  const row = (label, ...kids) => el("div", { class: "con-row" + (label === "Text size" ? " size" : "") }, el("span", { class: "con-lab", text: label }), ...kids);
  const sizeIn = el("input", { class: "con-size", type: "number", "data-chat": "size", min: String(ChatPrefs.SIZE.min), max: String(ChatPrefs.SIZE.max), step: "0.5",
    title: "the chat messages' text size in px — emptied, it is the chat's own again",
    onchange: () => chatSave(ChatPrefs.change("size", sizeIn.value)), onkeydown: (e) => { if (e.key === "Enter") sizeIn.blur(); } });
  const stepBtn = (dir) => el("button", { class: "mini con-step", "data-dir": String(dir), text: dir > 0 ? "+" : "−", title: dir > 0 ? "bigger" : "smaller",
    onclick: () => chatSave({ size: ChatPrefs.step(ChatPrefs.effective(chatPrefs()).size, dir) }) });
  const color = (k, title) => el("input", { type: "color", "data-chat": k, title,
    oninput: (e) => chatPreview(ChatPrefs.change(k, e.target.value, chatNow())), onchange: (e) => chatSave(ChatPrefs.change(k, e.target.value, chatPrefs())) });
  const opv = el("span", { class: "con-opv" });
  const op = el("input", { type: "range", "data-chat": "opacity", min: "0", max: "100", step: "5", title: "how much of the chat's background colour covers the desk — 0 % lets the desk show through, as by default",
    oninput: () => { chatPreview(ChatPrefs.change("opacity", op.value)); opv.textContent = op.value + " %"; }, onchange: () => chatSave(ChatPrefs.change("opacity", op.value)) });
  const box = el("div", { class: "conset chatset" },
    row("Text size", stepBtn(-1), sizeIn, stepBtn(1), el("span", { class: "con-sizenote" })),
    ...Object.entries(ChatPrefs.COLOURS).map(([k, label]) => row(label, color(k, k.startsWith("ai") ? `${label.toLowerCase()} — a persona with colours of her own keeps hers (Settings › Personas)` : label.toLowerCase()))),
    row("Background", color("bg", "the chat's background colour")),
    row("Background opacity", op, opv),
    el("div", { class: "con-foot" }, el("button", { class: "soft con-reset", text: "Reset to theme", title: "every setting back to the theme: the chat's own size, bubbles and background",
      onclick: () => chatSave({ reset: true }) })));
  chatFill(box);
  return box;
}
// ---- the gear beside chat | console in a chat view, and its popover (the console gear's, #conpop) ----
function chatGear() {
  const b = el("button", { class: "chatgear", title: "Chat settings: text size, bubbles, background", "aria-label": "Chat settings",
    onclick: (e) => { e.stopPropagation(); chatToggle(e.currentTarget); } });
  b.innerHTML = CON_GEAR_SVG;   // a constant, no user text
  return b;
}
function chatToggle(anchor) {
  const m = document.querySelector("#conpop");
  if (!m.hidden && m._chat) return chatPrefClose();
  m._chat = true;
  m.replaceChildren(el("div", { class: "dm-hd", text: "Chat" }), chatControls());
  m.hidden = false;
  const r = anchor.getBoundingClientRect(), w = m.offsetWidth;
  m.style.left = `${Math.max(8, Math.min(r.right - w, innerWidth - w - 8))}px`;
  m.style.top = `${r.bottom + 6}px`;
  dockSync();   // a docked website's window under it steps aside (CFG-1328)
}
function chatPrefClose() { const m = document.querySelector("#conpop"); if (m && !m.hidden && m._chat) conClose(); }
function chatPanel() {   // Settings › Chat
  return [el("div", { class: "isec chat-set" }, el("h4", { text: "Chat" }),
    el("div", { class: "w", text: "The chat view's look on this device — each machine keeps its own. The gear beside chat | console opens the same controls. A persona with colours of her own (Settings › Personas) keeps them." }),
    chatControls())];
}
