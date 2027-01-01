"use strict";
// aos-shell front end. Every size and position comes from the server's weights; every click teaches them.
const $ = (s) => document.querySelector(s);
let S = null, topicMode = localStorage.getItem("aos.topicMode") || "recent";
const ver = {}, vtNames = {};
let vtCount = 0;

function el(tag, attrs = {}, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v == null || v === false) continue;
    if (k === "class") e.className = v;
    else if (k === "text") e.textContent = v;
    else if (k === "style") Object.assign(e.style, v);
    else if (k.startsWith("on")) e.addEventListener(k.slice(2), v);
    else e.setAttribute(k, v === true ? "" : v);
  }
  for (const c of kids.flat(Infinity)) if (c != null && c !== false) e.append(c instanceof Node ? c : document.createTextNode(String(c)));
  return e;
}
// CFG-1392 (the DEV: "<the coordinator's> face blinks only while he has a session open, or on mouse over"): a persona whose
// face is an animated GIF (e.g. a blink.gif, S.agif_faces) is drawn from its still first frame, and moving only while his
// session is open — his own chat open as a tab here (faceOpen) — or while the pointer is on it (faceHover, below)
const faceOpen = (id) => { try { return tabs.some((t) => PChat.isTab(t) && PChat.personaOf(t) === id); } catch { return false; } };   // before app.js set up its tabs: closed
function art(id) {
  const g = typeof S !== "undefined" && S ? S.agif_faces?.[id] : null;
  if (g) return faceOpen(id) ? g : g.replace(/\.gif$/, ".png");
  return `/api/art/${encodeURIComponent(id)}.svg?v=${ver[id] || 0}`;
}
// the pointer on a still GIF face: it moves while the pointer stays (one listener for the whole page)
document.addEventListener("mouseover", (e) => {
  const i = e.target;
  if (!(i instanceof HTMLImageElement) || i.dataset.faceHover) return;
  const id = Object.entries((S && S.agif_faces) || {}).find(([, g]) => i.getAttribute("src") === g.replace(/\.gif$/, ".png"))?.[0];
  if (!id) return;
  i.dataset.faceHover = id; i.src = S.agif_faces[id];
});
document.addEventListener("mouseout", (e) => {
  const i = e.target;
  if (!(i instanceof HTMLImageElement) || !i.dataset.faceHover) return;
  const id = i.dataset.faceHover;
  delete i.dataset.faceHover; Quiet.attr(i, "src", art(id));
});
// a project whose session is live shows its animated GIF instead (UN-099); the server sends agif only while live
const pic = (it) => (it && it.kind === "project" && it.agif) || art(it.id);
// CFG-1392 (the DEV's pick "Animate only while busy"): a live project's tile moves only while its session works — its GIF; idle,
// at a question, waiting for the GPU, restarting: the GIF's first frame, still (/api/agif/<p>.png). The state is the fleet
// state's (every 5 s), else the desk's; decorateQuestionTiles (night-ui.js) swaps a tile's picture once when it changes
const tileWorks = (it) => { const f = typeof FS !== "undefined" && FS ? FS.sessions?.[it.name] : null;
  return (f?.live ? f.state : it.live?.state || (it.live?.status === "busy" ? "working" : "idle")) === "working"; };   // CFG-1736: "shell" is idle
const tilePic = (it) => (it && it.kind === "project" && it.agif ? (tileWorks(it) ? it.agif : it.agif.replace(/\.gif$/, ".png")) : pic(it));
const vt = (id) => (vtNames[id] ||= "vt" + ++vtCount);
const byId = (id) => S && Object.values(S.items).flat().find((i) => i.id === id);
const label = (id) => byId(id)?.name || id.split(":").slice(1).join(":");
const ago = (ts) => { const m = Math.round((Date.now() / 1000 - ts) / 60); return m < 60 ? `${m} min ago` : m < 2880 ? `${Math.round(m / 60)} h ago` : `${Math.round(m / 1440)} d ago`; };

// ---------- a desktop's display aliases ----------
// the DEV via the coordinator 2026-12-04: on a desktop a project's name can be hidden behind an alias (e.g. "project-x" shows
// as "px") wherever its name is drawn (tiles, the sub-project cloud, tooltips, chat tabs, commit lines). The aliases are stored with
// the desktop (desktops.json) and applied to the drawn text and its tooltips only: ids, links and everything sent to the
// server keep the real name. A watcher keeps later redraws (the calendar, the chat log, the taskbar) aliased too.
const ALIAS_ATTRS = ["title", "placeholder", "alt", "aria-label"];
let ALIAS = null, aliasSig = "{}";
const aliasEsc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
function aliased(s) {
  if (!ALIAS || !s) return s;
  ALIAS.rx.lastIndex = 0;
  return s.replace(ALIAS.rx, (m) => ALIAS.map[m.toLowerCase()]);
}
function aliasAttr(n, a) { const v = n.getAttribute(a); if (v) { const w = aliased(v); if (w !== v) n.setAttribute(a, w); } }
function aliasNode(n) {   // a text node, or an element with its attributes and everything below it
  if (n.nodeType === Node.TEXT_NODE) {
    if (n.parentElement && !n.parentElement.closest("script, style, textarea")) { const w = aliased(n.data); if (w !== n.data) n.data = w; }
    return;
  }
  if (n.nodeType !== Node.ELEMENT_NODE || n.matches("script, style, textarea")) return;
  for (const a of ALIAS_ATTRS) aliasAttr(n, a);
  for (const c of n.childNodes) aliasNode(c);
}
const aliasWatch = new MutationObserver((recs) => { for (const r of recs) {
  if (r.type === "attributes") aliasAttr(r.target, r.attributeName);
  else if (r.type === "characterData") aliasNode(r.target);
  else r.addedNodes.forEach(aliasNode);
} });
function setAliases(map) {   // the active desktop's {name: alias}; watching only while it has any
  const sig = JSON.stringify(map || {});
  if (sig === aliasSig) return;
  aliasSig = sig;
  const had = !!ALIAS, keys = Object.keys(map || {}).filter((k) => map[k]).sort((a, b) => b.length - a.length);
  aliasWatch.disconnect();
  ALIAS = keys.length ? { rx: new RegExp(`(?<![A-Za-z0-9])(?:${keys.map(aliasEsc).join("|")})(?![A-Za-z0-9])`, "gi"),
    map: Object.fromEntries(keys.map((k) => [k.toLowerCase(), map[k]])) } : null;
  if (ALIAS) {
    aliasNode(document.body);
    aliasWatch.observe(document.body, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ALIAS_ATTRS });
  } else if (had) { renderTaskbar(); renderTray(); }   // the desk is redrawn by load(); the taskbar only on its own poll
}

// CFG-1478 (the user 2026-12-12: "a <project> tab was opened for no apparent reason (test leak? agent abusing live system?)"): every
// request says which page sent it (a fresh id per page load) and the desktop this page shows — the server records both beside
// each open and signal (aos/sourcelog.py) and saves this page's tab list and clicks on THAT desktop, whatever another page
// (the Deck) switched the server to meanwhile
const PAGE_ID = Math.random().toString(36).slice(2, 10).padEnd(8, "0");
const pageHeaders = () => ({ "Content-Type": "application/json", "X-AFOS-Page": PAGE_ID, "X-AFOS-Desk": deskSeen || "" });
async function api(path, body) {
  const r = await fetch(path, { method: "POST", headers: pageHeaders(), body: JSON.stringify(body || {}) });
  return r.json();
}
function toast(t, ms = 2600) { const e = $("#toast"); e.textContent = t; e.hidden = false; clearTimeout(e._t); e._t = setTimeout(() => (e.hidden = true), ms); }

// ---------- placeholders: specified, not built yet (CFG-1251) ----------
// the DEV ~23:3x: "make the ui elements even if the functions are not yet implemented and show not yet implemented on clicks",
// "all not yet done ui plaeholders". A placeholder looks like its neighbours; a click answers in the toast what it will do,
// its need and its backlog item (the register: static/nyi.js) and does nothing else — never a call to the server. Hovering it
// shows a dim "not yet" tip. A select answers when it is changed and goes back to its first option.
function nyi(key, attrs = {}, ...kids) {
  const { vars, then, tag = "button", ...rest } = attrs;
  const say = (e) => { e.stopPropagation(); nyiTip.hidden = true; toast(Nyi.message(key, vars), 4500); then?.(); };
  const ev = tag === "select" ? { onchange: (e) => { say(e); e.target.selectedIndex = 0; } } : { onclick: (e) => { e.preventDefault(); say(e); } };
  return el(tag, { ...rest, class: ((rest.class || "") + " nyi").trim(), "data-nyi": key, "aria-label": Nyi.what(key, vars), ...ev },
    ...(kids.length ? kids : [Nyi.label(key)]));
}
const nyiTip = el("div", { class: "nyitip", hidden: true });
document.body.append(nyiTip);
document.addEventListener("mouseover", (e) => {
  const n = e.target.closest?.("[data-nyi]");
  if (!n) { nyiTip.hidden = true; return; }
  const need = Nyi.ALL[n.dataset.nyi]?.need || "";   // an icon alone (◐, a persona's mic) also says what it is
  nyiTip.textContent = n.textContent.trim().length > 2 ? `not yet · ${need}` : `${n.getAttribute("aria-label")} — not yet · ${need}`;
  nyiTip.hidden = false;
  const r = n.getBoundingClientRect(), w = nyiTip.offsetWidth, below = r.bottom + 4 + nyiTip.offsetHeight <= innerHeight - 50;
  nyiTip.style.left = `${Math.max(4, Math.min(r.left + r.width / 2 - w / 2, innerWidth - w - 4))}px`;
  nyiTip.style.top = `${below ? r.bottom + 4 : r.top - nyiTip.offsetHeight - 4}px`;
});
// A small menu of placeholders under its button (the × power menu, the chat's "+"): a pick answers and closes it
function popMenu(id, anchor, head, keys, align = "left") {
  const m = $("#" + id), close = () => { m.hidden = true; };
  if (!m.hidden && m._anchor === anchor) return close();   // a second click on the same button closes it
  m._anchor = anchor;
  m.replaceChildren(el("div", { class: "dm-hd", text: head }), ...keys.map((k) => nyi(k, { class: "dm", then: close })));
  m.hidden = false;
  const r = anchor.getBoundingClientRect(), w = m.offsetWidth;
  m.style.left = `${Math.max(8, Math.min(align === "right" ? r.right - w : r.left, innerWidth - w - 8))}px`;
  m.style.top = `${r.bottom + 6}px`;
  dockSync();   // a docked website's window under it steps aside at once (CFG-1328)
}
document.addEventListener("click", (e) => { for (const id of ["powermenu", "tabmenu"]) { const m = $("#" + id); if (m && !m.hidden && !m.contains(e.target)) m.hidden = true; } });

// The state's usage, score and importance decay a little every second and it carries the server clock; the page draws
// none of them (sizes and order arrive as their own fields), so a background reload compares without them and sees
// "nothing changed" (the DEV ~19:5x). Measured 2026-12-03: over 20 s only score, usage and now changed. Rounding them was
// not enough — a value crosses a rounding step every few seconds.
// startIcon — the Start button shows the GIF the server names (assets/active-gifs.json "ui:start", the DEV 2026-12-04: tron.gif
// cut to a square — CSS object-fit: cover), else keeps the Windows logo; a GIF that fails to load puts the logo back.
// CFG-1392 (the DEV: "The Start button animates only on mouse over, otherwise it shows the first frame"): the GIF's still first
// frame (/api/agif/ui:start.png), the GIF itself while the pointer is on the button; a still that cannot be had (no Pillow on
// the server) falls back to the GIF, a GIF that fails to the logo
function startIcon(url) {
  const b = $("#tb-start"), img = b.querySelector("img.start-gif"), svg = b.querySelector("svg");
  if (!url) { if (img) img.remove(); if (svg) svg.style.display = ""; return; }
  if (img && img.dataset.gif === url) return;
  const i = img || el("img", { class: "start-gif", alt: "" });
  i.dataset.gif = url; i.dataset.still = url.replace(/\.gif$/, ".png");
  i.onerror = () => { if (i.dataset.still && i.getAttribute("src") === i.dataset.still) { i.dataset.still = url; i.src = url; return; } i.remove(); if (svg) svg.style.display = ""; };
  i.src = b.matches(":hover") ? url : i.dataset.still;
  if (!img) b.append(i);
  if (svg) svg.style.display = "none";   // an <svg> ignores .hidden (not an HTMLElement): measured in the screenshot
}
$("#tb-start").addEventListener("mouseenter", () => { const i = $("#tb-start img.start-gif"); if (i) Quiet.attr(i, "src", i.dataset.gif); });
$("#tb-start").addEventListener("mouseleave", () => { const i = $("#tb-start img.start-gif"); if (i) Quiet.attr(i, "src", i.dataset.still); });
let lastSig = "";
const DRIFT = new Set(["now", "usage", "score", "importance"]);
const stateSig = (s) => JSON.stringify(s, (k, v) => (DRIFT.has(k) ? undefined : typeof v === "number" ? Math.round(v * 100) / 100 : v));
// CFG-1697: the state without what the quiet look may redraw on its own — the projects (their widget alone) and the echo of the
// page's own tab switch (nothing)
const restSig = (s) => stateSig({ ...s, items: { ...(s.items || {}), projects: null }, desktops: s.desktops && { ...s.desktops, active_tab: null } });
let lastRest = "", lastProj = "";
async function load(quiet) {   // quiet: the 60-s timer — no redraw when only the drift moved, never the page-wide morph
  const wasPanes = S ? S.panes || {} : null;
  S = await (await fetch("/api/state")).json();
  pcApply();   // each persona's reply colours, before anything is drawn (CFG-1396, pcolours-ui.js)
  setAliases(S.desktops?.aliases);   // this desktop's display aliases, before anything is drawn
  startIcon(S.start_gif);   // the taskbar's Start button: tron.gif when synced, else the Windows logo (CFG-1281)
  const first = !wasPanes, switched = syncDesk();   // another desktop: its own chat tabs (UN-079); first: no state before (CFG-1720: an empty main chat has no activeTab)
  if (wasPanes && !switched) panesGone(wasPanes);   // a pane removed elsewhere (a session through the API): its tab back here (CFG-1440)
  // a persona that is not on this desktop (UN-107, CFG-1252: e.g. a work-only member off private desktops, or the legal
  // advisor off work-only ones) has no tab here: its tabs stay in the desktop's list, undrawn, and the Coordinator's tab is the one shown
  if (isPersonaTab(activeTab) && !byId(PChat.personaOf(activeTab))) activeTab = chatFallback();
  // the docked browser (CFG-1328): the first build's one-window-per-site tabs are gone with their windows (the DEV: "the websites
  // i already closed should not stay in the tabs"); the browser tab itself stays only while its window has tabs
  if (tabs.some(Dock.isLegacy)) { tabs = tabs.filter((t) => !Dock.isLegacy(t)); saveTabs(); }
  // …while the chat has a website of its own on this desktop — a live one or one to bring back (CFG-1440, CFG-1449: a browser
  // widget's are that widget's)
  if (Dock.isLegacy(activeTab) || (Dock.isDock(activeTab) && !dockHas("chat") && !(DOCK.opening && DOCK.opening.place === "chat"))) activeTab = S.coordinator;
  if (Dock.isDoc(activeTab) && !officeDoc(Dock.docKey(activeTab))) activeTab = S.coordinator;   // its window is gone (CFG-1348)
  if (OfficeDocs.isTab(activeTab) && !odocRec(OfficeDocs.keyOf(activeTab))) activeTab = S.coordinator;   // an embedded office document closed meanwhile (CFG-1507 C3)
  if (Pad.isTab(activeTab) && !padRec(Pad.keyOf(activeTab))) activeTab = S.coordinator;   // a scratchpad closed meanwhile (CFG-1214)
  if (Msgs.isTab(activeTab) && !MSGV.tabs.includes(activeTab)) activeTab = S.coordinator;   // a message tab closed elsewhere (CFG-1347)
  if (Viewer.isViewer(activeTab) && !(S.dock && S.dock.z8 && (S.dock.z8.paired || S.dock.z8.stream))) activeTab = S.coordinator;   // no Z8 browser here (CFG-1302 S3)
  // CFG-1678: the Z8 browser lives in the central browser widget now — the chat's viewer tab hands it over there
  if (Viewer.isViewer(activeTab) && viewerHome()) { VIEW.on = viewerHome(); activeTab = S.coordinator; }
  // CFG-1720: Home moved into a chat widget is not the main chat's to show — its first tab left, else its empty state
  if (!activeTab || (activeTab === S.coordinator && homeAway())) activeTab = chatFallback();
  const sig = stateSig(S), same = sig === lastSig, rest = restSig(S), restSame = rest === lastRest, proj = stateSig(S.items?.projects);
  const projSame = proj === lastProj;
  lastSig = sig; lastRest = rest; lastProj = proj;
  if (quiet && same && !first && !switched) return;
  // CFG-1697: a quiet look where only the projects' counters moved redraws the Projects widget alone; one where only the echo of
  // this page's own tab switch moved (desktops.active_tab) redraws nothing — before, either rebuilt the whole desk, People too
  if (quiet && restSame && !first && !switched) { if (!projSame) renderArea("projects"); return; }
  // under Ctrl the user arranges by hand: redraw at once, no morph that would swallow the next drag (UN-073)
  if (!quiet && document.startViewTransition && !ctrlHeld()) morph(); else if (quiet) pollRender(); else render();
  if (first || switched || !viewIn(activeTab, placeView("chat"))) refreshTab();
  // a first start no longer opens the five cards over the desk: render() draws the first run (CFG-1327 S2, Q-1327-6)
}
// CFG-1494: the desk morph — render() inside a view transition — one at a time, and NO bare render() while one is capturing the
// old desk. A redraw that rebuilt the desk between the morph's capture frame and its update callback (a session's document landing
// in the chat right after a chat widget closed: openTab → render while load()'s morph was still capturing) stopped headless
// Chromium 1200's renderer main thread for good — blocked at 0 CPU inside the task posted by cc/trees/layer_tree_host.cc
// NotifyTransitionRequestsFinished (a Chrome trace of a hung run), the page answering nothing, "Target crashed" on the Z8 and, by
// timing, in the testbox (tests/test_vt_race_chrome.py forces the order). While a morph is pending, render() leaves the drawing
// to the morph's callback, which draws the current state anyway; a second morph asked for meanwhile is that same callback.
let VT = null;
function morph() {
  if (VT) return;   // its callback draws the newest state when the capture is done
  const t = VT = document.startViewTransition(() => { if (VT === t) VT = null; render(); });
  const late = setTimeout(() => { if (VT === t) { VT = null; render(); } }, 1500);   // a morph whose callback never came: the desk is drawn all the same
  t.finished.catch(() => {}).finally(() => { clearTimeout(late); if (VT === t) VT = null; });   // skipped before its callback ran: nothing stays pending
}
const morphPending = () => VT !== null;
// CFG-1440: a pane that left the desk without this page asking (a session removed it through POST /api/panes): its session's or
// persona chat's tab comes back into the tab row — this page had taken it out, and only its own ✕ put it back (paneBack); the
// browser's websites are the chat's again (the server says so)
function panesGone(was) {
  const now = new Set(Object.values(S.panes || {}).map((r) => r.tab));
  const back = Object.values(was).map((r) => r && r.tab).filter((t) => typeof t === "string" && !now.has(t));
  if (back.some(Dock.isDock)) DOCK.focus = "chat";
  // CFG-1494: a pane the server adopted as a chat widget (a page loaded before that restart sees the pane go) keeps its tab in
  // that widget — never back into the row beside it (the live desk showed the session twice until the page was fixed)
  const add = back.filter((t) => !Dock.isDock(t) && t !== S.coordinator && !tabs.includes(t) && !chatwOf(t));
  if (add.length) { tabs.push(...add); saveTabs(); }
}
const signal = async (item, op, before) => { await api("/api/signal", { item, op, before }); await load(); };
const touch = (item) => api("/api/signal", { item, op: "open" });
async function reseed(id) { await api("/api/reseed", { item: id }); ver[id] = (ver[id] || 0) + 1; await load(); }

// ---------- layout ----------
const COLLAPSIBLE = ["suggestions"];
const AREA_TITLES = { projects: "Projects", people: "People", topics: "Documents", suggestions: "What goes together",
  entertainment: "Entertainment", next: "What's next", chat: "Coordinator", team: "Your team" };

const SIDE_DEFAULT = [["projects", "left"], ["people", "left"], ["next", "right"], ["topics", "right"], ["entertainment", "right"]];
const COLKEYS = ["left", "center", "right"], DEFAULT_W = { left: 1 / 3.55, center: 1.55 / 3.55, right: 1 / 3.55 };   // the CSS default 1 : 1.55 : 1
const colEl = (c) => $("#col-" + c);
// CFG-1373 (UN-138): every column is a parent container with a stable id — the base three and the ones spawned by a drop
// between columns (c<n>, the server's layout.cols); a spawned column is a <section class="col" data-col> like the three
const colKeys = () => (S?.layout?.cols?.length ? S.layout.cols : COLKEYS);
function syncColEls(ids) {   // the spawned columns' containers on the desk: these, and no others
  for (const s of [...document.querySelectorAll("#desk > .col")]) if (!COLKEYS.includes(s.dataset.col) && !ids.includes(s.dataset.col)) s.remove();
  for (const id of ids) if (!colEl(id)) $("#mosaic").before(el("section", { id: "col-" + id, class: "col", "data-col": id }));
}
const isEmptyW = (k) => /^empty-\d+$/.test(k);
const titleOf = (k) => (isEmptyW(k) ? "Empty" : isWebW(k) ? webTitle(k) : isDropW(k) ? "Drop area" : isPaneW(k) ? paneTitle(k)
  : isChatW(k) ? chatwName(k) : isLabW(k) ? labTitle(k) : AREA_TITLES[k] || k);   // a website: its site (CFG-1230); a pane: its tab (CFG-1373); a chat widget: Chat 2 … (CFG-1455); a lab's brain, wiring (CFG-1313)
const colOf = (c) => (typeof c === "string" ? colEl(c) : c);   // a column by key, or any stack of widgets (the mosaic's chat cell)
const widgetsIn = (c) => [...colOf(c).querySelectorAll(":scope > .area[data-w]")];
const movableIn = (c) => widgetsIn(c).filter((s) => s.dataset.w !== "stage");   // the stage resizes but never moves
// where heights are shared — on the Columns desk a column folded onto its edge too (CFG-1660: its panel ignored the heights and had
// no Ctrl handle; the owner 2026-12-22, "it got way too much vertical height for the documents now, so i cant see the tasks")
const stacks = () => (mosaicMode() ? [...document.querySelectorAll("#mosaic .mstack")]
  : [...colKeys().map(colEl).filter(Boolean), ...document.querySelectorAll("#edges .epanel.ecol")]);
function sideOf(k) {   // left, right, the chat's column or a spawned one (UN-073, CFG-1373); the team's "side" is its strip inside the chat
  const s = S.areas[k]?.side;
  return colKeys().includes(s) ? s : (SIDE_DEFAULT.find(([x]) => x === k) || [k, "right"])[1];
}
// CFG-1368: a redraw that a poll asks for waits while he has text selected in the chat or console (the rebuild would take the
// selection away) and runs shortly after the selection is gone; a redraw he causes (a click, a tab) runs at once
let RENDER_DUE = false;
const selBusy = () => { const s = getSelection(); return !!s && !s.isCollapsed && !!s.anchorNode && !!$("#chat-log")?.contains(s.anchorNode); };
function pollRender() { if (selBusy()) { RENDER_DUE = true; return; } render(); }
document.addEventListener("selectionchange", () => {
  if (RENDER_DUE && !selBusy()) setTimeout(() => { if (RENDER_DUE && !selBusy()) { RENDER_DUE = false; render(); } }, 400);
});
function render() {
  if (DRAG) return;   // a Ctrl drag in flight keeps the desk it started on (UN-073)
  if (morphPending()) return;   // a desk morph is capturing the old desk: its callback draws the current state (CFG-1494, morph)
  RENDER_DUE = false;
  // CFG-1365 (the DEV 2026-12-08: "this inputbox is losing focus on time at the beginning of typing every time"), CFG-1592: the
  // field he types in — a question card's, the chat's or a widget's input box — is the same element after the rebuild (askCard,
  // keptInput), but emptying the columns below takes it off the page and the focus with it: it gets its focus and caret back at
  // the end of this redraw, in the same task, so no key lands while it is away — scrolled where it was (CFG-1772, keep.js)
  const KEEP = Keep.field();
  unpeek();   // the hovered name is about to be replaced, and a replaced node never reports the mouse leaving
  webPark();   // the website widgets' frames wait, still alive, while the desk is rebuilt (CFG-1230, web-ui.js)
  labPark();   // … and a lab's widgets' (CFG-1313, lab-ui.js)
  // where the user reads in the log, taken before the columns are emptied: the rebuilt log finds no old one on the page
  // and jumped to the end on every redraw (CFG-1323, the DEV: "every half minute or so the console auto jumped to the end")
  const oldLog = $("#chat-log");
  // CFG-1323 reopened: the log itself goes back in (BUILD.chat) — the lines kept above the server's window and the line he reads
  // stay the same nodes — with that line's place, put back to the pixel once it is on the page again (fillLog)
  CHAT_POS = oldLog ? { tab: oldLog.dataset.tab, top: oldLog.scrollTop, stick: oldLog.scrollHeight - oldLog.scrollTop - oldLog.clientHeight < 80,
    anchor: readerAt(oldLog), el: oldLog } : null;
  paneLogsKeep();   // the panes' logs the same way (panes-ui.js)
  const imgs = imgPool();   // the pictures on the desk now: the rebuilt desk takes them back where they are the same (CFG-1392)
  const steady = Keep.take(STEADY, $("#desk"));   // … and People and Entertainment, grafted back below (CFG-1772, keep.js)
  COLKEYS.forEach((c) => colEl(c).replaceChildren());
  syncColEls([]);   // the spawned columns: renderColumns makes them again (CFG-1373)
  renderBar();
  renderDesktops();   // the chips at the far left of the taskbar (UN-079, desktops.js)
  const phone = phoneSync();   // a phone (CFG-1310, UN-126; phone-ui.js): the chat widget alone, whatever the desktop's layout
  // the first run (CFG-1327 S2, UN-091; firstrun-ui.js): the chat alone with the first run's card, on a phone too
  const first = FirstRun.on(S);
  const mosaic = mosaicMode() && !phone && !first;   // this desktop's layout mode (UN-084): Columns, or the tiled Mosaic (mosaic-ui.js)
  $("#desk").classList.toggle("mosaic", mosaic);
  if (!first) firstRunOff();
  if (first) renderFirstRun();
  else if (phone) renderPhone();
  else if (mosaic) { COLKEYS.forEach((c) => { colEl(c).hidden = true; }); renderMosaic(); }
  else { $("#mosaic").hidden = true; $("#mosaic").replaceChildren(); $("#hovers").replaceChildren(); renderColumns(); }
  renderEdges(phone || first);   // the auto-collapse panels on the desk's edges, in either mode (CFG-1346, edges-ui.js)
  sizeRows();   // CFG-1660: a folded column's panel is drawn just now — its widgets take the heights the user gave them
  Keep.put(steady, $("#desk"), aliasFresh);   // after sizeRows (old and new carry the same heights), before the pictures go back
  webAdopt();   // … and go back into their widgets
  labAdopt();
  imgReuse(imgs);
  basketsOverPut();   // a drag still going on: Documents keeps its baskets on top (CFG-1273, attach-ui.js)
  if (ctrlHeld()) ctrlShow();
  renderBadge();   // the dot or the persona badge top left: it depends on whether the chat is on the desk now (UN-092)
  decorateQuestionTiles();   // the ? on the tiles of sessions that ask (Q-1283-SIGNAL, night-ui.js): the tiles were just rebuilt
  acTickSync();   // a countdown in the rebuilt tab row keeps its 1-s tick, none stops it (CFG-1392, autocls-ui.js)
  paneTicks();   // the panes' 4-s refresh only while a pane is on the desk (CFG-1392, panes-ui.js)
  requestAnimationFrame(() => { fitFamilies(); fitPickers(); dockFit(); dockSync(); msgsRewire(); });   // the docked browser follows the new layout (CFG-1328)
  Keep.refocus(KEEP);
}
// CFG-1772: the widgets a full redraw keeps as they were (keep.js) — the owner: "the people and entertainment widgets still keep
// resizing down and up vertically in random intervals"
const STEADY = ["people", "entertainment"];
const aliasFresh = (n) => { if (ALIAS) aliasNode(n); };   // a new build is compared aliased, as the page shows it (the observer aliases later)
// a kept messages list sits in a new body when People's header or body changed: that body scrolls, and loads older mail, as its list's did
const msgsRewire = () => { if (typeof msgsWire === "function") document.querySelectorAll(".area.people .mlist").forEach(msgsWire); };
// CFG-1697 (the user 2026-12-23: "every time i change tab in the main chat widget the people widget rebuilds slowly and
// visibly"): a tab switch in the chat redraws the chat's own widget, in place — People, Projects and every other widget stay the
// nodes they are. The same bookkeeping as render() for what lives in the chat: the field he types in, where he reads in the log,
// its pictures, the team strip, the docked browser. No chat on the desk, a drag or a desk morph in flight: the whole desk.
function renderChat() {
  const old = document.querySelector("#desk .area.chat");
  if (!old || DRAG || morphPending()) return render();
  const KEEP = Keep.field(old);
  unpeek();
  const oldLog = $("#chat-log");
  CHAT_POS = oldLog ? { tab: oldLog.dataset.tab, top: oldLog.scrollTop, stick: oldLog.scrollHeight - oldLog.scrollTop - oldLog.clientHeight < 80,
    anchor: readerAt(oldLog), el: oldLog } : null;
  const imgs = imgPool();
  old.replaceWith(area("chat"));
  sizeRows();   // the chat's dragged height below a stage, as renderArea keeps a widget's
  imgReuse(imgs);
  if (ctrlHeld()) ctrlShow();
  renderBadge();
  decorateQuestionTiles();
  acTickSync();
  fitTeam();
  requestAnimationFrame(() => { dockFit(); dockSync(); });
  Keep.refocus(KEEP);
}
// CFG-1697: one widget redrawn in place (the quiet look's Projects): its pictures kept, its tiles' marks and family rows fitted
// again. Not on the desk, under the user's selection, a drag or a desk morph in flight: the whole desk, as before.
function renderArea(key) {
  const old = document.querySelector(`#desk .area.${key}`);
  if (!old || DRAG || morphPending() || selBusy()) return pollRender();
  unpeek();
  const imgs = imgPool();
  old.replaceWith(area(key));
  // the height the user dragged, in the same task: without it the new widget fell back to its content height until the next
  // full redraw, and its column's neighbours jumped (People shrank and grew back)
  sizeRows();
  imgReuse(imgs);
  if (ctrlHeld()) ctrlShow();
  decorateQuestionTiles();
  requestAnimationFrame(() => { fitFamilies(); });
}
// A chat widget redrawn in place (CFG-1455 widgets; the user 2026-12-24: "switching tabs in chat 2 reliably causes the vertical
// resizing of the people widget AND the entertainment widget … switching tab in the main chat doesnt"): its tab switch and its
// chat | console switch redraw that widget alone, as renderChat does the chat — People and every other widget stay the nodes
// they are. The same bookkeeping: the field he types in, the logs' places (panes-ui.js paneLogsKeep), its pictures.
function renderChatW(k) {
  const old = [...document.querySelectorAll(".area.chatw[data-w]")].find((a) => a.dataset.w === k);
  if (!old || DRAG || morphPending()) return render();
  const KEEP = Keep.field(old);
  unpeek();
  paneLogsKeep();
  const imgs = imgPool();
  old.replaceWith(area(k));
  sizeRows();   // its dragged height, in the same task
  imgReuse(imgs);
  if (ctrlHeld()) ctrlShow();
  decorateQuestionTiles();
  acTickSync();
  paneTicks();
  requestAnimationFrame(() => { dockFit(); dockSync(); });
  Keep.refocus(KEEP);
}
// CFG-1392: a redraw of the desk made every picture new — each animated GIF decoded again from its first frame and every
// face fetched again (the DEV: "thats a lot of gpu for a few animated spinners and gifs"). The pictures on the desk before the
// redraw go back in place of the new ones that are the same picture (same markup) in the same tile, tab or widget; a
// picture carries no listener of its own (a tile's picture takes no pointer), so nothing is lost by keeping the old one.
const imgOwner = (i) => { const o = i.closest("[data-id], [data-tab], [data-w]"); return o ? o.dataset.id || o.dataset.tab || o.dataset.w : ""; };
function imgPool() {
  const pool = new Map();
  for (const i of document.querySelectorAll("#desk img")) {
    const k = imgOwner(i) + "\u0001" + i.outerHTML;
    if (!pool.has(k)) pool.set(k, []);
    pool.get(k).push(i);
  }
  return pool;
}
function imgReuse(pool) {
  for (const i of document.querySelectorAll("#desk img")) {
    const old = pool.get(imgOwner(i) + "\u0001" + i.outerHTML)?.shift();
    if (old && !old.isConnected) i.replaceWith(old);
  }
}
function columnPlan() {   // the widgets each column would hold, top to bottom — the mosaic's "today's order" comes from this too
  const A = S.areas, L = S.layout, keys = [...SIDE_DEFAULT.map(([k]) => k), ...L.empty, ...Object.keys(S.web?.widgets || {}), ...Object.keys(S.drops || {}),
    ...Object.keys(S.panes || {}), ...chatwIds(), ...Object.keys(S.lab?.widgets || {})];   // the chat tabs dragged out as panes (CFG-1373); the chat widgets (CFG-1455); a lab's brain and wiring (CFG-1313)
  const rank = (a) => { const i = L.order.indexOf(a); return i < 0 ? 100 + keys.indexOf(a) : i; };
  const shown = [...keys].sort((x, y) => rank(x) - rank(y)).filter((k) => !A[k]?.hidden && !onEdge(k));   // an edge panel keeps its place for its return (CFG-1346)
  return Object.fromEntries(colKeys().map((c) => [c, shown.filter((k) => sideOf(k) === c)]));
}
function renderColumns() {
  // the DEV's default layout (2026-12-03): Projects and People left; What's next, Documents and a small Entertainment strip
  // right; the chat keeps the centre (UN-072). The user's own choices win: a side, the up/down order, the column order
  // (UN-069), widths, heights and empty widgets (UN-073), columns spawned by a drop between columns (CFG-1373). A stage
  // above the chat holds a video or, later, an embedded app; the chat then sits below it.
  syncColEls(colKeys().filter((c) => !COLKEYS.includes(c)));
  const L = S.layout, plan = columnPlan(), folded = new Set(Object.values(S.edgecols || {}));   // a side column folded onto its edge is that edge's panel (CFG-1580, edges-ui.js)
  // each widget sized before it is on the page (sizeAs): the centre column's shares count the stage and the chat below its widgets
  const rowShare = (c) => stackShares([...(plan[c] || []), ...(c === "center" ? [...(STAGE ? ["stage"] : []), "chat"] : [])]);
  for (const c of colKeys()) {
    if (folded.has(c)) continue;
    const f = rowShare(c);
    for (const k of plan[c]) colEl(c).append(sizeAs(isEmptyW(k) ? emptyArea(k) : area(k), f));
  }
  const fc = rowShare("center");
  if (STAGE) colEl("center").append(sizeAs(stageEl(), fc));
  colEl("center").append(sizeAs(area("chat"), fc));   // the team is a vertical strip inside it (UN-056)
  colKeys().forEach((c) => { colEl(c).hidden = !colEl(c).children.length; colEl(c).classList.remove("folding"); });
  const W = L.widths, wsized = Object.keys(W).length > 0;
  $("#desk").classList.toggle("wsized", wsized);
  // the columns shown share the whole desk: flex-grow values that sum below 1 hand out only that part of it (the user 2026-12-10:
  // "i still have tons of unclaimable space right of my rightmost usable column" — a gone column's width went nowhere)
  const share = (c) => W[c] ?? DEFAULT_W[c] ?? DEFAULT_W.left, sum = L.cols.filter((c) => !colEl(c).hidden).reduce((n, c) => n + share(c), 0) || 1;
  L.cols.forEach((c, i) => { colEl(c).style.order = String(i); colEl(c).style.flex = wsized ? `${(share(c) / sum).toFixed(4)} 1 0px` : ""; });
  sizeRows();
  fitTeam();
  if (typeof noteBand === "function") noteBand();   // the extension notice's free band, in the column(s) under it (build-ui.js)
}
// A project tile with sub-projects gets exactly the grid rows its content needs, measured once it is drawn (the DEV
// 2026-12-03: "the blank area below the subproject list adds no value and must go away"); the character estimate in
// tile() is only the first guess.
function fitFamilies() {
  for (const t of document.querySelectorAll(".area.projects .tile")) {
    if (!t.querySelector(".cloud")) continue;
    const kids = [...t.children].filter((c) => getComputedStyle(c).position !== "absolute" && c.getClientRects().length);
    const cs = getComputedStyle(t), gap = parseFloat(cs.rowGap) || 0;
    // a part's content, not its box: the cloud's last line runs a few px past its box (one tile was 3 px short)
    const mg = (c) => { const s = getComputedStyle(c); return parseFloat(s.marginTop) + parseFloat(s.marginBottom); };   // the cloud's 4 px top margin
    const need = kids.reduce((h, c) => h + Math.max(c.getBoundingClientRect().height, c.scrollHeight) + mg(c), 0) + gap * (kids.length - 1)
      + parseFloat(cs.paddingTop) + parseFloat(cs.paddingBottom) + 2;
    const row = parseFloat(getComputedStyle(t.parentElement).gridAutoRows) || 8, mb = parseFloat(cs.marginBottom) || 0;
    t.style.gridRow = `span ${Math.ceil((need + mb) / row)}`;
  }
}
function sizeRows() {   // heights the user dragged (UN-073): a column holding any keeps them all; the rest share the mean
  for (const c of stacks()) sizeStack(widgetsIn(c));
}
function sizeStack(secs) {   // one column's widgets on the page, top to bottom
  const f = stackShares(secs.map((s) => s.dataset.w));
  if (f) secs.forEach((s) => sizeAs(s, f));
}
function stackShares(keys) {   // a column's widgets (keys, top to bottom) → { key: its flex share }, or null when none has a dragged height
  const H = S.layout.heights, mine = keys.filter((k) => H[k] != null);
  if (!mine.length) return null;
  const mean = mine.reduce((n, k) => n + H[k], 0) / mine.length;
  const f = keys.map((k) => H[k] ?? (k === "stage" ? 1.35 : mean));   // the stage starts at its own 1.35
  // shares below 1 in all (a sized widget moved away or was hidden) would leave the column's bottom empty
  const sum = f.reduce((n, x) => n + x, 0), k = Math.max(1, 1 / sum);
  return Object.fromEntries(keys.map((key, i) => [key, (f[i] * k).toFixed(4)]));
}
// CFG-1772 reopened: a widget enters the page with its dragged share already set — styled once with its use weight first (a
// layout read while the desk is drawn: the browser widget's slot), `.area`'s flex-grow transition animated it from the one to the
// other, and his whole column jumped and grew back (Projects 574 → 1034 → 574 px, People 483 → 131 → 483)
function sizeAs(s, f) { if (f && f[s.dataset.w] != null) { s.classList.add("sized"); s.style.setProperty("--f", f[s.dataset.w]); } return s; }
async function resetLayout() {   // the active desktop only (UN-079); in the desktop chip's ^ menu since it left the top right (UN-092)
  // the panes go with the layout: their tabs come back into the chat's tab row (CFG-1373)
  const back = Object.values(S.panes || {}).map((r) => r.tab).filter((t) => !Dock.isDock(t) && t !== S.coordinator && !tabs.includes(t));
  if (back.length) { tabs.push(...back); saveTabs(); }
  await api("/api/reset-layout"); await load(); toast("This desktop's layout forgotten — back to what your use says");
}
function sideOrder() { return colKeys().filter(colEl).flatMap((c) => movableIn(c).map((s) => s.dataset.w)).filter((k) => k !== "chat"); }
async function saveLayout(order, cols) { await api("/api/layout", { order, cols }); await load(); }
function moveArea(key, dir) {   // ▲ ▼ within its column
  const col = [...document.querySelector(`.area[data-w='${key}']`).parentElement.querySelectorAll(":scope > .area[data-w]")]
    .map((s) => s.dataset.w).filter((k) => k !== "chat" && k !== "stage");
  const i = col.indexOf(key), j = i + dir;
  if (j < 0 || j >= col.length) return;
  const all = sideOrder(), a = all.indexOf(col[i]), b = all.indexOf(col[j]);
  [all[a], all[b]] = [all[b], all[a]];
  saveLayout(all, S.layout.cols);
}
function swapCols(a, b) {
  const cols = [...S.layout.cols], i = cols.indexOf(a), j = cols.indexOf(b);
  [cols[i], cols[j]] = [cols[j], cols[i]];
  saveLayout(sideOrder(), cols);
}
function swapCenter(dir) {   // the chat's ◀ ▶: the centre column changes place with its neighbour
  const cols = S.layout.cols, j = cols.indexOf("center") + dir;
  if (j >= 0 && j < cols.length) swapCols("center", cols[j]);
}

