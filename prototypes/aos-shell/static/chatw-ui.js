"use strict";
// Chat widgets beside the chat (CFG-1455, UN-045) — the DOM half; static/chatw.js is the pure half, aos/chatwidgets.py the server's.
// The user 2026-12-11, verbatim: "strictly i dont need a mirror of the coordinator, i need a mirror of the chat widget, so i can have
// two consoles ore chats of different projects side by side"; "it is nice that it supports mirroring the coordinator chat, but this
// should be an exception with a warning: are you sure you want to open \"project xy\" in a second window? it is already open in
// \"position\", tab nr. x."; "the widget type should not be chat (coordinator) but just \"Chat\" and it should be the first in the
// list"; "coordinator mirroring is buggy. questions go to the secondary mirror even when the primary is focused. lets keep that
// experimental, non dupliocated sessions are more important."
// "Chat" in an empty widget's picker puts a chat widget there: its own tab row — any project's session (chat or console, by its own
// switch: Q-1455-B1 "Switch per widget"), a persona's chat, its own websites (a place of the docked browser, dock-ui.js) and its own "+" — below it
// the tab's log and input box as a pane draws them (panes-ui.js paneChatBody, so the queue, the question card and the reader's
// place behave the same). A session that only came by itself into the chat's tab row opens here without a word and leaves that
// row; a tab he opened himself elsewhere (the chat's Home included) asks first, naming the place and its tab number; Yes opens it
// a second time. A tile of a session open here shows it here. Its tabs are kept with the desktop (POST /api/chatw). Loads before
// app.js and touches its globals (S, el, api, render, views, tabs, …) only when called.
const isChatW = (k) => ChatW.isId(k);
const chatwIds = () => ChatW.ids(typeof S !== "undefined" && S ? S.chatw : null);
const chatwRec = (k) => (S && S.chatw && S.chatw[k]) || { tabs: [], active: null };
const chatwName = (k) => ChatW.name(S && S.chatw, k);
const chatwOf = (t) => chatwIds().find((k) => chatwRec(k).tabs.includes(t)) || null;   // the first chat widget holding that tab
const chatwShowing = (t) => chatwIds().filter((k) => chatwRec(k).active === t);   // the widgets showing it now
const chatwInput = (k) => `.area.chatw[data-w='${k}'] .pane-in`;

