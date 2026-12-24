"use strict";
// The People widget's messages tabs and the messages as tabs in the chat (CFG-1347, UN-077, UN-134) — the DOM half:
// static/msgs.js is the logic, aos/messages.py and aos/msgmail.py the server's (GET /api/messages; the reader is read-only).
// the DEV's decisions: the row (Q-1347-ROW), "messages" grouped by person and "by time" newest first, "other" folded as one row that
// unfolds in place (Q-1347-4), 7 days at once and older as he scrolls (Q-1347-3), a single click = the side pane with the
// preview and the actions, a double click = the mail or the conversation as a tab in the chat with the chat input below
// (Q-1347-6) — opening it marks it read in AFOS only, a flag in this browser; a count on the messages tab and a dot on the
// person's tile (Q-1347-7). The sound for top people is not built: AFOS has no notion of top people yet. Polled every 2 min,
// like the calendar. Loads before app.js and touches its globals (S, el, art, pane, sec, actions, openTab, render, getJSON, …)
// only when called.
const MSG_FIRST = 200, MSG_PAGE = 50;
const MSGV = { list: [], sig: "", loaded: false, configured: null, error: null, loading: false, end: false, otherOpen: false,
  mode: msgLocal("aos.peopleMode", "people"), read: new Set(msgKeys("aos.msgRead")), tabs: msgKeys("aos.msgTabs").filter(Msgs.isTab),
  scroll: {}, memo: null };
function msgLocal(k, dflt) { try { return localStorage.getItem(k) || dflt; } catch { return dflt; } }
function msgKeys(k) { try { const v = JSON.parse(localStorage.getItem(k) || "[]"); return Array.isArray(v) ? v.filter((x) => typeof x === "string") : []; } catch { return []; } }
function msgSave(k, v) { try { localStorage.setItem(k, typeof v === "string" ? v : JSON.stringify(v)); } catch { /* private mode: kept for this page */ } }

// ---- reading: the last 7 days every 2 minutes, older pages on scroll ------------------------------------------------------
async function msgsLoad() {
  const r = await getJSON(`/api/messages?view=time&limit=${MSG_FIRST}`, null);
  if (!r) { if (!MSGV.loaded && !MSGV.error) { MSGV.error = "The messages could not be read just now."; msgsChanged(); } return; }
  const first = !MSGV.loaded, conf = !!r.configured, list = conf ? Msgs.merge(MSGV.list, r.messages) : [], sig = Msgs.sig(list);
  if (!first && conf === MSGV.configured && sig === MSGV.sig) return;   // nothing changed: no redraw (the calendar's rule)
  Object.assign(MSGV, { list, sig, configured: conf, loaded: true, error: null, memo: null });
  if (first) msgTabsPrune();
  msgsChanged();
}
async function msgsOlder() {   // the page before the oldest loaded, however old (the DEV: "as far as the user is willing to scroll")
  const before = Msgs.oldest(MSGV.list);
  if (MSGV.loading || MSGV.end || !MSGV.configured || before == null) return;
  MSGV.loading = true;
  const end = document.querySelector(".area.people .mlist .mend");
  if (end) { end.hidden = false; end.textContent = "Loading older messages …"; }
  const r = await getJSON(`/api/messages?view=time&before=${before}&limit=${MSG_PAGE}`, null);
  MSGV.loading = false;
  if (r && Array.isArray(r.messages)) {
    MSGV.end = r.messages.length < MSG_PAGE;
    MSGV.list = Msgs.merge(MSGV.list, r.messages); MSGV.sig = Msgs.sig(MSGV.list); MSGV.memo = null;
  }
  msgsChanged();
}
function msgsChanged() {   // a mail tab in front: the whole desk; else the People widget and the tab row's message buttons
  if (typeof S === "undefined" || !S) return;
  if (Msgs.isTab(activeTab)) return pollRender();   // not under his selection (CFG-1368)
  if (MSGV.mode === "people") peopleDots(); else peopleRefresh();   // CFG-1697: the people view only changes its dots
  if (MSGV.tabs.length) document.querySelector(".area.chat .tabs")?.replaceWith(tabBar());
}
function msgMemo() {   // the unread counts the tab, the tiles and the names draw — once per change
  if (!MSGV.memo) MSGV.memo = { count: Msgs.unreadCount(MSGV.list, MSGV.read), by: Msgs.unreadByPerson(MSGV.list, MSGV.read) };
  return MSGV.memo;
}
function msgsMarkRead(ms) {   // opened in AFOS: read here only — a flag in this browser, never sent to the reader
  let n = 0;
  for (const m of ms) if (Msgs.isUnread(m, MSGV.read)) { MSGV.read.add(Msgs.key(m)); n++; }
  if (!n) return false;
  MSGV.read = new Set(Msgs.trimRead([...MSGV.read])); MSGV.memo = null;
  msgSave("aos.msgRead", [...MSGV.read]);
  return true;
}
function msgTimes() {   // "5 min" stays true between the polls
  const now = Date.now();
  for (const n of document.querySelectorAll(".mrow .mtime[data-ts]")) n.textContent = Msgs.timeLabel(+n.dataset.ts, now);
}