// ---------- Ctrl held: rearrange like Windows 11 snap layouts, drag separators, empty widgets (UN-073) ----------
// the DEV: "pressing ctrl should: make panels (lets call them widgets …) drag-droppable by displaying on top a panel layouting
// overview similar to hovering over the maximize button in win11 does and we need a empty panel for free real estate";
// Q-073-CTRL: hold Ctrl; letting go closes the overview and cancels a drag not yet dropped. Ctrl+C, Ctrl+V, Ctrl+F stay
// shortcuts: only Ctrl held alone for 300 ms, or the mouse moving with Ctrl down, opens it, and never while typing.
// body.ctrl is the one Ctrl-held flag: the alternative actions on items (UN-074) hook in there.
let DRAG = null, ctrlTimer = 0;
const MIN_W = 220, MIN_H = 90;
const ctrlHeld = () => document.body.classList.contains("ctrl");
const typing = () => { const a = document.activeElement;
  return !!a && (a.isContentEditable || ["TEXTAREA", "SELECT"].includes(a.tagName) || (a.tagName === "INPUT" && !["checkbox", "radio", "range", "button"].includes(a.type))); };
function ctrlOn() {
  if (ctrlHeld() || !S || !$("#overlay").hidden || typing()) return;
  document.body.classList.add("ctrl");
  ctrlShow();
}
function ctrlOff() {
  clearTimeout(ctrlTimer);
  if (!ctrlHeld()) return;
  document.body.classList.remove("ctrl");
  $("#snap").hidden = true; $("#seps").replaceChildren();
  if (DRAG) { DRAG.cancel(); render(); }   // a drag not yet dropped is cancelled
}
function ctrlShow() { snapMap(); seps(); }
document.addEventListener("keydown", (e) => {
  if (e.key !== "Control") { ctrlOff(); return; }   // Ctrl+C, Ctrl+F …: a shortcut, never the overview
  if (!e.repeat && !typing()) { clearTimeout(ctrlTimer); ctrlTimer = setTimeout(ctrlOn, 300); }
});
document.addEventListener("keyup", (e) => { if (e.key === "Control") ctrlOff(); });
document.addEventListener("mousemove", (e) => { if (e.ctrlKey) ctrlOn(); else if (ctrlHeld()) ctrlOff(); });
window.addEventListener("blur", ctrlOff);

function snapMap() {   // a small map of the desk, like Win 11's snap layouts: every widget is a place to drop on; Columns | Mosaic (UN-084)
  const mosaic = mosaicMode();
  $("#snap").replaceChildren(el("div", { class: "snap-hd" }, modeSwitch(),
    // CFG-1495 (the user: 'the "+empty" in the layout diagram is worthless'): no "+ empty" here — the (+) on every handle adds a
    // column or a row in place (plusHandles)
    el("span", { text: mosaic ? "Drag a widget's header onto a place · drag a corner to reshape it, flat for a hover panel · (+) on a gap adds a column or a row there · let go of Ctrl to close"
      : "Drag a widget's header onto a place · drag the lines to resize · (+) on a line adds a column or a row there · let go of Ctrl to close" })),
    // below the header (the DEV ~16:2x: "should have two column template below that and a mural option and maybe 1-2 more"): the
    // templates still to come (UN-073, CFG-1205) and, in the mosaic, its modes — fixed is today's (UN-084) — as placeholders
    el("div", { class: "snap-tpl" }, el("span", { class: "lbl", text: "Templates" }), el("span", { class: "seg" }, Nyi.GROUPS.templates.map((k) => nyi(k))),
      mosaic ? [el("span", { class: "lbl", text: "Mosaic" }), el("span", { class: "seg" }, el("button", { class: "on", text: "fixed", title: "the shapes you give the widgets: today's mosaic" }),
        Nyi.GROUPS.mosaicModes.map((k) => nyi(k)))] : null),
    mosaic ? snapMosaic() : el("div", { class: "snap-map" }, S.layout.cols.map(snapCol)));
  $("#snap").hidden = false;
}
function snapCol(c) {
  const col = colEl(c), h = (s) => Math.max(1, s.getBoundingClientRect().height);
  const zone = (s) => { const k = s.dataset.w;
    return el("div", { class: "zone" + (isEmptyW(k) ? " emp" : "") + (k === "chat" ? " chat" : ""), "data-col": c, "data-before": k,
      title: k === "chat" ? "drop here: above the chat" : isEmptyW(k) ? "drop here: it takes this empty widget's place"
        : `drop here: in place of ${titleOf(k)}, which moves down`, style: { flexGrow: String(h(s)) },
      onmousedown: (e) => startDrag(e, k) }, el("span", { text: titleOf(k) }),
      isEmptyW(k) ? el("button", { class: "x", title: "remove this empty widget", text: "×", onclick: () => removeEmpty(k) }) : null); };
  return el("div", { class: "snap-col", "data-col": c, style: { flexGrow: String(col.hidden ? 120 : col.getBoundingClientRect().width) } },
    movableIn(c).map(zone),
    c === "center" ? null : el("div", { class: "zone end", "data-col": c, "data-before": "", title: "drop here: at the bottom of this column", text: "+" }));
}
function seps() {   // thin handles in the gaps: between columns (their widths), between stacked widgets (their heights)
  const vis = mosaicMode() ? [] : S.layout.cols.filter((c) => !colEl(c).hidden), r = (n) => n.getBoundingClientRect(), out = [];
  vis.slice(1).forEach((b, i) => { const a = vis[i], ra = r(colEl(a)), rb = r(colEl(b));
    out.push(el("div", { class: "sep v", "data-a": a, "data-b": b, title: "drag: the widths of these two columns",
      style: { left: (ra.right + rb.left) / 2 - 7 + "px", top: ra.top + "px", height: ra.height + "px" }, onmousedown: (e) => dragCols(e, a, b) })); });
  for (const c of stacks()) {   // the columns, or in the mosaic the chat cell's stage above the chat
    if (c.hidden) continue;
    const kids = [...c.children];
    kids.slice(1).forEach((s, i) => { const p = kids[i], rp = r(p), rs = r(s);
      if (!p.dataset.w || !s.dataset.w) return;   // the stage counts as a widget here (data-w="stage")
      out.push(el("div", { class: "sep h", "data-a": p.dataset.w, "data-b": s.dataset.w, title: "drag: the heights of these two widgets",
        style: { top: (rp.bottom + rs.top) / 2 - 7 + "px", left: rp.left + "px", width: rp.width + "px" }, onmousedown: (e) => dragRows(e, c, p, s) })); });
  }
  $("#seps").replaceChildren(...out, ...sectionSeps(), ...plusHandles());
}
// CFG-1495 (the user 2026-12-13: "each layout size change handle needs also a (+) button for adding layout rows or columns in
// place. the \"+empty\" in the layout diagram is worthless."): under Ctrl a (+) sits on every gap between two columns and between
// two stacked widgets — on the Columns desk exactly where its resize handle is, in the mosaic on the gaps between its cells (which
// have no handles; a corner reshapes a cell). A click puts a new empty widget right there: a column of its own, or a row between the
// two; its picker fills it. The gaps come from the same geometry the drag placeholders use (dnd-ui.js dndRows, Grid.gaps).
function plusHandles() {
  if (phoneOn()) return [];
  const word = (g) => (g.kind === "col" ? "column" : "row");
  return Grid.gaps(dndRows("widget", "empty:new"), { band: 18 }).map((g) => el("button", { class: "sep-add " + g.kind, "data-kind": g.kind,
    "data-before": g.before ?? "", "data-col": g.col ?? "", text: "+", title: `add a ${word(g)} here: a new empty widget, its picker fills it`,
    style: px4(g), onmousedown: (e) => e.stopPropagation(), onclick: (e) => { e.stopPropagation(); addAt(g); } }));
}
async function addAt(g) {   // the (+): a new empty widget exactly at that gap, as a widget dropped on that placeholder would land
  const r = await api("/api/empty", { op: "add" });
  if (!r.id) { toast("That is enough empty widgets"); return; }
  const b = dndPlace(r.id, g), ok = (b.layout ? await post("/api/layout", b.layout) : await post("/api/mosaic", b.mosaic)).ok;
  await load();
  toast(ok ? `An empty widget — a new ${g.kind === "col" ? "column" : "row"} here; its picker fills it` : "That place could not be added");
}
// Inside What's next, between Day, Week and Tasks (Q-NEXT-SLIDERS: only under Ctrl, like every separator)
const MIN_SEC = 40;
function sectionSeps() {
  const r = (n) => n.getBoundingClientRect(), out = [];
  for (const wk of document.querySelectorAll("#desk .area.next .wk")) {
    const kids = [...wk.children].filter((k) => k.dataset.sec);
    kids.slice(1).forEach((s, i) => { const p = kids[i], rp = r(p), rs = r(s);
      if (!rp.width || !rs.width) return;   // a closed hover panel
      out.push(el("div", { class: "sep hs", "data-w": "next", "data-a": p.dataset.sec, "data-b": s.dataset.sec, title: "drag: the heights of these two parts",
        style: { top: (rp.bottom + rs.top) / 2 - 7 + "px", left: rp.left + "px", width: rp.width + "px" }, onmousedown: (e) => dragSections(e, wk, p, s) })); });
  }
  return out;
}
function dragSections(e, wk, p, s) {   // the two neighbouring parts trade height and follow the mouse exactly; the shares are learned layout
  if (e.button !== 0) return;
  e.preventDefault();
  const secs = [...wk.children].filter((k) => k.dataset.sec), h0 = new Map(secs.map((x) => [x, x.getBoundingClientRect().height])), y0 = e.clientY;
  const unit = [...h0.values()].reduce((n, h) => n + h, 0);   // flex-basis 0 and no padding: the shares are exactly the heights
  const frac = (y) => { const d = Math.max(Math.min(0, MIN_SEC - h0.get(p)), Math.min(Math.max(0, h0.get(s) - MIN_SEC), y - y0));
    return Object.fromEntries(secs.map((x) => [x.dataset.sec, +((h0.get(x) + (x === p ? d : x === s ? -d : 0)) / unit).toFixed(4)])); };
  const show = (f) => { secs.forEach((x) => { x.style.flex = `${f[x.dataset.sec]} 1 0px`; }); seps(); };
  dragging((ev) => show(frac(ev.clientY)), async (ev) => { await api("/api/layout", { sections: { next: frac(ev.clientY) } }); await load(); });
  show(frac(y0));
}
function dragging(move, done, cancel) {   // window-wide mouse tracking until the button is let go — or Ctrl is
  const up = (e) => { off(); done(e); };
  const off = () => { removeEventListener("mousemove", move); removeEventListener("mouseup", up); document.body.classList.remove("dragging"); DRAG = null; };
  DRAG = { cancel: () => { off(); cancel?.(); } };
  document.body.classList.add("dragging");
  addEventListener("mousemove", move); addEventListener("mouseup", up);
}
function startDrag(e, key) {   // a widget, by its header or its place in the map, onto a place in the map — or the desk's placeholders (CFG-1373)
  const b = e.target.closest("button, input, select");
  if (e.button !== 0 || !ctrlHeld() || (b && b !== e.currentTarget)) return;
  e.preventDefault();
  const ghost = el("div", { class: "snap-ghost", text: titleOf(key) });
  let over = null;
  const at = (ev) => {   // a place in the map; in the mosaic also a cell on the desk (a hover panel dragged back in, UN-084)
    ghost.style.left = ev.clientX + 14 + "px"; ghost.style.top = ev.clientY + 10 + "px";
    const under = document.elementFromPoint(ev.clientX, ev.clientY);
    // a placeholder or an edge target on the desk wins over a cell under it — never over the map, which floats above them (CFG-1373)
    const strong = under?.closest("#snap") ? null : dndHit(ev.clientX, ev.clientY);
    const z = strong ? null : under?.closest(mosaicMode() ? "#snap .zone, #mosaic .mcell" : "#snap .zone") || null;
    if (z !== over) { over?.classList.remove("over"); over = z; over?.classList.add("over"); }
    dndShow(strong || (z ? null : dndOnto(ev.clientX, ev.clientY)));
  };
  document.body.append(ghost);
  dndBegin("widget", key);
  dragging(at, () => { ghost.remove(); const t = dndEnd();
    if (over) dropOn(key, over.dataset.col, (over.classList.contains("mcell") ? over.dataset.w : over.dataset.before) || null); else if (t) dndDropWidget(key, t); },
  () => { ghost.remove(); dndEnd(); });
  at(e);
}
async function dropOn(key, col, before) {   // the widget goes in place of `before` (that one moves down), or to the bottom
  if (before === key) return;
  // an empty widget's place in the map takes the widget, as on the desk (the user 2026-12-10: "it went into an additional new row")
  if (isEmptyW(before) && key !== "chat" && !isEmptyW(key)) return dndFill(key, before);
  if (mosaicMode()) return dropOnMosaic(key, before);   // in the mosaic the rest flow on (UN-084, mosaic-ui.js)
  if (key === "chat") { if (col !== "center") swapCols("center", col); return; }   // the chat takes its column along (UN-069)
  const C = Object.fromEntries(colKeys().filter(colEl).map((c) => [c, movableIn(c).map((s) => s.dataset.w).filter((k) => k !== "chat" && k !== key)]));
  const i = C[col].indexOf(before);
  C[col].splice(i < 0 ? C[col].length : i, 0, key);
  const moved = sideOf(key) !== col;   // a new column forgets the height dragged in the old one (server side)
  await api("/api/layout", { order: S.layout.cols.flatMap((c) => C[c] || []), ...(moved ? { sides: { [key]: col } } : {}) });
  await load();
  toast(`${titleOf(key)} moved — I'll remember that`);
}
// (the map's "+ empty" and its addEmpty went with CFG-1495: the (+) on every handle adds an empty widget in place, plusHandles)
async function removeEmpty(id) { await api("/api/empty", { op: "remove", id }); await load(); }
function emptyArea(id) {   // free real estate: semi-transparent (UN-081); outline and header only under Ctrl; the picker always
  return el("section", { class: "area empty", "data-w": id, style: { flexGrow: "1", viewTransitionName: vt("area:" + id) } },
    el("h2", { onmousedown: (e) => startDrag(e, id), onclick: (e) => { if (e.shiftKey) deskPicker(e, { kind: "widget", id, name: "Empty" }); } }, "Empty", el("span", { class: "tools" },
      el("button", { class: "mini wx", title: "remove this empty widget", text: "✕", onclick: () => removeEmpty(id) }))),
    widgetPicker(id));
}

// ---------- × under Ctrl and the picker in every empty widget (CFG-1223, Q-073T-CLOSE, Q-073T-PICKER) ----------
// the DEV ~21:1x: "small x top right on ctrl to close, and all empty widgets need a way to add content, i dont know how to get the
// media controls back into the empty widget i made LOL". Each layout mode keeps its own arrangement, as every move does.
// CFG-1455 (the user 2026-12-11: "the widget type should not be chat (coordinator) but just \"Chat\" and it should be the first in
// the list"): "Chat" first — a chat widget of its own here (chatw-ui.js)
const PICKABLE = ["chat", "people", "projects", "next", "topics", "entertainment"];
const pickName = (k) => (k === "chat" ? "Chat" : AREA_TITLES[k]);
const colOrder = () => { const p = columnPlan(); return colKeys().flatMap((c) => p[c]); };   // the columns' order as drawn (no chat)
const placed = (key) => (mosaicMode() ? { order: mosaicSeq() } : { order: colOrder(), side: sideOf(key) });
function widgetPicker(eid) {   // centred, shown without Ctrl too: every widget by its visible name
  const where = (k) => (S.areas[k]?.hidden ? "closed now — it comes back here" : mosaicMode() && S.layout.mosaic.hover[k] ? "a hover panel now — it comes out here"
    : onEdge(k) ? `a panel on the ${onEdge(k)} edge now — it comes out here`
    : k === "chat" ? "a chat widget of its own here — its own tabs: any project's chat or console, websites; the chat stays where it is"
    : "on the desk — it moves here");   // CFG-1455
  const ha = S.web?.presets?.ha;
  return el("div", { class: "wpick" }, el("div", { class: "wpick-hd", text: "Put here" }),
    el("div", { class: "wpick-list" }, PICKABLE.map((k) => el("button", { class: "wpick-w" + (S.areas[k]?.hidden ? " off" : ""), "data-w": k,
      text: pickName(k), title: `${pickName(k)}: ${where(k)}`, onclick: () => fillEmpty(eid, k) })),
      // a Website widget, as many as you like, each with its own address; Home Assistant is one of them, preset (UN-094,
      // CFG-1230, Q-WEB-WIDGET) — a pick makes a NEW one here, never moves one from elsewhere
      el("button", { class: "wpick-w web", "data-w": "web", text: "Website", title: `Website: a new one here, with its own address — it starts on ${S.web?.start || "the start page"}`,
        onclick: () => fillWeb(eid, "web") }),
      // Q-1327-17: Home Assistant only once its address is set (the server lists the preset then)
      ha ? el("button", { class: "wpick-w web", "data-w": "web:ha", text: "Home Assistant", title: `Home Assistant: a new website widget here, on ${ha.url}`,
        onclick: () => fillWeb(eid, "web:ha") }) : null,
      // a Drop area (CFG-1273, Q-ATTACH-HOW): a NEW one here, with a new basket of its own — files, text and links to work with
      el("button", { class: "wpick-w drop", "data-w": "drop", text: "Drop area", title: "Drop area: a new basket here — drop or paste files, text and links into it, drag them into a chat",
        onclick: () => fillDrop(eid) }),
      // a lab's brain (its display server's wall) and its wiring viewers (CFG-1313, UN-128) — only where a lab display server is set up
      S.lab?.on ? [["lab:brain", "lab-brain-0", "the wall: is an experiment running, and the latest brain render"],
        ["lab:wiring", "lab-wiring-0", "every exported 3D wiring viewer as a tab, newest first"]].map(([key, kind, what]) =>
        el("button", { class: "wpick-w lab", "data-w": key, text: labTitle(kind), title: `${labTitle(kind)}: a new one here — ${what}`,
          onclick: () => fillLab(eid, key) })) : null,
      // the widgets still to come (Q-073T-PICKER "the picker lists every widget"): Day, Week, Tasks, Month, Board, Recent …
      // (UN-073, CFG-1204/1224) — placeholders
      Nyi.GROUPS.picker.map((k) => nyi(k, { class: "wpick-w" }))));
}
async function fillWeb(eid, key) {   // a new Website widget (or one on Home Assistant) in this empty widget's place (CFG-1230)
  const r = await api("/api/widget", { op: "fill", id: eid, key, ...placed(eid) });
  await load();
  toast(r.ok ? `${key === "web:ha" ? "Home Assistant" : "A website"} is here now — type an address, or words to search` : r.error || "No website could be put here");
}
async function fillDrop(eid) {   // a new Drop area with a new basket in this empty widget's place (CFG-1273)
  const r = await api("/api/widget", { op: "fill", id: eid, key: "drop", ...placed(eid) });
  await load();
  toast(r.ok ? "A Drop area is here — drop or paste files, text and links into its basket" : r.error || "No Drop area could be put here");
}
// An empty widget's picker never needs scrolling: in a small widget its names get smaller until they all fit (as the team
// strip's faces do), so the whole list stays centred
function fitPickers() {
  for (const p of document.querySelectorAll("#desk .wpick")) {
    p.classList.remove("dense", "denser");
    if (p.scrollHeight > p.clientHeight + 1) p.classList.add("dense");
    if (p.scrollHeight > p.clientHeight + 1) p.classList.add("denser");
  }
}
async function closeWidget(key) {   // the widget leaves the desk (hidden); an empty widget with the picker keeps its place and size
  const shape = mosaicMode() ? { ratio: Mosaic.clampRatio(mosaicRatio(key)) } : {};
  const name = titleOf(key), r = await api("/api/widget", { op: "close", key, ...placed(key), ...shape });
  await load();
  toast(!r.ok ? `${name} could not be closed` : isWebW(key) ? `${name} closed — the empty widget there takes a new website, or anything else`   // gone for good (CFG-1230)
    : isDropW(key) ? `${name} closed — its basket stays under Documents › baskets`   // CFG-1273
    : isChatW(key) ? `${name} closed — the empty widget there takes a new chat widget`   // CFG-1455, CFG-1494 (its ✕ ended its sessions first)
    : isLabW(key) ? `${name} closed — the empty widget there takes a new one, or anything else`   // CFG-1313
    : r.id ? `${name} closed — the empty widget there brings it back, or say "show ${key}"`
    : `${name} closed — that is enough empty widgets, so none took its place`);
}
async function fillEmpty(eid, key) {   // the picked widget takes the empty widget's place; one already on the desk moves here
  const r = await api("/api/widget", { op: "fill", id: eid, key, ...placed(eid) });
  await load();
  // the chat on the desk: a chat widget of its own here (CFG-1455)
  toast(!r.ok ? `${pickName(key)} could not be put here` : isChatW(r.key) ? `${chatwName(r.key)} is here — + opens a project's chat or console, or a website`
    : `${pickName(key)} is here now — I'll remember that`, 4000);
}
function dragCols(e, a, b) {   // the separator between columns a and b: one gains what the other gives
  if (e.button !== 0) return;
  e.preventDefault();
  const vis = S.layout.cols.filter((c) => !colEl(c).hidden), w0 = Object.fromEntries(vis.map((c) => [c, colEl(c).getBoundingClientRect().width]));
  const total = vis.reduce((n, c) => n + w0[c], 0), x0 = e.clientX;
  const frac = (x) => { const d = Math.max(Math.min(0, MIN_W - w0[a]), Math.min(Math.max(0, w0[b] - MIN_W), x - x0));
    return Object.fromEntries(vis.map((c) => [c, +((w0[c] + (c === a ? d : c === b ? -d : 0)) / total).toFixed(4)])); };
  // CFG-1580 (the owner 2026-12-18): the leftmost or rightmost column dragged on below its minimum folds onto its edge as a hover
  // panel — while the pointer is that far the column says so (.folding), letting go folds it; a taken edge keeps the stop
  const taken = { ...(S.edges || {}), ...(S.edgecols || {}) };
  const foldAt = (x) => Edges.sideFold({ vis, a, b, w0, dx: x - x0, min: MIN_W, taken });
  const mark = (fo) => vis.forEach((c) => colEl(c).classList.toggle("folding", fo?.col === c));
  const show = (f, x) => { for (const c in f) colEl(c).style.flex = `${f[c]} 1 0px`; mark(foldAt(x)); seps(); };
  dragging((ev) => show(frac(ev.clientX), ev.clientX), async (ev) => {
    const fo = foldAt(ev.clientX);
    mark(null);
    if (fo) await edgeFold(fo.col, fo.edge);
    else { await api("/api/layout", { widths: frac(ev.clientX) }); await load(); }
  }, () => mark(null));
  $("#desk").classList.add("wsized");
  show(frac(x0), x0);
}
function dragRows(e, c, p, s) {   // the separator between widgets p (above) and s (below): the column's heights become the user's
  if (e.button !== 0) return;
  e.preventDefault();
  // flex shares only what is left after each widget's padding and border, so heights count without them
  const pb = (x) => { const s = getComputedStyle(x); return ["paddingTop", "paddingBottom", "borderTopWidth", "borderBottomWidth"].reduce((n, k) => n + parseFloat(s[k]), 0); };
  const inner = (x) => x.getBoundingClientRect().height - pb(x);
  const secs = widgetsIn(c), h0 = new Map(secs.map((x) => [x, inner(x)])), y0 = e.clientY;
  const unit = [...h0.values()].reduce((n, h) => n + h, 0);   // the stage is one of secs (data-w="stage")
  const floor = (x) => { const bd = x.querySelector(":scope > .body");   // the entertainment strip never needs scrolling
    return (x.dataset.w === "entertainment" && bd ? x.offsetHeight - bd.clientHeight + (bd.firstElementChild?.offsetHeight || 0) : MIN_H) - pb(x); };
  const lo = [floor(p), floor(s)];
  const frac = (y) => { const d = Math.max(Math.min(0, lo[0] - h0.get(p)), Math.min(Math.max(0, h0.get(s) - lo[1]), y - y0));
    return Object.fromEntries(secs.map((x) => [x.dataset.w, +((h0.get(x) + (x === p ? d : x === s ? -d : 0)) / unit).toFixed(4)])); };
  const show = (f) => { secs.forEach((x) => { x.classList.add("sized"); x.style.setProperty("--f", String(f[x.dataset.w])); }); seps(); };
  dragging((ev) => show(frac(ev.clientY)), async (ev) => { await api("/api/layout", { heights: frac(ev.clientY) }); await load(); });
  show(frac(y0));
}

// ---------- the stage: a video (later an embedded app) above the chat, with fullscreen (UN-069) ----------
let STAGE = null, SERVICES = [];
async function loadServices() { try { SERVICES = await (await fetch("/api/services")).json(); } catch { /* keep the last list */ } }
function stageApp(a) { STAGE = { kind: "app", url: a.url, title: `${a.project} · ${a.name}` }; render(); }   // UN-051
const ytId = (u) => (u.match(/(?:v=|youtu\.be\/|\/shorts\/|\/embed\/)([\w-]{11})/) || [])[1];
function stageYouTube(idx) {
  const yt = S.items.entertainment.find((e) => e.id === "ent:youtube"), list = (yt?.links || []).filter((l) => ytId(l.url));
  if (!list.length) { toast("No saved YouTube tabs yet"); return; }
  const i = ((idx % list.length) + list.length) % list.length;
  STAGE = { kind: "youtube", list, idx: i, id: ytId(list[i].url), title: list[i].title, url: list[i].url, playing: true };
  touch("ent:youtube");
  render();
}
function stageCmd(func) {
  const f = document.querySelector("#stage iframe");
  if (f) f.contentWindow.postMessage(JSON.stringify({ event: "command", func, args: [] }), "https://www.youtube-nocookie.com");
}
function stageEl() {
  const btn = (title, text, fn) => el("button", { class: "mini", title, text, onclick: fn });
  const src = STAGE.kind === "youtube" ? `https://www.youtube-nocookie.com/embed/${STAGE.id}?autoplay=1&enablejsapi=1&rel=0` : STAGE.url;
  const frame = el("iframe", { src, title: STAGE.title,
    allow: "autoplay; encrypted-media; picture-in-picture; fullscreen", allowfullscreen: true, referrerpolicy: "strict-origin-when-cross-origin" });
  const box = el("section", { id: "stage", class: "area stage", "data-w": "stage" },
    el("h2", {}, el("span", { class: "stitle", text: STAGE.title }), el("span", { class: "tools on" },
      btn("fullscreen", "⛶", () => box.requestFullscreen?.()),
      btn("open in its own tab", "↗", () => window.open(STAGE.url, "_blank", "noopener")),
      btn("close", "×", () => { STAGE = null; render(); }))),
    el("div", { class: "body" }, frame));
  return box;
}

