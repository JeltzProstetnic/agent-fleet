"use strict";
// Chat tabs as panes on the desk (CFG-1373, UN-138) — the DOM half; static/grid.js is the model, aos/panes.py and
// aos/layout.py (pane_add / pane_remove) the server's. The DEV 2026-12-08, verbatim: "tabs should be draggable onto a column or
// into a column, so users can have: two chats or webpages side by side, or their webpage with chat next to their session
// with chat." A session's tab, one of a persona's chats or the docked browser, dragged out of the chat's tab row (dnd-ui.js),
// is a pane: a widget of its own — on top its tab's dot, face and name; below its log and its own input box (the browser:
// the slot its Chrome window covers, and the Coordinator's input about the page, as in the chat). Its ✕, or its header
// dragged back onto the chat's tab row, returns it there; its header dragged elsewhere moves it. The Coordinator's tab stays
// the chat's own. Loads before app.js and touches its globals (S, el, api, load, toast, views, drafts, tabs, activeTab, …)
// only when called.
const isPaneW = (k) => Grid.isPane(k);
const paneTab = (k) => S?.panes?.[k]?.tab || null;
const paneOfTab = (t) => Grid.paneOf(S?.panes, t);
const dockPaned = () => dockPaneKeys().length > 0;   // CFG-1449: any browser widget on this desktop (there may be several)
// CFG-1449: each browser widget's input box has a draft of its own — two of them side by side never share what is typed
const paneDraftOf = (key, tab) => (Dock.isDock(tab) ? "pane:" + key : paneDraft(tab));
const PANE_POS = {};   // per tab: where its pane's log was read ({ top, stick }), kept across the desk's redraws
// a second Coordinator (the user 2026-12-10: "i want 4 colums with two coordinator tabs"): "Chat (Coordinator)" picked in an empty
// widget while the chat is on the desk was the Coordinator's tab as a pane there; its Home tab stays in the chat's tab row. Since
// CFG-1455 the pick makes a chat widget instead (chatw-ui.js); a Coordinator pane a desktop still has keeps working as before
const isCoordPane = (t) => typeof S !== "undefined" && !!S && t === S.coordinator;
const paneDraft = (t) => (isCoordPane(t) ? "pane:" + t : t);   // its own input box: never the chat's draft of the same tab
function paneTitle(k) {
  const t = paneTab(k);
  if (!t) return "Pane";
  if (isCoordPane(t)) return "Coordinator";
  if (Dock.isDock(t)) return "Browser";
  if (isPersonaTab(t)) { const who = byId(PChat.personaOf(t)); return who ? PChat.tabName(who.name, t) : t; }
  return t;
}
function paneDot(t) {   // a session's dot as its tab shows it (the desk's live state, else the fleet state's)
  const lv = liveOf(t), fs = !lv && FS?.sessions?.[t]?.live ? FS.sessions[t] : null;
  return lv ? liveDot(lv) : fs ? fsDot(fs) : "off";
}
function paneArea(key) {
  const tab = paneTab(key), dock = Dock.isDock(tab), persona = isPersonaTab(tab);
  const pr = !dock && !persona ? S.items.projects.find((x) => x.name === tab) : null;
  const face = dock ? el("img", { src: WEB_GLOBE, alt: "" }) : persona ? el("img", { class: "pf", src: art(PChat.personaOf(tab)), alt: "" })
    : pr ? el("img", { src: pic(pr), alt: "" }) : null;
  const head = el("h2", { class: "pane-hd", title: "drag: to another column, between widgets, onto an edge, or back onto the chat's tabs",
    onmousedown: (e) => paneGrab(e, key) },
    dock ? null : el("span", { class: "dot " + (persona ? (views[tab]?.pending ? "busy" : "idle") : paneDot(tab)) }), face,
    el("span", { class: "pname", text: aliased(paneTitle(key)) }), dock ? roleMark(key) : null,   // Q-1715-MARK (roles-ui.js)
    // CFG-1531: "worktree: <name>" while its session runs in a worktree of its project (night-ui.js wtBadge, decorateTabs)
    dock || persona ? null : el("span", { class: "pwt", "data-tab": tab }, [wtBadge(FS?.sessions?.[tab])].filter(Boolean)),
    // a browser widget: its own websites' buttons and its "+" (CFG-1440: the chat's stay in the chat's tab row; CFG-1449: each
    // widget its own; dock-ui.js redraws these whenever the docked windows change)
    dock ? el("span", { class: "psites" }, dockPaneButtons(key)) : null,
    el("span", { class: "tools" }, edgeTool(key), dock ? roleButton(key) : null,   // a browser widget's role (CFG-1715 S2, roles-ui.js)
      // CFG-1449 (Q-1449-REMOVE "Close them"): a browser widget's ✕ closes its websites — nothing goes back to the chat
      el("button", { class: "mini pback", text: "✕", title: dock ? "close this browser widget and its websites" : "back into the chat's tabs",
        onclick: (e) => { e.stopPropagation(); paneBack(key); } })));
  // CFG-1678: the central browser widget showing the Z8 browser — its video in the body (viewer-ui.js)
  const z8 = dock && typeof viewerIn === "function" && viewerIn(key);
  const body = el("div", { class: "body" }, z8 ? viewerPaneBody(key) : dock ? paneDockBody(key) : paneChatBody(tab));
  return el("section", { class: "area pane" + (dock ? " site" : ""), "data-w": key, "data-tab": tab, style: { flexGrow: "1", viewTransitionName: vt("area:" + key) } }, head, body);
}
function paneInput(tab, place, go, draft = paneDraft(tab)) {   // its own input box: the draft survives redraws as the chat's does
  const input = keptInput(draft, { class: "pane-in", "data-tab": tab, "data-draft": draft, autocomplete: "off", placeholder: place,   // the same box across redraws (app.js, CFG-1592)
    oninput: () => { drafts[draft] = input.value; }, onkeydown: (e) => { if (e.key === "Enter") go(); } });
  return input;
}
// CFG-1323 reopened (the user 2026-12-11: "also the console is jumping position a bit again when new text is appended"): render()
// takes every pane's log off the page; each goes back in as the same element (paneChatBody), its lines and the line he reads
// with it, put back to the pixel (fillPaneLog) — as the chat's log does (app.js CHAT_POS)
const PANE_LOGS = {};   // per place and tab ("<place>|<tab>"): { el, top, stick, anchor } as render() found its log
const logKey = (place, tab) => `${place || ""}|${tab}`;
function paneLogsKeep() {
  for (const k of Object.keys(PANE_LOGS)) delete PANE_LOGS[k];
  for (const l of document.querySelectorAll(".pane-log")) {
    const k = logKey(l.dataset.place, l.dataset.tab);
    if (l.dataset.tab && !PANE_LOGS[k]) PANE_LOGS[k] = { el: l, top: l.scrollTop, stick: l.scrollHeight - l.scrollTop - l.clientHeight < 80, anchor: readerAt(l) };
  }
}
// place: the widget it is drawn in — its pane, or a chat widget showing the tab (CFG-1455, chatw-ui.js), which draws its tabs this
// way; a chat widget's input box keeps a draft of its own (the same session in the chat is another box)
function paneChatBody(tab, place = paneOfTab(tab)) {
  // the mosaic builds its new cells before it drops the old ones: the log is taken off the page first, and taken once
  const was = PANE_LOGS[logKey(place, tab)], old = was && !was.taken ? was.el : null;
  if (old) { old.remove(); was.taken = true; }
  const log = old || el("div", { class: "log pane-log", "data-tab": tab, "data-place": place || "", onscroll: () => { PANE_POS[tab] = { top: log.scrollTop, stick: log.scrollHeight - log.scrollTop - log.clientHeight < 80 }; } });
  const persona = isPersonaTab(tab), who = persona ? byId(PChat.personaOf(tab)) : null, draft = isChatW(place) ? `${place}:${tab}` : paneDraft(tab);
  const kind = placeView(place);   // a chat widget's own chat | console switch; a pane follows the chat's (Q-1455-B1)
  const sq = conQueue(el("div", { class: "sendq" + (kind === "console" && !persona ? " con" : ""), "data-tab": tab, hidden: true }));   // CFG-1405, as the chat's
  const input = paneInput(tab, persona ? `Write to ${who?.name || "her"}` : tab === S.coordinator ? "Write to the Coordinator" : `Write to the ${tab} session`,
    () => paneSend(input, tab, sq), draft);
  fillPaneLog(log, tab);
  renderSendQ(sq);
  if (!viewIn(tab, kind)) paneFetch(tab, kind);   // its log is not on the page yet: the kind is said
  return el("div", { class: "chat pane-chat" }, log, sq, el("div", { class: "chatbar" }, input, sendButton(draft, () => paneSend(input, tab, sq))));
}
function paneDockBody(key) {   // the slot its Chrome window covers (dock-ui.js places it there; its launcher when it has none), the Coordinator's input below
  const slot = dockSlotEl(key), draft = paneDraftOf(key, Dock.TAB);
  // a chat widget on one of its documents (CFG-1469): the line below names the document, not a page
  const tab = typeof isChatW === "function" && isChatW(key) && Dock.isDoc(chatwRec(key).active) ? chatwRec(key).active : Dock.TAB;
  requestAnimationFrame(() => { dockSlotFill(); dockSync(); });
  const input = webInput(paneInput(Dock.TAB, "", () => paneSend(input, tab, null), draft), Dock.isDoc(tab) ? "doc" : "page");   // CFG-1751: names its target
  return el("div", { class: "chat site" }, slot, el("div", { class: "chatbar" }, input, sendButton(draft, () => paneSend(input, tab, null))));
}
function fillPaneLog(log, p) {   // the tab's log as the chat draws it: its lines, its work, its question card
  const at = log.dataset.place || "", was = PANE_LOGS[logKey(at, p)], kept = !log.isConnected && was?.el === log ? was : null;   // the same log render() found
  chatLook(log, isPersonaTab(p) || placeView(at) !== "console");   // the chat view's look from this device's settings (CFG-1357)
  const v = viewIn(p, placeView(at)), pos = log.isConnected ? { top: log.scrollTop, stick: log.scrollHeight - log.scrollTop - log.clientHeight < 80 } : kept || PANE_POS[p] || { top: 0, stick: true };
  const anchor = pos.stick ? null : log.isConnected ? readerAt(log) : kept ? kept.anchor : null;   // the line he reads (CFG-1323)
  const face = sessionFace(p), kids = [];   // the persona answering there, as in the chat (CFG-1456)
  if (v && SENDQ[p]) SENDQ[p] = SendQ.settle(SendQ.confirm(SENDQ[p], (v.messages || []).filter(isUser).map(msgText)), v.sends);   // a sent line the transcript shows leaves the queue; an unknown one takes the driver's late verdict (CFG-1379)
  if (!v) kids.push(el("div", { class: "sys", text: "Loading " + paneTitle(paneOfTab(p) || "") + " …" }));
  else if (isPersonaTab(p)) kids.push(...personaLog(p, v, log));
  else if (!v.live) kids.push(startRow(p));   // CFG-1623: the chat's own "Start it" row (app.js), never a bare line
  else if (v.confidential) kids.push(el("div", { class: "sys", text: `${p} is confidential: status only — ${v.live.status}, ${v.live.context} % context. Its content stays in its own console.` }));
  else if (v.view === "console") kids.push(consoleBox(log, p, v, !pos.stick));
  else {
    const msgs = chatMsgs(log, p, v.messages, (m) => sessionMsg(m, face, () => null), face);   // kept while unchanged (CFG-1371)
    kids.push(...(pos.stick ? msgs : keepOld(log, msgs)));   // reading further up: what left the window stays (CFG-1323)
  }
  // its own card, as in its tab (qpin-ui.js pins it nowhere else) — shown twice (CFG-1455), in the copy he worked in last only
  const qhome = v && v.dialog ? qHomeOf(p) : null;
  if (v && v.dialog) kids.push(!qhome || qhome === at ? questionCard(p, v.dialog) : qElsewhere(p, qhome));
  if (v && v.view !== "console") {   // CFG-1717: the working indicator, the log's last line (busy-ui.js); CFG-1768: the auto-mode refusal under it
    const bn = busyNode(log, p, v);
    kids.push(bn, bn && bn.classList.contains("busy-dots") ? denyNode(log, p, v, "busy-deny") : null);
  }
  syncChildren(log, kids);
  const place = () => { log.scrollTop = pos.stick ? log.scrollHeight : pos.top; if (!pos.stick) readerBack(log, anchor); };
  if (log.isConnected) place(); else requestAnimationFrame(place);
}
// the tab's view, as refreshTab fetches the chat's: into every pane and chat widget showing it — once per kind they show it in
// (Q-1455-B1: one may show it as a chat, another as a console); kind: only that one
async function paneFetch(p, kind) {
  if (!p || Dock.isDock(p)) return;
  const persona = isPersonaTab(p), logs = [...document.querySelectorAll(".pane-log")].filter((l) => l.dataset.tab === p);
  const shown = [...new Set(logs.map((l) => placeView(l.dataset.place || "")))];
  const kinds = persona ? ["chat"] : kind ? [kind] : shown.length ? shown : [placeView("chat")];   // none drawn: its queue still follows it
  await Promise.all(kinds.map(async (k) => {
    let v;
    try {
      const r = await fetch(persona ? "/api/persona-chat/" + encodeURIComponent(PChat.chatOf(p)) : "/api/session/" + encodeURIComponent(p) + (k === "console" ? "?view=console" : ""));
      if (!r.ok) return;
      v = await r.json();
    } catch { return; }
    if (persona) views[p] = v; else keepView(p, v);
    if (!persona) queueFresh(p, v);   // an entry the view just fetched never shows turns "not confirmed" (CFG-1442)
    // its panes' and the chat widgets showing it (CFG-1455) — those that show it in this kind, as they are now (a switch since
    // the request went out: not theirs)
    for (const log of document.querySelectorAll(".pane-log")) if (log.dataset.tab === p && (persona || placeView(log.dataset.place || "") === (v.view === "console" ? "console" : "chat"))) {
      fillPaneLog(log, p);
      const sq = log.parentElement?.querySelector(":scope > .sendq");
      if (sq) renderSendQ(sq);
    }
  }));
}
// every 4 s while a pane or a chat widget is on the desk (the tab each shows), no timer while none is, none while the page is hidden
// (CFG-1392; render calls paneTicks)
let paneTimer = null;
const paneShown = () => [...new Set([...Object.values(S.panes || {}).map((r) => r.tab), ...chatwIds().map((k) => chatwRec(k).active)])]
  .filter((t) => t && !Dock.isDock(t));