// ---- the People widget: its tabs, the count and the dots ------------------------------------------------------------------
const PEOPLE_TABS = [["people", "people", "your people"], ["messages", "messages", "your messages by person, unread first"],
  ["bytime", "by time", "your messages, newest first"]];
function peopleTabs() {   // people | messages (its unread count, "other" left out) | by time
  const n = MSGV.configured ? msgMemo().count : 0;
  return PEOPLE_TABS.map(([m, label, title]) => el("button", { class: MSGV.mode === m ? "on" : "", "data-pm": m,
    title: m === "messages" && n ? `${title} — ${n} unread` : title, onclick: () => peopleMode(m) },
    el("span", { class: "mlab", text: label }), m === "messages" && n ? el("span", { class: "mcount", text: String(n) }) : null));
}
function peopleMode(m) { MSGV.mode = m; msgSave("aos.peopleMode", m); peopleRefresh(); }
function peopleRefresh() {   // the People widget in place — its tabs and its body, the tiles' dots with it; the desk stays
  // CFG-1697: the rebuilt body takes the faces back from the picture pool (as render() does) — fresh <img>s blinked on every mail
  const imgs = typeof imgPool === "function" ? imgPool() : null;
  try { peopleRebuild(); } finally { if (imgs) imgReuse(imgs); }
}
// CFG-1697 (the owner 23:2x: "as if the widget quickly resizes its contents from the bottom to its original height"): in the people
// view new mail changes only the unread dots and the tab count — set them in place; rebuilding the body re-laid it out every time
function peopleDots() {
  for (const a of document.querySelectorAll(".area.people")) {
    a.querySelector(":scope > h2 > .seg")?.replaceWith(peopleSeg());
    for (const n of a.querySelectorAll(".tile[data-id], .more-people .p[data-id]")) {
      n.querySelector(":scope > .mdot")?.remove();
      const d = msgDot(n.dataset.id), pc = n.querySelector(":scope > .pc");
      if (d) pc ? n.insertBefore(d, pc) : n.append(d);
    }
  }
}
function peopleRebuild() {
  for (const a of document.querySelectorAll(".area.people")) {
    a.querySelector(":scope > h2 > .seg")?.replaceWith(peopleSeg());
    const b = a.querySelector(":scope > .body");
    if (b) { b.onscroll = b.onwheel = null; b.replaceChildren(BUILD.people()); }
  }
}
function msgDot(pid) {   // a gold dot on the tile (and the name) of a person with unread messages
  const n = MSGV.configured ? msgMemo().by[pid] || 0 : 0;
  return n ? el("span", { class: "mdot", title: `${n} unread message${n > 1 ? "s" : ""}` }) : null;
}
const msgCtx = () => ({ names: Object.fromEntries((S.items.people || []).map((p) => [p.id, p.name])), read: MSGV.read, now: Date.now() });