// ---------- taskbar mirror + Start menu (UN-062, UN-063) ----------
let APPS = { pinned: [], start: [], running: [], favourites: [] };
const appIcon = (x) => (x.icon ? el("img", { src: `/api/icon/${x.id}.png`, alt: "" }) : el("span", { class: "tb-letter", text: (x.name || "?")[0].toUpperCase() }));
// a taskbar or Start-menu entry: started on the PC — or, CFG-1469 (the user 2026-12-12: "starting chrome or libreoffice apps through our
// duplicated taskbar should also launch the windows in the primary chat widget"), Chrome and the LibreOffice apps DOCKED in the chat:
// the server says what to dock (`dock`: Chrome's own startup pages or its new-tab page, a new blank document) or which docked
// window of that app to bring forward (`docked`); office-ui.js dockFromTaskbar / dockedFront. A running window's own entry (`win:`)
// is brought forward as before
// CFG-1729 (the user 2026-12-23: "applications started through the bottom afos taskbar dont get a loading indication visually on the
// taskbar icon"): the clicked icon spins (.launching) until the app is reported running, its docked document has its window, or
// LaunchCue.TIMEOUT_MS (launchcue.js) — then a toast says it did not start; the taskbar is reloaded once right after the call
const LAUNCHING = {};
let cueTimer = null;
function cueCheck(draw = true) {
  const { done, failed } = LaunchCue.settle(LAUNCHING, APPS, typeof officeDocs === "function" ? officeDocs() : [], Date.now());
  failed.forEach((f) => toast(PcOff.toast({ pc: APPS.pc }, LaunchCue.message(f.name)), 5000));
  if (draw && (done.length || failed.length)) renderTaskbar();
  if (!Object.keys(LAUNCHING).length && cueTimer) { clearInterval(cueTimer); cueTimer = null; }
}
const launch = async (x) => {
  const key = LaunchCue.begin(LAUNCHING, x, Date.now());
  renderTaskbar();
  if (!cueTimer) cueTimer = setInterval(cueCheck, 1000);
  let r;
  try { r = await api("/api/launch", { id: x.id, ...(x.win ? { win: x.win } : {}) }); } catch { r = { ok: false }; }
  LaunchCue.answer(LAUNCHING, key, x, r);
  loadApps();   // once, right after the call: the server dropped its cached list, so a started app shows as running
  if (!r.ok) return toast(PcOff.toast(r, `${x.name} could not be started`));   // PC off (CFG-1302 S1)
  if (r.docked) dockedFront(r.docked);
  else if (r.office) odocNew(r.office.kind, null);   // CFG-1507 C3 (Q-1507-RETIRE): a LibreOffice app → a new document in the embedded office, its name asked first
  else if (r.dock) dockFromTaskbar(r.dock);
};
const openFav = (f) => { window.open(f.url, "_blank", "noopener,noreferrer"); touch(f.id); };
const openDoc = async (d) => {   // a recent document opens in its Windows app (UN-050; lost in e0f7dc48 until 2026-12-03)
  if (await officeOpen(d)) return;   // an office document: the embedded office's tab in the presentation widget (CFG-1507 C3, office-ui.js → officedocs-ui.js)
  const x = await api("/api/open", { id: d.id });
  toast(x.ok ? `Opening ${d.name} in ${d.app}` : PcOff.toast(x, "That file is no longer in the recent list"));
};
let appsArrived = false;   // Entertainment draws the taskbar's icons (UN-097): redraw the desk once when they first arrive
async function loadApps() {
  const was = JSON.stringify(APPS.running || []);
  try { APPS = await (await fetch("/api/apps")).json(); } catch { /* keep the last list */ }
  cueCheck(false);   // CFG-1729: an app the list reports running ends its icon's loading cue
  renderTaskbar(); renderTray();
  // a call app's window that appeared stops its meeting's blinking (CFG-1374) — looked at when the windows change, not by a tick (CFG-1392)
  if (JSON.stringify(APPS.running || []) !== was && typeof calNowApply === "function") calNowApply();
  if (!appsArrived && APPS.pinned.length) { appsArrived = true; if (S) pollRender(); }
}
function renderTaskbar() {
  // AFOS on the Z8 with the PC off (CFG-1302 S1): the taskbar is the PC's — two words in its place until the PC answers
  if (PcOff.off(APPS.pc)) { Quiet.kids($("#tb-apps"), el("span", { class: "tb-off", title: PcOff.note(APPS.pc), text: PcOff.short(APPS.pc) })); return; }
  const extra = APPS.running.filter((w) => !w.pinned);
  // only when an icon changed (CFG-1392): every 20 s. A kept button launches what its markup names (data-app: what launch sends)
  const busy = (x) => (LaunchCue.on(LAUNCHING, x.win || x.id) ? " launching" : "");   // CFG-1729: its loading cue
  Quiet.kids($("#tb-apps"), APPS.pinned.map((a) => el("button", { class: "tb-app" + (a.running ? " run" : "") + busy(a), title: a.name, "data-app": a.win || a.id, onclick: () => launch(a) }, appIcon(a))),
    extra.length ? el("span", { class: "tb-sep" }) : null,
    extra.map((w) => el("button", { class: "tb-app run" + busy(w), title: w.title, "data-app": w.win || w.id, onclick: () => launch(w) }, appIcon(w))));
}
const TRAY_SVG = (d) => `<svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><path d="${d}" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
const TRAY_GLYPH = { overflow: TRAY_SVG("M6 15l6-6 6 6"),
  network: TRAY_SVG("M5 4h14a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2zM12 16v4M8 20h8"),
  volume: TRAY_SVG("M3 9v6h4l5 4V5L7 9H3zM16 9a4 4 0 0 1 0 6M18.5 6.5a7.5 7.5 0 0 1 0 11"),
  bluetooth: TRAY_SVG("M7 7l10 10-5 5V2l5 5L7 17") };
let trayOpen = false;
function renderTray() {   // the notification area like Windows 11 (UN-066): "^" holds the running programs whose icon is not
  // on the bar, then the promoted icons (one per program), then Network, Volume, Bluetooth. A click clicks the real icon;
  // a right click on a system icon opens its settings page.
  const over = APPS.overflow || [];
  const prog = (t) => el("button", { class: "tb-tray-app", title: t.name, "data-program": t.program, "data-app": t.win || t.id,
    onclick: () => { if (trayOpen) { trayOpen = false; renderTray(); } launch(t); } }, appIcon(t));
  const glyph = (attrs, kind) => { const b = el("button", attrs); b.innerHTML = TRAY_GLYPH[kind] || ""; return b; };   // constants, no user text
  const more = glyph({ id: "tb-overflow", class: "tb-tray-app tb-more" + (trayOpen ? " on" : ""), title: "Show hidden icons",
    onclick: (e) => { e.stopPropagation(); trayOpen = !trayOpen; renderTray(); } }, "overflow");
  const pop = el("div", { class: "tb-overflow-pop", hidden: !trayOpen, style: { gridTemplateColumns: over.length ? `repeat(${Math.min(5, over.length)}, 28px)` : "auto" } },
    over.length ? over.map(prog) : el("p", { class: "tb-none", text: "No other programs in the tray" }));
  const sys = (APPS.system || []).map((s) => glyph({ class: "tb-sys", "data-kind": s.kind, "data-app": s.win || s.id, "data-settings": s.settings, title: `${s.name} (right-click: settings)`,
    onclick: () => launch(s), oncontextmenu: (e) => { e.preventDefault(); launch({ id: s.settings, name: s.name }); } }, s.kind));
  // only when an icon changed (CFG-1392): every 20 s with the taskbar's apps; the markup carries what a click launches
  Quiet.kids($("#tb-tray-icons"), el("span", { class: "tb-ovf" }, more, pop), (APPS.tray || []).map(prog), el("span", { class: "tb-sys-group" }, sys));
}
const closeTray = () => { if (trayOpen) { trayOpen = false; renderTray(); } };
document.addEventListener("click", (e) => { if (!e.target.closest(".tb-ovf")) closeTray(); });
document.addEventListener("keydown", (e) => { if (e.key === "Escape") closeTray(); });
function clock() {   // every 15 s, redrawn only when the minute moved (CFG-1392)
  const d = new Date();
  Quiet.kids($("#tb-tray"), el("div", { text: d.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" }) }), el("div", { text: d.toLocaleDateString() }));
}
function startMenu() {
  const m = $("#startmenu");
  if (!m.hidden) { m.hidden = true; return; }
  const q = el("input", { class: "sm-q", placeholder: "Search apps and favourites" }), body = el("div", { class: "sm-body" });
  const go = (x, fn) => () => { m.hidden = true; fn(x); };
  const cell = (x, fn) => el("button", { class: "sm-cell", title: x.folder ? `${x.folder} › ${x.name}` : x.url || x.name, onclick: go(x, fn) }, appIcon(x), el("span", { text: x.name }));
  const fill = () => {
    const s = q.value.trim().toLowerCase(), hit = (x) => !s || `${x.name} ${x.folder || ""}`.toLowerCase().includes(s);
    const pin = APPS.pinned.filter(hit), fav = APPS.favourites.filter(hit), all = APPS.start.filter(hit);
    const svc = SERVICES.filter((x) => !s || `${x.name} ${x.project}`.toLowerCase().includes(s));
    const svcCell = (x) => el("button", { class: "sm-cell svc" + (x.up ? " up" : ""), title: `${x.project} · ${x.name} · port ${x.port}${x.up ? "" : " · not running"}`,
      onclick: go(x, (a) => (a.up ? stageApp(a) : toast(`${a.project}'s ${a.name} is not running — start it from its project`))) },
      el("img", { src: art("project:" + x.project), alt: "" }), el("span", { text: x.name }));
    body.replaceChildren(...(pin.length ? [el("h4", { text: "Pinned" }), el("div", { class: "sm-grid" }, pin.map((x) => cell(x, launch)))] : []),
      ...(svc.length ? [el("h4", { text: "Fleet apps" }), el("div", { class: "sm-grid" }, svc.map(svcCell))] : []),
      ...(fav.length ? [el("h4", { text: "Favourites" }), el("div", { class: "sm-grid" }, fav.map((x) => cell(x, openFav)))] : []),
      ...(all.length ? [el("h4", { text: "All apps" }), el("div", {}, all.map((x) => el("button", { class: "sm-row", onclick: go(x, launch) }, appIcon(x), el("span", { text: x.name }), el("small", { text: x.folder }))))] : []),
      ...(pin.length + fav.length + all.length ? [] : [el("p", { class: "w", text: `Nothing called "${q.value}".` })]));
  };
  q.oninput = fill;
  q.onkeydown = (e) => { if (e.key === "Escape") m.hidden = true; if (e.key === "Enter") body.querySelector("button")?.click(); };
  m.replaceChildren(q, body); fill(); m.hidden = false; q.focus();
}
document.addEventListener("click", (e) => { const m = $("#startmenu"); if (!m.hidden && !m.contains(e.target) && !e.target.closest("#tb-start")) m.hidden = true; });

// ---------- voice (UN-042): a split button — the mic, and a drop-up for the mode and the audio devices ----------
// Voice message: click, speak, click again. Listen mode: always listening; speech that starts with a team member's name
// ("<Coordinator>, …") is typed into the chat and sent. Full voice streaming: not built yet. Everything stays on this PC.
// The mode's name is the server's (S.listen_label: an installation may call it after its own voice assistant).
let rec = null, recBusy = false, listening = null, micMenuOpen = false;
let micMode = localStorage.getItem("aos.micMode") || "message";
const listenName = () => S?.listen_label || "Listen mode";
const MIC_SVG = '<svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true"><rect x="9" y="3" width="6" height="11" rx="3" fill="currentColor"/>' +
  '<path d="M6 11a6 6 0 0 0 12 0M12 17v4M9 21h6" stroke="currentColor" stroke-width="2" fill="none" stroke-linecap="round"/></svg>';
const micConstraint = () => { const id = localStorage.getItem("aos.micIn"); return id ? { deviceId: { exact: id } } : true; };
function micButton() {
  const main = el("button", { id: "mic", class: "mic" + (rec ? " rec" : "") + (recBusy ? " busy" : "") + (listening ? " listening" : ""),
    title: micMode === "listen" ? (listening ? `${listenName()} is listening — say a team member's name first; click to stop` : `${listenName()}: click to start listening`)
      : rec ? "Listening — click to send" : "Voice message: click, speak, click again to send (stays on this PC)",
    onclick: () => (micMode === "listen" ? (listening ? listenStop() : listenStart()) : micToggle()) });
  main.innerHTML = MIC_SVG;   // a constant, no user text
  const more = el("button", { id: "mic-more", class: "mic-more", title: "voice mode and audio devices", text: "▴", onclick: (e) => { e.stopPropagation(); micMenuOpen = !micMenuOpen; redrawMic(); } });
  return el("div", { class: "micsplit" }, main, more, micMenuOpen ? micMenu() : null);
}
const redrawMic = () => $(".micsplit")?.replaceWith(micButton());
function micMenu() {
  const mode = (k, label, hint, off) => el("button", { class: "mode" + (micMode === k ? " on" : ""), "data-mode": k, disabled: off, title: hint,
    onclick: () => { if (off) return; if (listening && k !== "listen") listenStop(); micMode = k; localStorage.setItem("aos.micMode", k); micMenuOpen = false;
      if (k === "listen") listenStart(); else redrawMic(); } }, el("b", { text: label }), el("small", { text: hint }));
  const inSel = el("select", { class: "mic-in", onchange: (e) => { localStorage.setItem("aos.micIn", e.target.value); if (listening) { listenStop(); listenStart(); } } });
  const outSel = el("select", { class: "mic-out", onchange: (e) => localStorage.setItem("aos.micOut", e.target.value) });
  fillDevices(inSel, outSel);
  return el("div", { class: "micmenu", onclick: (e) => e.stopPropagation() },
    el("h6", { text: "Voice" }),
    mode("message", "Voice message", "click, speak, click again — sent as text"),
    mode("listen", listenName(), `always listening: start with a name ("${S?.items?.team?.[0]?.name || "Coordinator"}, …") and it is typed in and sent`),
    // full voice streaming and spoken replies (UN-042: "a switch between model writes into chat only and model speaks … and a
    // not yet implemente streaming voice mode") answer "not yet implemented" (CFG-1251); the replies are written today
    nyi("voice-stream", { class: "mode", "data-mode": "stream" }, el("b", { text: "Full voice streaming" }), el("small", { text: "no typing box and no Send — you just talk" })),
    el("h6", { text: "Replies" }),
    el("button", { class: "rmode on", "data-reply": "written", title: "the chat is the log; nothing is read aloud" }, el("b", { text: "Written" }), el("small", { text: "in the chat, the log of everything" })),
    nyi("voice-spoken", { class: "rmode", "data-reply": "spoken" }, el("b", { text: "Spoken" }), el("small", { text: "the persona says its answer aloud too" })),
    el("h6", { text: "Microphone" }), inSel, el("h6", { text: "Speaker" }), outSel,
    // UN-042: an installation's voice assistant's tray controls for switching audio devices, while it runs (its own page
    // script, CFG-1250 — none in the public AFOS)
    typeof assistantDevSection === "function" ? assistantDevSection() : null);
}
async function fillDevices(inSel, outSel) {
  let devs = await navigator.mediaDevices.enumerateDevices();
  if (devs.some((d) => d.kind === "audioinput" && !d.label)) {   // labels only after the browser was allowed the mic once
    try { (await navigator.mediaDevices.getUserMedia({ audio: true })).getTracks().forEach((t) => t.stop()); devs = await navigator.mediaDevices.enumerateDevices(); } catch { /* no permission */ }
  }
  const fill = (sel, kind, key) => {
    const own = localStorage.getItem(key) || "";
    sel.replaceChildren(el("option", { value: "", text: "system default" }),
      ...devs.filter((d) => d.kind === kind && d.deviceId !== "default").map((d) => el("option", { value: d.deviceId, text: d.label || kind })));
    sel.value = own;
  };
  fill(inSel, "audioinput", "aos.micIn"); fill(outSel, "audiooutput", "aos.micOut");
}
document.addEventListener("click", () => { if (micMenuOpen) { micMenuOpen = false; redrawMic(); } });

async function micToggle() {
  if (recBusy) return;
  if (rec) { rec.stop(); return; }
  let stream;
  try { stream = await navigator.mediaDevices.getUserMedia({ audio: micConstraint() }); } catch { toast("No microphone, or the browser was not allowed to use it"); return; }
  const chunks = [], type = MediaRecorder.isTypeSupported("audio/webm;codecs=opus") ? "audio/webm;codecs=opus" : "";
  rec = new MediaRecorder(stream, type ? { mimeType: type } : {});
  rec.ondataavailable = (e) => { if (e.data.size) chunks.push(e.data); };
  rec.onstop = async () => {
    stream.getTracks().forEach((t) => t.stop());
    rec = null; recBusy = true; redrawMic();
    try {
      const blob = new Blob(chunks, { type: chunks[0]?.type || "audio/webm" });
      const r = await (await fetch("/api/voice", { method: "POST", headers: { "Content-Type": blob.type || "audio/webm" }, body: blob })).json();
      if (r.text) send(r.text); else toast(r.error || "I didn't catch that — try again");
    } catch { toast("The voice message did not reach the shell"); }
    finally { recBusy = false; redrawMic(); }
  };
  rec.start();
  redrawMic();
  toast("Listening — click the mic again to send");
}

async function listenStart() {   // continuous: a speech segment ends after 0.9 s of quiet (or 20 s), then it is transcribed
  let stream;
  try { stream = await navigator.mediaDevices.getUserMedia({ audio: micConstraint() }); } catch { toast(`No microphone for ${listenName()}`); micMode = "message"; redrawMic(); return; }
  const ctx = new AudioContext(), an = ctx.createAnalyser();
  an.fftSize = 1024; ctx.createMediaStreamSource(stream).connect(an);
  const buf = new Float32Array(an.fftSize), type = MediaRecorder.isTypeSupported("audio/webm;codecs=opus") ? "audio/webm;codecs=opus" : "";
  let seg = null, chunks = [], lastVoice = 0, started = 0;
  listening = { stream, ctx, timer: setInterval(() => {
    an.getFloatTimeDomainData(buf);
    const rms = Math.sqrt(buf.reduce((s, x) => s + x * x, 0) / buf.length), now = performance.now();
    if (rms > 0.02) {
      lastVoice = now;
      if (!seg) {
        chunks = []; seg = new MediaRecorder(stream, type ? { mimeType: type } : {}); started = now;
        seg.ondataavailable = (e) => { if (e.data.size) chunks.push(e.data); };
        const mine = chunks; seg.onstop = () => listenSegment(new Blob(mine, { type: mine[0]?.type || "audio/webm" }));
        seg.start();
      }
    }
    if (seg && (now - lastVoice > 900 || now - started > 20000)) { seg.stop(); seg = null; }
  }, 60) };
  redrawMic();
  toast(`${listenName()}: say a team member's name, then what you want`);
}
async function listenSegment(blob) {
  if (blob.size < 3000) return;
  try {
    const r = await (await fetch("/api/voice?trigger=1", { method: "POST", headers: { "Content-Type": blob.type || "audio/webm" }, body: blob })).json();
    if (!r.trigger) return;   // speech without a name is not for the fleet
    if (r.tab && r.tab !== activeTab) openTab(r.tab);   // a local sub-persona answers in its own tab; the name alone is the Coordinator (Q-LOCAL-ON)
    const input = $("#chat-in");
    if (input) input.value = r.message;
    toast(`${r.trigger} heard you`);
    send(r.message);
    if (input) input.value = "";
    drafts[activeTab] = "";
  } catch { /* the next segment tries again */ }
}
function listenStop() {
  if (!listening) return;
  clearInterval(listening.timer); listening.stream.getTracks().forEach((t) => t.stop()); listening.ctx.close(); listening = null;
  redrawMic();
}

function fitTeam(s = document.querySelector(".area.chat .team-strip .team")) {   // shrink the faces until the whole team fits; never cut anyone off
  if (!s) return;
  const imgs = [...s.querySelectorAll("img")];
  for (let k = 1; s.scrollHeight > s.clientHeight && k > 0.35; k -= 0.05)
    imgs.forEach((i) => { i.width = i.height = Math.round(i.dataset.px * k); });
  s.classList.toggle("tight", s.scrollHeight > s.clientHeight);   // last resort: roles only on hover
}
window.addEventListener("resize", () => S && !phoneKeyboard() && render());   // not for the phone's keyboard (CFG-1310): CSS follows the height

// renderBar() — the top line — is night-ui.js's since UN-118 (CFG-1269): the long-running tasks replace "Now: <project> ·
// last change …", which went to Settings › Audit log; the green "<coordinator> is on" pill is gone (UN-092)

// ---------- the badge top left, the team as an overlay (UN-092, CFG-1225; CFG-1289) ----------
// the DEV ~21:3x: "for layouts without a chat … the currently active persona should be shown … top left circular, half current
// max size, instead of yellow glowing top left yellow circle. should overlap when actively working, but shrink within current
// top line height during inactivity"; Q-PERSONA-BADGE: a double click on it or on the dot switches it on or off, a click
// opens the full persona list as an overlay like a start menu, looking exactly like the chat's team strip, where the persona
// is switched. Since CFG-1289 (UN-122, Q-1289-WHERE) the badge shows the user's AFOS logo with the accumulated state of ALL
// personas — their sessions' dots and a "?" — and collapses to one status dot; it is on every layout, starting as the dot
// where the team is visible: renderBadge and toggleBadge are pstate-ui.js's. A click elsewhere on it still opens the team.
const TEAM_PX = [54, 100];   // the team strip's smallest and largest face
let badgeTimer = 0;
const COORD = "persona:coordinator";   // the Coordinator's seat (server.COORDINATOR)
const coordName = () => S?.items?.team?.find((p) => p.id === COORD)?.name || "Coordinator";   // the name the user gave it
const activePersona = () => S?.persona?.active || COORD;   // an older server without the field: the Coordinator, as before
const chatOnDesk = () => !!document.querySelector("#desk .area[data-w='chat']");
function personaMenu() {   // the team as an overlay like a start menu: the chat's team strip, reused; a pick switches the persona
  const m = $("#personamenu");
  if (!m.hidden) { m.hidden = true; return; }
  m.dataset.mode = "pick";   // the phone's team button fills the same box with the strip itself (CFG-1310, phone-ui.js teamOverlay)
  m.replaceChildren(el("div", { class: "team-strip" }, el("div", { class: "lbl", text: "Your team" }), teamList(pickPersona)));
  m.hidden = false;
  fitTeam(m.querySelector(".team"));
}
async function pickPersona(p) {   // only the shell's own state: the Coordinator session is not told (yet)
  $("#personamenu").hidden = true;
  if (p.id === activePersona()) return;
  await selectPersona(p);   // no tab opens (Q-1244-B1) — except the local Coordinator's, whose pick is its tab (Q-LOCAL-ON)
}
async function pollPersona() {   // the badge grows and shrinks with the Coordinator's work without waiting for the 60-s reload
  if (!S || !$("#brand-mark")?.classList.contains("badge") || document.hidden) return;
  const p = await getJSON("/api/persona", null);
  if (p && p.active) { S.persona = p; renderBadge(); }
}
$("#brand-mark").addEventListener("click", (e) => {   // a single click opens the team; the first click of a double click waits
  if (e.detail > 1 || e.target.closest(".pq")) return;   // the "?" has its own click: the oldest waiting question (CFG-1289)
  clearTimeout(badgeTimer);
  badgeTimer = setTimeout(() => { if ($("#brand-mark").classList.contains("badge")) personaMenu(); }, 260);
});
$("#brand-mark").addEventListener("dblclick", () => {   // on the badge or on the dot: switch it, remembered for this kind of layout
  clearTimeout(badgeTimer);
  toggleBadge();
});
document.addEventListener("click", (e) => { const m = $("#personamenu"); if (!m.hidden && !m.contains(e.target) && !e.target.closest("#brand-mark, #brainmenu")) m.hidden = true; });

function area(key) {
  if (isPaneW(key)) return paneArea(key);   // a chat tab dragged out as a pane (CFG-1373, panes-ui.js)
  if (isChatW(key)) return chatwArea(key);   // a chat widget beside the chat, with its own tabs (CFG-1455, chatw-ui.js)
  const a = S.areas[key], web = isWebW(key);   // a Website widget: its site's header, its bar and the site (CFG-1230, web-ui.js)
  const drop = isDropW(key);   // a Drop area: its basket (CFG-1273, attach-ui.js)
  const lab = isLabW(key);   // a lab's brain or wiring (CFG-1313, lab-ui.js)
  const body = el("div", { class: "body" }, web ? webBody(key) : drop ? dropBody(key) : lab ? labBody(key) : BUILD[key]());
  const opacity = nyi("widget-opacity", { class: "mini", vars: { name: titleOf(key) } });   // every widget's opacity (UN-081): not built yet
  const tools = key === "chat" ? [   // the chat moves its whole column (UN-069)
    el("button", { class: "mini", title: "swap with the left column", text: "◀", onclick: () => swapCenter(-1) }),
    el("button", { class: "mini", title: "swap with the right column", text: "▶", onclick: () => swapCenter(1) }), opacity,
    roleButton(key)] : [   // its role, Presentation or Agents (CFG-1715 S2, roles-ui.js)
    el("button", { class: "mini", title: "up", text: "▲", onclick: () => moveArea(key, -1) }),
    el("button", { class: "mini", title: "down", text: "▼", onclick: () => moveArea(key, 1) }),
    el("button", { class: "mini", title: "to the other column", text: "⇄", onclick: () => signal("area:" + key, sideOf(key) === "left" ? "right" : "left") }),
    el("button", { class: "mini", title: "bigger", text: "+", onclick: () => signal("area:" + key, "grow") }),
    el("button", { class: "mini", title: "smaller", text: "−", onclick: () => signal("area:" + key, "shrink") }), opacity,
    ...(drop ? dropTools(key) : []),   // a Drop area empties its basket (two clicks)
    ...(lab ? labTools(key) : []),   // ↗: the brain or the viewer in a browser tab of its own (CFG-1313)
    edgeTool(key),   // ⇥: onto an edge as an auto-collapse panel, or back onto the desk (CFG-1346, edges-ui.js)
    // a website widget, a Drop area or a lab widget is closed, not hidden: nothing would bring a hidden one back (CFG-1230, CFG-1273)
    web || drop || lab ? el("button", { class: "mini hide", title: drop ? "close: an empty widget keeps this place; the basket stays under Documents › baskets"
      : "close: an empty widget keeps this place", text: "✕", onclick: () => closeWidget(key) })
      : el("button", { class: "mini hide", title: "hide (say \"show " + key + "\" to bring it back)", text: "✕", onclick: () => signal("area:" + key, "hide") })];
  const nLive = key === "projects" ? S.items.projects.filter((p) => p.live).length : 0;
  // under Ctrl a × at the top right closes the widget and an empty widget keeps its place (Q-073T-CLOSE); the chat stays
  const x = key === "chat" ? null : el("button", { class: "mini wx", text: "✕", onclick: () => closeWidget(key),
    title: web || lab ? "close: an empty widget keeps this place" : drop ? "close: an empty widget keeps this place; the basket stays under Documents › baskets"
      : `close: an empty widget keeps this place — pick ${titleOf(key)} there again, or say "show ${key}"` });
  const head = el("h2", { class: key === "chat" || web ? "favhead" : null, onmousedown: (e) => startDrag(e, key),   // the handle under Ctrl (UN-073); shift-click copies the widget onto a desktop (UN-079)
    onclick: (e) => { if (e.shiftKey && key !== "chat" && !e.target.closest("button, input, select")) deskPicker(e, { kind: "widget", id: key, name: titleOf(key) }); } },
    // the chat: "Coordinator", and Chrome's bookmarks bar in its place on hover (UN-093, CFG-1228; chathead-ui.js); a Website widget:
    // its site, and the same bar in its place on hover — a bookmark opens in this widget (CFG-1454)
    web ? [webHead(key), favBar((url) => webGo(key, url))] : drop ? dropHead(key) : lab ? labHead(key) : key === "chat" ? chatHead() : AREA_TITLES[key],
    key === "topics" ? topicSeg() : key === "projects" ? projectsSeg() : key === "people" ? peopleSeg() : null,
    nLive ? el("span", { class: "livecount", text: `● ${nLive} live` }) : null,
    key === "chat" ? roleMark(key) : null,   // Q-1715-MARK: the presentation widget's mark (roles-ui.js)
    el("span", { class: "why", text: "sized by how much you use it" }), el("span", { class: "tools" }, tools), x);
  const sec = el("section", { class: "area " + key + (web ? " web" : drop ? " drop" : lab ? " lab" : ""), "data-w": key, style: { flexGrow: String(Math.max(0.25, a.weight * 4)), viewTransitionName: vt("area:" + key) } }, head, body);
  if (COLLAPSIBLE.includes(key)) {   // for automation more than for people: folded by default (the DEV 2026-12-03)
    const folded = localStorage.getItem("aos.fold." + key) !== "0";
    sec.classList.toggle("folded", folded);
    head.classList.add("foldable");
    head.prepend(el("span", { class: "chev", text: folded ? "▸" : "▾" }));
    head.onclick = (e) => { if (e.shiftKey || e.target.closest(".tools")) return; localStorage.setItem("aos.fold." + key, folded ? "0" : "1"); render(); };
  }
  return sec;
}

// ---------- tiles ----------
// A live session's dot on its tile, sub-tile and tab is its persona dot's state (CFG-1344, the server's live.state from
// aos/pstate.py): error, a question, the GPU queue and the automatic cls over the record's status; the tooltip says why.
const LIVE_DOT = { error: "error", question: "waiting", gpu: "gpu", restarting: "restarting" };
// CFG-1736: a background job only — idle; CFG-1756: a Workflow waited on — its own ring (Busy.dot), not the idle blink
const liveDot = (lv) => LIVE_DOT[lv.state] || Busy.dot(lv.status === "shell" ? "idle" : lv.status, lv.wait);
const fsDot = (f) => LIVE_DOT[f.state] || (f.state === "idle" ? Busy.dot("idle", f.wait) : "busy");   // a fleet-state entry's dot
const liveWhy = (name, lv) => (lv?.why ? `${name} · ${lv.state} — ${lv.why}\n` : "");
function tile(it, children) {
  const fam = children && children.length;
  const size = fam ? (it.size === "xl" ? "xl" : "m") : it.size;
  const cur = () => byId(it.id) || it;   // the item as the state has it now: a tile kept across redraws (keep.js) opens the current one
  const t = el("div", {
    class: `tile ${size} ${fam ? "family" : ""} ${it.kind === "person" ? "face" : ""}${it.confidential ? "conf" : ""} ${it.present === false ? "away" : ""} ${it.non_trusted ? "untrusted" : ""} ${it.pinned ? "pinned" : ""}`,
    draggable: "true", "data-id": it.id, style: { viewTransitionName: vt(it.id) },
    title: it.kind === "doc" ? `Open ${it.name} in ${it.app}` : liveWhy(it.name, it.live) + `${it.name} — size follows use × importance (click for why)`,
    // shift-click: send it to a desktop the user picks (UN-079)
    onclick: (e) => (e.shiftKey ? deskPicker(e, cur()) : it.kind === "project" ? openTab(it.name) : it.kind === "doc" ? openDoc(cur()) : drawer(cur())),
    // a document also travels as an attachment (UN-075, CFG-1265): into a chat as a chip, into a basket (CFG-1273); any
    // other tile is marked a tile, which no basket takes
    ondragstart: (e) => { e.dataTransfer.setData("text/plain", it.id);
      if (it.kind === "doc") e.dataTransfer.setData(Attach.REF, Attach.refPayload({ doc: it.id }, it.name, it.doctype || "file"));
      else e.dataTransfer.setData(Attach.TILE, it.id); },
    ondragover: (e) => { e.preventDefault(); t.classList.add("drop"); },
    ondragleave: () => t.classList.remove("drop"),
    ondrop: (e) => { e.preventDefault(); t.classList.remove("drop"); const src = e.dataTransfer.getData("text/plain");
      if (src && src !== it.id) { signal(src, "place", it.id); toast(`${label(src)} moved up — I'll remember that`); } },
  });
  // CFG-1766: a session kept from the last good list says "status unknown — probe slow (…)" (night-ui.js keeps it current)
  const sub = it.kind === "project" ? (it.live ? Probe.of(it.live) || `● ${it.live.status} · ${it.live.context} %` : it.status)
    : it.kind === "person" ? it.role : it.kind === "topic" ? `${it.count} documents` : it.status;
  if (it.live) t.classList.add("is-live", "live-" + liveDot(it.live));
  if (fam) {   // the tile grows with its cloud: two columns, rows by how much text the children need
    const chars = children.reduce((n, c) => n + c.name.length + 3, 0);
    t.style.gridColumn = "span 2";
    t.style.gridRow = `span ${Math.ceil(((it.size === "xl" ? 192 : 92) + 20 * Math.ceil(chars / 60) + 8) / 8)}`;   // 8 px rows (Projects)
  }
  const txt = el("div", { class: "txt" }, el("div", { class: "nm", text: it.name }), el("div", { class: "st", text: sub || "" }),
    it.size === "xl" && it.recent?.[0] ? el("div", { class: "rc", text: "↳ " + it.recent[0] }) : null);
  t.append(el("img", { src: tilePic(it), alt: "", loading: "lazy" }), txt, el("div", { class: "ctl" },   // moving only while it works (CFG-1392)
    el("button", { title: "bigger", text: "+", onclick: (e) => { e.stopPropagation(); signal(it.id, "grow"); } }),
    el("button", { title: "smaller", text: "−", onclick: (e) => { e.stopPropagation(); signal(it.id, "shrink"); } }),
    it.kind === "project" ? el("button", { title: "details", text: "i", onclick: (e) => { e.stopPropagation(); drawer(cur()); } }) : null,
    // a document's side pane (its actions, its active icon: UN-074, UN-106) — a single click still opens the file (CFG-1227 changes that)
    it.kind === "doc" ? el("button", { title: "details", text: "i", onclick: (e) => { e.stopPropagation(); docPane(cur()); } }) : null,
    it.kind === "person" || it.kind === "doc" ? el("button", { class: "pin" + (it.pinned ? " on" : ""), text: "📌",   // UN-057
      title: it.pinned ? "unpin" : "pin: stays first at this size (+ and − still resize it)",
      onclick: (e) => { e.stopPropagation(); signal(it.id, it.pinned ? "unpin" : "pin"); toast(`${it.name} ${it.pinned ? "unpinned" : "pinned"}`); } }) : null,
    el("button", { title: "new look (seed)", text: "⟳", onclick: (e) => { e.stopPropagation(); reseed(it.id); } }),
    el("button", { title: "hide", text: "✕", onclick: (e) => { e.stopPropagation(); signal(it.id, "hide"); toast(`${it.name} hidden`); } })));
  const unread = it.kind === "person" ? msgDot(it.id) : null;   // a person with unread messages: a gold dot (CFG-1347, Q-1347-7)
  if (unread) t.append(unread);
  return t;
}
const grid = (items, n) => el("div", { class: "grid" }, items.filter((i) => !i.hidden).slice(0, n).map(tile));
// the DEV 2026-12-03: "text only persons should show portrait on hover" — a small card beside the name with the face, name
// and role; the picture is fetched only now, when the name is hovered.
function peek(p, node) {
  const c = $("#peek");
  c.replaceChildren(el("img", { src: art(p.id), alt: "" }), el("div", { class: "txt" }, el("div", { class: "nm", text: p.name }),
    p.role ? el("div", { class: "st", text: p.role }) : null));
  c.hidden = false;
  const r = node.getBoundingClientRect(), w = c.offsetWidth, h = c.offsetHeight, room = innerHeight - 48;   // above the taskbar
  c.style.left = `${Math.max(8, Math.min(r.left, innerWidth - w - 8))}px`;
  c.style.top = `${r.bottom + 6 + h <= room ? r.bottom + 6 : Math.max(8, r.top - h - 6)}px`;
}
function unpeek() { const c = $("#peek"); c.hidden = true; c.replaceChildren(); }