function chatwSet(k, rec, redraw = true, extra = {}) {   // its tabs and the one it shows: here at once, and kept with the desktop on the server
  const was = chatwRec(k).view, view = rec.view ?? was;   // its own chat | console switch stays (Q-1455-B1)
  S.chatw = { ...(S.chatw || {}), [k]: { tabs: [...(rec.tabs || [])], active: rec.active ?? null, ...(view ? { view } : {}) } };
  // extra: `took` — a tab dropped onto this widget (chatwTake) leaves the desktop's tab list on the server in the same request (CFG-1494)
  const saved = [api("/api/chatw", { op: "tabs", id: k, tabs: S.chatw[k].tabs, active: S.chatw[k].active, ...extra })];
  if (rec.view && rec.view !== was) saved.push(api("/api/chatw", { op: "view", id: k, view: rec.view }));
  if (redraw === "self") renderChatW(k);   // a tab switch: this widget alone (app.js renderChatW)
  else if (redraw) render();
  return Promise.all(saved);   // a caller about to reload the state waits for it (CFG-1494: a tab moved out of this widget)
}
// Q-1455-B1 (the user: "Switch per widget"): its own chat | console switch, kept with its tabs on the server; a widget that has
// never been switched (made before, or just now) takes the chat's view the first time it is drawn, and keeps it from then on
const chatwView = (k) => (chatwRec(k).view === "console" ? "console" : "chat");
function chatwSetView(k, m) {
  S.chatw = { ...(S.chatw || {}), [k]: { ...chatwRec(k), view: m } };
  api("/api/chatw", { op: "view", id: k, view: m });
}
function chatwViewInit(k) { if (S?.chatw?.[k] && !S.chatw[k].view) chatwSetView(k, placeView("chat")); }
function chatwShow(k, t, focus) {   // a tab of the widget shown — his click puts the caret into its input box (as CFG-1450 in the chat)
  const r = chatwRec(k), docked = Dock.isDock(t) || Dock.isDoc(t) || Pad.isTab(t) || OfficeDocs.isTab(t);   // its websites, its documents (CFG-1469; the embedded office's, CFG-1507 C3), its scratchpads (CFG-1214): no hand tabs, shown all the same
  if (!r.tabs.includes(t) && !docked) return;
  if (!docked) touch(isPersonaTab(t) ? PChat.personaOf(t) : "project:" + Machines.project(t));
  chatwSet(k, { ...r, active: t }, "self");   // only the tab it shows changed: the rest of the desk stays as it is
  if (focus) focusInput(chatwInput(k));
}
function chatwCloseTab(k, t) {   // Home there: it shows Home (CFG-1720); Home itself closed here is the main chat's again
  const home = t === S.coordinator && !activeTab;
  if (home) { activeTab = t; saveTabs(); }
  chatwSet(k, ChatW.close(chatwRec(k), t, S.coordinator));
  if (home) refreshTab();
}
async function chatwOpen(k, t, asked = false) {   // "+" › Project session…, a live session's button: the question first when it is open elsewhere
  const r = chatwRec(k);   // asked: the caller asked it already (a browser widget's "+", CFG-1715)
  if (r.tabs.includes(t)) return chatwShow(k, t, true);
  if (!asked && !(await askSecond(t, k))) return;
  if (t === S.coordinator) return chatwTake(k, t, chatwOf(t) || "chat");   // CFG-1720: Home is open once — after the question it moves here
  touch(isPersonaTab(t) ? PChat.personaOf(t) : "project:" + Machines.project(t));
  chatwSet(k, ChatW.open(chatwRec(k), t));
  focusInput(chatwInput(k));
}
// ---- CFG-1494: tabs move between the chat and the chat widgets by drag (dnd-ui.js) — the user 2026-12-13: "dragging the
// [project] chat into it split the widget into two" ----
async function chatwLeave(from, t) {   // the tab leaves the place it came from: the chat's hand tabs, or another chat widget's row
  if (from === "chat") {
    tabs = tabs.filter((x) => x !== t);
    if (activeTab === t) activeTab = chatFallback(t);   // CFG-1720: Home itself may leave — the chat's first tab left, else its empty state
    saveTabs();
  } else if (isChatW(from)) await chatwSet(from, ChatW.close(chatwRec(from), t, S.coordinator), false);
}
// CFG-1720 (Q-HOME-DRAG "Home moves freely"): Home drags like any session — onto a chat widget it is that widget's tab and leaves
// the main chat's row; it still writes to the Coordinator (deliver's /api/chat); a widget's ✕ or a drag back gives it to the chat
async function chatwTake(k, t, from) {   // a tab let go on chat widget k: its tab, shown, the caret in its input box — never a second widget
  await chatwLeave(from, t);
  touch(isPersonaTab(t) ? PChat.personaOf(t) : "project:" + Machines.project(t));
  chatwSet(k, ChatW.open(chatwRec(k), t), true, { took: t });   // the server takes it off the desktop's tab list in the same request
  focusInput(chatwInput(k));
  toast(`${aliased(t === S.coordinator ? "Home" : t)} is a tab of ${chatwName(k)} now`);
}
async function chatwToMain(from, t) {   // a tab dragged out of a chat widget onto the chat: the chat's again, in front
  await chatwLeave(from, t);
  openTab(t, true);
  focusInput();
}
async function chatwBack(k) {   // the deliberate move only — its header dragged onto the chat under Ctrl (dnd-ui.js dndDropWidget): its
  // session and persona tabs go into the chat's row, the one it showed in front, its websites close, an empty widget keeps its place
  const r = chatwRec(k), back = r.tabs.filter((t) => t !== S.coordinator && !tabs.includes(t));
  if (back.length) { tabs.push(...back); saveTabs(); }
  if (r.active && r.tabs.includes(r.active) && r.active !== S.coordinator) openTab(r.active, true);   // before the close: one redraw shows both
  await closeWidget(k);
  if (r.active === S.coordinator && !homeAway()) openTab(S.coordinator, true);   // CFG-1720: Home it showed is the chat's again, in front
}
// ---- its ✕ closes like a tab's × (the user, CFG-1494; Q-1494-X "Ask + end, like a tab") ----
// The live sessions in its tabs are asked about ONCE — one: the tab's own question; N: "Do you want to end these N sessions?" —
// Yes ends each as a tab's × does (the ENDING mark, the red ×, endOp) and closes the widget with its websites (an empty widget
// keeps the place); No leaves everything as it is; with no live session in it the widget closes at once. Its tabs go with it:
// none goes back into the chat's row (that is chatwBack, the deliberate move). A session already shutting down or restarting is
// not asked about again: the widget closes around it, its tab comes back by itself when and where the fleet state says
async function chatwClose(k) {
  const r = chatwRec(k), ends = r.tabs.filter((t) => t !== S.coordinator && tabEndable(t) && !tabEnding(t) && !tabRestarting(t));
  if (ends.length && !(await dupAsk(EndTab.endManyQ(ends.length)))) return;
  for (const p of ends) { ENDING[p] = Date.now(); if (!tabs.includes(p)) chatwForget(p); }
  if (ends.length) { endPaint(); saveTabs(); }
  await Promise.all(ends.map((p) => endOp(p, "end")));   // a failed end says so (endOp) and drops its mark
  const failed = ends.filter((p) => !ENDING[p]);
  for (const p of failed) delete closed[p];
  if (failed.length) { saveTabs(); return; }   // the widget stays with the session that did not end
  await closeWidget(k);
}
function chatwForget(p) {   // ended from here: it does not come back as an automatic tab while it shuts down (hideTab's bookkeeping, CFG-1333/1391)
  const rec = AutoTabs.closing(FS, p, S.coordinator);
  if (rec) closed[p] = rec; else delete closed[p];
  delete tabSeen[p]; tabLinger = tabLinger.filter((t) => t !== p);
}
function chatwFocus(k, t) {   // a tile or a question of a session open here: shown here, the widget flashes
  chatwShow(k, t, false);
  requestAnimationFrame(() => {
    const a = document.querySelector(`.area.chatw[data-w='${k}']`);
    if (!a) return;
    a.scrollIntoView({ block: "nearest" });
    a.classList.add("flash");
    setTimeout(() => a.classList.remove("flash"), 900);
  });
}