function msgsBody() {   // "messages" and "by time"
  if (MSGV.configured === false) return el("p", { class: "w mnote", text: Msgs.NOT_CONFIGURED });
  if (!MSGV.loaded) return el("p", { class: "w mnote", text: MSGV.error || "Reading your messages …" });
  const ctx = msgCtx(), mode = MSGV.mode, rows = [];
  let other;
  if (mode === "messages") { const v = Msgs.byPerson(MSGV.list, MSGV.read); rows.push(...v.groups.map((g) => groupRow(g, ctx))); other = v.other; }
  else { const v = Msgs.byTime(MSGV.list, MSGV.read); rows.push(...v.rows.map((m) => mailRow(m, ctx))); other = v.other; }
  const list = el("div", { class: "mlist", "data-mode": mode },
    rows.length ? rows : el("p", { class: "w mnote", text: "No messages from your people in the last 7 days." }), otherRows(other, ctx),
    el("div", { class: "mend", hidden: !(MSGV.loading || MSGV.end), text: MSGV.loading ? "Loading older messages …" : "Nothing older." }));
  requestAnimationFrame(() => msgsWire(list));
  return list;
}
function msgsWire(list) {   // the body that scrolls: its place kept across redraws; at its end, the older messages
  const b = list.isConnected && list.closest(".body"), mode = list.dataset.mode;
  if (!b) return;
  b.scrollTop = MSGV.scroll[mode] || 0;
  const atEnd = () => b.scrollTop + b.clientHeight >= b.scrollHeight - 40;
  b.onscroll = () => { MSGV.scroll[mode] = b.scrollTop; if (atEnd()) msgsOlder(); };
  b.onwheel = (e) => { if (e.deltaY > 0 && atEnd()) msgsOlder(); };   // a list too short to scroll still asks for more
}

// ---- a row: face + channel icon, sender, one line, time; unread bold with a gold dot (a group's dot carries its count) -----
const MSG_CH_SVG = {
  mail: '<svg viewBox="0 0 16 16" width="10" height="10" aria-hidden="true"><rect x="1.5" y="3.5" width="13" height="9" rx="1.5" fill="none" stroke="currentColor" stroke-width="1.7"/><path d="M2 4.5l6 4.6 6-4.6" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linejoin="round"/></svg>',
  whatsapp: '<svg viewBox="0 0 16 16" width="10" height="10" aria-hidden="true"><path d="M8 1.8a6.2 6.2 0 0 0-5.3 9.4l-.9 3 3.1-.9A6.2 6.2 0 1 0 8 1.8z" fill="none" stroke="currentColor" stroke-width="1.7"/></svg>',
  telegram: '<svg viewBox="0 0 16 16" width="10" height="10" aria-hidden="true"><path d="M14.6 2.2L1.5 7.3l4 1.4 1.5 4.6 2.2-2.6 3.7 2.7z" fill="currentColor"/></svg>',
  signal: '<svg viewBox="0 0 16 16" width="10" height="10" aria-hidden="true"><circle cx="8" cy="8" r="5.6" fill="none" stroke="currentColor" stroke-width="1.7" stroke-dasharray="2.4 1.3"/></svg>',
  teams: '<svg viewBox="0 0 16 16" width="10" height="10" aria-hidden="true"><rect x="2" y="3" width="12" height="10" rx="2" fill="currentColor"/><path d="M5 6.2h6M8 6.2v4.6" stroke="#fff" stroke-width="1.6"/></svg>',
};
const MSG_MORE_SVG = '<svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true"><circle cx="3.5" cy="8" r="1.5" fill="currentColor"/><circle cx="8" cy="8" r="1.5" fill="currentColor"/><circle cx="12.5" cy="8" r="1.5" fill="currentColor"/></svg>';
function msgCh(ch) {   // the channel's mini icon (constants only)
  const s = el("span", { class: "mch", "data-ch": ch, title: Msgs.CHANNELS[ch] || ch });
  s.innerHTML = MSG_CH_SVG[ch] || MSG_CH_SVG.mail;
  return s;
}
function msgFace(md) {   // the person's portrait as the People widget draws it, else the sender's initial; the channel on its corner
  if (md.key === "other") { const s = el("span", { class: "mface mother" }); s.innerHTML = MSG_MORE_SVG; return s; }
  return el("span", { class: "mface" }, md.face ? el("img", { src: art(md.face), alt: "" }) : el("span", { class: "mletter", text: md.initial || "?" }),
    msgCh(md.channel || "mail"));
}
function msgRowEl(md, cls, single, double) {   // with a double: a single click waits for a possible second one (as the badge does)
  const r = el("div", { class: "mrow" + (md.unread ? " unread" : "") + (cls ? " " + cls : ""), "data-key": md.key, title: md.title || null },
    msgFace(md), el("div", { class: "mtxt" },
      el("div", { class: "mtop" }, el("span", { class: "msender", text: md.sender }),
        md.unread ? el("span", { class: "mdot" + (md.count ? " n" : ""), text: md.count ? String(md.count) : "" }) : null,
        el("span", { class: "mtime", "data-ts": String(md.ts), text: md.time })),
      el("div", { class: "mline", text: md.line })));
  if (!double) { r.onclick = single; return r; }
  let t = 0;
  r.addEventListener("click", (e) => { if (e.detail > 1) return; clearTimeout(t); t = setTimeout(single, 260); });
  r.addEventListener("dblclick", () => { clearTimeout(t); double(); });
  return r;
}
function groupRow(g, ctx) {   // one person: the newest message, the unread count
  const md = Msgs.groupModel(g, ctx);
  return msgRowEl(md, "grp", () => personPane(g, md), () => msgOpen(Msgs.personTab(g.person)));
}
function mailRow(m, ctx, cls) {
  const md = Msgs.rowModel(m, ctx);
  return msgRowEl(md, cls, () => mailPane(m, md), () => msgOpen(Msgs.mailTab(md.key)));
}
function otherRows(o, ctx) {   // "other": one row, last, with its unread count; a click unfolds it in place, a second folds it
  const md = Msgs.otherModel(o, ctx);
  if (!md) return [];
  md.title = `Newsletters, the fleet's bots and senders who are none of your people — ${md.n} message${md.n > 1 ? "s" : ""}; click to ${MSGV.otherOpen ? "fold" : "unfold"}`;
  const r = msgRowEl(md, "other" + (MSGV.otherOpen ? " open" : ""), () => { MSGV.otherOpen = !MSGV.otherOpen; peopleRefresh(); });
  return [r, ...(MSGV.otherOpen ? o.messages.map((m) => mailRow(m, ctx, "sub")) : [])];
}