// ---------- areas ----------
const BUILD = {
  projects: () => {
    // A desktop showing one family (UN-101, CFG-1240, the DEV: "projects widget should have icons for <work> projects, so one
    // level deeper in project viewer hierarchy, not just one <work> button for all"): every project its own tile.
    if (S.desktops?.one_family) return grid(S.items.projects, 44);
    // Subprojects sit on their top ancestor's tile as a tag cloud, sized by weight (the DEV 2026-12-03).
    const byName = Object.fromEntries(S.items.projects.map((p) => [p.name, p]));
    const top = (p) => { let q = p, n = 0; while (q.parent && byName[q.parent] && n++ < 6) q = byName[q.parent]; return q; };
    const kids = {};
    for (const p of S.items.projects) { const t = top(p); if (t !== p) (kids[t.name] ||= []).push(p); }
    const roots = S.items.projects.filter((p) => top(p) === p && !p.hidden);
    const ws = S.items.projects.map((p) => p.weight), mx = Math.max(...ws), mn = Math.min(...ws);
    return el("div", { class: "grid" }, roots.slice(0, 44).map((p) => {
      const t = tile(p, kids[p.name]);
      const ch = (kids[p.name] || []).filter((c) => !c.hidden).sort((a, b) => b.weight - a.weight);
      if (ch.length) t.append(el("div", { class: "cloud" }, ch.map((c) => el("span", {
        class: "sub" + (c.live ? " live-" + liveDot(c.live) : "") + (c.confidential ? " conf" : ""), "data-id": c.id,   // the ? badge finds it (Q-1283-SIGNAL)
        style: { fontSize: (10 + 6 * ((c.weight - mn) / ((mx - mn) || 1))).toFixed(1) + "px" },
        title: `${liveWhy(c.name, c.live)}${c.name}${c.live ? ` · live, ${c.live.status}, ${c.live.context} %` : ""} — click to open`,
        onclick: (e) => { e.stopPropagation(); if (e.shiftKey) deskPicker(e, c); else openTab(c.name); } }, c.live ? el("span", { class: "dot " + liveDot(c.live) }) : null, c.name))));
      return t;
    }));
  },
  people: () => {   // everyone past the smallest faces as plain names below them (UN-055); a name shows its face on hover
    if (MSGV.mode !== "people") return msgsBody();   // the messages tabs: by person, by time (CFG-1347, msgs-ui.js)
    const vis = S.items.people.filter((p) => !p.hidden), rest = vis.slice(60);
    // a name also gets a pin and a + on hover (the DEV: "need a way to pin them or make them more important")
    const pc = (p) => el("span", { class: "pc" },
      el("button", { class: "pin", title: "pin: a tile at the top", text: "📌", onclick: (e) => { e.stopPropagation(); unpeek(); signal(p.id, "pin"); toast(`${p.name} pinned`); } }),
      el("button", { title: "more important: rises toward the tiles", text: "+", onclick: (e) => { e.stopPropagation(); signal(p.id, "grow"); } }));
    return el("div", {}, grid(vis, 60), rest.length ? el("div", { class: "more-people" }, rest.map((p) => el("span", {
      class: "p", "data-id": p.id, onclick: (e) => { unpeek(); const q = byId(p.id) || p; if (e.shiftKey) deskPicker(e, q); else drawer(q); },
      onmouseenter: (e) => peek(byId(p.id) || p, e.currentTarget), onmouseleave: unpeek }, p.name, msgDot(p.id), pc(p)))) : null);
  },
  team: () => teamList(),
  chat: () => {
    const coord = S.coordinator, tabbar = tabBar();   // the Coordinator, the hand-opened tabs, the ones that came by themselves (CFG-1333)
    // CFG-1720 (Q-HOME-DRAG): Home moved into a chat widget and no tab left here — its row (to drop onto, "+") and an empty state
    if (!activeTab) return chatWrap(el("div", { class: "chat", style: { display: "flex", flexDirection: "column", height: "100%" } }, tabbar,
      el("div", { class: "chatw-none chat-none" }, el("p", { text: "No tab here — drop a tab here, or + opens a project's chat or console, or a website." }))));
    // the docked browser (CFG-1328 Q-1328-9): where the log would be, the slot its Chrome window covers (dock-ui.js); below it
    // the Coordinator's input (the DEV: "how would i tell you in afos that you should fill out a form on the page i am viewing")
    // a docked LibreOffice document (CFG-1348, office-ui.js) the same way
    if (Dock.isDock(activeTab) || Dock.isDoc(activeTab)) return chatWrap(el("div", { class: "chat site", style: { display: "flex", flexDirection: "column", height: "100%" } }, tabbar, dockArea(), dockChat()));
    // a mail or a person's conversation opened from the People widget (CFG-1347 Q-1347-6, msgs-ui.js): its text, the input below
    if (Msgs.isTab(activeTab)) return chatWrap(msgChat(tabbar));
    // the Z8 browser's viewer (CFG-1302 S3, viewer-ui.js): its one screen as video, the Coordinator's input below
    if (Viewer.isViewer(activeTab)) return chatWrap(viewerChat(tabbar));
    // a scratchpad (CFG-1214, UN-087; pad-ui.js): the editor on a text file a session opened — no input box in slice 1
    if (Pad.isTab(activeTab)) return chatWrap(padChat(tabbar));
    // a document in the embedded office (CFG-1507 C3, officedocs-ui.js): the slot its frame is laid over, the Coordinator's input below
    if (OfficeDocs.isTab(activeTab)) return chatWrap(odocChat(tabbar));
    // the log render() found, when it is this tab's: the same element and lines again (CFG-1323 reopened). The mosaic builds its
    // new cells before it drops the old ones, so it may still be on the page: taken off first — fillLog then places it once it
    // is back, never where the old cell had it
    const keep = CHAT_POS && CHAT_POS.el && CHAT_POS.tab === activeTab && CHAT_POS.el.id === "chat-log" ? CHAT_POS.el : null;
    if (keep) { keep.remove(); CHAT_POS.el = null; }   // taken once: no later build takes the log off the page again
    const log = keep || el("div", { class: "log", id: "chat-log" });
    fillLog(log);
    const tab = activeTab;
    // a line goes when it has words or attachments (CFG-1265: files alone are a message too)
    const go = () => goSend(input, tab);   // the line stays in the box until it was accepted (CFG-1366)
    const input = keptInput(tab, { id: "chat-in", autocomplete: "off", "data-draft": tab,   // the same box across redraws (CFG-1592)
      placeholder: activeTab === coord ? "Tell your Agent Fleet team what you need"   // the DEV 2026-12-08
        : isPersonaTab(activeTab) ? `Write to ${byId(PChat.personaOf(activeTab))?.name}` : `Write to the ${Machines.project(activeTab)} session${Machines.where(activeTab, FS)}`,
      oninput: () => { drafts[tab] = input.value; }, onpaste: attPaste,   // Ctrl+V of a screenshot or files: chips (CFG-1265)
      onkeydown: (e) => { if (e.key === "Enter") go(); } });
    // UN-118 (the DEV, Q-AFOS-USAGE: "the useless no passwords disclaimer and the useless onboarding prompt suggestions"): the row
    // under the input is gone; proper prompt suggestions come later. Above the input: the chips of the next message, and
    // the 📎 split button left of the mic (CFG-1265, Q-ATTACH-HOW); the whole chat takes dropped files (attach-ui.js). Between the
    // log and the input, a session tab's background work: its agents and tmux jobs (CFG-1270, UN-118; bg-ui.js), and the
    // automatic cls's animated button while this session counts down (CFG-1242 S2; autocls-ui.js).
    // Above the input box, bottom right: another session's open question, pinned in whatever tab this is (CFG-1329, UN-130;
    // qpin-ui.js) — the log scrolls above it; this tab's own question stays in its log (above), never pinned twice.
    const pin = el("div", { class: "qpin", id: "qpin", hidden: true });
    // right above the input box: the lines sent from this tab that its console does not show yet (CFG-1366, renderSendQ) —
    // in the console view in his console lines' colours (CFG-1405, "con"; conQueue), else in the input box's (style.css)
    const sq = conQueue(el("div", { class: "sendq" + (placeView("chat") === "console" && !isPersonaTab(tab) ? " con" : ""), id: "sendq", "data-tab": tab, hidden: true }));
    const main = attDropZone(el("div", { class: "chat", style: { display: "flex", flexDirection: "column", height: "100%" } }, tabbar, log,
      isPersonaTab(tab) ? null : bgBar(tab), isPersonaTab(tab) ? null : acBar(tab), pin, attRow(tab), sq,
      el("div", { class: "chatbar" }, input, attachButton(), micButton(), sendButton(tab, go))));
    renderPinned(pin);
    renderSendQ(sq);
    inputState(tab, views[tab] && !isPersonaTab(tab) ? Machines.readonly(views[tab], FS) : null);   // off for a session nobody can type into from here (CFG-1321)
    return chatWrap(main);
  },
  next: () => nextArea(),   // Next | Month | Board (UN-054, UN-071)
  topics: () => {
    if (topicMode === "recent") {
      const off = PcOff.note(S.pc);   // AFOS on the Z8, the PC off (CFG-1302 S1): the recent list lives on the PC; pinned ones stay
      if (!S.recent.length) return el("p", { class: "w", text: off || "No recent documents found on this PC." });
      const grid = el("div", { class: "grid" }, S.recent.map((r) => tile({ ...r, kind: "doc", doctype: r.kind,   // sized and pinned like people (UN-057)
        status: `${r.app} · ${r.when ? ago(Date.parse(r.when) / 1000) : "pinned"}` })));
      return off ? el("div", {}, el("p", { class: "w", text: off }), grid) : grid;
    }
    if (topicMode === "folders") return folderTree();
    if (topicMode === "baskets") return basketsView();   // this desktop's baskets and "+ new basket" (CFG-1273)
    if (topicMode === "labels") return grid(S.items.topics, 60);
    return el("div", { class: "cats" }, S.categories.map((c) => el("div", { class: "cat", onclick: () => { topicMode = "labels"; localStorage.setItem("aos.topicMode", topicMode); render(); } },
      el("b", { text: c.name }), el("span", { text: c.count }), el("div", { class: "lbls" }, c.labels.map((l) => el("span", { class: "chip", text: l }))))));
  },
  suggestions: () => {
    if (!S.suggestions.length) return el("p", { class: "w", text: "Still learning. The more you use this, the more I link." });
    return el("div", {}, S.suggestions.map((s) => el("div", { class: "sg" }, el("img", { src: art(s.a), alt: "" }), el("img", { src: art(s.b), alt: "" }), el("span", { text: s.text }))));
  },
  entertainment: () => {   // one compact strip: what plays + controls on top, the sources as buttons below (UN-068)
    const src = localStorage.getItem("aos.ent") || "youtube";
    const win = APPS.running.find((w) => (src === "vlc" ? /vlc/i.test(w.name) : /youtube/i.test(w.title)));
    const title = STAGE && src === "youtube" ? STAGE.title : win ? win.title.replace(/ - (YouTube|VLC media player|Google Chrome).*$/i, "")
      : src === "music" ? "the music library is not connected yet" : "nothing playing";
    const onStage = () => STAGE && STAGE.kind === "youtube" && src === "youtube";
    const ctl = (op, sym, t) => { const b = el("button", { class: "mc", title: t, onclick: async () => {
      if (onStage()) {   // the stage's own video: previous / next saved tab, play-pause through the player API
        if (op === "play") { stageCmd(STAGE.playing ? "pauseVideo" : "playVideo"); STAGE.playing = !STAGE.playing; } else stageYouTube(STAGE.idx + (op === "next" ? 1 : -1));
        return;
      }
      const r = await api("/api/media", { op }); if (!r.ok) toast(PcOff.toast(r, "No player answered")); } });   // PC off (CFG-1302 S1)
      b.innerHTML = MEDIA_SVG[op]; return b; };   // drawn, so no symbol font is needed (KDE, headless)
    const yt = S.items.entertainment.find((e) => e.id === "ent:youtube");
    // YouTube (the DEV 2026-12-07: "make the youtube button in the entertainment widget then also trigger a new youtube tab"):
    // a new YouTube tab in the docked browser (CFG-1328, chathead-ui.js ytTab); shift-click: the saved tabs on the stage
    const pick = (k, label, extra) => el("button", { class: "es" + (src === k ? " on" : ""), title: extra || label,
      onclick: (e) => { localStorage.setItem("aos.ent", k);
        if (k !== "youtube") render(); else if (e.shiftKey) stageYouTube(STAGE?.kind === "youtube" ? STAGE.idx : 0); else ytTab(); } }, label);
    // UN-097 (the DEV: "entertainment should be tabs per service … youtube, vlc, strem, blank only billiard ball icon, also icon
    // only, rsi logo only"): Stremio, the 8-ball service, the X4 and the RSI launcher, with their taskbar icons; not built yet (CFG-1233)
    const svc = (k, rx, svg) => { const a = rx && [...APPS.pinned, ...APPS.start].find((x) => x.icon && rx.test(x.name));
      return nyi(k, { class: "es" + (Nyi.label(k) ? "" : " ico") }, a ? el("img", { src: `/api/icon/${a.id}.png`, alt: "" }) : glyph(svg || ""), Nyi.label(k) || null); };
    return el("div", { class: "entbar" },
      el("div", { class: "now" }, el("span", { class: "ti", text: title, title }), ctl("prev", "", "previous"), ctl("play", "", "play / pause"), ctl("next", "", "next")),
      el("div", { class: "srcs" }, pick("youtube", "YouTube", "YouTube in a tab of the chat — shift-click: your saved YouTube tabs on the stage" +
        (yt?.status ? ` (${yt.status})` : "")), pick("music", "Music"), pick("vlc", "VLC"),
        svc("ent-stremio", /^stremio$/i), svc("ent-8ball", null, EIGHT_BALL), svc("ent-x4", /^x4\b/i), svc("ent-rsi", /^rsi launcher$/i)));
  },
};
// CFG-1751: a web-tab box's placeholder names the session its line goes to (Night.lineTo) — the caretaker while care is on and
// it is live, else the Coordinator — and follows care switching on or off: loadFS calls webPhSync on every fleet-state poll
const webWho = () => { const t = Night.lineTo(typeof FS !== "undefined" ? FS : null, S.coordinator); return t.caretaker ? t.to : coordName(); };
const WEB_PH = { page: (w) => `Tell ${w} what to do on this page — fill the form, find, compare …`, doc: (w) => `Tell ${w} what to do with this document …`,
  z8: (w) => `Tell ${w} what to do on this page in the Z8 browser …`, mail: (w) => `Ask ${w} for help — the message is not shown to the team yet` };
const webPh = (kind) => WEB_PH[kind](webWho());
function webInput(input, kind) { input.dataset.webph = kind; input.placeholder = webPh(kind); return input; }   // a box drawn as a web-tab box
function webPhSync() {   // a box a session's "off" note covers keeps that note; the placeholder it gets back is the new one
  for (const i of document.querySelectorAll("input[data-webph]")) {
    const p = webPh(i.dataset.webph);
    if (i.dataset.ph) i.dataset.ph = p; else if (i.placeholder !== p) i.placeholder = p;
  }
}
function dockChat() {   // below the docked browser: the Coordinator's input; its line names the page he views (send → sendFromDock)
  const tab = Dock.TAB;
  const go = () => goSend(input, tab);   // out of the box at once, into the Coordinator's queue — the caretaker's while care is on (CFG-1442, CFG-1751, toWebQueue)
  const input = webInput(keptInput(tab, { id: "chat-in", autocomplete: "off", "data-draft": tab,
    oninput: () => { drafts[tab] = input.value; }, onkeydown: (e) => { if (e.key === "Enter") go(); } }), "page");   // the same box across redraws (CFG-1592)
  return el("div", { class: "chatbar" }, input, micButton(), sendButton(tab, go));
}
function chatWrap(main) {   // the chat with the team strip beside it — on a phone the team is behind the top bar's button (CFG-1310, Q-1310-TEAM)
  if (S.areas.team.hidden || phoneOn()) return main;
  return el("div", { class: "chatwrap" + (S.areas.team.side === "left" ? " left" : "") }, main,
    el("div", { class: "team-strip" }, el("div", { class: "lbl", text: "Your team" }), BUILD.team()));
}
// the 8-ball service's "billiard ball icon": no taskbar or Start-menu entry carries one, so it is drawn (CFG-1251)
const EIGHT_BALL = '<svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><circle cx="12" cy="12" r="10" fill="#0e1116" stroke="currentColor" stroke-width="1.4"/>' +
  '<circle cx="12" cy="10" r="4.6" fill="#e8ecf2"/><circle cx="12" cy="8.5" r="1.3" fill="none" stroke="#0e1116" stroke-width="1.1"/><circle cx="12" cy="11.4" r="1.6" fill="none" stroke="#0e1116" stroke-width="1.1"/></svg>';
const glyph = (svg) => { const s = el("span", { class: "eglyph" }); s.innerHTML = svg; return s; };   // constants only, no user text

// The team top to bottom: the chat's strip (UN-056) — a click hears them — and the persona overlay (UN-092), where a click
// makes them the active persona (onPick). One rendering for both, so the overlay looks exactly like the strip.
// Where an installation has a local Coordinator too, both are always on (Q-LOCAL-ON, CFG-1297): the local one's tile says
// what it answers to ("local <name>"), and a pick of it in the overlay opens its own tab instead of taking the Coordinator's
// seat.
// Every tile carries a ▾ with its brain options (UN-102, Q-1244-SHOW), the same in the strip and in the overlay.
function teamList(onPick) {
  const ws = S.items.team.map((p) => p.weight), mx = Math.max(...ws), mn = Math.min(...ws), cur = activePersona();
  const talking = isPersonaTab(activeTab) ? PChat.personaOf(activeTab) : activeTab === S.coordinator ? cur : null;   // whose chat is open
  return el("div", { class: "team" }, S.items.team.filter((p) => !p.hidden).map((p) => {
    const px = Math.round(TEAM_PX[0] + (TEAM_PX[1] - TEAM_PX[0]) * ((p.weight - mn) / ((mx - mn) || 1)));
    const on = onPick ? p.id === cur : p.id === talking;   // the persona you are talking to
    const hail = p.hail && p.hail !== p.name ? ` (${p.role}) — answers to "${p.hail}"` : "";
    const title = onPick ? (p.sub_of ? `${p.name}${hail} — click: open ${p.name}'s own chat` : `${p.name}${on ? " — your active persona" : " — click: make " + p.name + " your active persona"}`)
      : `${p.name}${hail}${on ? " — you are talking to " + p.name : ""} — click to hear them`;
    const node = el("div", { class: "persona" + (on ? " active" : ""), "data-id": p.id, style: onPick ? null : { viewTransitionName: vt(p.id) }, title,
      onclick: () => { if (onPick) onPick(p); else { speak(p, p.line, node); touch(p.id); } } },
      el("div", { class: "pface" }, el("img", { src: art(p.id), alt: "", width: px, height: px, "data-px": px }),
        el("button", { class: "bsel", "data-persona": p.id, text: "▾", title: `${p.name}: chat directly, add to chat, switch model (${brainLabel(p)}), clone`,
          onclick: (e) => { e.stopPropagation(); brainMenu(p, e.currentTarget); } }),
        // each persona its own microphone split button, mic + ▴ for its devices (UN-092, CFG-1226): not built yet
        el("span", { class: "pmic" }, nyi("persona-mic", { class: "pmic-main", vars: { name: p.name } }, glyph(MIC_SVG.replace('width="18" height="18"', 'width="11" height="11"'))),
          nyi("persona-mic-devices", { class: "pmic-more", vars: { name: p.name } }))),
      pstateRow(p.id),   // her sessions' dots and the "?" (CFG-1289, pstate-ui.js), built with the strip so the fit measures them
      el("div", { class: "nm", text: p.name }), el("div", { class: "st", text: p.role }),
      el("div", { class: "ctl" }, el("button", { title: "new face and voice", text: "⟳", onclick: (e) => { e.stopPropagation(); reseed(p.id); } }),
        el("button", { title: "details", text: "i", onclick: (e) => { e.stopPropagation(); drawer(p); } })));
    return node;
  }), nyi("persona-new", { class: "addp" }));   // "The user can add custom personas" (UN-016): not built yet
}

// ---------- a persona's brain (UN-102, CFG-1244): its ▾ lists the options, a pick switches and is remembered ----------
// The DEV Q-1244-SHOW: "every switch is made in the persona's ▾ menu and remembered; a switch mid-chat hands the new brain the
// chat so far" (the server does the handover). Coming switches (the coder's cheap coder, the designer's writer: CFG-1246) are
// listed, greyed. The Z8 shows "not set up" with a URL field until the user gives its address (Q-1234-Z8).
const pkey = (pid) => pid.split(":")[1];
const brainMenuOf = (p) => S.brains?.menus?.[pkey(p.id)] || [];
const brainLabel = (p) => brainMenuOf(p).find((o) => o.on)?.label || p.brain || "";
// CFG-1253 (the DEV Q-1244-B1: "keep but personas dont have their tabs open by default, only when the click submenu point for talk
// directly is chosen. the persona click submenu should offer chat directly, add to chat (adds persona to the current active
// session), switch model, clone."): the ▾ reads Chat directly · Add to chat · Switch model (the brains) · Clone. Add to chat
// (UN-103, CFG-1245) and Clone (UN-107, CFG-1252) answer "not yet implemented"; a brain switch opens no tab.
// CFG-1267 (UN-117: "a persona chat or several"): under Chat directly (her first chat), her other chats that hold words
// ("Chat 2", hover: its first line) and New chat (an empty one she has, else the next number).
let BRAIN_MENU = null;   // the persona whose ▾ is open
function brainMenu(p, anchor) {
  const m = $("#brainmenu"), close = () => { m.hidden = true; BRAIN_MENU = null; };
  if (!m.hidden && BRAIN_MENU === p.id) return close();
  BRAIN_MENU = p.id;
  const pick = async (o) => {
    close();
    const r = await api("/api/persona-brain", { persona: pkey(p.id), brain: o.id });
    if (!r.ok) return toast(`${p.name}: ${r.error || "could not switch"}`);
    await load();
    toast(`${p.name} is on ${o.label} now` + (r.handed ? ", with the chat so far" : ""));
  };
  const url = el("input", { class: "burl", placeholder: "http://<the Z8>:8080/v1", autocomplete: "off" });
  const saveUrl = async () => {
    const r = await api("/api/brain-url", { brain: "z8", url: url.value.trim() });
    if (!r.ok) return toast(r.error || "not an address");
    await load(); m.hidden = true; BRAIN_MENU = null; brainMenu(byId(p.id) || p, anchor); toast(url.value.trim() ? "Z8 address saved" : "Z8 address removed");
  };
  const vars = { name: p.name };
  m.replaceChildren(el("h6", { class: "pname", text: p.name }),
    el("button", { class: "pact", "data-act": "chat", title: PChat.directTitle(p.name, p.own_brain, brainLabel(p)),
      onclick: () => { close(); chatDirect(p); } }, "Chat directly"),
    ...PChat.menuChats(S.brains?.chats?.[pkey(p.id)]).map((c) => el("button", { class: "pact pchat", "data-act": "chat-n", "data-tab": c.tab, title: c.title,
      onclick: () => { close(); chatDirect(p, c.tab); } }, c.label)),
    el("button", { class: "pact", "data-act": "new", title: `another chat with ${p.name}, on the same brain`, onclick: () => { close(); newChat(p); } }, "New chat"),
    nyi("persona-add", { class: "pact", "data-act": "add", vars, then: close }),
    el("h6", { class: "bhd", text: "Switch model" }),
    ...brainMenuOf(p).map((o) => {
      if (o.kind === "coming")   // the coder's cheap coder, the designer's writer (UN-104, CFG-1246): placeholders, no longer greyed
        return nyi("brain-" + o.id, { class: "bopt", "data-brain": o.id, vars, then: close }, el("b", { text: o.label }), el("small", { text: o.note || "Claude Opus 4.6" }));
      const b = el("button", { class: "bopt" + (o.on ? " on" : ""), "data-brain": o.id, disabled: o.disabled,
        title: o.why ? `${o.label}: ${o.why}` : o.on ? `${p.name} runs on ${o.label}` : `switch ${p.name} to ${o.label}`,
        onclick: () => { if (!o.disabled && !o.on) pick(o); else if (o.on) close(); } },
        el("b", { text: (o.on ? "✓ " : "") + o.label }), el("small", { text: o.why || o.model || o.url || "" }));
      if (o.id === "perplexity") {   // CFG-1300 (Q-PPLX-MODEL): her three models as sub-buttons, the active one ticked; a click switches and keeps it
        const pickModel = async (mid) => {
          const r = await api("/api/pplx-model", { persona: pkey(p.id), model: mid });
          if (!r.ok) return toast(`${p.name}: ${r.error || "could not switch the model"}`);
          await load(); close(); brainMenu(byId(p.id) || p, anchor);
        };
        return el("div", { class: "bpplx" }, b, el("div", { class: "pplx-models" },
          ...(o.models || []).map((mid) => el("button", { class: "bopt pplx-model" + (mid === o.active_model ? " on" : ""), "data-model": mid,
            title: mid === o.active_model ? `${p.name} asks Perplexity's ${mid}` : `switch ${p.name}'s Perplexity model to ${mid}`,
            text: (mid === o.active_model ? "✓ " : "") + mid, onclick: () => { if (mid !== o.active_model) pickModel(mid); else close(); } }))));
      }
      if (o.id !== "z8") return b;
      url.value = o.url || "";
      url.onkeydown = (e) => { if (e.key === "Enter") saveUrl(); };
      return el("div", { class: "bz8" }, b, el("div", { class: "row" }, url, el("button", { class: "soft", text: "Save", onclick: saveUrl })));
    }),
    ...voiceSection(p, close),
    ...colourSection(p),   // her text and reply background colours, as in Settings › Personas (CFG-1396, pcolours-ui.js)
    nyi("persona-clone", { class: "pact", "data-act": "clone", vars, then: close }));
  if (!VS) loadVS().then(() => { if (BRAIN_MENU === p.id && voiceSection(p, close).length) { close(); brainMenu(byId(p.id) || p, anchor); } });
  const r = anchor.getBoundingClientRect();
  m.hidden = false;
  m.style.left = `${Math.max(8, Math.min(r.left, innerWidth - m.offsetWidth - 8))}px`;
  m.style.top = `${r.bottom + 4 + m.offsetHeight <= innerHeight - 48 ? r.bottom + 4 : Math.max(8, r.top - m.offsetHeight - 4)}px`;
}
// Her ▾'s Voice section (UN-125, CFG-1309, the DEV Q-LINDA-SWITCH: a choice of two voices in the designer's ▾, remembered): only for a
// persona with more than one voice (GET /api/voice/status); a pick is saved by the server and her next line uses it.
function voiceSection(p, close) {
  const opts = Voices.menuVoices(VS?.personas?.[pkey(p.id)]);
  if (!opts.length) return [];
  const pick = async (o) => {
    close();
    const r = await api("/api/voice/settings", { persona: pkey(p.id), voice: o.id });
    if (!r.ok) return toast(`${p.name}: ${r.error || "could not switch the voice"}`);
    await loadVS();
    toast(Voices.switchedText(p.name, o.label));
  };
  return [el("h6", { class: "bhd vhd", text: "Voice" }),
    ...opts.map((o) => el("button", { class: "bopt vopt" + (o.on ? " on" : ""), "data-voice": o.id, "data-label": o.label,
      title: o.on ? `${p.name} speaks as ${o.label}` : `switch ${p.name}'s voice to ${o.label}`,
      onclick: () => { if (!o.on) pick(o); else close(); } }, el("b", { text: (o.on ? "✓ " : "") + o.label })))];
}
document.addEventListener("click", (e) => { const m = $("#brainmenu"); if (m && !m.hidden && !m.contains(e.target) && !e.target.closest(".bsel")) { m.hidden = true; BRAIN_MENU = null; } });
// Selecting a persona: the overlay's pick. No tab opens (Q-1244-B1): a persona's own tab opens only through "Chat directly" in
// its ▾ — except for a local Coordinator, which never takes the Coordinator's seat: the server answers with its tab (Q-LOCAL-ON).
async function selectPersona(p) {
  const r = await api("/api/persona", { id: p.id });
  if (r.ok && r.tab) { await chatDirect(p, r.tab); return; }
  await load();
  toast(r.ok ? `${p.name} is your active persona now` : `${p.name} could not be made active`);
}
// "Chat directly" (Q-1244-B1), the one way a persona's tab opens: always her own tab, whatever brain she is on (UN-117,
// CFG-1267) — on the agent fleet the fleet's Claude with her character, no tools; the Coordinator tab stays the fleet session.
async function chatDirect(p, tab) {
  const now = byId(p.id) || p;
  openTab(tab || now.id);
  if (!chatOnDesk()) toast(`${now.name}'s chat is open, but the chat is not on this desk — say "show chat"`);
}
async function newChat(p) {   // another chat with her (UN-117): an empty one she has, else the next number
  const r = await api(`/api/persona-chat/${encodeURIComponent(pkey(p.id))}/new`, {});
  if (!r.ok) return toast(`${p.name}: ${r.error || "no new chat"}`);
  await chatDirect(p, r.tab);
}

// ---------- folders as an Explorer tree (UN-058): click picks, the chevron expands, double-click opens ----------
const FT = { roots: null, kids: {}, open: new Set(), sel: null, file: null };
const fi = (kind) => el("span", { class: "fi " + (kind || "file") });   // drawn in CSS: no emoji font needed
async function ftKids(id) { if (!FT.kids[id]) FT.kids[id] = await (await fetch("/api/tree/" + id)).json(); return FT.kids[id]; }
async function ftToggle(id) { if (FT.open.has(id)) FT.open.delete(id); else { await ftKids(id); FT.open.add(id); } ftRefresh(); }
async function ftPick(id) { await ftKids(id); FT.sel = id; FT.file = null; ftRefresh(); }
const fsOpen = async (x) => { const r = await api("/api/fs-open", { id: x.id }); toast(r.ok ? `Opening ${x.name}${x.app ? " in " + x.app : ""}` : `${x.name} cannot be opened`); };
function ftPanes() {
  const node = (d, depth) => {
    const kids = FT.kids[d.id], isOpen = FT.open.has(d.id);
    return [el("div", { class: "fnode" + (FT.sel === d.id ? " sel" : ""), style: { paddingLeft: 4 + depth * 14 + "px" }, title: d.name,
      onclick: () => ftPick(d.id), ondblclick: () => fsOpen(d) },
      el("span", { class: "chev", text: kids && !kids.dirs.length ? "" : isOpen ? "▾" : "▸", onclick: (e) => { e.stopPropagation(); ftToggle(d.id); } }),
      fi("folder"), el("span", { class: "fn", text: d.name })),
      ...(isOpen && kids ? kids.dirs.flatMap((c) => node(c, depth + 1)) : [])];
  };
  const groups = [...new Set(FT.roots.map((r) => r.group))];
  const sel = FT.sel && FT.kids[FT.sel];
  return [el("div", { class: "ftree" }, groups.flatMap((g) => [el("div", { class: "fgroup", text: g }), ...FT.roots.filter((r) => r.group === g).flatMap((r) => node(r, 0))])),
    el("div", { class: "ffiles" }, !sel ? [el("p", { class: "w", text: "Pick a folder on the left." })] : sel.error ? [el("p", { class: "w", text: "This folder cannot be read." })] : [
      ...sel.dirs.map((d) => el("div", { class: "frow", title: d.name, ondblclick: () => { FT.open.add(FT.sel); ftPick(d.id); } }, fi("folder"), el("span", { class: "fn", text: d.name }))),
      // a file drags into a chat or a basket by its id (CFG-1265, CFG-1273), never by its path
      ...sel.files.map((f) => el("div", { class: "frow" + (FT.file === f.id ? " sel" : ""), title: `${f.name} — double-click opens it in ${f.app}; drag it into a chat or a basket`,
        draggable: "true", ondragstart: (e) => { e.dataTransfer.setData(Attach.REF, Attach.refPayload({ fs: f.id }, f.name, f.kind)); e.dataTransfer.setData("text/plain", f.name); },
        onclick: () => { FT.file = f.id; ftRefresh(); }, ondblclick: () => fsOpen(f) }, fi(f.kind), el("span", { class: "fn", text: f.name }))),
      ...(sel.dirs.length + sel.files.length ? [] : [el("p", { class: "w", text: "Empty folder." })])])];
}
function ftRefresh() {   // redraw only the tree, keeping both panes' scroll positions
  const h = $("#ftree-host");
  if (!h) return;
  const keep = [...h.children].map((c) => c.scrollTop);
  h.replaceChildren(...ftPanes());
  [...h.children].forEach((c, i) => { c.scrollTop = keep[i] || 0; });
}
function folderTree() {
  if (!FT.roots) {
    fetch("/api/tree").then((r) => r.json()).then((r) => { FT.roots = r; ftRefresh(); });
    return el("div", { id: "ftree-host", class: "fhost" }, el("p", { class: "w", text: "Reading folders …" }));
  }
  return el("div", { id: "ftree-host", class: "fhost" }, ...ftPanes());
}

function topicSeg() {   // the combined tab comes first (UN-080) — a placeholder until unified tabs (CFG-1204)
  // baskets last (CFG-1273, the DEV: "Documents gets a basket tab which automatically comes to foreground during drag drop"): while
  // something droppable is dragged it is lit and its panel lies over the tab shown (attach-ui.js basketsOver)
  const lit = (m) => (BASKET_OVER?.shown ? m === "baskets" : topicMode === m);
  return el("span", { class: "seg" }, nyi("docs-combined"), ["recent", "topics", "labels", "folders", "baskets"].map((m) => el("button", { class: lit(m) ? "on" : "", text: m, "data-tm": m,
    onclick: () => { basketsOver(false); topicMode = m; localStorage.setItem("aos.topicMode", m); render(); } })));
}
// Projects' tabs are bins (UN-095): "all" is today's view; the work bin and "+" for more bins are placeholders (CFG-1231).
// People's tabs (UN-077, UN-096): people | messages (by person) | by time — real since CFG-1347 (msgs-ui.js); social media later.
const projectsSeg = () => el("span", { class: "seg" }, el("button", { class: "on", text: "all", title: "all your projects" }), nyi("projects-work", { vars: { name: presetOf("work").name } }, presetOf("work").name), nyi("projects-bin"));
const peopleSeg = () => el("span", { class: "seg" }, peopleTabs(), Nyi.GROUPS.people.map((k) => nyi(k)));

const MEDIA_SVG = {
  prev: '<svg viewBox="0 0 16 16" width="12" height="12"><path d="M3 2v12M13 2L5 8l8 6z" fill="currentColor" stroke="currentColor" stroke-width="1.5"/></svg>',
  play: '<svg viewBox="0 0 16 16" width="12" height="12"><path d="M2 2l7 6-7 6z" fill="currentColor"/><path d="M11 2v12M14 2v12" stroke="currentColor" stroke-width="2"/></svg>',
  next: '<svg viewBox="0 0 16 16" width="12" height="12"><path d="M13 2v12M3 2l8 6-8 6z" fill="currentColor" stroke="currentColor" stroke-width="1.5"/></svg>',
};