// ---- the widget ----
function chatwArea(key) {
  chatwViewInit(key);   // never switched: the chat's view, from now on its own (Q-1455-B1)
  const head = el("h2", { class: "chatw-hd favhead", onmousedown: (e) => startDrag(e, key),   // the handle under Ctrl, as every widget's (UN-073)
    title: "a chat widget of its own: its tabs, its websites — drag its header under Ctrl to move it, or onto the chat to hand it your tabs" },
    // its name, and his bookmarks bar in its place on hover, as the chat's (CFG-1454): a bookmark opens a website in this widget
    el("span", { class: "ctitle", text: chatwName(key) }), roleMark(key), favBar((url) => openSite(url, key)),   // Q-1715-MARK (roles-ui.js)
    el("span", { class: "tools" }, edgeTool(key), roleButton(key),   // its role, Presentation or Agents (CFG-1715 S2, roles-ui.js)
      // CFG-1494 (Q-1494-X "Ask + end, like a tab"): asks once to end the live sessions in its tabs, then closes it with its websites
      el("button", { class: "mini chatw-x", text: "✕", title: "close this chat widget — asks to end the live sessions in its tabs, then closes it with its websites; an empty widget keeps the place",
        onclick: (e) => { e.stopPropagation(); chatwClose(key); } })),
    el("button", { class: "mini wx", text: "✕", title: "close: asks to end the live sessions in its tabs; an empty widget keeps this place", onclick: () => chatwClose(key) }));
  const body = el("div", { class: "body" }, el("div", { class: "chat chatw-chat" }, chatwTabs(key), chatwContent(key)));
  return el("section", { class: "area chatw", "data-w": key, style: { flexGrow: "1", viewTransitionName: vt("area:" + key) } }, head, body);
}
function chatwContent(key) {
  const shown = chatwRec(key).active;
  const a = Pad.isTab(shown) && !padRec(Pad.keyOf(shown)) ? chatwRec(key).tabs[0] || null : shown;   // a scratchpad closed meanwhile: its first tab (as the server settles it)
  if (Dock.isDock(a) || Dock.isDoc(a)) return paneDockBody(key);   // one of its websites or documents (CFG-1469): the slot its window covers, the Coordinator's input below
  if (OfficeDocs.isTab(a)) return odocPaneBody(key);   // one of the embedded office's documents (CFG-1507 C3, officedocs-ui.js): the slot its frame is laid over
  if (Pad.isTab(a)) return padBody(a, key);   // one of its scratchpads (CFG-1214, pad-ui.js): the editor on the file
  if (a && (!isPersonaTab(a) || byId(PChat.personaOf(a)))) return paneChatBody(a, key);   // the tab's log and input box, as a pane's
  const live = S.items.projects.filter((p) => p.live && !p.hidden).slice(0, 16);
  return el("div", { class: "chatw-none" },
    el("p", { text: "No tab here yet — + opens a project's chat or console, or a website." }),
    live.length ? el("div", { class: "chatw-live" }, live.map((p) => el("button", { class: "soft chatw-pick", "data-p": p.name, title: `open ${p.name}'s session here`,
      onclick: () => chatwOpen(key, p.name) }, el("span", { class: "dot " + liveDot(p.live) }), aliased(p.name)))) : null);
}
function chatwTabs(key) {   // its tab row: its tabs, its websites, "+", its own chat | console switch (Q-1455-B1) and that view's gear
  const r = chatwRec(key), sess = r.tabs.filter((t) => !isPersonaTab(t));
  const shorts = ChatHead.names([...S.items.projects.map((x) => x.name), ...sess.map(Machines.project)].map(aliased));
  return el("div", { class: "tabs chatw-tabs", "data-w": key }, r.tabs.map((t) => chatwTab(key, t, t === r.active, shorts)),
    dockButtons(key),   // its websites: one button each, its own as the chat's are the chat's (CFG-1449)
    officeButtons(key),   // its documents: "+" › Office document opened here (CFG-1469)
    odocButtons(key),   // its documents in the embedded office (CFG-1507 C3)
    padButtons(key),   // its scratchpads: text files the sessions shown here opened (CFG-1214)
    el("button", { class: "tab tab-add", text: "+", title: "a new tab in this chat widget — a project's session, a website",
      onclick: (e) => { e.stopPropagation(); newTabMenu(e.currentTarget, key); } }),
    expertSeg(key), viewGear(key));
}
function chatwTab(key, t, on, shorts) {
  // the × of a live session's tab ENDS the session after the question, as the chat's does (CFG-1451, app.js closeTab), red and
  // blinking while it shuts down; a persona's chat or a project without a session: the tab alone leaves this widget
  const x = (title, ending = false) => el("button", { class: "x" + (ending ? " ending" : ""), text: "×", title,
    onclick: (e) => { e.stopPropagation(); closeTab(t, () => chatwCloseTab(key, t)); } });
  if (isPersonaTab(t)) {   // one of a persona's own chats (UN-060): her face and name
    const who = byId(PChat.personaOf(t));
    if (!who) return null;
    return el("div", { class: "tab persona-tab" + (on ? " on" : ""), "data-tab": t, title: PChat.tabName(who.name, t), onclick: () => chatwShow(key, t, true) },
      el("span", { class: "dot " + (views[t]?.pending ? "busy" : "idle") }), el("img", { class: "pf", src: art(PChat.personaOf(t)), alt: "" }),
      el("span", { text: PChat.tabName(who.name, t) }), x("close tab"));
  }
  const base = Machines.project(t), pr = S.items.projects.find((p) => p.name === base), lv = liveOf(t), ends = tabEndable(t);   // never Home's session
  const chip = Machines.chip(t, FS), off = Machines.down(t, FS);   // the machine chip on every session, grey while its machine is silent (CFG-1321), as the chat's row
  const mchip = chip ? el("span", { class: "mchip", "data-machine": chip.id, text: chip.label, title: `runs on ${chip.label}` }) : null;
  if (mchip) mchip.style.setProperty("--mh", chip.hue);
  return el("div", { class: "tab" + (on ? " on" : "") + (off ? " unreach" : ""), "data-tab": t, "data-machine": chip ? chip.id : null, onclick: () => chatwShow(key, t, true),
    title: liveWhy(t, lv) + (lv ? `${t} · ${lv.status} · ${lv.context} %` : `${t} · not running`) + (chip ? ` · on ${chip.label}` : "") + ` — in ${chatwName(key)}` },
    el("span", { class: "dot " + paneDot(t) }), pr ? el("img", { src: art(pr.id), alt: "" }) : null,
    el("span", { class: "tname", text: t === S.coordinator ? "Home" : shorts[aliased(base)] || base }), mchip,
    tabMarks(t),   // the same live marks as the chat's row: ↻▾ loop, ☾ care, parked, the context ring, the ? (CFG-1494, night-ui.js)
    // Home's × here only leaves the widget: Home is the main chat's again (CFG-1720)
    x(ends ? EndTab.xTitle(tabEnding(t), tabRestarting(t)) : xTitleJobs(t), ends && tabEnding(t)));   // restarting: gray, so titled (CFG-1477)
}