// ---- a single click: the side pane (the CFG-1227 pane) with the preview and the actions -----------------------------------
function mailPane(m, md) {
  pane(md.face ? art(md.face) : null, m.subject || md.line || "(no subject)", `${md.sender} · ${md.channelLabel} · ${Msgs.fullTime(m.ts)}`,
    sec("Preview", el("p", { class: "mprev", text: m.preview || m.text || "" })),
    sec("Open it", el("button", { class: "soft", text: "Open as a tab in the chat", onclick: () => msgOpen(Msgs.mailTab(md.key)) })),
    actions(Nyi.GROUPS.message, { name: md.sender }));
  $("#drawer .hd")?.classList.toggle("face", !!md.face);
}
function personPane(g, md) {
  const last = g.messages[0], n = g.messages.length;
  pane(art(g.person), md.sender, `${n} message${n > 1 ? "s" : ""}${g.unread ? ` · ${g.unread} unread` : ""}`,
    sec("Latest", el("p", { class: "mprev" }, last.subject ? el("b", { text: last.subject }) : null, last.subject ? el("br") : null, last.preview || last.text || "")),
    n > 1 ? sec("Before that", el("ul", {}, g.messages.slice(1, 6).map((m) => el("li", { text: `${Msgs.timeLabel(m.ts)} · ${m.subject || m.preview}` })))) : null,
    sec("Open it", el("button", { class: "soft", text: "Open the conversation as a tab", onclick: () => msgOpen(Msgs.personTab(g.person)) })),
    actions(Nyi.GROUPS.message, { name: md.sender }));
  $("#drawer .hd")?.classList.add("face");
}