// ---------- What's next: Next (today | week | tasks), Month, Board — calendar live, nothing stored (UN-054, UN-071) ----------
let CAL = null, CALM = null, BOARD = null, boardProj = "";
let nextTab = localStorage.getItem("aos.nextTab") || "next";
const ymd = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const hhmm = () => new Date().toTimeString().slice(0, 5);
async function getJSON(u, fallback) { try { return await (await fetch(u)).json(); } catch { return fallback; } }
// The timers reload these every 2 minutes: redraw only when they really changed (the DEV ~19:5x: the tab kept flickering).
const changed = (a, b) => JSON.stringify(a) !== JSON.stringify(b);
// CFG-1392: the calendar, the month and the board are drawn by What's next alone — a change of theirs redraws that widget's
// body (in Columns, the Mosaic or an edge panel), never the desk
function nextRefresh() {
  if (!S) return;
  for (const b of document.querySelectorAll(".area.next > .body")) b.replaceChildren(BUILD.next());
}
async function loadCal() {
  const c = await getJSON("/api/calendar?days=8", { days: [], error: "the calendar could not be read" });
  const ch = changed(c, CAL); CAL = c; if (S && ch) nextRefresh();
}
async function loadMonth() {
  const d = new Date(); d.setDate(d.getDate() - ((d.getDay() + 6) % 7));   // Monday of this week
  const c = await getJSON(`/api/calendar?days=35&from=${ymd(d)}`, { days: [], error: "the calendar could not be read" });
  const ch = changed(c, CALM); CALM = c; if (S && ch) nextRefresh();
}
async function loadBoard() {
  const b = await getJSON("/api/board", { cards: [], projects: [], confidential: [] });
  const ch = changed(b, BOARD); BOARD = b; if (S && ch) nextRefresh();
}
const evTitle = (e) => (e.place ? `${e.start ? e.start + "–" + e.end + " " : ""}${e.title} — ${e.place}` : `${e.start ? e.start + "–" + e.end + " " : ""}${e.title}`);

function todayView() {
  if (!CAL) return el("p", { class: "w", text: "Reading your calendar …" });
  if (CAL.error) return el("p", { class: "w cal-err", text: CAL.error });
  const today = ymd(new Date()), hm = hhmm(), d = CAL.days.find((x) => x.date === today);
  let nextMarked = false;
  return el("div", { class: "cal" }, el("div", { class: "cal-day today", text: "Today · " + (d ? d.label : today) }),
    d && d.events.length ? d.events.map((e) => {
      const past = !e.all_day && e.end <= hm, cur = !e.all_day && e.start <= hm && hm < e.end;
      const nxt = !past && !cur && !nextMarked && !e.all_day && e.start > hm && (nextMarked = true);
      return el("div", { class: "cal-ev" + (past ? " past" : "") + (cur ? " now" : "") + (nxt ? " next" : ""), title: evTitle(e), "data-id": e.id,
        onclick: (ev) => { if (ev.shiftKey) deskPicker(ev, { kind: "cal", id: e.id, name: e.title }); else calPane(e, d); } },   // shift-click: onto a desktop (UN-079)
        el("span", { class: "t", text: e.all_day ? "all day" : `${e.start}–${e.end}` }), e.project ? el("img", { src: art("project:" + e.project), alt: "" }) : null,
        el("span", { class: "ti", text: e.title }), e.place ? el("span", { class: "pl", text: e.place }) : null);
    }) : el("div", { class: "cal-none", text: "nothing in the calendar today" }));
}

function weekView() {   // today and the seven days after it side by side, appointments placed by time, like Outlook's week;
  // the 'now' line in today's column and the next meeting lit and blinking are calnow-ui.js's (CFG-1374)
  if (!CAL || CAL.error) return el("p", { class: "w", text: CAL ? "" : "…" });
  const today = ymd(new Date()), days = CAL.days.filter((d) => d.date >= today).slice(0, 8);
  const timed = days.flatMap((d) => d.events.filter((e) => !e.all_day));
  const toH = (t) => +t.slice(0, 2) + +t.slice(3) / 60;
  const { h0, h1 } = CalNow.hours(timed, CalNow.minuteOf(Date.now()));   // the current time is always inside the drawn hours
  const pct = (t) => (100 * (toH(t) - h0)) / (h1 - h0);
  return calNowApply(el("div", { class: "wkcols", "data-h0": h0, "data-h1": h1 }, days.map((d) => el("div", { class: "wkcol", "data-date": d.date },
    el("div", { class: "wkhd", text: d.label }),
    el("div", { class: "wkall" }, d.events.filter((e) => e.all_day).map((e) => el("div", { class: "wkchip", text: e.title, title: e.title, onclick: () => calPane(e, d) }))),
    el("div", { class: "wkbody", title: `${h0}:00–${h1}:00` }, lanes(d.events.filter((e) => !e.all_day)).map(({ e, lane, of }) => el("div", {
      class: "wkev" + (e.project ? " fleet" : ""), title: evTitle(e), "data-id": e.id,
      onclick: (ev) => { if (ev.shiftKey) deskPicker(ev, { kind: "cal", id: e.id, name: e.title }); else calPane(e, d); },
      style: { top: pct(e.start) + "%", height: Math.max(3, pct(e.end || e.start) - pct(e.start)) + "%",
        left: `calc(${(100 * lane) / of}% + 1px)`, width: `calc(${100 / of}% - 2px)`, right: "auto" } }, el("b", { text: e.start }), " " + e.title)))))));
}

function lanes(evs) {   // overlapping appointments side by side, as Outlook does: each cluster shares its width
  const sorted = [...evs].sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0)), out = [];
  let cluster = [], ends = [], clusterEnd = "";
  const flush = () => { cluster.forEach((c) => (c.of = ends.length)); out.push(...cluster); cluster = []; ends = []; };
  for (const e of sorted) {
    const end = e.end || e.start;
    if (cluster.length && e.start >= clusterEnd) flush();
    let lane = ends.findIndex((x) => x <= e.start);
    if (lane < 0) { lane = ends.length; ends.push(end); } else ends[lane] = end;
    cluster.push({ e, lane });
    clusterEnd = clusterEnd && cluster.length > 1 ? (end > clusterEnd ? end : clusterEnd) : end;
  }
  flush();
  return out;
}

function tasksView() {
  return S.next.length ? el("div", { class: "nextlist" }, S.next.slice(0, 7).map(nextCard))
    : el("p", { class: "w tasks-empty", text: "Nothing open that I can see. Tell me what you're up to." });
}

function monthView() {
  if (!CALM) return el("p", { class: "w", text: "Reading the month …" });
  if (CALM.error) return el("p", { class: "w cal-err", text: CALM.error });
  const today = ymd(new Date());
  return calNowApply(el("div", { class: "month" },   // today's square and its line at the time of day: calnow-ui.js (CFG-1374)
    el("div", { class: "mgrid" }, ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].map((w) => el("div", { class: "mhd", text: w })),
      CALM.days.map((d) => el("div", { class: "mcell" + (d.date === today ? " today" : "") + (d.date < today ? " past" : ""), "data-date": d.date },
        el("div", { class: "mnum", text: String(+d.date.slice(8)) }),
        d.events.slice(0, 3).map((e) => el("div", { class: "mchip" + (e.project ? " fleet" : ""), title: evTitle(e), text: (e.all_day ? "" : e.start + " ") + e.title, "data-id": e.id,
          onclick: (ev) => { if (ev.shiftKey) deskPicker(ev, { kind: "cal", id: e.id, name: e.title }); else calPane(e, d); } })),
        d.events.length > 3 ? el("div", { class: "mmore", text: `+${d.events.length - 3} more` }) : null))),
    el("p", { class: "note", text: "Embedded calendars (Outlook on the web, others) come with the native host: Outlook refuses to be framed inside a browser page." })));
}

const BCOLS = [["backlog", "Backlog"], ["selected", "Selected"], ["progress", "In progress"], ["review", "Review"], ["done", "Done"]];
function boardView() {
  if (!BOARD) return el("p", { class: "w", text: "Reading the backlogs …" });
  const cards = BOARD.cards.filter((c) => !boardProj || c.project === boardProj);
  const sel = el("select", { class: "bfilter", onchange: (e) => { boardProj = e.target.value; render(); } },
    el("option", { value: "", text: `all projects (${BOARD.projects.length})` }), BOARD.projects.map((p) => el("option", { value: p, text: p })));
  sel.value = boardProj;
  // the second filter, by who holds a task (UN-071, the DEV ~16:1x: "only mind vs only (list of persons) vs only ai"): not built yet
  const who = nyi("board-who", { tag: "select", class: "bwho" }, ["who: everyone", "only mine", "only AI", "only a person …"].map((t, i) => el("option", { value: String(i), text: t })));
  return el("div", { class: "boardwrap" }, el("div", { class: "bbar" }, sel, who,
    BOARD.confidential.length ? el("span", { class: "note", text: `not shown (confidential): ${BOARD.confidential.join(", ")}` }) : null),
    el("div", { class: "board" }, BCOLS.map(([k, label]) => {
      const mine = cards.filter((c) => c.state === k);
      return el("div", { class: "bcol " + k }, el("h5", { text: `${label} ${mine.length}` }), mine.slice(0, 60).map((c) => el("div", {
        class: "bcard", "data-project": c.project, title: `${c.id} · ${c.project}${c.prio ? " · " + c.prio : ""}\n${c.title}`, onclick: () => taskPane(c, k) },
        el("div", { class: "bmeta" }, el("img", { src: art("project:" + c.project), alt: "" }), el("span", { text: c.id }), c.prio ? el("span", { class: "prio " + c.prio, text: c.prio }) : null),
        el("div", { class: "bt", text: c.title }))));
    })));
}

function nextArea() {
  const tabs = el("div", { class: "nseg seg" }, [["next", "Next"], ["month", "Month"], ["board", "Board"]].map(([k, l]) => el("button", {
    class: nextTab === k ? "on" : "", text: l,
    onclick: () => { nextTab = k; localStorage.setItem("aos.nextTab", k); if (k === "month" && !CALM) loadMonth(); if (k === "board" && !BOARD) loadBoard(); render(); } })));
  const own = S.layout.sections?.next;   // Day | Week | Tasks as the user dragged them under Ctrl (CFG-1223), else the CSS 1 : 1.7 : 1
  const part = (k, ...kids) => el("div", { class: "wk-" + k, "data-sec": k, style: own ? { flex: `${own[k]} 1 0px` } : null }, ...kids);
  const body = nextTab === "month" ? monthView() : nextTab === "board" ? boardView()
    : el("div", { class: "wk" }, part("today", todayView()), part("week", weekView()), part("tasks", el("h3", { class: "sub", text: "Tasks" }), tasksView()));
  return el("div", { class: "nextwrap" }, tabs, body);
}

function nextCard(n) {
  const proj = S.items.projects.find((p) => p.name === n.project);
  const ans = async (a) => { await api("/api/answer", { id: n.id, answer: a, project: n.project }); toast(a === "yes" ? `Noted — ${n.project} comes first` : a === "later" ? "Later, then" : "Dropped"); await load(); };
  return el("div", { class: "nx" + (n.answer ? " ans-" + n.answer : "") }, proj ? el("img", { src: art(proj.id), alt: "" }) : null,
    el("div", { class: "grow" }, el("div", { class: "t" }, n.title, el("span", { class: "badge", text: n.source })), el("div", { class: "w", text: `${n.project} · ${n.why}` })),
    el("div", { class: "acts" }, el("button", { class: "y", text: "That's next", onclick: () => ans("yes") }), el("button", { text: "Later", onclick: () => ans("later") }),
      el("button", { text: "Not mine", onclick: () => ans("no") })));
}

// ---------- chat tabs: one per session, the session's own transcript is the log; the open tabs belong to the desktop (UN-079) ----------
// `tabs` are the ones the user opened by hand. A tab also appears by itself for every live session and every project with a
// running tmux job (CFG-1333, Q-1333-TABS "Live sessions + running jobs"; autotabs.js), after the hand tabs and without taking the
// focus; closing one remembers what was going (`closed`, the desktop's too) and it stays away until that project's next session
// or a job the memory has not seen. Clicking an automatic tab adopts it as a hand tab. And the counterpart (CFG-1391, the DEV: "tabs
// with no live session and no background jobs like <a project> should be closed in afos"): a session's tab — hand or automatic —
// closes by itself once its project has had nothing going for AutoTabs.GRACE_MS (3 min), unless he is on it or it holds an
// unsent draft or chips; `tabSeen` is when each one's project was last seen going, `tabLinger` the automatic tabs that stopped
// less than a grace ago (autotabs.js sweep, on every fleet-state poll).
let tabs = [], closed = {}, activeTab = null, deskSeen = null, autoSig = "", tabSeen = {}, tabLinger = [];
// chat | console (UN-048): the chat's own switch — its panes follow it — kept in this browser; each chat widget has its own, kept
// with its tabs (Q-1455-B1 "Switch per widget"; chatw-ui.js)
let expert = !!localStorage.getItem("aos.expert");
const placeView = (place = "chat") => (isChatW(place) ? chatwView(place) : expert ? "console" : "chat");
// views: each tab's latest view (its live state, its question, its sends — the same in either kind); VIEWS: the one drawn, per
// kind — one session may show as a chat in one widget and as a console in another
const views = {}, notes = {}, VIEWS = { chat: {}, console: {} };
const viewIn = (p, kind) => (isPersonaTab(p) ? views[p] : VIEWS[kind === "console" ? "console" : "chat"][p]);
function keepView(p, v) { views[p] = v; VIEWS[v.view === "console" ? "console" : "chat"][p] = v; }
const drafts = {};   // what the user typed but has not sent, per chat tab: survives every redraw (the DEV ~19:5x)
// CFG-1592 (the user 2026-12-18: "when typing into the inputbox frequently the cursor jumps back to the very beginning"): every
// redraw made the input boxes new — the box he typed in left the page, and its focus came back only an animation frame later, so
// the keys typed in between fell on no box, and a second redraw inside that frame left no box focused at all. Each input box is
// now ONE element per kind and draft, kept across redraws (its value, caret and listeners with it); render() gives the focus back
// to that same element at its end, in the same task, before any key can land. Its handlers are the newest build's (they close
// over the rebuilt widget around it, a pane's queue for one).
const KEPT_INPUTS = new Map();
function keptInput(key, attrs) {
  const { placeholder, oninput, onkeydown, onpaste, ...rest } = attrs;
  const k = (rest.id ? "#" + rest.id : "." + rest.class) + "\u0001" + key;
  let input = KEPT_INPUTS.get(k);
  if (input && !input.__taken) {   // back to what a new box starts as; inputState puts a session's "off" on again
    input.disabled = false; input.removeAttribute("title"); delete input.dataset.ph;
  } else {   // the first box of this draft — or a second one drawn in the same redraw, which gets an element of its own
    const fresh = el("input", rest);
    for (const t of ["input", "keydown", "paste"]) fresh.addEventListener(t, (e) => fresh.__on[t]?.(e));
    if (!input) KEPT_INPUTS.set(k, fresh);
    input = fresh;
  }
  input.__on = { input: oninput, keydown: onkeydown, paste: onpaste };
  input.placeholder = placeholder || "";
  const v = drafts[key] || "";
  if (input.value !== v) input.value = v;   // the same text keeps its caret where he left it
  input.__taken = true;
  queueMicrotask(() => { input.__taken = false; });
  return input;
}
// a chat tab's dot (CFG-1717: an idle one blinks like a console cursor, style.css): a persona's chat busy while her answer is
// pending; a session's from the fleet state (every 5 s) while it lists the session live — fresher than the desk's record (every
// 60 s), so the dot says what the session does now — else the desk's; kept up in place on every fleet-state poll (busySync)
function tabDotOf(p) {
  if (isPersonaTab(p)) return views[p]?.pending ? "busy" : "idle";
  const f = typeof FS !== "undefined" && FS ? FS.sessions?.[p] : null;
  if (f?.live) return fsDot(f);
  const lv = liveOf(p);
  return lv ? liveDot(lv) : "off";
}
const liveOf = (p) => S.items.projects.find((x) => x.name === p)?.live || (views[p] && views[p].live) || null;
// A persona's own chat tab: "persona:<key>" her first, "persona:<key>~<n>" another — any persona, any brain (UN-060, UN-098,
// UN-102, UN-117; static/pchat.js)
const isPersonaTab = PChat.isTab;
function saveTabs() { api("/api/desktops/tabs", { tabs, active: activeTab, closed, page: 2 }); }   // page: 2 — a page that knows chat widgets (CFG-1494: the server drops held tabs from a list without it)
function syncDesk() {   // the desktop changed (or this is the first load): its own tabs replace the ones on screen; the Coordinator's chat stays
  const d = S.desktops;
  if (!d || d.active === deskSeen) return false;
  const old = deskSeen === null && JSON.parse(localStorage.getItem("aos.tabs") || "[]");   // before UN-079 the tabs lived in the browser: carried over once
  const left = tabs;   // the hand tabs of the desktop left
  deskSeen = d.active;
  tabs = [...d.tabs]; closed = { ...(d.closed || {}) }; activeTab = d.active_tab || S.coordinator;
  if (old && old.length && !d.tabs.length) { tabs = old; activeTab = localStorage.getItem("aos.activeTab") || S.coordinator; saveTabs(); }
  if (old) { localStorage.removeItem("aos.tabs"); localStorage.removeItem("aos.activeTab"); }
  // CFG-1478 (the user: "all i did was switching between desktops. maybe other desktops somehow leaked state into this deskop"):
  // the desktop left's hand tabs leave the closing clocks with it — they lingered here as tabs that came by themselves
  ({ seen: tabSeen, linger: tabLinger } = AutoTabs.switched(tabSeen, tabLinger, left, tabs, FS, S.coordinator));
  return true;
}
function openTab(p, here = false) {   // the docked browser (CFG-1328) and docked documents (CFG-1348) are no hand tabs: their buttons are their windows;
  // nor are messages (CFG-1347): msgs-ui.js keeps their own list
  // Home stays the chat's own view beside a second Coordinator (the user 2026-12-10); so does the browser beside the browser's pane
  // (CFG-1440: the chat's websites are the chat's — "no more browser tabs can be opened in the chat tab" while the pane was there)
  // here: he chose the chat for it ("+" › Project session…, after the question when it is open elsewhere, CFG-1455)
  if (p === S.coordinator && homeAway()) return chatwFocus(chatwOf(p), p);   // CFG-1720: Home in a chat widget is shown there — Home is open once
  const pane = here || p === S.coordinator || Dock.isDock(p) ? null : paneOfTab(p);
  if (pane) return paneFocus(pane);   // a tab that is a pane on the desk (CFG-1373): its pane, never a second view in the chat
  // CFG-1455: a session open in a chat widget and not in the chat's own row (a tile, a question's title): shown there
  const cw = here || p === S.coordinator || Dock.isDock(p) || tabs.includes(p) ? null : chatwOf(p);
  if (cw) return chatwFocus(cw, p);
  const docked = Dock.isDock(p) || Dock.isDoc(p) || Msgs.isTab(p) || Viewer.isViewer(p) || Pad.isTab(p) || OfficeDocs.isTab(p);   // a scratchpad's button is its record (CFG-1214); an office document's too (CFG-1507 C3)
  // CFG-1697: a plain switch between tabs already in the chat's own row redraws the chat alone; anything else — a tab new to the
  // row, a docked window, a message tab, the viewer, a scratchpad, from or to one of those — the whole desk, as before
  const inRow = [...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].some((b) => b.dataset.tab === p && !b.closest(".area.chatw"));   // hand or automatic (CFG-1333)
  // CFG-1715 S3 (CFG-1741: "new agent windows open in the less crowded chat tab of any agents tabs"): an agent chat open in no
  // widget yet goes to the agents widget with the fewest tabs (a tie: the leftmost) — the chat no longer gets it by default
  const aw = !here && !docked && !inRow && p !== S.coordinator && !tabs.includes(p) ? agentsPlace() : null;
  if (aw && aw !== "chat") return chatwOpen(aw, p, true);
  const plain = !docked && !here && inRow && activeTab !== p
    && !(Dock.isDock(activeTab) || Dock.isDoc(activeTab) || Msgs.isTab(activeTab) || Viewer.isViewer(activeTab) || Pad.isTab(activeTab) || OfficeDocs.isTab(activeTab));
  if (p !== S.coordinator && !docked && !tabs.includes(p)) tabs.push(p);   // an automatic tab clicked becomes a hand tab (CFG-1333)
  delete closed[p];
  scrollToCard = isPersonaTab(p) || docked ? null : p;   // a session that asks: the tab opens scrolled to its question card (Q-1283-SIGNAL)
  activeTab = p; saveTabs();
  if (!docked) touch(isPersonaTab(p) ? PChat.personaOf(p) : "project:" + Machines.project(p));   // a window is no project; a Z8 tab counts for its project (CFG-1321)
  if (plain) renderChat(); else render();   // CFG-1697: the chat alone — People and the other widgets stay as they are
  refreshTab();
}
// CFG-1450 (the user: "click on a chat tab button or any tab with a llm inputbox should not only bring that tab to the front but also
// put the cursor (focus) to the inputbox"): his click on a tab — never a tab AFOS switches to by itself, which would take the focus
// from where he types — puts the focus into that tab's input box, the caret after what he had typed there. sel: a pane's box
function focusInput(sel = "#chat-in") {
  requestAnimationFrame(() => {
    const i = document.querySelector(sel);
    if (!i || i.disabled || !i.isConnected) return;   // a box that is off (a session nobody can type into from here) stays as it is
    i.focus({ preventScroll: true });
    const n = i.value.length;
    try { i.setSelectionRange(n, n); } catch { /* not a text box */ }
  });
}
const tabClick = (p) => { openTab(p); focusInput(); };
function hideTab(p) {   // the tab alone goes — a project with a live session or running jobs: remembered, so the tab stays away until something new (CFG-1333)
  const rec = AutoTabs.closing(FS, p, S.coordinator);
  if (rec) closed[p] = rec; else delete closed[p];
  delete tabSeen[p]; tabLinger = tabLinger.filter((t) => t !== p);   // closed by him: it does not linger as an automatic tab (CFG-1391)
  tabs = tabs.filter((t) => t !== p); if (activeTab === p) activeTab = chatFallback(p); saveTabs(); render(); refreshTab();
}
// ---- CFG-1451: the × on a session tab ENDS the session (the user 2026-12-11: "click on close on a session tab should end the
// session, not kill the window. and the user should be asked: do you want to end this session yes no"; "on yes the x should go red
// and blink and on repeated click a messagebox telling user "session is already shutting down, interrupt shutdown yes no"").
// Yes → the session runs its own `end` (fleet-session.sh stop = remote-session.sh end-exit: the full shutdown, its handover pushed,
// then /exit) through the typing gate with the click as the order; the tab goes once the session has really exited (endSweep);
// the window is never killed. While it shuts down the × is red and blinking — from the fleet state, so a reload keeps it — and a
// further click offers to interrupt (remote-session.sh interrupt). A persona's chat, a window, a document, a project with no
// live session: the tab alone goes, as before. `hide`: how THIS row hides the tab (a chat widget's own close, chatw-ui.js).
// The pure half is static/endtab.js; the state the server's (aos/ending.py).
const ENDING = {}, ENDED = {}, ENDED_I = {};   // when he said Yes here; the outcomes and the failed interrupts already said
const tabEnding = (p) => EndTab.ending(FS, p, ENDING);
// CFG-1477: the session clears and restarts (care's cls-restart, its loop, the automatic cls) — its ↻ blinks yellow, the × stays gray
const tabRestarting = (p) => EndTab.restarting(FS, p, ENDING);
const tabLive = (p) => !!(liveOf(p) || FS?.sessions?.[p]?.live);
const tabEndable = (p) => EndTab.endable(tabLive(p), isPersonaTab(p), Dock.isDock(p) || Dock.isDoc(p) || Msgs.isTab(p) || Viewer.isViewer(p) || Pad.isTab(p) || OfficeDocs.isTab(p), p === S.coordinator);
async function closeTab(p, hide = () => hideTab(p)) {
  if (!tabEndable(p)) return jobsLeftAsk(p, hide);   // CFG-1472: its session gone, its jobs running — asked; else the tab alone goes
  if (tabRestarting(p)) return toast(EndTab.restartToast(p), 6000);   // CFG-1477: nothing asked or typed while it restarts
  if (tabEnding(p)) { if (await dupAsk(EndTab.INTERRUPT_Q)) await endOp(p, "interrupt"); return; }
  if (!(await dupAsk(EndTab.END_Q))) return;
  ENDING[p] = Date.now(); endPaint();   // red at once; the fleet state confirms it with its next polls
  await endOp(p, "end");
}
async function endOp(p, op) {
  let r = null;
  try { r = await api(`/api/session/${encodeURIComponent(p)}/end`, { op }); } catch { /* r stays null */ }
  if (r && r.ok) { if (typeof fsPollSoon === "function") fsPollSoon(); return; }
  delete ENDING[p]; endPaint();
  toast(r?.error || `${p}: AFOS did not answer — nothing was ended`, 6000);
}
function endPaint() {   // every session tab's × — the chat's row and the chat widgets' rows — red and blinking while its session shuts down
  for (const x of document.querySelectorAll(".tabs .tab[data-tab] .x")) {
    const p = x.closest(".tab").dataset.tab;
    if (!tabEndable(p)) continue;
    const on = tabEnding(p);
    x.classList.toggle("ending", on);   // a restarting session's × stays gray, titled with the restart (CFG-1477)
    const t = EndTab.xTitle(on, tabRestarting(p)); if (x.title !== t) x.title = t;
  }
}
function endSweep() {   // on every fleet-state poll: a job that finished — the tab goes once the session has exited; a failure or an interruption is said once
  for (const p of Object.keys(FS?.ending || {})) {
    const f = EndTab.finished(FS, p, ENDED);
    if (f) { ENDED[p] = f.at; delete ENDING[p]; toast(EndTab.toast(p, f), 6000); if (f.state === "done") tabGone(p); }
    const i = EndTab.interruptFailed(FS, p, ENDED_I);
    if (i) { ENDED_I[p] = i.key; toast(`${p}: the shutdown could not be interrupted — ${i.detail}`, 7000); }
  }
}
// CFG-1472 (the user 2026-12-12: "after a session no longer exists for a chat tab, it should be removed, unless it has running
// background processes. clicking x should then ask if the background processes should be killed or if the user just wants to hide
// the tab or cancel"): a tab whose session is gone goes by itself (CFG-1391) unless its jobs run on — then it stays (CFG-1333) and its
// × asks: Kill stops them properly (POST /api/session/<p>/jobs, aos/jobs.py) and the tab goes; Just hide the tab leaves them running
// (the Jobs panel still lists them); Cancel changes nothing. `hide`: how THIS row hides the tab (a chat widget's own, chatw-ui.js)
const xTitleJobs = (p) => (typeof FS !== "undefined" && EndTab.jobsLeft(FS, p).length
  ? "close tab — its session has ended, its background processes run on: asks whether to kill them or just hide the tab" : "close tab");
async function jobsLeftAsk(p, hide) {
  const jobs = AutoTabs.isSession(p, S.coordinator) ? EndTab.jobsLeft(FS, p) : [];
  if (!jobs.length) return hide();
  const pick = await pickAsk(EndTab.jobsQ(Machines.project(p), jobs.length), [EndTab.KILL, EndTab.HIDE, EndTab.CANCEL], EndTab.HIDE, [EndTab.KILL]);
  if (pick === EndTab.HIDE) return hide();
  if (pick !== EndTab.KILL) return;
  toast(`${p}: stopping ${jobs.length} background process${jobs.length === 1 ? "" : "es"} …`, 4000);
  let r = null;
  try { r = await api(`/api/session/${encodeURIComponent(p)}/jobs`, { op: "kill" }); } catch { /* r stays null */ }
  toast(EndTab.killToast(p, r), 6000);
  if (r && r.ok) { hide(); if (typeof fsPollSoon === "function") fsPollSoon(); }
}
function tabGone(p) {   // the session has exited: its tab leaves the chat's row and every chat widget (as a closed tab: it comes back with the project's next session)
  for (const k of chatwIds()) if (chatwRec(k).tabs.includes(p)) chatwSet(k, ChatW.close(chatwRec(k), p, S.coordinator), false);   // Home there: it shows Home (CFG-1720)
  hideTab(p);
}
// CFG-1720 (Q-HOME-DRAG "Home moves freely"): Home is the main chat's while no chat widget holds it. Wherever Home is, a closed
// tab falls back to it; the main chat without Home falls back to its first tab left, and with none left shows "drop a tab here"
const homeAway = () => !!(typeof S !== "undefined" && S && chatwOf(S.coordinator));
function chatFallback(not = null) {   // the tab the main chat shows when its own goes (not: the one going)
  const c = S.coordinator;
  if (c !== not && !homeAway()) return c;
  return mainTabsDrawn().find((t) => t !== not && t !== c) || null;
}
function openFallback(not = null) {   // the main chat back on its fallback tab — none: its empty state
  const p = chatFallback(not);
  if (p) return openTab(p);
  activeTab = null; saveTabs(); render();
}
// the hand tabs, then the automatic ones (CFG-1333) and those that stopped a moment ago (CFG-1391)
const tabList =() => AutoTabs.list(tabs, FS, closed, S.coordinator, tabLinger);
// the chat's tab row as drawn: Home first, then the hand-opened and the automatic tabs — never one that is a pane on the desk
// (CFG-1373), nor one that only came by itself while a chat widget holds it (CFG-1455: it is there, not here)
// CFG-1720 (Q-HOME-DRAG "Home moves freely"): Home drags like any session — while a chat widget holds it, it is not in this row
function mainTabsDrawn(tl = tabList()) {
  const coord = S.coordinator;
  return [...(homeAway() ? [] : [coord]), ...tl.tabs.filter((t) => t !== coord && (!isPersonaTab(t) || byId(PChat.personaOf(t))) && !Dock.isDock(t) && !Dock.isLegacy(t) && !Dock.isDoc(t)
    && !Pad.isTab(t) && !OfficeDocs.isTab(t) && !paneOfTab(t) && !(!tabs.includes(t) && chatwOf(t)))];
}
// chat | console: a switch of its own in the chat's row and in each chat widget's (Q-1455-B1, the user: "Switch per widget") — two
// chats, two consoles, or one of each side by side (CFG-1455); the chat's panes follow the chat's
const expertSeg = (place = "chat") => el("span", { class: "seg expert", "data-place": place,
  title: `Chat: the plain conversation. Console: everything the real console shows — in ${place === "chat" ? "this chat and its panes" : "this chat widget"}.` },
  ["chat", "console"].map((m) => el("button", { class: placeView(place) === m ? "on" : "", text: m, onclick: () => setView(place, m) })));