function paneTicks() {
  const on = typeof S !== "undefined" && S && (Object.keys(S.panes || {}).length > 0 || chatwIds().length > 0);
  if (on && !paneTimer) paneTimer = Quiet.every(4000, () => { for (const t of paneShown()) paneFetch(t); });
  else if (!on && paneTimer) { paneTimer.stop(); paneTimer = null; }
}
// Enter / Send in a pane: to its session, its persona chat, or (the browser) the Coordinator — the caretaker while care is on
// (CFG-1751, app.js toWebQueue). CFG-1442: as in the chat — Send is
// grey and Enter does nothing while the line moves into the queue, and the line leaves the box once it is there (the persona
// chat's when she took it); CFG-1441: it carries his view, typed in this pane
async function paneSend(input, p, sq) {
  const t = input.value.trim(), key = input.dataset.draft || paneDraft(p), area = input.closest("section.area[data-w]")?.dataset.w || "chat";
  if (!t || MOVING[key]) return;
  const tok = {};
  moving(key, tok);
  try {
    if (isPersonaTab(p)) await sendPersona(p, t, []);   // out of the box once she took it (sendPersona)
    else if (Dock.isDock(p) || Dock.isDoc(p) || OfficeDocs.isTab(p)) await sendFromDock(t, [], p, area);   // about the page the browser's pane shows (CFG-1440), or the widget's document (CFG-1469; the embedded office's, CFG-1507 C3)
    else if (Viewer.isViewer(p)) await sendFromViewer(t, [], key, area);   // below the Z8 browser in the central browser widget (CFG-1678)
    else {
      const q = (SENDQ[p] ||= []), it = SendQ.add(q, t, seenOf(p));   // it waits above the pane's input box until the transcript shows it (CFG-1366)
      it.ui = uiView(area);
      if (sq) renderSendQ(sq);
      clearSent(key, t);
      await deliver(p, it.id, t, []);
      if (sq) renderSendQ(sq);
    }
  } finally { if (MOVING[key] === tok) moving(key, null); }
  setTimeout(() => paneFetch(p), 1200);
}
function paneFocus(key) {   // a paned tab opened from elsewhere (a tile, a question): its pane, not a second view in the chat
  const a = document.querySelector(`#desk .area.pane[data-w='${key}']`);
  if (!a) return;
  a.scrollIntoView({ block: "nearest" });
  a.classList.add("flash");
  setTimeout(() => a.classList.remove("flash"), 900);
  a.querySelector(".pane-in")?.focus({ preventScroll: true });
}