// ---- open a second time: the exception, after the question ----
// every place a tab is open now, as drawn: the chat's row (Home and the tabs he opened — one that came by itself is not his; its
// number still counts as drawn), each chat widget's row, each pane
function openPlaces() {
  const drawn = mainTabsDrawn().map((t) => (t === S.coordinator || tabs.includes(t) ? t : null));
  const out = [{ place: "chat", name: "the main chat", tabs: drawn }];
  for (const k of chatwIds()) out.push({ place: k, name: chatwName(k), tabs: chatwRec(k).tabs });
  for (const [k, r] of Object.entries(S.panes || {})) if (r && r.tab && !Dock.isDock(r.tab)) out.push({ place: k, name: `the pane "${r.tab}"`, tabs: [r.tab] });
  return out;
}
// a place's position on the desk as he sees it: its column from the left among the columns shown, its row when it shares the
// column, or the edge panel it is folded into
function placePos(place) {
  const a = document.querySelector(`#desk .area[data-w='${place}'], #edges .area[data-w='${place}']`);
  if (!a) return null;
  const eg = a.closest("#edges .egroup");
  if (eg) return { edge: eg.dataset.edge };
  const mos = !!a.closest("#mosaic");
  const boxes = (mos ? [...document.querySelectorAll("#mosaic > .mcol")] : [...document.querySelectorAll("#desk > .col")])
    .filter((c) => !c.hidden && c.getClientRects().length).sort((x, y) => x.getBoundingClientRect().left - y.getBoundingClientRect().left);
  const box = boxes.find((b) => b.contains(a));
  if (!box) return null;
  const tops = [...new Set([...box.querySelectorAll(".area[data-w]")].filter((w) => w.dataset.w !== "stage" && !w.parentElement.closest(".area"))
    .map((w) => Math.round(w.getBoundingClientRect().top)))].sort((x, y) => x - y);
  return { col: boxes.indexOf(box) + 1, cols: boxes.length, row: tops.indexOf(Math.round(a.getBoundingClientRect().top)) + 1, rows: tops.length };
}
function askSecond(t, target) {   // → true: open it (nowhere else, or he said Yes); false: he said No
  const hit = ChatW.findOpen(t, openPlaces().filter((p) => p.place !== target));
  if (!hit) return Promise.resolve(true);
  return dupAsk(ChatW.question(t, hit, ChatW.position(placePos(hit.place))));
}
// CFG-1472: the same small dialog with several answers (Kill the background processes / Just hide the tab / Cancel): the label
// picked, null for Esc. Enter takes the focused button — `focus`, never a destructive one; `danger` names the ones drawn in the
// warning colour
function pickAsk(text, labels, focus, danger = []) {
  let d = document.querySelector("#askdup");
  if (!d) { d = el("div", { id: "askdup", class: "askdup", role: "dialog", "aria-modal": "true", hidden: true }); document.body.append(d); }
  return new Promise((done) => {
    const end = (v) => { d.hidden = true; d.replaceChildren(); removeEventListener("keydown", key, true); dockSync(); done(v); };
    const key = (e) => { if (e.key === "Escape") { e.preventDefault(); end(null); } };
    const btns = labels.map((l, i) => el("button", { class: (l === focus ? "solid" : "soft") + (danger.includes(l) ? " dup-kill" : ""),
      "data-pick": String(i), text: l, onclick: () => end(l) }));
    d.replaceChildren(el("div", { class: "dupbox" }, el("p", { class: "dupq", text }), el("div", { class: "duprow" }, ...btns)));
    d.hidden = false;
    addEventListener("keydown", key, true);
    (btns.find((b) => b.textContent === focus) || btns[btns.length - 1]).focus({ preventScroll: true });
    dockSync();   // a docked website's window under it steps aside
  });
}
function dupAsk(text) {   // a small dialog over the desk: Yes / No; Enter is Yes, Esc is No
  let d = document.querySelector("#askdup");
  if (!d) { d = el("div", { id: "askdup", class: "askdup", role: "dialog", "aria-modal": "true", hidden: true }); document.body.append(d); }
  return new Promise((done) => {
    const end = (v) => { d.hidden = true; d.replaceChildren(); removeEventListener("keydown", key, true); dockSync(); done(v); };
    const key = (e) => { if (e.key === "Escape") { e.preventDefault(); end(false); } else if (e.key === "Enter") { e.preventDefault(); end(true); } };
    const yes = el("button", { class: "solid dup-yes", text: "Yes", onclick: () => end(true) });
    d.replaceChildren(el("div", { class: "dupbox" }, el("p", { class: "dupq", text }),
      el("div", { class: "duprow" }, el("button", { class: "soft dup-no", text: "No", onclick: () => end(false) }), yes)));
    d.hidden = false;
    addEventListener("keydown", key, true);
    yes.focus({ preventScroll: true });
    dockSync();   // a docked website's window under it steps aside
  });
}

// ---- a session shown twice (the experimental duplicate): its question card in ONE copy — the one he worked in last ----
function qHomeOf(p) {   // from the state, never from what is on the page halfway through a redraw
  const shown = [...(activeTab === p && !S.areas?.chat?.hidden ? ["chat"] : []), ...chatwShowing(p),
    ...Object.entries(S.panes || {}).filter(([, r]) => r && r.tab === p).map(([k]) => k)];
  return ChatW.qHost(shown, TOUCHED.map(([k]) => k));
}
function qElsewhere(p, home) {   // where the card is not: one line naming where it is, and a click brings it here
  const name = home === "chat" ? "the main chat" : isChatW(home) ? chatwName(home) : `the pane "${p}"`;
  return el("div", { class: "sys qelse", title: "click: answer it here", onclick: (e) => {
    const k = e.currentTarget.closest("section.area[data-w]")?.dataset.w || "chat";
    TOUCHED.unshift([k, Date.now()]);
    if (k === "chat") refreshTab(); else paneFetch(p);
    if (home === "chat") refreshTab(); else paneFetch(p);
  } }, `${p} asks — its question is in ${name}`);
}