function setView(place, m) {   // one place's switch: its tabs drawn anew in that kind (a fresh fetch, "Loading …" until it is in)
  if (placeView(place) === m) return;
  conClose();   // the console's or the chat's settings popover (one popover, CFG-1324 / CFG-1357)
  if (isChatW(place)) {
    chatwSetView(place, m);
    const t = chatwRec(place).active;
    if (t && !isPersonaTab(t)) delete VIEWS[m][t];
    renderChatW(place);   // that widget alone (renderChatW)
    if (t) paneFetch(t);
    return;
  }
  expert = m === "console"; localStorage.setItem("aos.expert", expert ? "1" : "");
  for (const t of [activeTab, ...Object.values(S.panes || {}).map((r) => r && r.tab)]) if (t && !isPersonaTab(t)) delete VIEWS[m][t];
  render(); refreshTab();
  for (const r of Object.values(S.panes || {})) if (r && r.tab) paneFetch(r.tab);
}
// the settings gear beside a place's switch: the console's in its console view (CFG-1324), the chat's in its chat view (CFG-1357)
const viewGear = (place = "chat") => (placeView(place) === "console" ? conGear() : chatGear());
function tabBar() {   // the chat's tab row: the Coordinator first, then the hand-opened and the automatic tabs, "+", chat | console
  const coord = S.coordinator, tl = tabList(), list = mainTabsDrawn(tl);
  autoSig = AutoTabs.sig(tl);
  // UN-093: 3-letter short names, the full name in the tooltip; a clash between projects takes the initials of the parts
  // (the DEV 2026-12-07) — judged against every project AFOS shows, so a tab keeps its name whichever others are open. A desktop's
  // display alias (project-x → px) is what is shortened, so the short name never spells out what the alias hides.
  const sess = list.filter((t) => !isPersonaTab(t));
  const shorts = ChatHead.names([...S.items.projects.map((x) => x.name), ...sess.map(Machines.project)].map(aliased));   // a Z8 tab is named after its project; the chip says where (CFG-1321)
  return el("div", { class: "tabs" }, list.map((p) => {
    if (isPersonaTab(p)) {   // one of a persona's own chats (UN-060, UN-098, UN-117): her face, her name, the chat's number past
      // the first, and what it runs on — her brain, or on the fleet the lightweight Claude
      const who = byId(PChat.personaOf(p)), says = `${PChat.tabName(who.name, p)} · ${PChat.brainText(who.own_brain, brainLabel(who))}`;
      return el("div", { class: "tab persona-tab" + (p === activeTab ? " on" : ""), "data-tab": p, title: says,
        onclick: () => tabClick(p) }, el("span", { class: "dot " + tabDotOf(p) }), el("img", { class: "pf", src: art(PChat.personaOf(p)), alt: "" }),
        el("span", { text: says }),
        el("button", { class: "x", text: "×", title: "close tab", onclick: (e) => { e.stopPropagation(); closeTab(p); } }));
    }
    // a session on another machine is keyed project@machine (CFG-1321): named after its project, its chip says where it runs
    const base = Machines.project(p), lv = liveOf(p), pr = S.items.projects.find((x) => x.name === base), auto = tl.auto[p];
    const chip = Machines.chip(p, FS), off = Machines.down(p, FS);   // the chip on EVERY session (Q-1321-1); grey while its machine is silent (Q-1321-3)
    // a session the desk has not loaded yet (the fleet state polls every 5 s, the desk every 60): its dot from the fleet state
    const fsLive = !lv && FS?.sessions?.[p]?.live ? FS.sessions[p] : null;
    const dot = tabDotOf(p);
    const stale = Probe.label(p, FS, lv);   // CFG-1766: kept from the last good list — "status unknown — probe slow (…)" leads its hover
    const title = (stale ? stale + "\n" : "") + liveWhy(p, lv || fsLive) + (lv ? `${p} · ${lv.status} · ${lv.context} %` : fsLive ? `${p} · ${fsLive.state}` : `${p} · not running`) +
      (chip ? ` · on ${chip.label}` : "") + (off ? ` — ${Machines.sinceText(off)}` : "") +
      (auto?.linger ? ` — this tab came by itself; nothing is going there any more, so it goes by itself shortly (CFG-1391)`
        : auto ? ` — this tab came by itself: ${AutoTabs.why(auto)}; close it and it stays away until ${base}'s next session or a new job` : "");
    const mchip = chip ? el("span", { class: "mchip", "data-machine": chip.id, text: chip.label, title: `runs on ${chip.label}` }) : null;
    if (mchip) mchip.style.setProperty("--mh", chip.hue);
    // beside the name (CFG-1259, CFG-1269; night-ui.js): ↻▾ the loop control, ☾ under care, the parked-decisions badge, the
    // CRI context ring — filled again on every /api/fleet-state change without redrawing the desk
    return el("div", { class: "tab" + (p === activeTab ? " on" : "") + (off ? " unreach" : "") + (stale ? " stale" : ""), "data-tab": p, "data-auto": auto ? "1" : null,
      "data-machine": chip ? chip.id : null, title, onclick: () => tabClick(p) }, el("span", { class: "dot " + dot }),
      // no "<persona> · " on the Coordinator's tab (UN-093: the persona widget shows who is active); the project's static icon,
      // never its animated GIF (CFG-1392, the DEV 2026-12-09: "the tab buttons on the chat dont need a downscaled versino of
      // their animated gifs, they can use the non animated icon"). The Coordinator's tab, the one without ×, is titled Home
      // (CFG-1407, the DEV 2026-12-09: "it should be titled HOME in that case", "not in capitals though"); its tooltip still
      // names the session
      pr ? el("img", { src: art(pr.id), alt: "" }) : null, el("span", { class: "tname", text: p === coord ? "Home" : shorts[aliased(base)] || base }), mchip,
      tabMarks(p),   // the same marks on a chat widget's session tab (CFG-1494, chatw-ui.js chatwTab)
      // the × ends a live session after the question, red and blinking while it shuts down (CFG-1451, closeTab); a project without a session: the tab alone goes
      p === coord ? null : el("button", { class: "x" + (lv || fsLive ? (tabEnding(p) ? " ending" : "") : ""), text: "×",
        title: lv || fsLive ? EndTab.xTitle(tabEnding(p), tabRestarting(p)) : xTitleJobs(p), onclick: (e) => { e.stopPropagation(); closeTab(p); } }));
  }),
  // the docked browser's websites (CFG-1328, CFG-1401): one button per website AFOS opened — a docked window each — the rest
  // under "+N ▾" (dock-ui.js dockFit);
  // the docked LibreOffice documents (CFG-1348, office-ui.js); the mails and conversations opened from People (CFG-1347, msgs-ui.js)
  dockButtons("chat"), officeButtons("chat"), odocButtons("chat"), padButtons("chat"), msgButtons(), viewerButtons("chat"),   // the Z8 browser's tabs (CFG-1302 S3, viewer-ui.js) — none here while a browser widget carries them (CFG-1678); the chat's own websites, documents (the embedded office's, CFG-1507 C3) and scratchpads (CFG-1214); a chat widget carries its own (CFG-1449, CFG-1469)
  // "+" right of the last tab (UN-090, CFG-1219): a new tab — a website, a project's session; person or mixed chat and a NEW
  // scratchpad still placeholders (chathead-ui.js) — a scratchpad opens from a session's text file (CFG-1214 slice 1, pad-ui.js)
  el("button", { class: "tab tab-add", text: "+", title: "a new tab", onclick: (e) => { e.stopPropagation(); newTabMenu(e.currentTarget); } }),
  expertSeg("chat"),
  // the console's gear (CFG-1324, Q-1324-WHERE): its text size, colours and background, here and under Settings › Console; in the
  // chat view the chat's gear (CFG-1357): its look, here and under Settings › Chat
  viewGear("chat"));
}
function renderAutoTabs() {   // on every fleet-state poll (night-ui.js loadFS): the tab row in place when the automatic tabs changed
  if (!S) return;
  let save = false;
  const pruned = AutoTabs.prune(closed, FS, S.coordinator);   // a closed tab's project is back: its memory is spent
  if (Object.keys(pruned).length !== Object.keys(closed).length) { closed = pruned; save = true; }
  // CFG-1391: the tabs whose project has had nothing going for the grace close by themselves — never the one he is on, never one
  // holding his unsent words or chips; nothing is remembered as closed (a session that comes back brings its tab back)
  const sw = AutoTabs.sweep({ tabs, fs: FS, coordinator: S.coordinator, seen: tabSeen, now: Date.now(), grace: AutoTabs.GRACE_MS,
    active: activeTab, keep: AutoTabs.keeps(tabs, drafts, typeof ATT === "undefined" ? {} : ATT) });
  tabSeen = sw.seen; tabLinger = sw.linger;
  if (sw.close.length) { tabs = tabs.filter((t) => !sw.close.includes(t)); save = true; }
  if (save) saveTabs();
  if (AutoTabs.sig(tabList()) === autoSig) return;
  const old = document.querySelector(".area.chat .tabs");
  if (old) { old.replaceWith(tabBar()); requestAnimationFrame(dockFit); acTickSync(); }
}
let personaPoll = 0;
async function refreshTab() {
  const p = activeTab;
  if (!p) return;   // CFG-1720: the main chat without a tab (Home moved into a chat widget, nothing left here)
  if (Dock.isDock(p) || Dock.isDoc(p) || Msgs.isTab(p) || Viewer.isViewer(p) || Pad.isTab(p) || OfficeDocs.isTab(p)) return;   // no transcript: the window is the page (CFG-1328, CFG-1348), the message comes from the store (CFG-1347), the file is the scratchpad's (CFG-1214), the editor's frame is the document's (CFG-1507 C3)
  if (isPersonaTab(p)) {   // the chat, her brain, LM Studio's state while Gemma comes up, a work-AI warning
    const r = await fetch("/api/persona-chat/" + encodeURIComponent(PChat.chatOf(p)));
    if (!r.ok) return;
    const v = await r.json(), was = views[p]?.pending;
    views[p] = v;   // a persona's chat has one kind of view
    const log = $("#chat-log");
    if (log && p === activeTab) fillLog(log);
    if (!!was !== !!v.pending) pollRender();   // the tab's dot
    clearTimeout(personaPoll);
    if (v.pending) personaPoll = setTimeout(() => { if (activeTab === p) refreshTab(); }, 1500);   // the answer is on its way
    return;
  }
  const r = await fetch("/api/session/" + encodeURIComponent(p) + (expert ? "?view=console" : ""));
  if (!r.ok) return;
  const v = await r.json();
  if ((v.view === "console") !== expert) return;   // a reply from before the switch
  keepView(p, v);
  queueFresh(p, v);   // the queue follows the view just fetched; an entry it never shows turns "not confirmed" (CFG-1442)
  const log = $("#chat-log");
  if (log && p === activeTab) fillLog(log);
  else renderQueues(p);
}
function personaLog(p, v, log) {   // a persona's own chat: the lines, the answers, the shell's notes; a warning stays on top
  const face = art(PChat.personaOf(p)), kids = [];
  if (v.warning) kids.push(el("div", { class: "azwarn", role: "alert", text: "⚠ " + v.warning }));
  // an empty lightweight chat (UN-117) says once what it is: Claude with her character, no tools, a session for work
  if (v.light && !v.messages.some((m) => m.role !== "note")) kids.push(el("div", { class: "sys pintro", text: PChat.intro(v.name) }));
  kids.push(...chatMsgs(log, p, v.messages, (m) => personaMsg(m, face, pkey(PChat.personaOf(p))), face));   // kept while unchanged (CFG-1371)
  if (v.pending) {
    // waiting for the GPU, loading Gemma (Q-1234-START): her engine's word; else she thinks — the indicator's dots (CFG-1717, busy-ui.js)
    const st = v.status && v.status.state !== "ready" ? v.status.detail : "";
    if (st) kids.push(el("div", { class: "msg ai working status" }, el("img", { src: face, alt: "" }), el("div", { class: "tx", text: st })));
  } else if (v.status && v.status.state !== "ready" && v.status.detail) {
    // his engine's word when it is not ready: LM Studio unreachable or in error, the Z8 not set up / freed for another job / a
    // refused key (CFG-1297, aos/endpoint.py) — plain, in his tab, before the next line is typed
    kids.push(el("div", { class: "sys bstatus", "data-state": v.status.state, text: v.status.detail }));
  }
  return kids;
}
// CFG-1342: a chat entry of a role or kind this page does not know (a server newer than the page sent it) is drawn as
// nothing, and a known one without text as an empty line — never "undefined" (an old page printed that for every new entry)
const msgText = (m) => (typeof m?.text === "string" ? m.text : "");
function personaMsg(m, face, pc) {   // one entry of a persona's own chat, or null; pc: her key, her replies' colours (CFG-1396)
  if (m.role === "user") return userMsg(msgText(m), m.files);   // its attachments as chips (CFG-1265)
  if (m.role === "assistant") return el("div", { class: "msg ai", "data-pc": pc }, el("img", { src: face, alt: "" }), el("div", { class: "tx" }, inline(msgText(m)),
    m.suggest ? suggestButton(m.suggest) : null,
    ...pplxSources(m.sources)));   // CFG-1300 (Q-PPLX-SOURCES): Perplexity's sources as numbered links under her answer
  if (m.role === "answers") return answersMsg(m);   // an answered round, as in a session's chat (CFG-1322)
  if (m.role === "note") return el("div", { class: "sys", text: msgText(m) });   // the shell's notes
  return null;
}
// CFG-1456 (the user 2026-12-11: "the chat mesages should show not the project icon but the persona icon"; 2026-12-12: "it should be
// the persona in all session chats"): a session's reply wears the face of the persona that wrote it — the server names her per
// reply (aos/transcript.py conversation) — else the face of the one answering in that session now (the fleet state's), else the
// Coordinator's; in every session's chat, the Coordinator's as any other
const sessionFace = (p) => art(FS?.sessions?.[p]?.persona || COORD);
const replyFace = (m, face) => (typeof m?.persona === "string" && m.persona.startsWith("persona:") ? art(m.persona) : face);
function sessionMsg(m, face, workOpen) {   // one entry of a session's chat view, or null
  if (m.role === "user") return userMsg(msgText(m));   // a line with "[attached: `p`, …]" shows its words and a chip per file (CFG-1265)
  if (m.role === "answers") return answersMsg(m);   // an answered round, where it happened (CFG-1322)
  if (m.role !== "assistant") return null;
  // a reply that opens with a persona's bold name ("**Companion** — …") is hers: her colours (CFG-1396, pcolours.js)
  return el("div", { class: "msg ai" + (m.working ? " working" : ""), "data-pc": PColours.speaker(msgText(m), S.chat_colours), "data-who": m.persona || null },
    el("img", { src: replyFace(m, face), alt: "" }), el("div", { class: "tx" }, rich(msgText(m))), m.working ? workOpen() : null);
}
// one entry of the console view as Claude Code's normal view draws it (CFG-1380, static/conview.js) — ● ⎿ ❯, the output's
// colours, the fold, an Update's numbered diff, the collapsed reads and searches, CFG-1369's labelled notices — or null for a
// kind this page does not know
function consoleLine(m) { return ConView.line(m, el); }
// Her suggestion when work is ordered (UN-108: "suggests starting a session when work is ordered or things get complicated"):
// one button under her answer — start that project's session, or open its tab while it runs. The click is the user's;
// nothing of her chat is typed into the session (UN-108), which can read her history itself.
function suggestButton(proj) {
  const live = !!liveOf(proj);
  return el("div", { class: "psuggest" }, el("button", { class: "soft", "data-suggest": proj, text: PChat.suggestLabel(proj, live),
    onclick: async () => {
      openTab(proj);
      if (live) return;
      const r = await api(`/api/session/${encodeURIComponent(proj)}/start`);
      toast(r.ok ? `Starting ${proj} — it opens in a console tab too` : `${proj} could not be started`);
      setTimeout(refreshTab, 8000);
    } }));
}
// CFG-1300 (Q-PPLX-SOURCES, the DEV: the [1] markers stay in the text; under the answer a numbered list "title — site", clickable):
// Perplexity's sources, stored on the entry (entry.sources), as an <ol> under her answer — each a link in a new tab (noopener),
// numbered as cited; only http(s) URLs (Pplx.sourceItems drops anything else).
function pplxSources(sources) {
  const items = Pplx.sourceItems(sources);
  if (!items.length) return [];
  return [el("ol", { class: "pplx-sources" }, ...items.map((s) => el("li", { value: s.n },
    el("a", { href: s.url, target: "_blank", rel: "noopener", title: s.url, text: Pplx.lineOf(s) }))))];
}
function inline(text) {   // **bold** and `code`, everything else as plain text
  return text.split(/(\*\*[^*]+\*\*|`[^`]+`)/g).filter(Boolean).map((s) =>
    s.startsWith("**") ? el("b", { text: s.slice(2, -2) }) : s.startsWith("`") ? el("code", { text: s.slice(1, -1) }) : s);
}
// A message's text with its markdown tables drawn as tables (CFG-1243, the DEV: "tables dont render nicely in the agenticos
// chat. neiuther console view nor chat view."); cells keep **bold** and `code`; wide tables scroll inside their box.
function rich(text) {
  return MdTable.blocks(text).map((b) => {
    if (b.kind === "text") return inline(b.text);
    const cell = (tag, s, i) => el(tag, { style: b.align[i] ? { textAlign: b.align[i] } : null }, inline(s));
    return el("div", { class: "mdt-wrap" }, el("table", { class: "mdt" },
      el("thead", {}, el("tr", {}, b.head.map((s, i) => cell("th", s, i)))),
      el("tbody", {}, b.rows.map((r) => el("tr", {}, r.map((s, i) => cell("td", s, i)))))));
  }).flat();
}
function fillLog(log) {
  // A full render() builds a fresh, detached log: it takes the old log's position (at the end → stays at the end) and
  // scrolls once it is on the page (the DEV 2026-12-03: "chat window currently doesnt scroll to end automatically").
  // With no log on the page (render() emptied the columns), the place render() saved for this tab (CFG-1323).
  const ref = log.isConnected ? log : $("#chat-log"), saved = !ref && CHAT_POS?.tab === activeTab ? CHAT_POS : null;
  const top = ref ? ref.scrollTop : saved ? saved.top : 0;
  const p = activeTab, v = viewIn(p, placeView("chat")), stick = ref ? ref.scrollHeight - ref.scrollTop - ref.clientHeight < 80 : saved ? saved.stick : true;
  // the first line he reads, put back to the pixel after the update (CFG-1323 reopened) — on the page, or as render() found it;
  // a log of another tab (ref is the old one, render() not yet run) has nothing of his to keep
  const anchor = stick ? null : ref ? (ref.dataset.tab === p ? readerAt(ref) : null) : saved ? saved.anchor : null;
  Quiet.attr(log, "data-tab", p);   // whose log this is: a redraw after a tab switch must not carry the old tab's place over
  chatLook(log, isPersonaTab(p) || placeView("chat") !== "console");   // the chat view's look from this device's settings (CFG-1357)
  const face = sessionFace(p), kids = [];   // the persona answering there (CFG-1456), never the project's face
  // CFG-1366: a sent line leaves the queue above the input box once the transcript shows it (sendq.js); CFG-1379: an unknown one takes the driver's late verdict
  if (v && SENDQ[p]) SENDQ[p] = SendQ.settle(SendQ.confirm(SENDQ[p], (v.messages || []).filter(isUser).map(msgText)), v.sends);   // chat or console view
  // the question is gone (answered here or elsewhere, closed, timed out, the session moved on): the draft with it — his unsent
  // text goes to the input box first (CFG-1365 for a failed send; CFG-1746 for any typed text, qRescue)
  if (v && !v.dialog && qDraft[p]) { const st = qDraft[p]; delete qDraft[p]; qRescue(p, st); }
  if (!v) kids.push(el("div", { class: "sys", text: "Loading " + (isPersonaTab(p) ? byId(PChat.personaOf(p))?.name || p : p) + " …" }));
  else if (isPersonaTab(p)) kids.push(...personaLog(p, v, log));
  else if (!v.live) kids.push(startRow(p));   // "Start it", with a ▾ for the machine when there are several (CFG-1321 Q-1321-6)
  else if (v.confidential) kids.push(el("div", { class: "sys", text: `${Machines.project(p)} is confidential: status only — ${v.live.status}, ${v.live.context} % context. Its content stays in its own console${Machines.where(p, FS)}.` }));
  else if (v.view === "console") {
    // its text size, colours and background from the user's console settings (CFG-1324, conprefs-ui.js); by default the
    // input box's size and the theme. An Edit / Write shows as a coloured diff and the line at the bottom is the real
    // statusline's — project, model, context bar with the exact tokens, the account's weekly use, the 5-h window (CFG-1271,
    // constatus-ui.js); without the server's numbers, the list's project, state and context percentage
    kids.push(consoleBox(log, p, v, !stick));
  } else {
    // "Working…" gets a small open icon for the current work step as a 4:3 console excerpt (UN-088): not built yet (CFG-1216)
    const workOpen = () => nyi("work-excerpt", { class: "wopen" });
    // every entry kept while unchanged (CFG-1371, chatMsgs) — what he sent from here to another session's round too
    // while it works, the log ends in the working indicator (CFG-1717, busy-ui.js — below), no longer a "working" reply of its own
    const sent = (sentAnswers[p] || []).map((a, i) => [`sent:${a.id ?? i}`, JSON.stringify(a), () => answersMsg(a, a.project)]);
    const msgs = chatMsgs(log, p, v.messages, (m) => sessionMsg(m, face, workOpen), face, sent);
    kids.push(...(stick ? msgs : keepOld(log, msgs)));   // reading further up: what left the window stays (CFG-1323)
  }
  // CFG-1321: a session that cannot be typed into from here — its machine has not answered (Q-1321-3), or it runs outside tmux
  // there (Q-1321-7) — says so under its log, and its input box is off (inputState)
  const ro = v && !isPersonaTab(p) ? Machines.readonly(v, FS) : null;
  if (ro) kids.push(el("div", { class: "sys ro", text: ro }));
  // CFG-1766: the session list did not answer — this session is the last one AFOS saw, its status not known now
  const stale = v && v.live && !isPersonaTab(p) ? Probe.label(p, FS, v.live) : null;
  if (stale) kids.push(el("div", { class: "sys stale", text: stale }));
  inputState(p, ro);
  for (const n of notes[p] || []) kids.push(el("div", { class: "sys", text: n }));
  // a session shown twice (CFG-1455, experimental): its card in one copy only — the one he worked in last (the user: "questions go to
  // the secondary mirror even when the primary is focused"); the other copy says where it is
  const qhome = v && v.dialog ? qHomeOf(p) : null;
  if (v && v.dialog) kids.push(!qhome || qhome === "chat" ? questionCard(p, v.dialog) : qElsewhere(p, qhome));
  // CFG-1717: while the session runs a turn (a persona thinks), the chat's last line — the same node every time; the console's is in its box
  if (v && v.view !== "console") {
    const bn = busyNode(log, p, v);
    kids.push(bn, bn && bn.classList.contains("busy-dots") ? denyNode(log, p, v, "busy-deny") : null);   // CFG-1768: the auto-mode refusal under the dots
  }
  // the question card is the same element as before (askCard): a cursor in its text field, and the field's selection, stay
  const ae = document.activeElement, inCard = ae && ae.closest && ae.closest(".qcard.ask") && kids.includes(ae.closest(".qcard.ask"));
  const sel = inCard && ae.tagName === "TEXTAREA" ? [ae.selectionStart, ae.selectionEnd] : null;
  syncChildren(log, kids);   // what stays (the console box, the question card) is never taken off the page (CFG-1368)
  if (inCard) { ae.focus({ preventScroll: true }); if (sel) ae.setSelectionRange(sel[0], sel[1]); }
  renderSendQ();   // CFG-1366: the queue above the input box follows the transcript
  const place = () => {
    log.scrollTop = stick ? log.scrollHeight : top;
    if (!stick) readerBack(log, anchor);   // the line he reads, to the pixel (CFG-1323)
    const card = log.querySelector(".qcard");   // the tab was just opened: straight to the card (Q-1283-SIGNAL)
    if (v && scrollToCard === p) { scrollToCard = null; if (card) log.scrollTop += card.getBoundingClientRect().top - log.getBoundingClientRect().top - 6; }
  };
  if (log.isConnected) place(); else requestAnimationFrame(place);
}
// CFG-1321 (Q-1321-6, the DEV: a ▾ offering WSL or Z8, default WSL until the move flips it): "Start it on WSL ▾" — the ▾ lists the
// other machines; a tab of another machine starts there. Single-machine mode: the plain button as before.
// CFG-1623: the panes and chat widgets draw it too (panes-ui.js fillPaneLog) — after a start, every place showing the tab is refreshed;
// a start still coming up at the server's wait says so (r.note), a refusal says the script's reason (r.error)
function startRow(p) {
  const base = Machines.project(p), t = Machines.startTargets(p, FS);
  const again = () => { refreshTab(); if (typeof paneFetch === "function") paneFetch(p); };
  const go = async (mid) => {
    const r = await api(`/api/session/${encodeURIComponent(p)}/start`, mid ? { machine: mid } : {});
    if (r.ok === false) { toast(r.error || `${base} was not started`, 8000); return; }
    toast(r.note || `Starting ${base}${mid ? " on " + Machines.label(mid, FS) : ""} — it opens in a console tab too`, 8000); setTimeout(again, 8000);
  };
  // CFG-1530 (the owner 2026-12-14, P0): the same project on the Z8's local LLM — works with no Claude tokens left; tmux <project>-z8
  const goZ8 = async () => {
    const r = await api(`/api/session/${encodeURIComponent(p)}/start`, { model: "z8" });
    if (r.ok === false) { toast(r.error || `${base} was not started on the Z8 model`, 8000); return; }
    toast(r.note || `Starting ${base} on the Z8 model`, 8000); setTimeout(again, 8000);
  };
  const z8 = el("button", { class: "soft", "data-start": "z8-model", text: "on the Z8 model (local)", title: `start ${base} on the Z8's local LLM (no Claude tokens)`, onclick: goZ8 });
  if (!t) return el("div", { class: "sys" }, `${p} has no live session.`, el("button", { class: "soft", text: "Start it", onclick: () => go(null) }), z8);
  const pick = el("div", { class: "startpick", hidden: true }, t.others.map((m) => el("button", { class: "soft", "data-machine": m.id, text: `on ${m.label}`,
    disabled: m.up === false, title: m.up === false ? `${m.label} has not answered` : `start ${base} on ${m.label}`, onclick: () => go(m.id) })).concat([z8]));
  return el("div", { class: "sys" }, `${base} has no live session${Machines.where(p, FS)}.`,
    el("span", { class: "startsplit" }, el("button", { class: "soft", "data-start": t.def, text: `Start it on ${t.label}`, onclick: () => go(t.def) }),
      el("button", { class: "soft startmore", text: "▾", title: "start it on another machine", onclick: () => { pick.hidden = !pick.hidden; } })), pick);
}
// the input box under a session's log is off with the reason as its placeholder while the session cannot be typed into
// from here (CFG-1321); back on, with its own placeholder, when it can
function inputState(p, ro) {
  const inp = $("#chat-in");
  if (!inp || activeTab !== p) return;
  // every value set only when it differs: refreshTab calls this every 4 s (CFG-1392)
  Quiet.attr(inp, "disabled", !!ro); Quiet.attr(inp, "title", ro || null);
  if (ro) { inp.dataset.ph ||= inp.placeholder; Quiet.attr(inp, "placeholder", ro); } else if (inp.dataset.ph) { inp.placeholder = inp.dataset.ph; delete inp.dataset.ph; }
  const send = inp.closest(".chatbar")?.querySelector("button.solid");
  if (send) Quiet.attr(send, "disabled", !!ro || !!MOVING[p]);   // also while a line moves into the queue (CFG-1442)
}
// CFG-1368 (the DEV 2026-12-08: "copy pasting from the console is quite difficult because focus and selection is taken away after
// a few seconds", "and duplicates occasionally"): the console box stays across polls and is updated in place, each entry keyed
// by its stable id (aos/transcript.py console_view) — an unchanged entry is never replaced, a changed one (a partial line now
// complete) is replaced where it stands, a new one appended, a key seen twice drawn once — so a selection in it survives
function consoleBox(log, p, v, keep = false) {   // keep: he reads away from the end — the lines that left the window stay (CFG-1323)
  let box = log.querySelector(":scope > .console");
  if (!box || box.dataset.tab !== p) box = el("div", { class: "console", "data-tab": p });
  conStyle(box);
  const have = new Map([...box.children].filter((c) => c.dataset.key).map((c) => [c.dataset.key, c])), used = new Set(), kids = [];
  v.messages.forEach((m, i) => {
    const key = m.id || `i${i}`, sig = JSON.stringify(m);
    if (used.has(key)) return;
    used.add(key);
    let n = have.get(key);
    if (!n || n._sig !== sig) {
      const fresh = consoleLine(m);   // null: a kind this page does not know
      if (!fresh) return;
      fresh.dataset.key = key; fresh._sig = sig;
      if (n) n.replaceWith(fresh);
      n = fresh;
    }
    kids.push(n);
  });
  // the status line in place, only what changed in it (CFG-1392: it was a new line on every 4-s refresh); it has no listeners
  const st = conStatusEl(v.statusline || { project: p, status: v.live.status, model: null, context: { pct: v.live.context }, week: null, five: null });
  const oldSt = box.querySelector(":scope > .cl.status");
  const cl = conLine(box, p, v);   // CFG-1717: Claude Code's working line, or the idle line, right above the status line (busy-ui.js)
  kids.push(cl, cl && cl.classList.contains("busy") ? denyNode(box, p, v, "cl autodeny") : null);   // CFG-1768: the auto-mode refusal under it
  kids.push(oldSt ? Quiet.morph(oldSt, st) : st);
  syncChildren(box, keep ? keepOld(box, kids) : kids);
  return box;
}
// CFG-1323 reopened (the user 2026-12-11: "also the console is jumping position a bit again when new text is appended, which is
// annoying when i scrol up to read sth"): the server sends a window of the transcript's tail (the chat's last 60 entries, the
// console's last 200), so every new line pushed the oldest out of the log — and what he read further up moved up with them. While
// he reads away from the end, the lines that left the window stay above (keepOld), and the first line he sees is put back to the
// pixel where it was (readerAt before an update, readerBack after: a line above that changed its height, a full redraw); at the
// end the log follows the end as before and the old lines go.
const logRows = (log) => [...log.querySelectorAll(":scope > [data-key], :scope > .console > [data-key]")];
function readerAt(log) {   // the first line he sees: the node, its key, how far below the log's top edge it starts
  if (!log || !log.isConnected) return null;
  const top = log.getBoundingClientRect().top, n = logRows(log).find((x) => x.getBoundingClientRect().bottom > top + 1);
  return n ? { node: n, key: n.dataset.key, off: n.getBoundingClientRect().top - top } : null;
}
function readerBack(log, a) {   // that line where it was, to the pixel — the same node, or the one now drawn under its key
  if (!a || !log.isConnected) return;
  const n = a.node.isConnected && log.contains(a.node) ? a.node : logRows(log).find((x) => x.dataset.key === a.key);
  if (!n) return;
  const d = n.getBoundingClientRect().top - log.getBoundingClientRect().top - a.off;
  if (Math.abs(d) >= 0.5) log.scrollTop += d;
}
function keepOld(parent, kids) {   // kids, with the keyed lines that left the server's window kept above the first one still in it
  const at = kids.find((k) => k && k.parentNode === parent && k.dataset?.key);
  if (!at) return kids;
  const old = [...parent.children], i = old.indexOf(at), want = new Set(kids);
  return i > 0 ? [...old.slice(0, i).filter((c) => c.dataset.key && !want.has(c)), ...kids] : kids;
}
function syncChildren(parent, kids) {   // parent's children become kids, in order, moving or removing only what differs
  kids = kids.filter(Boolean);
  const want = new Set(kids);
  for (const c of [...parent.childNodes]) if (!want.has(c)) c.remove();
  kids.forEach((k, i) => { if (parent.childNodes[i] !== k) parent.insertBefore(k, parent.childNodes[i] || null); });
}
// CFG-1371 (the CFG-1365 builder: the chat VIEW still redrew fully, so a selection there still broke): the chat view as the
// console (CFG-1368) — each entry keyed by its stable id (aos/transcript.py conversation), or where it has none (a persona's
// own chat, an older server) by its role, its time and how often that pair came before; an unchanged entry keeps its node, a
// changed one (a reply still being written) is replaced where it stands, a new one appended, a key seen twice drawn once — so
// a selection in the chat log, in a pane's log or in a persona's chat survives the next refresh
function msgKeys(list) {
  const n = {};
  return list.map((m) => {
    if (m.id != null && m.id !== "") return `${m.role}:${m.id}`;
    const k = `${m.role}@${m.ts ?? ""}`;
    n[k] = (n[k] || 0) + 1;
    return `${k}#${n[k]}`;
  });
}
function keyedKids(parent, p, entries) {   // entries: [key, sig, make] → nodes; an unchanged entry's is the one it had in parent
  const have = new Map(), used = new Set(), out = [];
  for (const c of parent ? parent.children : []) if (c._key && c._tab === p) have.set(c._key, c);
  for (const [key, sig, make] of entries) {
    if (used.has(key)) continue;
    used.add(key);
    let n = have.get(key);
    if (!n || n._sig !== sig) {
      n = make();   // null: an entry this view does not draw
      if (!n) continue;
      Object.assign(n, { _key: key, _sig: sig, _tab: p });
      n.dataset.key = key;
    }
    out.push(n);
  }
  return out;
}
function chatMsgs(parent, p, list, make, face, extra = []) {   // a chat's entries (make: sessionMsg / personaMsg), then extra entries
  const keys = msgKeys(list);
  return keyedKids(parent, p, [...list.map((m, i) => [keys[i], face + JSON.stringify(m), () => make(m)]), ...extra]);
}
// CFG-1322 (the DEV: "answers should be shown in summary in the chat after answering"): one compact entry — the title, then per
// question its header (or its text, cut) → the picks and his text, 'no answer' for a skipped one, 'declined' / 'chatted
// instead'; a denied tool is its title alone. In the tab he answered from (another session's pinned card) the same entry,
// titled with the project (QSum.title); a confidential session's carries no content.
const sentAnswers = {};   // per tab: the summaries of rounds answered from here for OTHER sessions (CFG-1329's pinned card)
function answersMsg(m, project) {
  return el("div", { class: "msg ans", "data-outcome": m.outcome || "answered", ...(m.id ? { "data-qid": m.id } : {}) },
    el("div", { class: "ans-title", text: QSum.title(m, project) }),
    QSum.lines(m).map((l) => el("div", { class: "ans-line" }, el("span", { class: "ans-q", title: l.q, text: l.q }), el("span", { class: "ans-a" + (l.muted ? " muted" : ""), text: l.a }))),
    m.line ? el("div", { class: "ans-line" }, el("span", { class: "ans-q", text: "your line" }), el("span", { class: "ans-a", text: m.line })) : null);
}
let scrollToCard = null;   // the project whose tab was just opened, until its log was placed once
let CHAT_POS = null;       // the log's place as render() found it before rebuilding: { tab, top, stick } (CFG-1323)
const qDraft = {};         // per project: the round's card and its half-given answers, kept across the 4-s refresh (CFG-1283)
// A session waiting at an AskUserQuestion or a dialog: its question, its options, the user's pick answers it (UN-052).
function questionCard(p, d) {
  const answer = async (picks, text, expect) => {   // expect (CFG-1768 F4): the dialog the card was drawn from — another one on the screen is never pressed
    const r = await api(`/api/session/${encodeURIComponent(p)}/answer`, { picks, text, ...(expect ? { expect } : {}) });
    toast(r.ok ? "Answered" : r.why === "changed" ? "Not pressed — the dialog on its screen is not the one this card showed; look at its console"
      : r.why === "stale" ? "Not pressed — this page is older than AFOS; reload it, then pick again"
      : "Not answered — the question changed or is gone; look at its console");
    if (r.ok) pinAnswered(p, null);   // answered from any tab: the pinned card moves on (CFG-1329, qpin-ui.js)
    setTimeout(refreshTab, 2000);
  };
  if (d.kind === "ask") return askCard(p, d);   // the whole round, held by the session's hook for AFOS: the answer goes into its slot (CFG-1395)
  if (d.kind === "permission") return permissionCard(p, d);   // a tool permission request held by afd-permission.sh (CFG-1542 S4)
  if (d.kind === "auto-deny") return autoDenyCard(p, d, answer);   // CFG-1768: the approval prompt for a call auto mode blocked, read from the screen
  if (d.kind === "ask-console") return consoleAskCard(p, d);   // CFG-1503: no hook holds it — Claude Code's own picker is up in the console
  if (d.kind === "confidential") return el("div", { class: "qcard" }, el("b", { text: `${p} waits for you at its console.` }), el("div", { class: "w", text: "Confidential: the question stays there." }));
  if (d.kind === "console-only") return el("div", { class: "qcard" }, el("b", { text: `${p} waits at a question this view cannot read.` }), el("div", { class: "w", text: "Answer it in its console." }));
  const head = el("div", { class: "qhead" }, el("b", { text: d.question || d.label }));
  if (d.kind === "ask-multi") {
    const boxes = d.options.map((o) => el("input", { type: "checkbox", checked: !!o.checked, "data-n": o.n }));
    return el("div", { class: "qcard" }, head, d.options.map((o, i) => el("label", { class: "qopt" }, boxes[i], o.text)),
      el("button", { class: "solid", text: "Send", onclick: () => answer(boxes.filter((b) => b.checked).map((b) => +b.dataset.n)) }));
  }
  const other = el("input", { placeholder: "Or answer in your own words", onkeydown: (e) => { if (e.key === "Enter" && other.value.trim()) answer([], other.value.trim()); } });
  return el("div", { class: "qcard" }, head, el("div", { class: "qbtns" }, d.options.map((o) => el("button", { class: "soft", text: o.text, onclick: () => answer([o.n]) }))),
    d.kind === "ask-single" ? other : null);
}
// A tool PERMISSION request ("Do you want to proceed?") held by the session's PermissionRequest hook for AFOS (CFG-1542 S4; the
// permission part of CFG-1523). The card shows the tool, the command or file, the description and Claude Code's reason when it
// sends one (the owner, Q-1542-1), then Allow once / Deny — a Deny may carry words that reach the session as the reason — and "Always
// allow …" only when Claude Code itself offered it (its permission_suggestions, in words). The answer goes into the hook's slot
// as data; the session's own console dialog is drawn alongside, so a request answered there reads `changed` here. The card is
// built once per request and put back on every refresh, so typed words survive.
const permDraft = {};
function permissionCard(p, d) {
  const had = permDraft[p];
  if (had && had.id === d.id && had.card) return had.card;
  const st = { id: d.id, card: null, busy: false, done: null };
  permDraft[p] = st;
  const err = el("div", { class: "qerr", hidden: true });
  const words = el("textarea", { class: "qother", rows: "1", placeholder: "why not, or what to do instead (optional — goes to the session with a Deny)",
    oninput: () => { words.style.height = "auto"; words.style.height = (words.scrollHeight + words.offsetHeight - words.clientHeight) + "px"; } });
  const allow = el("button", { class: "solid qsend", text: "Allow once", title: "this one call runs; the next asks again" });
  const deny = el("button", { class: "soft qdecline", text: "Deny", title: "the call is not run; the session is told, with your words if you wrote any" });
  const always = d.always ? el("button", { class: "soft", text: `Always allow: ${d.always}`, title: "exactly what Claude Code itself offers for this request (its own 'always allow' option)" }) : null;
  const update = () => { for (const b of [allow, deny, always]) if (b) b.disabled = st.busy || !!st.done; };
  const go = async (permission, outcome) => {
    st.busy = true; err.hidden = true; update(); allow.textContent = "Sending…";
    const r = await api(`/api/session/${encodeURIComponent(p)}/answer`, { id: d.id, permission });
    const wait = QSum.waiting(r);   // CFG-1814: sent, the live hook takes it at its next check — not an error
    if (r.ok || wait) {
      st.done = outcome; allow.textContent = wait ? wait.label : outcome === "allowed" ? "Allowed" : "Denied"; update();
      if (wait) { err.textContent = wait.note; err.classList.add("qwait"); err.hidden = false; }
      toast(wait ? wait.note : outcome === "allowed" ? "Allowed" : "Denied");
      pinAnswered(p, d.id); setTimeout(refreshTab, 2000); return;
    }
    st.busy = false; allow.textContent = "Allow once"; update();
    err.textContent = r.why === "changed" ? "Not sent: this request was answered in the session's console or has ended."
      : `Not sent: ${r.error || "the session did not take it"}`;
    err.hidden = false;
    if (r.why === "changed") setTimeout(refreshTab, 500);
  };
  allow.onclick = () => go({ allow: true }, "allowed");
  if (always) always.onclick = () => go({ allow: true, always: true }, "allowed");
  deny.onclick = () => go({ deny: true, text: words.value.trim() }, "denied");
  st.card = el("div", { class: "qcard permission", "data-qid": d.id },
    el("div", { class: "qhead" }, el("b", { text: d.label || `${p} asks permission` }),
      el("span", { class: "w", text: `Claude Code asks "Do you want to proceed?"${d.mode ? ` · ${d.mode} mode` : ""}` })),
    el("div", { class: "qq" },
      el("div", { class: "qt" }, el("span", { class: "qh", text: d.tool || "?" }), d.description ? el("span", { class: "qtext", text: d.description }) : null),
      el("pre", { class: "qprev qwhat", text: d.what || "" }),
      d.reason ? el("div", { class: "w qreason", text: `Claude Code's reason: ${d.reason}` }) : null),
    words, err, el("div", { class: "qfoot" }, el("div", { class: "qalt" }, deny, always), allow));
  update();
  return st.card;
}
// CFG-1768 (the user 2026-12-25: "afos commands must be on same level as direct console commands"): Claude Code's approval prompt for a
// call its auto-mode classifier refused — read from the session's screen (aos/dialog.py parse_dialog, shown auto-deny; the shape is
// COMPOSED until a real capture: setup/tests/fixtures/cfg1768/README.md) and drawn like the permission card: the tool, the call, the
// classifier's reason, then the console's OWN options as buttons, their words from the screen. A click presses that option in the
// pane through the driver's answer-dialog (the screen path, a labelled last resort) — never a key the console does not offer.
function autoDenyCard(p, d, answer) {
  const buttons = [];
  let busy = false;
  const pick = async (n) => {
    if (busy) return;
    busy = true; for (const b of buttons) b.disabled = true;
    try { await answer([n], undefined, { shown: "auto-deny", tool: d.tool, what: d.what }); } finally { busy = false; for (const b of buttons) b.disabled = false; }   // F4: the card's own refusal goes with the click
  };
  const btn = (o, cls, title) => { const b = el("button", { class: cls, text: o.text, "data-n": o.n, title, onclick: () => pick(o.n) }); buttons.push(b); return b; };
  const opts = d.options || [], yes = opts.find((o) => /^yes$/i.test(o.text)), no = opts.find((o) => /^no\b/i.test(o.text)), rest = opts.filter((o) => o !== yes && o !== no);
  return el("div", { class: "qcard permission autodeny", "data-shown": "auto-deny" },
    el("div", { class: "qhead" }, el("b", { text: d.label || `${p}: auto mode blocked a call — Claude Code asks you` }),
      el("span", { class: "w", text: "Claude Code's auto-mode classifier refused this call during the turn; its console asks whether it may run now." })),
    el("div", { class: "qq" }, el("div", { class: "qt" }, el("span", { class: "qh", text: d.tool || "?" })),
      el("pre", { class: "qprev qwhat", text: d.what || "(the call could not be read from the screen)" }),
      el("div", { class: "w qreason", text: `Auto mode: ${d.reason || "no reason could be read from the screen"}` })),
    el("div", { class: "qfoot" }, el("div", { class: "qalt" }, no ? btn(no, "soft qdecline", "the call does not run; the session goes on without it") : null,
      ...rest.map((o) => btn(o, "soft", "exactly what the console offers"))),
      yes ? btn(yes, "solid qsend", "the refused call runs now, as if you had allowed it in the console") : null));
}
// CFG-1503 (the 2026-12-13 lockout: with the hook's slot gone, the card fell back to typing into a console that drew no picker and
// every answer and Decline was refused): a question no live hook holds is Claude Code's OWN picker in the session's console. The
// card shows it — every question, its options — read-only, with no Send, Decline or Chat: nothing offered here would ever be
// typed into the console (the owner: "AFOS answers through the question's data, never the console screen").
function consoleAskCard(p, d) {
  const n = (d.questions || []).length;
  return el("div", { class: "qcard ask-console", ...(d.id ? { "data-qid": d.id } : {}) },
    el("div", { class: "qhead" }, el("b", { text: n > 1 ? `${p} asks ${n} questions in its console` : `${p} asks in its console` })),
    (d.questions || []).map((q, i) => el("div", { class: "qq" },
      el("div", { class: "qt" }, n > 1 ? el("span", { class: "qn", text: `${i + 1}/${n}` }) : null, q.header ? el("span", { class: "qh", text: q.header }) : null),
      el("div", { class: "qtext", text: q.question }),
      el("ol", { class: "qro" }, (q.options || []).map((o) => el("li", { text: o.label }))))),
    el("div", { class: "w", text: "This question is in the session's own console (not held for AFOS): answer it there." }));
}
// A whole AskUserQuestion round, held by the session's hook for AFOS (CFG-1395; before that read from the transcript, CFG-1283,
// UN-052 — the DEV: "i keep getting messwages in the afos chat saying the question cannot be asked in the chat"). Every question is its own block — its header, its text, each
// option with its description under the label (Q-1283-DETAIL), a preview box beside the options while an option with one is
// hovered or selected, and a free-text field "or write your own answer…" that grows as you type (Q-1283-OTHER; text wins
// over a pick, as in the console: the server drops the pick of a single-select that has text) — and ONE Send at the end
// (Q-1283-LAYOUT), greyed until at least one question has a pick or text: a blank question goes to the session as Claude
// Code's own no answer (Q-1322-SKIP, the DEV: "Send what's answered"). At the bottom left, Claude Code's own two ways out of a
// round (Q-1322-DECLINE, the DEV: "Both, as in Claude Code"): "Decline" (Esc — the round dismissed, the session told he declined)
// and "Chat about this" (its last line — the round dismissed, his typed line goes to the session instead). The card is built
// once per round and put back on every refresh, so the hover, the picks and the cursor survive; a round with another id gets
// a fresh card. Answered from a tab that is not the asking session's (the pinned card, CFG-1329), that tab's chat gets the
// summary of what was sent, titled with the project (CFG-1322, answersMsg).
function askCard(p, d) {
  const had = qDraft[p];
  if (had && had.id === d.id && had.card) return had.card;
  if (had) qRescue(p, had);   // another round now: an answer to the last one that did not get through is not lost (CFG-1365)
  const st = { id: d.id, answers: d.questions.map(() => ({ picks: new Set(), text: "" })), card: null, busy: false, done: null, failed: false };
  qDraft[p] = st;
  const n = d.questions.length, answered = () => st.answers.filter((a) => a.picks.size || a.text.trim()).length;
  const send = el("button", { class: "solid qsend", text: "Send answers", disabled: true }), err = el("div", { class: "qerr", hidden: true });
  const decline = el("button", { class: "soft qdecline", text: "Decline", title: "as Esc in its console: the round is dismissed and the session is told you declined" });
  const chatBtn = el("button", { class: "soft qchatbtn", text: "Chat about this", title: "as its own last line: the round is dismissed and your line goes to the session instead" });
  const chatTa = el("textarea", { class: "qother qchat-ta", rows: "1", placeholder: "what do you want to say instead?",
    oninput: () => { st.chat = chatTa.value; chatTa.style.height = "auto"; chatTa.style.height = (chatTa.scrollHeight + chatTa.offsetHeight - chatTa.clientHeight) + "px"; chatSend.disabled = st.busy || !chatTa.value.trim(); },   // st.chat: rescued with the fields if the card goes (CFG-1746)
    onkeydown: (e) => { if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); if (!chatSend.disabled) chatSend.click(); } } });
  const chatSend = el("button", { class: "solid", text: `Send to ${p}`, disabled: true }), chatCancel = el("button", { class: "soft", text: "Cancel" });
  const chat = el("div", { class: "qchat", hidden: true }, el("span", { class: "w", text: `the question is dismissed; your line goes to ${p}` }), chatTa, el("div", { class: "qchat-row" }, chatCancel, chatSend));
  const update = () => {
    const lab = QSum.sendLabel(n, answered());
    if (!st.busy && !st.done) { send.textContent = lab.text; send.disabled = lab.disabled; }
    for (const b of [decline, chatBtn]) b.disabled = st.busy || !!st.done;
    chatSend.disabled = st.busy || !!st.done || !chatTa.value.trim();
    blocks.forEach((b, i) => b.classList.toggle("texted", !!st.answers[i].text.trim() && !d.questions[i].multiSelect));
  };
  const submit = () => { if (!send.disabled) send.click(); };
  const blocks = d.questions.map((q, i) => askBlock(p, q, i, n, st.answers[i], update, submit));
  // one round trip for the three ways out; on success the card is done, the pinned card moves on, and a tab that is not the
  // asking session's keeps the summary of what went out
  const go = async (body, outcome, line) => {
    st.busy = true; err.hidden = true; update(); send.textContent = "Sending…";
    const r = await api(`/api/session/${encodeURIComponent(p)}/answer`, body);
    const wait = QSum.waiting(r);   // CFG-1814: sent, the live hook takes it at its next check — not an error; the card stays sent until the slot goes
    if (r.ok || wait) {
      st.done = outcome; send.textContent = wait ? wait.label : outcome === "answered" ? "Sent" : outcome === "declined" ? "Declined" : "Sent to chat"; send.disabled = true; chat.hidden = true;
      if (wait) { err.textContent = wait.note; err.classList.add("qwait"); err.hidden = false; }
      toast(wait ? wait.note : outcome === "answered" ? "Answers sent" : outcome === "declined" ? "Declined" : "Round dismissed — your line went to the session");
      const sum = QSum.fromCard(d.questions, st.answers.map((a) => ({ picks: [...a.picks], text: a.text })), outcome, line);
      if (activeTab !== p) { (sentAnswers[activeTab] ||= []).push({ ...sum, project: p, id: d.id }); const log = $("#chat-log"); if (log) fillLog(log); }
      pinAnswered(p, d.id); setTimeout(refreshTab, 2000); return;   // the pinned card moves on (CFG-1329)
    }
    st.busy = false; st.failed = true; update();   // the card keeps every pick and text; qRescue saves them if the round goes
    if (qDraft[p] !== st) qRescue(p, st);   // the round went while the answer was on its way
    err.textContent = r.why === "changed" ? "Not sent: the question changed or was answered in the console."
      : r.why === "console" ? "Not sent: this question is no longer held for AFOS — it is in the session's console now; answer it there."   // CFG-1503
      : `Not sent: ${r.error || "the session did not take it"}`;
    err.hidden = false;
    if (r.why === "changed" || r.why === "console") setTimeout(refreshTab, 500);   // the card follows the new question, becomes read-only, or goes
  };
  send.onclick = () => go({ id: d.id, answers: st.answers.map((a) => ({ picks: [...a.picks].sort((x, y) => x - y), text: a.text.trim() })) }, "answered");
  decline.onclick = () => go({ id: d.id, decline: true }, "declined");
  chatBtn.onclick = () => { chat.hidden = !chat.hidden; if (!chat.hidden) chatTa.focus(); };
  chatCancel.onclick = () => { chat.hidden = true; };
  chatSend.onclick = () => go({ id: d.id, chat: chatTa.value.trim() }, "chat", chatTa.value.trim());
  st.card = el("div", { class: "qcard ask", "data-qid": d.id },
    el("div", { class: "qhead" }, el("b", { text: n > 1 ? `${p} asks ${n} questions` : `${p} asks` }),
      n > 1 ? el("span", { class: "w", text: QSum.hint(n) }) : null),
    blocks, err, chat, el("div", { class: "qfoot" }, el("div", { class: "qalt" }, decline, chatBtn), send));
  update();   // the Send label for this round's size ("Send answer" for one question)
  return st.card;
}
// one question of the round: its options (radio for one pick, boxes for a multiSelect), the preview box, the text field
function askBlock(p, q, i, n, a, update, submit) {
  const prev = el("pre", { class: "qprev", hidden: true });
  let hovered = null;
  const showPrev = () => { const o = hovered ?? [...a.picks][0], t = o ? q.options[o - 1].preview : null; prev.hidden = !t; if (t) prev.textContent = t; };
  const opts = q.options.map((o, k) => {
    const inp = el("input", { type: q.multiSelect ? "checkbox" : "radio", name: `q-${p}-${i}`, value: String(k + 1),
      onchange: () => { if (q.multiSelect) { if (inp.checked) a.picks.add(k + 1); else a.picks.delete(k + 1); } else a.picks = new Set([k + 1]); update(); showPrev(); } });
    return el("label", { class: "qopt" + (o.preview ? " haspv" : ""), onmouseenter: () => { hovered = k + 1; showPrev(); }, onmouseleave: () => { hovered = null; showPrev(); } },
      inp, el("span", { class: "qlab" }, el("span", { class: "ql", text: o.label }), o.description ? el("span", { class: "qdesc", text: o.description }) : null));
  });
  const ta = el("textarea", { class: "qother", rows: "1", placeholder: "or write your own answer…",
    oninput: () => { a.text = ta.value; ta.style.height = "auto"; ta.style.height = (ta.scrollHeight + ta.offsetHeight - ta.clientHeight) + "px"; update(); },   // grows with the text, borders included
    onkeydown: (e) => { if (e.key === "Enter" && (e.ctrlKey || e.metaKey)) { e.preventDefault(); submit(); } } });   // Ctrl+Enter sends the round
  return el("div", { class: "qq", "data-q": String(i + 1) },
    el("div", { class: "qt" }, n > 1 ? el("span", { class: "qn", text: `${i + 1}/${n}` }) : null, q.header ? el("span", { class: "qh", text: q.header }) : null,
      el("span", { class: "qtext", text: q.question })),
    el("div", { class: "qbody" }, el("div", { class: "qopts" }, opts), prev), ta);
}