// ---- out of the tab row, back into it ----
// the tab where it was dropped (target: dnd-ui.js) — since CFG-1494 a session's or a persona chat's tab is a CHAT WIDGET holding it
// (the server decides: aos/layout.py chat_out), the browser's a pane; want: the website (its window) shown there; from: the place
// the tab came from — the chat, or a chat widget's row (CFG-1494)
async function paneOut(tab, target, want, from = "chat") {
  const body = { op: "add", tab, ...(target.kind === "edge" ? { edge: target.edge }
    : target.kind === "fill" ? { fill: { id: target.id, ...placed(target.id) } } : dndPlace("pane:new", target)) };   // onto an empty widget: its place (the user 2026-12-10)
  const r = await post("/api/panes", body);
  if (!r.ok) { toast(r.error || "That tab could not go there"); return; }
  const site = Dock.isDock(tab) && Number.isInteger(want);
  if (!Dock.isDock(tab)) { if (from === "chat") tabs = tabs.filter((t) => t !== tab); else if (isChatW(from)) await chatwSet(from, ChatW.close(chatwRec(from), tab, S.coordinator), false); }
  if (activeTab === tab && !site && from === "chat") activeTab = chatFallback(tab);   // Home itself may go (CFG-1720)
  saveTabs();
  // a website's button dragged out (CFG-1440; CFG-1449: always a browser widget of its own): that website lives there now, every
  // other one stays where it was
  if (site) {
    await post("/api/dock", { op: "home", win: want, place: r.id });
    DOCK.focus = r.id; DOCK.last[r.id] = want; DOCK.ask = want;
    for (const [k, w] of Object.entries(DOCK.last)) if (w === want && k !== r.id) delete DOCK.last[k];
  }
  await load();
  if (site) await dockTabsLoad(true);
  refreshTab();
  if (isChatW(r.id)) focusInput(chatwInput(r.id));   // CFG-1494: his drop, so the caret goes into the new widget's box (as CFG-1450 for a tab)
  toast(site ? "That website is a browser widget of its own now — drag its button to move it, ✕ closes the widget and its websites"
    : isChatW(r.id) ? `${chatwName(r.id)} holds ${aliased(tab === S.coordinator ? "Home" : tab)} now — a chat widget like the chat: + for more tabs or a website, drop a tab onto it, ✕ puts its tabs back`
    : `${aliased(paneTitle(r.id))} is a pane now — ✕ or drag its header onto the chat's tabs to put it back`, 4000);
}
// CFG-1715 (UN-140): a browser widget whose "+" opened more than a website is a chat widget from now on — in its very place, its
// websites with it, the one it showed still shown (the server renames their place: POST /api/panes tochat). → its chat widget id,
// or null (no such browser widget, or the chat widgets' cap: said in a toast, nothing changed)
// the same windows on the screen, another name for their place: a browser widget that became the chat widget cid (also when the
// server made it one for a document, Q-1715-DOCOPEN — roles-ui.js placeReady)
function dockRename(key, cid) {
  for (const s of DOCK.shown.values()) if (s.place === key) s.place = cid;
  if (key in DOCK.last) { DOCK.last[cid] = DOCK.last[key]; delete DOCK.last[key]; }
  if (DOCK.focus === key) DOCK.focus = cid;
  if (DOCK.opening && DOCK.opening.place === key) DOCK.opening.place = cid;
}
async function browserToChat(key) {
  let r;
  try { r = await post("/api/panes", { op: "tochat", id: key }); } catch { r = { ok: false, error: "AFOS did not answer" }; }
  if (!r || !r.ok) { toast((r && r.error) || "That browser widget could not take more than websites", 4500); return null; }
  const cid = r.id;
  dockRename(key, cid);
  S.chatw = { ...(S.chatw || {}), [cid]: PlusMenu.asChat() };   // drawn at once as the chat widget it is now; load() brings the server's
  await load();
  await dockTabsLoad(true);
  // the desk's morph drawn first (app.js morph): the caller's next redraw — the new tab — is then drawn at once, so the caret it puts
  // into the widget's input box lands in that tab's box, not in the browser's one the morph would replace
  for (let i = 0; i < 40 && morphPending(); i++) await new Promise((res) => requestAnimationFrame(res));
  return cid;
}
// the pane leaves the desk; its tab is back in the chat's tab row, in front. CFG-1449 (Q-1449-REMOVE "Close them"): a browser widget
// closes its websites — unless he dragged it onto the chat (keep: "chat"), which hands them to the chat
async function paneBack(key, keep) {
  const tab = paneTab(key), dock = Dock.isDock(tab);
  const r = await post("/api/panes", { op: "remove", id: key, ...(dock && keep === "chat" ? { keep: "chat" } : {}) });
  if (!r.ok) { toast(r.error || "That did not work"); return; }
  if (dock) for (const [w, s] of [...DOCK.shown]) if (s.place === key) DOCK.shown.delete(w);   // closed, or the chat's now
  if (dock) delete DOCK.last[key];
  await load();
  if (dock) {
    await dockTabsLoad(true);
    if (keep === "chat") { DOCK.focus = "chat"; if (dockHas("chat")) openTab(Dock.TAB); else { render(); dockSync(); } }
    else { render(); dockSync(); }
    toast(keep === "chat" ? "Its websites are the chat's now" : `The browser widget is closed${r.closed ? ` — and its ${r.closed > 1 ? r.closed + " websites" : "website"}` : ""}`, 3500);
  } else openTab(r.tab || tab);
}