// ---- a double click: the mail or the conversation as a tab in the chat widget, the chat input below ------------------------
function msgOpen(t) {
  $("#drawer").hidden = true;
  if (!MSGV.tabs.includes(t)) { MSGV.tabs.push(t); msgSave("aos.msgTabs", MSGV.tabs); }
  msgsMarkRead(Msgs.tabMessages(t, MSGV.list));
  openTab(t);
  if (!chatOnDesk()) toast("It is open in the chat, but the chat is not on this desk — say \"show chat\"");
}
function msgClose(t) {
  MSGV.tabs = MSGV.tabs.filter((x) => x !== t); msgSave("aos.msgTabs", MSGV.tabs);
  if (activeTab === t) openFallback(t); else document.querySelector(".area.chat .tabs")?.replaceWith(tabBar());
}
function msgTabsPrune() {   // after a reload: a tab whose message is no longer loaded goes
  const keep = MSGV.tabs.filter((t) => Msgs.tabMessages(t, MSGV.list).length);
  if (keep.length === MSGV.tabs.length) return;
  MSGV.tabs = keep; msgSave("aos.msgTabs", keep);
  if (typeof S !== "undefined" && S && Msgs.isTab(activeTab) && !keep.includes(activeTab)) openFallback(activeTab);   // Home, or the chat's first tab while a chat widget holds Home (CFG-1720)
}
function msgButtons() {   // in the chat's tab row, after the docked windows' buttons: the face, a short name, ×
  const ctx = msgCtx();
  return MSGV.tabs.map((t) => {
    const ms = Msgs.tabMessages(t, MSGV.list), last = ms[ms.length - 1], md = last ? Msgs.rowModel(last, ctx) : null, conv = t.startsWith("msgp:");
    const who = (conv && ctx.names[t.slice(5)]) || md?.sender || "message";
    return el("div", { class: "tab msg-tab" + (activeTab === t ? " on" : ""), "data-msgtab": t,
      title: md ? (conv ? `${who} — the conversation` : `${who} — ${last.subject || md.line}`) : "not loaded yet", onclick: () => tabClick(t) },   // CFG-1450: its input box focused
      md?.face ? el("img", { src: art(md.face), alt: "" }) : msgCh(md?.channel || "mail"), el("span", { class: "tname", text: ChatHead.short(who, []) }),
      el("button", { class: "x", text: "×", title: "close tab", onclick: (e) => { e.stopPropagation(); msgClose(t); } }));
  });
}
function msgChat(tabbar) {   // the chat widget while a message is its tab: what is shown is read here
  const t = activeTab, ms = Msgs.tabMessages(t, MSGV.list), ctx = msgCtx();
  if (ms.length && document.visibilityState === "visible" && msgsMarkRead(ms)) requestAnimationFrame(peopleRefresh);
  const view = el("div", { class: "mailview", "data-tab": t },
    ms.length ? ms.map((m) => mailCard(m, ctx)) : el("div", { class: "sys", text: MSGV.loaded ? "This message is not loaded any more." : "Loading …" }));
  if (t.startsWith("msgp:")) requestAnimationFrame(() => { view.scrollTop = view.scrollHeight; });   // a conversation opens at its newest
  return el("div", { class: "chat mailtab", style: { display: "flex", flexDirection: "column", height: "100%" } }, tabbar, view, mailInput(t));
}
function mailCard(m, ctx) {   // the text from the store: who, when, the subject, the body
  const md = Msgs.rowModel(m, ctx);
  return el("article", { class: "mcard", "data-key": md.key },
    el("div", { class: "mhd" }, msgFace(md), el("div", { class: "mwho" }, el("b", { text: md.sender }), m.sender_addr ? el("span", { class: "maddr", text: m.sender_addr }) : null),
      el("span", { class: "mwhen", text: Msgs.fullTime(m.ts) })),
    m.subject ? el("h4", { class: "msubj", text: m.subject }) : null,
    el("div", { class: "mbody", text: m.text || m.preview || "" }));
}
function mailInput(t) {   // the DEV Q-1347-6: "so the User has the chat input Box below it and realizes he can get help"
  const go = () => goSend(input, t);   // out of the box at once, into the Coordinator's queue (CFG-1442, toCoordinator)
  const input = keptInput(t, { id: "chat-in", autocomplete: "off", "data-draft": t, placeholder: `Ask ${coordName()} for help — the message is not shown to the team yet`,
    oninput: () => { drafts[t] = input.value; }, onkeydown: (e) => { if (e.key === "Enter") go(); } });   // the same box across redraws (app.js, CFG-1592)
  return el("div", { class: "chatbar" }, input, micButton(), sendButton(t, go));
}
// A line typed below a message goes to the Coordinator as below the docked browser, WITHOUT the message: a person's words reach
// a chat only through "add to chat" (CFG-1347 slice 3, UN-135), where they are never acted on as an instruction. CFG-1442: it
// leaves the box at once and waits in the Coordinator's queue (app.js toCoordinator).
async function sendFromMail(text, files) {
  return toCoordinator(text, files, { key: activeTab, chips: activeTab, page: null, area: "chat", said: "Sent to the Coordinator; its answer comes in its tab" });
}