async function sendPersona(p, text, files) {   // one of her own chats: every line to her brain (never a layout command, CFG-1367)
  const r = await post(`/api/persona-chat/${encodeURIComponent(PChat.chatOf(p))}/send`, { text, ...(files.length ? { files } : {}) });
  if (r.ok === false) { toast(r.error || "not sent", 4500); return false; }   // the line stays in the box (CFG-1366)
  clearSent(p, text);   // she took it: out of the box (no queue here; CFG-1442 — CFG-1375 had left it in the box)
  attClear(p, files);   // the chips went with the line; a refused line keeps them (CFG-1265)
  // a chat past her first gets its place in her ▾ with its first line (UN-117): the state is read again, quietly
  if (r.ok && PChat.numberOf(p) > 1 && !PChat.menuChats(S.brains?.chats?.[pkey(PChat.personaOf(p))]).some((c) => c.tab === p)) load(true);
  refreshTab();
  return true;
}
async function send(text) {   // → true once the line was accepted; the input empties the moment the queue entry appears (CFG-1375)
  const p = activeTab, files = await attTake(p);   // the chips above the input go with the line (CFG-1265), uploads done first
  if (!text && !files.length) return false;
  if (isPersonaTab(p)) return sendPersona(p, text, files);
  if (Dock.isDock(p) || Dock.isDoc(p) || OfficeDocs.isTab(p)) return sendFromDock(text, files);   // below a docked window or the embedded office: to the Coordinator (the caretaker while care is on, CFG-1751), about it (CFG-1328/1348, CFG-1507 C3)
  if (Viewer.isViewer(p)) return sendFromViewer(text, files);   // below the Z8 browser: to the Coordinator, about its tab (CFG-1302 S3)
  if (Msgs.isTab(p)) return sendFromMail(text, files);   // below a message: to the Coordinator, without the message (CFG-1347)
  const q = (SENDQ[p] ||= []), same = q.find((x) => x.text === SendQ.norm(text) && x.state !== "sent");
  if (same && same.inflight) return false;   // Enter twice while it is on its way: once is enough
  const it = same ? SendQ.retry(q, same.id, seenOf(p)) : SendQ.add(q, text, seenOf(p));   // a refused line sent again: the same entry
  it.files = files;   // "send again" sends the same chips
  it.ui = uiView("chat");   // what he is looking at, with the line (CFG-1441); "send again" sends the same view
  renderSendQ();
  clearSent(p, text);   // CFG-1375: the queue entry owns the text — the input empties at once, not after the server accepts
  return deliver(p, it.id, text, files);
}
// CFG-1366 (the DEV 2026-12-08: "a visible sent messages queue between the inputbox and the console"): every line sent from a
// session tab waits above its input box — "sending…", "queued (session busy)" — until the transcript shows it, in the chat
// view and the console view alike (fillLog confirms it); anything but "delivered" — a refusal, a failure inside AFOS (5xx), a
// request that failed — stays with its reason and "send again" (sendq.js is the pure half). CFG-1375: the queue entry owns
// the text the moment it enters the queue — the input empties at once; a refused or failed line stays in the queue entry
// (never re-fills the input), and "send again" retries from the entry.
const SENDQ = {};   // per tab: its SendQ lines
const isUser = (m) => (m.role || m.kind) === "user";   // a chat entry has a role, a console entry a kind
const seenOf = (p) => (views[p]?.messages || []).filter(isUser).map(msgText);
async function post(path, body) {   // api() that never throws: a failed request or a non-2xx answer is {ok: false, error}
  try {
    const res = await fetch(path, { method: "POST", headers: pageHeaders(), body: JSON.stringify(body || {}) });   // its source (CFG-1478)
    const j = await res.json().catch(() => ({}));
    return res.ok ? j : { ...j, ok: false, error: j.error || `AFOS answered ${res.status} — the line was not sent` };
  } catch {
    return { ok: false, error: "AFOS did not answer — the line was not sent" };
  }
}
async function deliver(p, id, text, files) {   // → true once the session took the line
  const withFiles = files.length ? { files } : {}, coord = p === S.coordinator, mine = (SENDQ[p] || []).find((x) => x.id === id);
  // the entry's page (below a docked window) and his view (CFG-1441) go with it — "send again" too
  const extra = { ...(mine?.page ? { page: mine.page } : {}), ...(mine?.ui ? { ui: mine.ui } : {}),
    ...(mine?.again != null ? { again: mine.again } : {}), ...(mine?.sid ? { send: mine.sid } : {}) }, chips = mine?.chips ?? p;   // again: the refused send's id (CFG-1457 hold); send: the page's id for this line (CFG-1705: a repeat is a dup, never a new copy)
  if (mine) mine.inflight = true;
  const r = await post(coord ? "/api/chat" : `/api/session/${encodeURIComponent(p)}/send`, { text, ...withFiles, ...extra });
  if (mine) mine.inflight = false;
  const q = (SENDQ[p] ||= []), ok = !!(coord ? r.pending : r.ok);
  if (r.answered) {   // CFG-1471: the line was exactly an option of the question the session waits at — it answered it; nothing to wait for
    attClear(chips, files);
    SENDQ[p] = SendQ.dismiss(q, id);
    renderQueues(p); refreshTab();
    return true;
  }
  if (ok) {
    attClear(chips, files);
    SendQ.took(q, id, r.sent || text);   // with attachments: the line the session got, paths and all
  } else if (r.why === "timeout") {   // CFG-1379: the driver is still typing — unknown, never refused; the transcript or its late verdict (settle) decides
    attClear(chips, files);   // the chips went with the line (it is most likely in); a late refusal resends them from the entry
    SendQ.unknown(q, id, r.send, r.sent || text, r.label);
  } else if (r.why === "queued" || r.why === "held") {   // CFG-1457: another line is being typed into it — this one waits in AFOS's queue and goes
    // in by itself, in order; held: behind a refused line, it goes in by itself once that one went in — or, CFG-1471, held for the
    // question the session waits at (`hold: "question"`), and goes in once that is answered; r.label: the server's words for it (CFG-1705)
    attClear(chips, files);
    SendQ.queued(q, id, r.send, r.sent || text, r.why, r.hold, r.label);
  } else if (coord && r.ok !== false && !r.waiting && S.brain?.kind !== "fleet") {   // no fleet: the model's own answer IS the reply
    SENDQ[p] = SendQ.dismiss(q, id);
    (notes[p] ||= []).push(r.reply); render(); return true;
  } else {
    // refused: the session waits at a question (CFG-1218) — fetch its card now, not on the next 4-s poll; the chips stay
    const waits = !!r.waiting || r.why === "dialog";
    SendQ.refuse(q, id, waits ? "waits for your answer" : r.error || r.reply || "not delivered — is the session running?",
      waits ? `${p} waits for your answer to its question — answer it in its card, then send the line again` : r.error || r.reply || null,
      r.send ?? null);   // its send id: "send again" names it, so the lines held behind it follow it (CFG-1457 hold)
    if (waits) refreshTab();
  }
  renderQueues(p);
  setTimeout(refreshTab, 1500);
  return ok;
}
function resend(p, id) {
  const it = SendQ.retry(SENDQ[p], id, seenOf(p));
  if (!it) return;
  renderQueues(p);
  deliver(p, id, it.text, it.files || []);
}
const renderQueues = (p) => { for (const b of document.querySelectorAll(".sendq")) if (b.dataset.tab === p) renderSendQ(b); };   // the chat's and its panes'
// CFG-1442 (the user 2026-12-10: "the send button should be disabled gray while a message is still being moved from the inputbox
// to the message queue even if it normally is (should be) only milliseconds"): per input box — its draft key — the line on its
// way from the box into the queue (uploads first): its Send is grey and Enter does nothing until the entry is in the queue
// (clearSent), so one line is never sent twice. A token, so a send that ends late never frees the next line's move.
const MOVING = {};
function moving(key, tok) {
  if (tok) MOVING[key] = tok; else delete MOVING[key];
  for (const b of document.querySelectorAll(".chatbar button[data-send]")) if (b.dataset.send === key)
    b.disabled = !!tok || !!b.closest(".chatbar")?.querySelector("input")?.disabled;   // a box that is off keeps its Send off (CFG-1321)
}
const sendButton = (key, go) => el("button", { class: "solid", text: "Send", "data-send": key, disabled: !!MOVING[key], onclick: go });
async function goSend(input, tab) {   // Enter / Send: the input empties the moment the queue entry appears (CFG-1375)
  const t = input.value.trim();
  if (MOVING[tab] || (!t && !attCount(tab))) return;   // the last line is still moving into the queue (CFG-1442)
  const tok = {};
  moving(tab, tok);
  try { await send(t); } finally { if (MOVING[tab] === tok) moving(tab, null); }   // send() clears the input synchronously after the queue entry is created
}
function clearSent(key, t) {   // in the queue: out of its input box and draft — unless he has typed on since — and Send is on again (CFG-1442)
  if ((drafts[key] || "").trim() === t) drafts[key] = "";
  for (const inp of document.querySelectorAll("input[data-draft]")) if (inp.dataset.draft === key && inp.value.trim() === t) inp.value = "";
  moving(key, null);
}
// CFG-1442 (the user 2026-12-10: "on any web tabs, the message queue is overlapped by the browser and the mesages dont disappear
// from the inputbox. so the sent messages should disappear immediately and go into the queue of the coordinator … do NOT make
// the queue visible on browser tabs … the queue can be seen on the coordinator anyways, and the websites need the vertical
// space"): a line typed below a docked window or a message leaves its box at once and waits in the Coordinator's queue — drawn
// on the Coordinator's tab and its panes, never here; a toast says it went, or that it waits there with "send again".
// CFG-1751 (Q-1751-ROUTE, the user 2026-12-24: "Caretaker when care is on"): while a care shift is active and its caretaker's
// session is live, the line goes into the CARETAKER's queue instead (Night.lineTo picks) — drawn on its tab, never here — and
// every toast names the session it went to.
// o: key (the input box's draft key), chips (whose attachments), page (the docked tab or document), area (where he typed),
// about (the toast's " — about …", or "")
async function toWebQueue(text, files, o) {
  const { to: c, caretaker } = Night.lineTo(typeof FS !== "undefined" ? FS : null, S.coordinator), q = (SENDQ[c] ||= []);
  const it = Object.assign(SendQ.add(q, text, seenOf(c)), { files, page: o.page || null, chips: o.chips, ui: uiView(o.area || "chat") });
  renderQueues(c);
  clearSent(o.key, text);
  const ok = await deliver(c, it.id, text, files);
  const now = (SENDQ[c] || []).find((x) => x.id === it.id);
  if (now?.state === "refused") toast(Night.lineRefused(c, caretaker, now.why), 6000);
  else if (ok || now?.state === "unknown") toast(Night.lineSaid(c, caretaker, o.about), 4500);   // CFG-1705: in its outbox (queued) is on its way too
  return ok;
}
// CFG-1441 (the user 2026-12-10, after the Coordinator read "this tab" as a pane: "\"this tab\" is the tab right of yours" /
// "obviousle that piece of context wasnt sent along"): what he is looking at goes with every session and Coordinator line as
// `ui` — where he typed, the chat's tab, the tabs that are panes, the widget he touched last; the server adds the desktop and
// puts "[AFOS view: …]" at the end of the line (aos/uictx.py), which his chat never draws (Attach.splitLine). Real names (never
// a desktop's alias). CFG-1441 B3 (the user: "Name them"): the browser by the page that place shows (its title and host — CFG-1449:
// the chat's, or that browser widget's own), a document by its name, a message by its sender.
const WIDGET_RECENT_MS = 5 * 60000;   // a widget touched longer ago than this is no longer "the last widget"
const TOUCHED = [];   // [widget key, ms], the newest first
document.addEventListener("pointerdown", (e) => {
  const k = e.target?.closest?.("section.area[data-w]")?.dataset.w;
  if (!k) return;
  const i = TOUCHED.findIndex(([x]) => x === k);
  if (i >= 0) TOUCHED.splice(i, 1);
  TOUCHED.unshift([k, Date.now()]);
  TOUCHED.length = Math.min(TOUCHED.length, 4);
}, true);
function msgSender(t) {   // a message tab's sender — the conversation's person, or the last mail's sender — as its button names it
  const ms = Msgs.tabMessages(t, MSGV.list), last = ms[ms.length - 1], ctx = msgCtx(), conv = t.startsWith("msgp:");
  return (conv && ctx.names[t.slice(5)]) || (last ? Msgs.rowModel(last, ctx).sender : null);
}
function tabLabel(t, place = "chat") {   // place: where the tab is — the chat, or a pane's key (a browser widget names its own page)
  if (!t) return null;
  if (t === S.coordinator) return `Home (${t})`;
  if (isPersonaTab(t)) { const who = byId(PChat.personaOf(t)); return who ? PChat.tabName(who.name, t) : "a persona chat"; }
  if (Dock.isDock(t)) { const n = dockSiteName(place); return n ? `browser ${n}` : "browser"; }
  if (Dock.isDoc(t)) { const d = officeDoc(Dock.docKey(t)); return d && d.name ? `document ${d.name}` : "document"; }
  if (OfficeDocs.isTab(t)) return OfficeDocs.label(odocRec(OfficeDocs.keyOf(t)));   // "document Angebot.docx" in the embedded office (CFG-1507 C3)
  if (Pad.isTab(t)) return Pad.label(padRec(Pad.keyOf(t)));   // "scratchpad notes.md" (CFG-1214)
  if (Msgs.isTab(t)) { const who = msgSender(t); return who ? `message from ${who}` : "message"; }
  return t;
}
// a chat widget (CFG-1455): its name and the tab it shows — "Chat 2, tab alpha"
const chatwLabel = (k) => { const a = chatwRec(k).active; return `${chatwName(k)}${a ? `, tab ${tabLabel(a, k)}` : ""}`; };
const widgetLabel = (k) => (k === "chat" ? "the chat" : isPaneW(k) ? `pane ${tabLabel(paneTab(k), k)}` : isChatW(k) ? chatwLabel(k)
  : isWebW(k) ? "website widget" : isEmptyW(k) ? null : titleOf(k));
function uiView(area) {   // area: the widget whose input box he typed in — "chat", a pane's key, a chat widget's
  const now = Date.now(), last = TOUCHED.find(([k, at]) => k !== area && now - at <= WIDGET_RECENT_MS);
  // panes: what is open beside the chat — the panes' tabs and (CFG-1494: a tab dragged out is a chat widget now) every chat widget's
  return { typed: area === "chat" ? "the chat" : isChatW(area) ? chatwLabel(area) : `pane ${tabLabel(paneTab(area), area)}`, chat: tabLabel(activeTab),
    panes: [...Object.keys(S.panes || {}).map((k) => tabLabel(paneTab(k), k)), ...chatwIds().flatMap((k) => chatwRec(k).tabs.map((t) => tabLabel(t, k)))].filter(Boolean),
    widget: last ? widgetLabel(last[0]) : null };
}
// CFG-1442: a fresh view of p's transcript — the queue follows it (confirm, settle) and an entry it has not shown for
// SendQ.STALE_MIN idle minutes turns "not confirmed"; only here, on a view just fetched, never on an old one a redraw reuses
function queueFresh(p, v) {
  if (!v || !SENDQ[p]) return;
  SENDQ[p] = SendQ.stale(SendQ.settle(SendQ.confirm(SENDQ[p], (v.messages || []).filter(isUser).map(msgText)), v.sends),
    Date.now(), Busy.works(v.live?.status));   // CFG-1736: a background shell leaves it idle
}
function renderSendQ(box = $("#sendq")) {   // small and dim above the input box, the oldest first
  if (!box) return;
  const p = box.dataset.tab, q = SENDQ[p] || [], busy = Busy.works(views[p]?.live?.status);
  Quiet.attr(box, "hidden", !q.length);   // only what changed (CFG-1392): every refreshTab comes through here
  Quiet.kids(box, q.map((it) => el("div", { class: "sq-item", "data-state": it.state, "data-id": it.id, title: it.detail || "" },
    it.sent ? userMsg(it.sent, null, "sq-text") : el("span", { class: "sq-text", text: it.text || "(attachments)" }),   // its words and chips, never the paths (CFG-1265)
    el("span", { class: "sq-state", text: SendQ.label(it, busy) }),
    it.state === "refused" ? el("button", { class: "soft sq-again", text: "send again", onclick: () => resend(p, it.id) }) : null,
    it.state === "refused" ? el("button", { class: "sq-x", text: "×", title: "drop this line — the lines held behind it go in by themselves",
      onclick: () => dropLine(p, it) }) : null)));
}
// × on a refused line: gone from the queue; the lines the server holds behind it (CFG-1457 hold) go in now, in order — the server
// knows them by its send id
function dropLine(p, it) {
  SENDQ[p] = SendQ.dismiss(SENDQ[p], it.id);
  renderQueues(p);
  if (it.send == null) return;
  post(`/api/session/${encodeURIComponent(p)}/release`, { send: it.send }).then((r) => {
    if (!r.ok) return;   // nothing was held behind it
    setTimeout(() => { if (activeTab === p) refreshTab(); paneFetch(p); }, 600);
  });
}
// CFG-1365 (the DEV 2026-12-08: "answer sending failed", "copy paste from question box empty"): a round whose answer did not get
// through, gone before he could send it again (closed at the console, or another round came): his words go into that
// session's input box (when it is empty) with a note where he is, never lost with the card
// CFG-1746 (the user: "never close a question box with unsent text in it; keep a draft of typed text across a box closing"):
// whatever he typed into the card and never sent — a question's text field, the "Chat about this" line — goes to the session's
// input box as a draft the moment the card goes, for ANY reason (answered elsewhere, closed, timed out, the session moved on;
// CFG-1365 did this after a failed send alone), appended to a draft already there, in the tab's box and in every pane's or
// widget's box showing the session (kept elements, CFG-1592); one toast and one chat note say so. Nothing is ever sent for him.
// The words and the merge: static/qdraft.js.
function qRescue(p, st) {
  if (!st || st.done || st.rescued) return;
  const text = QDraft.unsent(st);
  if (!text) return;
  st.rescued = true;
  drafts[p] = QDraft.merge(drafts[p], text);
  for (const inp of document.querySelectorAll("input[data-draft]")) {
    if (inp.dataset.draft !== p && inp.dataset.tab !== p) continue;
    inp.value = QDraft.merge(inp.value, text);
    if (inp.dataset.draft !== p) drafts[inp.dataset.draft] = inp.value;   // a pane's own draft key keeps it across redraws
  }
  const note = QDraft.note(p, !!st.failed, activeTab === p);
  (notes[activeTab] ||= []).push(note);
  toast(note, 6000);
}
// ---------- a persona speaks (CFG-1238, UN-100) ----------
// Her cloned voice from the server (GET /api/voice/<persona>?text=…: the cache, else the Z8 worker), played from a blob — never
// the browser's computer voice unless Settings › Voices says so. The face glows while the line is fetched (pulsing) and
// played; a second click stops it; a refusal (503) is a short note saying why (Q-1238-FALLBACK), or the browser voice when
// the user chose that fallback (Q-1238-WAIT).
// Before a line plays, an installation's voice assistant is told to ignore its wake word for the line's length + 1 s
// (CFG-1318: a line that says the wake word woke it); a line stopped early ends the hush, a line whose length was unknown
// (hushed for the full 120 s) ends it a second after its end. The server holds its token; a failed hush never stops the
// line (waited for at most 400 ms). Without one the server answers "off" at once.
const hushAssistant = (seconds) => Promise.race([api("/api/assistant/hush", { seconds }).catch(() => null), new Promise((r) => setTimeout(r, 400))]);
const lengthOf = (a) => new Promise((r) => {   // the <audio>'s duration once its metadata is in (a WAV blob: at once)
  if (a.readyState >= 1) return r(a.duration);
  const t = setTimeout(() => r(NaN), 800);
  a.addEventListener("loadedmetadata", () => { clearTimeout(t); r(a.duration); }, { once: true });
  a.addEventListener("error", () => { clearTimeout(t); r(NaN); }, { once: true });
});
let SPEAKING = null;   // the one line being fetched or played: { id, node, ctl, audio, hushed }
function stopSpeaking(ended = false) {
  const s = SPEAKING; SPEAKING = null;
  if (!s) return;
  s.ctl.abort();
  if (s.audio) { s.audio.onended = s.audio.onerror = null; s.audio.pause(); }
  s.node?.classList.remove("speaking", "waiting");
  window.speechSynthesis?.cancel();
  if (s.hushed && !ended) hushAssistant(0);   // stopped early: the assistant listens again at once
  else if (s.hushed === 120) setTimeout(() => { if (!SPEAKING) hushAssistant(0); }, 1000);
}
async function speak(p, text, node) {
  if (SPEAKING) { const same = SPEAKING.id === p.id; stopSpeaking(); if (same) return; }
  const ctl = new AbortController(), me = (SPEAKING = { id: p.id, node, ctl, audio: null });
  node?.classList.add("speaking", "waiting");
  let r;
  try { r = await fetch(`/api/voice/${encodeURIComponent(pkey(p.id))}?text=${encodeURIComponent(text)}`, { signal: ctl.signal }); }
  catch { if (SPEAKING === me) { stopSpeaking(); toast(`${p.name}'s voice did not answer`, 4000); } return; }
  if (SPEAKING !== me) return;   // stopped meanwhile
  if (!r.ok) {
    const d = await r.json().catch(() => ({}));
    stopSpeaking();
    if (r.status === 503 && d.fallback === "browser") return speakBrowser(p, text, node);
    return toast(Voices.noteText(p.name, d), 5000);
  }
  const url = URL.createObjectURL(await r.blob());
  if (SPEAKING !== me) { URL.revokeObjectURL(url); return; }
  const a = (me.audio = new Audio(url));
  const done = (ended) => { URL.revokeObjectURL(url); if (SPEAKING === me) stopSpeaking(ended); };
  const failed = () => { done(false); toast(`${p.name}'s line could not be played`, 4000); };
  a.onended = () => done(true);
  a.onerror = failed;
  const secs = Voices.hushFor(await lengthOf(a));
  if (SPEAKING !== me) { URL.revokeObjectURL(url); return; }
  me.hushed = secs;
  await hushAssistant(secs);
  if (SPEAKING !== me) { URL.revokeObjectURL(url); return; }
  node?.classList.remove("waiting");
  a.play().catch(failed);
}
function speakBrowser(p, text, node) {   // the computer voice: only when the user chose it in Settings › Voices
  if (!("speechSynthesis" in window)) return toast("This browser has no speech");
  const voices = speechSynthesis.getVoices().filter((v) => v.localService);
  const u = new SpeechSynthesisUtterance(text);
  if (voices.length) u.voice = voices[p.seed % voices.length];
  u.pitch = 0.8 + ((p.seed >> 4) % 40) / 100; u.rate = 0.95 + ((p.seed >> 9) % 15) / 100;
  node?.classList.add("speaking"); u.onend = () => { node?.classList.remove("speaking"); setTimeout(() => hushAssistant(0), 1000); };
  speechSynthesis.cancel(); hushAssistant(Voices.browserSeconds(text)).then(() => speechSynthesis.speak(u));
}

// ---------- drawer ----------
function drawer(it) {
  touch(it.id);
  const d = $("#drawer");
  const close = () => { d.hidden = true; load(); };
  const rows = [["use (recent, decays weekly)", it.usage], ["importance", it.importance?.toFixed(2)], ["your adjustments", "× " + it.learned], ["weight → size", `${it.weight} → ${it.size}`]];
  const secs = [];
  if (it.kind === "project") {
    if (it.confidential) secs.push(sec("Confidential", el("p", { text: "Name and status only — its content stays in its own sessions." })));
    else {
      if (it.detail) secs.push(sec("What it is", el("p", { text: it.detail })));
      if (it.recent?.length) secs.push(sec("Last changes", el("ul", {}, it.recent.map((r) => el("li", { text: r })))));
    }
    secs.push(sec("Open it", el("button", { class: "soft", text: "Open as chat tab", onclick: () => { $("#drawer").hidden = true; openTab(it.name); } }),
      el("p", { text: it.live ? `Live: ${it.live.status}, ${it.live.context} % context.` : "No live session; the tab offers to start one." })));
    secs.push(actions(Nyi.GROUPS.project, { name: it.name }), activeIcon("icon-project", it.name, "Shown while its session runs."));
  }
  if (it.kind === "person") {
    secs.push(sec("Who", el("p", { text: [it.role, it.group, it.relationship].filter(Boolean).join(" · ") }), it.non_trusted ? el("p", { style: { color: "var(--warn)" }, text: "Marked non-trusted: anything sent to them is flagged first." }) : null));
    secs.push(actions(Nyi.GROUPS.person, { name: it.name }), activeIcon("icon-person", it.name, "Shown while in a call or chat with you."));
    secs.push(faceEditor(it));
  }
  if (it.kind === "persona") secs.push(sec("Says", el("p", { text: it.line }), el("div", { class: "row" }, el("button", { class: "soft", text: "▶ Hear " + it.name, onclick: () => speak(it, it.line) }),
    nyi("persona-character", { class: "soft", vars: { name: it.name } })),   // a character you can edit (UN-017): not built yet
    voiceLine(it)));   // her cloned voice's state (CFG-1238, voices-ui.js)
  if (it.kind === "topic") secs.push(sec(`${it.count} documents`, el("ul", {}, it.docs.map((x) => el("li", { text: x })))));
  if (it.related?.length) secs.push(sec("Usually together with", el("div", { class: "row" }, it.related.map((r) => el("span", { class: "chip", text: `${r.name} (${r.together}×)` })))));
  secs.push(sec("Why this size", el("table", { class: "why-tbl" }, rows.map(([k, v]) => el("tr", {}, el("td", { text: k }), el("td", { text: String(v) }))))));
  secs.push(sec("Look", el("div", { class: "row" }, el("button", { class: "soft", text: "⟳ New look", onclick: async () => { await reseed(it.id); drawer(byId(it.id) || it); } }),
    el("button", { class: "soft", text: "Original look", onclick: async () => { await api("/api/seed-reset", { item: it.id }); ver[it.id] = (ver[it.id] || 0) + 1; await load(); drawer(byId(it.id) || it); } }),
    it.kind === "persona" ? nyi("persona-portrait", { class: "soft", vars: { name: it.name } }) : null)));   // the portrait proposals (UN-043)
  d.replaceChildren(el("button", { class: "ghost x", text: "close", onclick: close }),
    el("div", { class: "hd" + (it.kind === "person" || it.kind === "persona" ? " face" : "") }, el("img", { src: art(it.id), alt: "" }),
      el("div", {}, el("h3", { text: it.name }), el("div", { class: "sub", text: it.role || it.status || it.kind }))), ...secs);
  d.hidden = false;
}
const sec = (title, ...kids) => el("div", { class: "sec" }, el("h4", { text: title }), ...kids);
// Every side pane carries its item's actions (UN-074, CFG-1227) and, for projects, people and documents, the choice of the
// icon shown while the item is active (UN-106, CFG-1249) — placeholders until they are built (CFG-1251)
const actions = (keys, vars) => sec("Actions", el("div", { class: "row" }, keys.map((k) => nyi(k, { class: "soft", vars }))));
const activeIcon = (key, name, when) => sec("Active icon", el("p", { text: when }), nyi(key, { class: "soft", vars: { name } }));
// A side pane without the weights' story: a document (its "i"), a calendar item or a task on the board (a single click,
// the DEV ~21:5x: "calendar item and task sindle click must each open side panel with details also")
function pane(img, title, sub, ...secs) {
  const d = $("#drawer");
  d.replaceChildren(el("button", { class: "ghost x", text: "close", onclick: () => { d.hidden = true; } }),
    el("div", { class: "hd" }, img ? el("img", { src: img, alt: "" }) : null, el("div", {}, el("h3", { text: title }), el("div", { class: "sub", text: sub }))),
    ...secs.filter(Boolean));
  d.hidden = false;
}
function docPane(it) {
  pane(art(it.id), it.name, `${it.app || it.doctype || "document"}${it.when ? " · opened " + ago(Date.parse(it.when) / 1000) : it.pinned ? " · pinned" : ""}`,
    sec("Open it", el("button", { class: "soft", text: `Open in ${it.app || "its app"}`, onclick: () => openDoc(it) })),
    actions(Nyi.GROUPS.doc, { name: it.name }), activeIcon("icon-doc", it.name, "Shown while it is open."));
}
function calPane(e, day) {
  pane(e.project ? art("project:" + e.project) : null, e.title, `${day?.label || ""} · ${e.all_day ? "all day" : `${e.start}–${e.end}`}`,
    e.place ? sec("Where", el("p", { text: e.place })) : null, e.project ? sec("Project", el("p", { text: e.project })) : null,
    actions(Nyi.GROUPS.cal, { name: e.title }));
}
function taskPane(c, state) {   // the status as the board's five columns, its own lit; moving it is not built yet
  pane(art("project:" + c.project), c.title, `${c.id} · ${c.project}${c.prio ? " · " + c.prio : ""}`,
    sec("Status", el("span", { class: "seg" }, BCOLS.map(([k, l]) => (k === state ? el("button", { class: "on", text: l }) : nyi("task-status", { vars: { name: c.id, state: l } }, l))))),
    actions(Nyi.GROUPS.task, { name: c.id }));
}
function faceEditor(it) {
  const age = el("input", { type: "range", min: "18", max: "90", value: "40" }), ageOut = el("span", { text: "—" });
  age.oninput = () => (ageOut.textContent = age.value);
  const glasses = el("input", { type: "checkbox" }), beard = el("input", { type: "checkbox" });
  const hair = el("select", {}, ["", "short", "long", "bun", "curly", "side", "none"].map((h) => el("option", { value: h, text: h || "hair: keep" })));
  const look = el("select", {}, [["auto", "look: from what is known"], ["feminine", "feminine"], ["masculine", "masculine"], ["neutral", "neutral"]]
    .map(([v, t]) => el("option", { value: v, text: t, selected: v === "auto" })));
  const save = async () => {
    const traits = { glasses: glasses.checked, beard: beard.checked };
    if (ageOut.textContent !== "—") traits.age = +age.value;
    if (hair.value) traits.hair = hair.value;
    if (look.value !== "auto") traits.presentation = look.value;
    await api("/api/traits", { item: it.id, traits }); ver[it.id] = (ver[it.id] || 0) + 1; await load(); drawer(byId(it.id) || it);
  };
  const file = el("input", { type: "file", accept: "image/png,image/jpeg,image/webp", style: { display: "none" },
    onchange: async () => {
      const f = file.files[0]; if (!f) return;
      if (f.size > 8 * 1024 * 1024) return toast("Photo larger than 8 MB");
      const r = await fetch("/api/photo/" + encodeURIComponent(it.id), { method: "POST", headers: { "Content-Type": f.type }, body: f });
      if (!r.ok) return toast("That file is not a PNG, JPEG or WebP photo");
      ver[it.id] = (ver[it.id] || 0) + 1; await load(); drawer(byId(it.id) || it); toast("Photo set — it stays on this machine");
    } });
  const photoRow = el("div", { class: "row", style: { marginTop: "8px" } }, file,
    el("button", { class: "soft", text: it.photo ? "Replace the photo" : "Use a real photo", onclick: () => file.click() }),
    it.photo ? el("button", { class: "ghost", text: "Remove photo", onclick: async () => { await api("/api/photo-remove", { item: it.id }); ver[it.id] = (ver[it.id] || 0) + 1; await load(); drawer(byId(it.id) || it); } }) : null);
  if (it.photo) return sec("Photo", el("p", { text: "A real photo you gave. It stays on this machine and never goes into git." }), photoRow);
  return sec("Refine the face", el("p", { text: "Generated from what is known. Tell it more, or use a real photo." }),
    el("div", { class: "row" }, look, el("label", {}, "age", age, ageOut), el("label", {}, glasses, "glasses"), el("label", {}, beard, "beard"), hair),
    el("div", { class: "row", style: { marginTop: "8px" } }, el("button", { class: "soft", text: "Apply", onclick: save })), photoRow);
}

// ---------- onboarding (UN-041 first, then UN-038, then UN-003; the AFOS logo and the badge's place, CFG-1289) ----------
function onboarding(step, only) {
  const o = $("#overlay"), steps = 5;
  const coord = S.items.team.find((p) => p.id === COORD);
  const nav = (n) => onboarding(n, only);
  const finish = async () => { o.hidden = true; await api("/api/onboarded"); await load(); };
  const who = (title, lead) => [el("div", { class: "steps" }, only ? [] : [...Array(steps).keys()].map((i) => el("i", { class: i <= step ? "on" : "" }))),
    el("div", { class: "who" }, el("img", { src: art(COORD), alt: "" }), el("h1", { text: title })), el("p", { class: "lead", text: lead })];
  let content, foot;
  if (step === 0) {
    content = [...who("Before anything else: what are you about to do?",
      `I'm ${coordName()}, your Coordinator. I went through what is open in your projects — handovers, dated items, what changed in the last two days. Which of these is really next? Every answer teaches me, and the answers stay on this machine.`),
      el("div", { class: "nextlist" }, S.next.slice(0, 6).map(nextCard)),
      el("div", { class: "chatbar", style: { marginTop: "14px" } }, el("input", { placeholder: "Something else? Tell me in a sentence", onkeydown: (e) => { if (e.key === "Enter" && e.target.value.trim()) { send(e.target.value.trim()); e.target.value = ""; toast("Noted"); } } })),
      el("p", { class: "w", style: { color: "var(--ink3)", fontSize: "12.5px" }, text: "Not connected yet, so not asked: unanswered mail and your calendar. They plug in here." })];
    foot = [el("span"), el("button", { class: "solid", text: "Next: getting to know you", onclick: () => nav(1) })];
  } else if (step === 1) {
    content = [...who("What may I read to know you better?",
      "The more I know, the less you have to explain. Each source is your call, and you can change it any time."),
      el("div", { class: "trust" }, el("div", {}, el("b", { text: "Persisted" }), "Only in files on this machine and your private backup. Never in someone's cloud."),
        el("div", {}, el("b", { text: "Processed" }), "Read by the fleet's model only when you ask. Today that is Claude; the fleet can swap it for another provider or a local model.")),
      S.insight.map((s) => el("div", { class: "src-row" }, el("div", { class: "grow" }, el("b", { text: s.label }), el("span", { class: "state " + s.state, text: " " + s.state + " " }),
        el("div", { class: "w", text: s.exists ? `${s.why} — ${s.path}` : "not found on this machine" }),
        s.summary ? el("div", { class: "hd2", text: "What I'd take from it: " + s.summary.headings.slice(0, 8).join(" · ") + (s.summary.headings.length > 8 ? " …" : "") }) : null),
        s.exists ? el("div", { class: "row" }, el("button", { class: "soft", text: "Allow", onclick: async () => { await api("/api/permission", { source: s.id, state: "granted" }); await load(); nav(1); } }),
          el("button", { class: "ghost", text: "Not now", onclick: async () => { await api("/api/permission", { source: s.id, state: "declined" }); await load(); nav(1); } })) : null))];
    foot = only ? [el("span"), el("button", { class: "solid", text: "Close", onclick: () => { o.hidden = true; load(); } })]
      : [el("button", { class: "ghost", text: "Back", onclick: () => nav(0) }), el("button", { class: "solid", text: "Next: your people", onclick: () => nav(2) })];
  } else if (step === 2) {   // bring in your people: names AND faces (UN-061, UN-065)
    const act = (n, state) => async () => { await api("/api/social", { id: n.id, state }); await load(); nav(2); };
    content = [...who("Bring in your people — names and faces",
      "Some of us remember faces, others names, so the desk shows both. Link the networks your people are on and I fetch their pictures for the people you already have: slowly, and only where the match is certain."),
      S.social.map((n) => el("div", { class: "src-row social" }, el("div", { class: "grow" }, el("b", { text: n.label }),
        el("span", { class: "state " + n.state, text: " " + n.state + " " }),
        el("div", { class: "w", text: n.built ? n.how : `${n.how} — not built yet: say you want it and it goes on the list` })),
        el("div", { class: "row" }, el("button", { class: "soft", text: n.built ? "Link" : "I want this", onclick: act(n, n.built ? "linked" : "wanted") }),
          el("button", { class: "ghost", text: "Not now", onclick: act(n, "declined") })))),
      el("p", { class: "w", style: { color: "var(--ink3)", fontSize: "12.5px" }, text: "A real photo always wins: add one by hand on any person, any time." })];
    foot = [el("button", { class: "ghost", text: "Back", onclick: () => nav(1) }), el("button", { class: "solid", text: "Next: your AFOS logo", onclick: () => nav(3) })];
  } else if (step === 3) {   // the AFOS logo and where its badge sits (CFG-1289, Q-1289-LOGO, Q-1289-WHERE): the picker Settings › Appearance has
    content = [...who("Your AFOS logo — and where its badge sits",
      "The badge carries your logo and, under it, one dot per session across your whole team; a click on it shows the team. Pick a mark or upload your own, and say where the badge goes: top left, or in the taskbar instead of or beside the Start menu."),
      logoPicker()];
    foot = [el("button", { class: "ghost", text: "Back", onclick: () => nav(2) }), el("button", { class: "solid", text: "Next: your desk", onclick: () => nav(4) })];
  } else {
    content = [...who("Make the desk yours — in words",
      "No layout editor. Say what you want bigger, smaller, hidden or where. And you don't have to: whatever you use most grows by itself, and anything you drag or resize teaches me."),
      el("div", { class: "chatbar" }, el("input", { placeholder: "e.g. people bigger and hide entertainment", onkeydown: async (e) => { if (e.key === "Enter" && e.target.value.trim()) { const r = await api("/api/chat", { text: e.target.value }); toast(r.reply); e.target.value = ""; await load(); } } })),
      el("div", { class: "hints" }, ["team on the left", "files larger", "chat smaller", "hide entertainment"].map((h) => el("button", { text: h, onclick: async () => { const r = await api("/api/chat", { text: h }); toast(r.reply); await load(); } })))];
    foot = [el("button", { class: "ghost", text: "Back", onclick: () => nav(3) }), el("button", { class: "solid", text: "Start", onclick: finish })];
  }
  o.replaceChildren(el("div", { class: "card" }, content, el("div", { class: "foot" }, foot)));
  o.hidden = false;
}

// ---------- House (Home until CFG-1407), Performance, Infrastructure at the top centre (UN-067; UN-053 split in three) ----------
const bar = (pct, cls = "") => el("div", { class: "ibar " + cls }, el("i", { style: { width: Math.max(0, Math.min(100, pct)) + "%" } }));
let PANEL = null;
const CPU_HIST = [];
function spark(vals) {   // the last minute of total CPU, like the task manager's graph
  const w = 520, h = 54, n = 60, pts = vals.slice(-n).map((v, i, a) => `${(w * (i + n - a.length)) / (n - 1)},${h - (h * v) / 100}`).join(" ");
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  svg.setAttribute("viewBox", `0 0 ${w} ${h}`); svg.setAttribute("class", "spark"); svg.setAttribute("preserveAspectRatio", "none");
  svg.innerHTML = `<rect width="${w}" height="${h}" fill="#ffffff06"/><polyline points="${pts}" fill="none" stroke="#4cc2ff" stroke-width="2"/>`;
  return svg;
}
// Settings, left of Home (UN-092), keeps the system's settings: the automatic cls (its switch, off by default, and care's
// restart limit — CFG-1242 S2, autocls-ui.js) and the Audit log, holding the old top line "Now: …" (UN-118, CFG-1269; the full
// log per desktop is CFG-1272). "What I know about you" and "Run onboarding again" moved to the account panel (the chip with
// the user's name at the top right, UN-115 — the DEV: profile things live with the account; night-ui.js)
function closePanel() { if (PANEL) openPanel(PANEL); }
const setRow = (label, why, fn) => el("div", { class: "set-row" },
  el("button", { class: "soft", text: label, onclick: () => { closePanel(); fn(); } }), el("span", { class: "w", text: why }));
const MACHINE_HIST = {};   // each other machine's CPU history for its sparkline (CFG-1314)
function gpuSection(title, g, L) {   // one card: its load, and the AFD lease on it with holders and queue
  return el("div", { class: "isec gpu" }, el("h4", { text: title }),
    el("div", { class: "irow" }, el("span", { text: `${g.util} % busy · card ${g.used} / ${g.total} MiB · ${g.temp} °C` }), bar(g.util)),
    L ? el("div", { class: "irow" }, el("span", { text: `leased ${L.used} / ${L.capacity} ${L.unit} · ${L.free} free` }), bar(100 * L.used / L.capacity, "lease")) : el("div", { class: "w", text: "lease service not reachable" }),
    L ? L.active.map((a) => el("div", { class: "iline", text: `● ${a.project} · ${a.job} · ${a.amount} ${L.unit} · ${a.minutes} min` })) : null,
    L ? L.queue.map((q) => el("div", { class: "iline q", text: `◌ queued #${q.position}: ${q.project} · ${q.job} · ${q.amount} ${L.unit}` })) : null);
}
const PANELS = {
  settings: async () => [...autoclsPanel(), ...appearancePanel(), ...personasPanel(), ...chatPanel(), ...consolePanel(), ...voicesPanel(), ...depsPanel(), ...auditPanel()],   // Appearance: CFG-1289, pstate-ui.js; Personas: CFG-1396, pcolours-ui.js; Chat: CFG-1357, chatprefs-ui.js; Console: CFG-1324, conprefs-ui.js; Voices: CFG-1238, voices-ui.js; Versions: CFG-1286, glance-ui.js
  account: async () => accountPanel(),
  performance: async () => {
    const d = await (await fetch("/api/performance")).json(), secs = [];
    if (d.cpu) {
      CPU_HIST.push(d.cpu.total);
      if (CPU_HIST.length > 120) CPU_HIST.shift();
      secs.push(el("div", { class: "isec" }, el("h4", { text: `CPU · ${d.cpu.total} % · ${d.cpu.cores.length} logical processors · ${d.scope}` }), spark(CPU_HIST),
        el("div", { class: "cores" }, d.cpu.cores.map((c, i) => el("div", { class: "core", title: `CPU ${i}: ${c} %` }, el("i", { style: { height: c + "%" } }))))));
    }
    if (d.memory) secs.push(el("div", { class: "isec mem" }, el("h4", { text: "Memory" }),
      el("div", { class: "irow" }, el("span", { text: `${d.memory.used_gb} / ${d.memory.total_gb} GB in use (${d.memory.pct} %) · swap ${d.memory.swap_used_gb} GB` }), bar(d.memory.pct, d.memory.pct >= 90 ? "hot" : ""))));
    // CFG-1712: every card of this machine, each with its own lease (the Z8 has two); a server without "gpus" as before
    if (d.gpus?.length) for (const g of d.gpus) secs.push(gpuSection(d.gpus.length > 1 ? `GPU ${g.index} · ${g.name}` : `GPU · ${g.name}`, g, g.lease));
    else if (d.gpu && !d.gpus) secs.push(gpuSection(`GPU · ${d.gpu.name}`, d.gpu, d.leases));
    // CFG-1314 (the DEV: "performance needs to show the z8 data as well"): each other machine after this PC — CPU, memory, every
    // card with its own lease; a line when it does not answer (or its first read is still under way)
    for (const m of d.machines || []) {
      if (!m.up) { secs.push(el("div", { class: "isec" }, el("h4", { text: m.name }), el("div", { class: "w", text: m.pending ? `reading the ${m.name} …` : `the ${m.name} does not answer` }))); continue; }
      if (m.cpu) {
        const h = (MACHINE_HIST[m.name] ||= []);
        h.push(m.cpu.total);
        if (h.length > 120) h.shift();
        secs.push(el("div", { class: "isec" }, el("h4", { text: `${m.name} · CPU · ${m.cpu.total} % · ${m.cpu.cores.length} logical processors` }), spark(h),
          el("div", { class: "cores" }, m.cpu.cores.map((c, i) => el("div", { class: "core", title: `CPU ${i}: ${c} %` }, el("i", { style: { height: c + "%" } }))))));
      }
      if (m.memory) secs.push(el("div", { class: "isec mem" }, el("h4", { text: `${m.name} · Memory` }),
        el("div", { class: "irow" }, el("span", { text: `${m.memory.used_gb} / ${m.memory.total_gb} GB in use (${m.memory.pct} %) · swap ${m.memory.swap_used_gb} GB` }), bar(m.memory.pct, m.memory.pct >= 90 ? "hot" : ""))));
      for (const g of m.gpus || []) secs.push(gpuSection(`${m.name} · GPU ${g.index} · ${g.name}`, g, g.lease));
    }
    secs.push(el("div", { class: "isec" }, el("h4", { text: "Accounts (7-day usage)" }), d.accounts.map((a) =>
      el("div", { class: "irow" }, el("span", { text: `${a.active ? "● " : ""}${a.alias} · ${a.pct ?? "?"} % · resets in ${a.resets_in}` }), bar(a.pct || 0, a.pct >= 90 ? "hot" : "")))));
    secs.push(el("div", { class: "isec" }, el("h4", { text: "Background jobs" }), d.jobs.length ? d.jobs.map((j) => el("div", { class: "iline", text: `${j.name} · ${j.hours} h` })) : el("div", { class: "w", text: "none" })));
    secs.push(el("div", { class: "isec" }, el("h4", { text: "Storage" }), d.disks.map((k) =>
      el("div", { class: "irow" }, el("span", { text: `${k.label} · ${k.free} GB free of ${k.size}` }), bar(k.pct, k.pct >= 90 ? "hot" : "")))));
    return secs;
  },
  infrastructure: async () => {
    const d = await (await fetch("/api/infrastructure")).json();
    return [el("div", { class: "isec" }, el("h4", { text: "Machines and servers" }), d.hosts.map((h) =>
      el("div", { class: "host" + (h.up ? " up" : ""), title: `${h.host}:${h.port} — a port check, never a login` }, el("span", { class: "dot" }),
        el("span", { text: h.name }), el("small", { text: h.up ? `${h.ms} ms` : "not reachable" })))),
      el("div", { class: "isec" }, el("h4", { text: "Fleet services" }), el("div", { class: "host" + (d.afd ? " up" : "") }, el("span", { class: "dot" }),
        el("span", { text: "AFD (tasks, leases, Telegram)" }), el("small", { text: d.afd ? "answering" : "not answering" })))];
  },
  home: async () => {   // the top bar's House (CFG-1407: "Home" is the Coordinator's tab)
    const d = await (await fetch("/api/home")).json();
    return [el("div", { class: "isec home-auto" }, el("h4", { text: "House automation" }), el("div", { class: "w", text: d.automation.note })),
      el("div", { class: "isec" }, el("h4", { text: "Devices" }), d.devices.map((h) =>
        el("div", { class: "host" + (h.up ? " up" : "") }, el("span", { class: "dot" }), el("span", { text: h.name }), el("small", { text: h.up ? "on" : "off or unreachable" }))))];
  },
};
async function refreshPanel() {
  if (!PANEL) return;
  const p = PANEL, secs = await PANELS[p]();
  if (PANEL === p) $("#infra").replaceChildren(...secs);
}
function openPanel(p) {
  const box = $("#infra");
  PANEL = PANEL === p ? null : p;
  document.querySelectorAll("#topnav button").forEach((b) => b.classList.toggle("on", b.dataset.p === PANEL));
  $("#acct")?.classList.toggle("on", PANEL === "account");   // the account chip opens its panel like these (UN-115) …
  box.classList.toggle("at-acct", PANEL === "account");      // … right under itself, at the top right
  box.hidden = !PANEL;
  if (PANEL) { box.replaceChildren(el("div", { class: "w", text: PANEL === "infrastructure" ? "Checking the machines …" : "Reading …" })); refreshPanel(); }
  panelTicks();
}
// each names the panel it opens (aria-controls): a docked website's window steps aside while it is open (CFG-1587, dock-ui.js)
document.querySelectorAll("#topnav button").forEach((b) => { b.setAttribute("aria-controls", "infra"); b.onclick = () => openPanel(b.dataset.p); });
// the open panel's refresh: Performance every 3 s, the others every 30 s, Settings never — and no timer at all while no panel
// is open, none while the page is hidden (CFG-1392, quiet.js)
let panelTimer = null;
function panelTicks() {
  panelTimer?.stop(); panelTimer = null;
  if (PANEL === "performance") panelTimer = Quiet.every(3000, refreshPanel);
  else if (PANEL && PANEL !== "settings") panelTimer = Quiet.every(30000, refreshPanel);
}

// ---------- the top right (CFG-1251): moon | minimize | re-pack | × ----------
// the DEV ~23:3x: "the top right symbols (moon for night care mode, then i dont remember what we already specified, and far right
// the x button"; the order from the DEV ~21:0x (UN-086): minimize | re-pack (UN-084's refresh icon) | ×. Minimize is native-only,
// greyed in the browser (UN-086), and still answers; × opens the power menu, whose every entry answers "not yet implemented".
// The account chip and the moon with its ▾ are real (CFG-1259): night-ui.js wires them.
// CFG-1728 (the owner 2026-12-23: "afos needs a fullscreen button top right, so i can fullscreen its browser tab and unfullscreen
// it"): the AFOS tab in and out of the browser's fullscreen; its label follows the state, also when fullscreen ends by Esc
const fsBtn = document.querySelector("#bar [data-tr='fullscreen']");
function fsShow() {
  const on = !!document.fullscreenElement;
  fsBtn.setAttribute("aria-label", on ? "Leave full screen" : "Full screen");
  fsBtn.title = fsBtn.getAttribute("aria-label");
  fsBtn.setAttribute("aria-pressed", String(on));
  fsBtn.classList.toggle("fs-on", on);
}
if (fsBtn) {
  fsBtn.onclick = (e) => {
    e.stopPropagation();
    const p = document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen();
    p?.catch?.((err) => toast(`Full screen refused by the browser (${err.name})`, 4500));
  };
  document.addEventListener("fullscreenchange", fsShow);
  fsShow();
}
for (const b of document.querySelectorAll("#bar .bar-right [data-tr]")) {
  const k = b.dataset.tr;
  if (!Nyi.ALL[k]) continue;
  b.setAttribute("aria-label", Nyi.what(k));
  b.classList.toggle("off", !!Nyi.ALL[k].greyed);
  if (k === "power") b.onclick = (e) => { e.stopPropagation(); popMenu("powermenu", b, "Power", Nyi.GROUPS.power, "right"); };
  else { b.dataset.nyi = k; b.classList.add("nyi"); b.onclick = (e) => { e.stopPropagation(); toast(Nyi.message(k), 4500); }; }
}

// ---------- boot ----------
$("#tb-start").onclick = startMenu;
// CFG-1392 (the DEV: "is there a way to save on compute while afos window is minimized or tab in background"): every periodic
// timer runs through Quiet.every — no fetch and no redraw while the page is hidden, and one catch-up of each that fell due
// when it is shown again (quiet.js). The only timer left running hidden is Listen mode's microphone loop (listenStart): a
// listening mode he switched on, which must still hear him while AFOS is minimized.
loadApps(); Quiet.every(20000, loadApps);
loadServices(); Quiet.every(30000, loadServices);
loadCal(); Quiet.every(120000, loadCal);
msgsLoad(); Quiet.every(120000, msgsLoad); Quiet.minutely(msgTimes);   // the messages tabs, polled like the calendar (CFG-1347)
if (nextTab === "month") loadMonth();
if (nextTab === "board") loadBoard();
Quiet.every(120000, () => { if (nextTab === "board") loadBoard(); if (nextTab === "month") loadMonth(); });
clock(); Quiet.minutely(clock);   // at each whole minute (it shows HH:MM), not every 15 s
// "/" jumps to the chat box from anywhere but a text field — a question card's answer field included (CFG-1365: "and/or" in
// the card moved the cursor to the chat box)
document.addEventListener("keydown", (e) => { if (e.key === "/" && !typing()) { e.preventDefault(); $("#chat-in")?.focus(); }
  if (e.key === "Escape") { for (const id of ["drawer", "personamenu", "brainmenu", "powermenu", "tabmenu", "nightmenu", "loopmenu"]) $("#" + id).hidden = true; } });
// the badge's own poll (pollPersona): every 3 s while it is the expanded badge, no timer otherwise (CFG-1392; renderBadge
// switches it)
let personaTimer = null;
function personaTicks(on) {
  if (on && !personaTimer) personaTimer = Quiet.every(3000, pollPersona);
  else if (!on && personaTimer) { personaTimer.stop(); personaTimer = null; }
}
// care, loop, AFK, DND, the usage and the long-running tasks (CFG-1259, CFG-1269): every 5 s, redrawing only the top bar and
// the tabs' marks when anything changed (night-ui.js)
loadFS(); Quiet.every(5000, loadFS);
// not while typing in the chat or in a question card (CFG-1365), working in a website widget (its address field, or the
// site itself: CFG-1230), or typing in a pane's input box. CFG-1440: only its input box — any focused element in a pane (a button
// that kept the focus after his click: the browser's pane's "+", a ×) held this look off for as long as nothing else took the
// focus, so a pane removed elsewhere could stay drawn
const deskLookOk = () => $("#drawer").hidden && $("#overlay").hidden && document.activeElement?.id !== "chat-in" &&
  !document.activeElement?.closest?.(".area.web, .qcard, .area.pane .pane-in") && !ctrlHeld();
Quiet.every(60000, () => { if (deskLookOk()) load(true); });
// CFG-1395 decides "AFOS is running" from the page's activity (sessions then hand their questions to AFOS): while the page is
// hidden, and only then, one heartbeat a minute — GET /api/afos-alive, nothing else, no DOM — the one request a hidden page
// makes (CFG-1392); closing or reloading the page says so at once (a beacon). Shown again, the polls catch up at once.
let aliveTimer = 0;
document.addEventListener("visibilitychange", () => {
  clearInterval(aliveTimer); aliveTimer = 0;
  if (document.hidden) aliveTimer = setInterval(() => { fetch("/api/afos-alive").catch(() => {}); }, 60000);
});
addEventListener("pagehide", () => { try { navigator.sendBeacon("/api/afos-alive", JSON.stringify({ gone: true })); } catch { /* no beacon */ } });
webProbe();   // whether the AFOS frames extension is on (CFG-1229): the website widgets need to know before they draw a frame
Quiet.every(4000, () => { if (S) refreshTab(); });
window.speechSynthesis?.getVoices();
load();
