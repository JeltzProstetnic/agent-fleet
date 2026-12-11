"use strict";
// The docked browser on the desk (CFG-1328, the DEV Q-1328-9; fix round 2026-12-07) — the DOM half: static/dock.js is the logic,
// aos/dock.py the server's, the afos-hands extension opens and places the windows (extension/afos-hands/geom.js). In the chat
// the browser is one tab (Dock.TAB) whose content area is a slot a docked Chrome window covers; the website buttons in the
// chat's tab row are the docked windows — since CFG-1401 one per website AFOS opened, never merged by site, and since its
// part 2 (the DEV Q-1401-WINDOWS "One window per AFOS tab") each a Chrome window of its own whose tab strip holds what that site
// opened; a click shows that window in the slot and the one shown steps aside (hidden, CFG-1389); an overflow ▾ for what does
// not fit. The page sends CSS pixels only — the slot's rect, innerWidth/innerHeight, where its window starts, and AFOS's area
// between its bars, where a pseudo-maximized window goes (CFG-1409) — on every redraw, resize, scroll and visibility change
// and 4×/s while the browser is the chat's tab (moving the AFOS window fires no event). The window is hidden when another tab
// is picked, the desktop changes, the chat is not on the desk, an AFOS menu or panel opens over the slot (over the area, while
// it is pseudo-maximized), the Ctrl map is up, or the AFOS page is hidden. A window or tab he closes takes its button along
// (the DEV: "the websites i already closed should not stay in the tabs"). Loads before app.js and touches its globals (S, el, api,
// activeTab, openTab, …) only when called.
// CFG-1440 (the user: "closing the last browser in this tab made the whole tab unusable because it show no favorites and provides
// no other way to add new chrome windows"; "trying to open a new website in THIS (coordinator) tab, opens it in the stranded web
// browser widget instead ... no more browser tabs can be opened in the chat tab, and the browsers in the web widget get no tab
// buttons so i cannot navigate between two sites open there"): every docked window lives in one place — the chat's tab row, or the
// browser's pane (Dock.split; the server flags the pane's). A website opened from the chat ("+" › Website, a bookmark, the
// YouTube button) is a tab of the chat's own, also while the browser is a pane; one opened from the pane (its "+", its launcher)
// is the pane's; each place draws its own buttons, redrawn whenever the mirror changes. AFOS shows one docked window at a time
// (Dock.host: where it shows); the other place shows its buttons and a launcher — the favourites and "+ Website" — as does a
// place with no website left: never a dead tab.
// opening: the website being opened ({text} | {blank}, where, body: the request once sent) until its answer; focus: where his
// last click on the docked browser was; last: per place, the window this page showed there last; showing / where: the window
// shown now and its place; fresh: the windows just opened that the mirror does not list yet (two quick opens: two)
const DOCK = { shown: false, sig: null, error: null, failAt: 0, timer: 0, opening: null, focus: "chat", last: { chat: null, pane: null },
  showing: null, where: null, fresh: [], ask: false };   // ask: his click on a website button — a show goes, whatever is shown
const DOCK_Q = [];
const DOCK_FRESH_MS = 5000;   // a window just opened counts this long before the mirror lists it
let dockBusy = false;
// what AFOS draws over the desk: while one of them overlaps the slot the window steps aside, or it would hide it
const DOCK_COVERS = "#tabmenu, #webmenu, #bmmenu, #powermenu, #startmenu, #personamenu, #brainmenu, #drawer, #overlay, #infra, #deskmenu, " +
  "#deskpick, #deskedit, #nightmenu, #loopmenu, #conpop, #peek, #edgemenu, #edges .epanel.open";   // an open edge panel (CFG-1346)
const DOCK_RETRY_MS = 5000;   // a show that failed (no paired browser) is asked again this often, not 4×/s
const dockTabs = () => (S && S.dock && Array.isArray(S.dock.tabs) ? S.dock.tabs : []);   // every docked tab, flat
function dockWins() {   // the docked windows: one per website AFOS opened (CFG-1401 part 2) — and those just opened, until the mirror has them
  const ws = Dock.windows(S && S.dock), now = Date.now();
  // one the mirror listed is the mirror's from then on (closed later, it is simply gone); one never listed counts DOCK_FRESH_MS
  if (DOCK.fresh.length) DOCK.fresh = DOCK.fresh.filter((f) => now - f.at <= DOCK_FRESH_MS && !ws.some((w) => w.id === f.id));
  return [...ws, ...DOCK.fresh.map((f) => ({ id: f.id, tabs: [{ id: Number.isInteger(f.tab) ? f.tab : 0, url: "", title: "", active: true }], max: false,
    ...(f.where === "pane" ? { pane: true } : {}) }))];
}
const dockCurrent = () => (S && S.dock && Number.isInteger(S.dock.current) ? S.dock.current : null);   // the one AFOS shows
const dockSplit = () => Dock.split(dockWins(), dockPaned());   // CFG-1440: the chat's websites and the pane's
function dockWhere() {   // CFG-1440: where the docked website shows (host) and which (pick: a window, null for that place's launcher)
  const sp = dockSplit(), o = DOCK.opening;
  const host = Dock.host({ focus: DOCK.focus, chatOn: Dock.isDock(activeTab), chat: sp.chat.length, pane: sp.pane.length, paned: dockPaned(),
    opening: o ? o.where : null });
  return { host, sp, pick: host && !o ? Dock.choose(sp[host], DOCK.last[host], dockCurrent()) : null };
}
function dockSetCurrent(win) {   // his click, an open's answer: that window is the one shown — its button lit before the next look
  if (!Number.isInteger(win) || !S) return;
  S.dock = { ...(S.dock || {}), current: win };
  dockRedraw();
}
// the website buttons where they are — the chat's tab row, the pane's header — and what each slot says (CFG-1440: whenever the
// mirror changes, not only when the desk is drawn again)
function dockRedraw() {
  const row = document.querySelector(".area.chat .tabs");
  if (row) row.replaceWith(tabBar());
  const ps = document.querySelector("#desk .area.pane[data-tab='web:dock'] .psites");
  if (ps) ps.replaceChildren(...dockPaneButtons());
  dockSlotFill();
  requestAnimationFrame(dockFit);
}
try { localStorage.removeItem("aos.dockOwn"); } catch {}   // part 1's list of the tabs AFOS opened: each is a window of its own now
const dockGroups = () => Dock.buttons(Dock.windows(S && S.dock), dockCurrent());   // the website buttons, in the order he opened them
function dockIcon(url) {   // a bookmark's own icon for the site, else a globe — never a fetch from the site
  let o = null;
  try { o = new URL(url).origin; } catch { return WEB_GLOBE; }
  const fav = (APPS.favourites || []).find((f) => f.icon && (() => { try { return new URL(f.url).origin === o; } catch { return false; } })());
  return fav ? `/api/icon/${fav.id}.png` : WEB_GLOBE;
}

function slotRect(s) {
  if (!s || !s.getClientRects().length) return null;
  const r = s.getBoundingClientRect();
  return r.width > 0 && r.height > 0 ? { left: r.left, top: r.top, width: r.width, height: r.height } : null;
}
function dockSlot() {   // the slot's rect in CSS px, or null when the chat shows no browser slot
  return slotRect(document.querySelector(".area.chat .dockslot"));
}
// the browser dragged out of the chat as a pane (CFG-1373, panes-ui.js): its window follows that pane's slot instead — not while
// the pane is folded into a closed edge panel
function dockPaneSlot() {
  const s = document.querySelector("#desk .area.pane .dockslot");
  return s && !s.closest(".epanel:not(.open)") ? slotRect(s) : null;
}
function dockCovered(slot) {
  if (!slot) return false;
  if (document.body.classList.contains("ctrl")) return true;   // the Ctrl map: widgets are being arranged
  if (document.body.classList.contains("dnd")) return true;   // a drag with its placeholders (CFG-1373, dnd-ui.js)
  const rects = [...document.querySelectorAll(DOCK_COVERS)].filter((n) => !n.hidden && n.getClientRects().length)
    .map((n) => n.getBoundingClientRect());
  return Dock.covered(slot, rects);
}
// CFG-1409 (the DEV: "maximizing (p3) should pseudo maximize the chrome tab ... within afos, so that only top and bottom bar remain
// visible"): AFOS's area between its top bar and its bottom bar, where a pseudo-maximized docked window goes
function dockAreaRect() {
  const r = (sel) => { const n = document.querySelector(sel); return n && !n.hidden && n.getClientRects().length ? n.getBoundingClientRect() : null; };
  return Dock.area(r("#bar"), r("#taskbar"), { width: innerWidth, height: innerHeight });
}
function dockGeo(slot) {
  const area = dockAreaRect();
  return { slot, inner: { width: innerWidth, height: innerHeight }, at: { x: screenX, y: screenY }, ...(area ? { area } : {}) };
}

function dockSync() {
  if (typeof S === "undefined" || !S) return;   // app.js (S, activeTab) has not run yet: a resize during the load
  const chatSlot = dockSlot(), paned = dockPaned();
  if (typeof officeSync === "function") officeSync(chatSlot, dockCovered(chatSlot));   // a docked LibreOffice document (CFG-1348, office-ui.js)
  // CFG-1440: the place it shows in — the chat's slot, or the browser's pane's (CFG-1373) — and which window
  const w = dockWhere(), o = DOCK.opening;
  const slot = w.host === "pane" ? dockPaneSlot() : w.host === "chat" ? chatSlot : null;
  // pseudo-maximized (CFG-1409): it covers AFOS's area between the bars — what AFOS opens there makes it step aside
  const cov = dockCovered(slot && w.pick && w.pick.max === true ? dockAreaRect() || slot : slot);
  const p = Dock.plan({ active: o || w.pick ? Dock.TAB : null, visible: document.visibilityState === "visible", slot, covered: cov, shown: DOCK.shown });
  if (p.hide) { dockPost({ op: "hide" }); DOCK.shown = false; DOCK.sig = null; }
  // another website than the one shown (its place's), or his click on a button — also the shown one's: it is placed again
  const id = w.pick ? w.pick.id : null, other = !o && (id !== DOCK.showing || DOCK.ask);
  // what he asked for (an open, a button, another place) always goes; only the automatic re-show waits after a failure
  if (p.show && (o || other || !(DOCK.error && Date.now() - DOCK.failAt < DOCK_RETRY_MS))) {
    const geo = dockGeo(slot), sig = JSON.stringify(geo);
    if (o && !o.body) {   // a new website: a docked window of its own, the pane's when opened there (CFG-1440)
      o.body = { op: "open", ...(o.blank ? { blank: true } : { text: o.text }), ...(o.where === "pane" ? { pane: true } : {}), ...geo, owner: document.title };
      dockPost(o.body);
      DOCK.shown = true; DOCK.sig = sig;
    } else if (!o && (!DOCK.shown || sig !== DOCK.sig || other)) {
      dockPost({ op: "show", ...geo, owner: document.title, ...(id !== null ? { win: id } : {}) });   // that website's window, in its place
      DOCK.showing = id; DOCK.where = w.host; DOCK.last[w.host] = id; DOCK.ask = false;
      DOCK.shown = true; DOCK.sig = sig;
      if (id !== null && id !== dockCurrent()) dockSetCurrent(id);   // its button lit now
    }
  }
  dockSlotFill();
  dockPoll(Dock.isDock(activeTab) || Dock.isDoc(activeTab) || paned);
  dockWatch();
}
// CFG-1392 (the DEV 2026-12-09: "dockSync 250 ms while docked — needed only while the slot moves/resizes?"): what moves or covers
// the docked window arrives as events — the page's redraws (render calls dockSync), a resize, a scroll, the page hidden or
// shown (the listener below: the window hides once and comes back once, nothing meanwhile), the slot resized (a
// ResizeObserver), an AFOS menu or panel opening over it and the Ctrl map (a MutationObserver on their hidden / class /
// style), the docked window's tabs or documents changing (dockTabsLoad). Only the AFOS window itself moved across the screen
// fires nothing in a page: for that alone a look at screenX / screenY / the inner size 4×/s while the browser is shown — two
// numbers, no layout — and the full sync only when they changed, or when a failed show is due again (DOCK_RETRY_MS).
let dockPos = "", dockRO = null, dockMO = null, dockRObs = new Set();
function dockProbe() {
  const pos = `${screenX},${screenY},${innerWidth},${innerHeight}`;
  if (pos !== dockPos || (DOCK.error && Date.now() - DOCK.failAt >= DOCK_RETRY_MS)) { dockPos = pos; dockSync(); }
}
function dockObserve(on) {
  dockRO?.disconnect(); dockMO?.disconnect(); dockRO = dockMO = null; dockRObs = new Set();
  if (!on) return;
  dockRO = new ResizeObserver(() => dockSync());
  dockMO = new MutationObserver(() => dockSync());
  dockMO.observe(document.body, { attributes: true, attributeFilter: ["class"] });   // the Ctrl map, a drag (body.ctrl, body.dnd)
  for (const sel of DOCK_COVERS.split(",").map((s) => s.trim().split(" ")[0])) {
    const n = document.querySelector(sel);
    if (n) dockMO.observe(n, { attributes: true, subtree: sel === "#edges", attributeFilter: ["hidden", "class", "style"] });
  }
}
function dockSlots() {   // the slots on the page now: a redraw makes new ones, the ResizeObserver follows them
  if (!dockRO) return;
  for (const s of document.querySelectorAll(".dockslot")) if (!dockRObs.has(s)) { dockRObs.add(s); dockRO.observe(s); }
}
function dockPoll(on) {
  if (on && !DOCK.timer) { DOCK.timer = Quiet.every(250, dockProbe); dockObserve(true); }
  else if (!on && DOCK.timer) { DOCK.timer.stop(); DOCK.timer = 0; dockObserve(false); }
  dockSlots();
}
// the docked window's tabs (dockTabsLoad): every 2 s while there is a docked window or document, else every 30 s — while
// there is none, only this page opens one (dockOpen, officeOpen look at once), or another AFOS page (CFG-1392)
let dockFast = null;
function dockWatch() {
  const d = typeof S !== "undefined" && S ? S.dock || {} : {}, live = dockTabs().length > 0 || !!d.window || (d.docs || []).length > 0;
  if (live && !dockFast) dockFast = Quiet.every(2000, dockTabsLoad);
  else if (!live && dockFast) { dockFast.stop(); dockFast = null; }
}
// one request at a time (the browser's /api/dock and the documents' /api/office); a newer show of the same window replaces
// one still waiting (a window dragged across the screen)
function dockPost(body, path = "/api/dock") {
  const i = DOCK_Q.findIndex((q) => q.path === path && q.body.op === "show" && body.op === "show" && q.body.tab === undefined && q.body.key === body.key);
  if (i >= 0) DOCK_Q[i] = { path, body }; else DOCK_Q.push({ path, body });
  dockPump();
}
async function dockPump() {
  if (dockBusy) return;
  dockBusy = true;
  while (DOCK_Q.length) {
    const { path, body } = DOCK_Q.shift();
    let r;
    try { r = await api(path, body); } catch { r = { ok: false, error: "AFOS did not answer" }; }
    if (path === "/api/dock" && body.op === "open") dockOpened(body, r);   // CFG-1401: a tab of its own, the one shown
    if (path === "/api/dock" && (body.op === "show" || body.op === "open")) dockAnswer(r);
    if (path === "/api/dock" && (body.op === "open" || body.op === "close")) setTimeout(dockTabsLoad, 400);   // its new or closed tab, soon
  }
  dockBusy = false;
}
function dockOpened(body, r) {   // an open's answer: the new window is its place's (CFG-1440), the one shown, its button lit at once
  if (DOCK.opening && DOCK.opening.body === body) DOCK.opening = null;
  if (!r || !r.ok || !Number.isInteger(r.window)) { dockSlotFill(); return; }
  const where = body.pane === true && dockPaned() ? "pane" : "chat";
  DOCK.fresh = [...DOCK.fresh.filter((f) => f.id !== r.window), { id: r.window, tab: r.tab, where, at: Date.now() }];
  DOCK.showing = r.window; DOCK.where = where; DOCK.last[where] = r.window; DOCK.focus = where;
  dockSetCurrent(r.window);
  requestAnimationFrame(dockSync);   // a slot that moved meanwhile: the window follows
  setTimeout(() => { if (S && !Dock.windows(S.dock).some((w) => w.id === r.window)) dockTabsLoad(true); }, DOCK_FRESH_MS + 200);   // never listed: its button goes
}
function dockAnswer(r) {
  if (r && r.gone) {   // he closed the window shown: its button goes — in the chat, the chat back to Home
    if (DOCK.where === "chat") dockLeave(); else { DOCK.shown = false; DOCK.sig = null; DOCK.showing = null; }
    dockTabsLoad();
    return;
  }
  const err = r && r.ok ? null : (r && r.error) || "the browser could not be opened";
  if (err) { DOCK.failAt = Date.now(); DOCK.sig = null; }
  if (err !== DOCK.error) { DOCK.error = err; dockSlotFill(); }
}
function dockLeave() {   // the chat's website is gone: the chat goes back to the Coordinator, the buttons are redrawn
  DOCK.shown = false; DOCK.sig = null; DOCK.showing = null;
  if (Dock.isDock(activeTab) && !(DOCK.opening && DOCK.opening.where === "chat")) openTab(S.coordinator);
  else dockRedraw();
}
let dockAsked = 0, dockTook = 0;   // the looks asked and the newest one taken: an older answer that comes after a newer one is dropped
async function dockTabsLoad(force) {   // the window's tabs as the extension reported them — the website buttons (dockWatch: how often)
  if (typeof S === "undefined" || !S || document.visibilityState !== "visible") return;
  const n = ++dockAsked;
  let v;
  try { v = await (await fetch("/api/dock")).json(); } catch { return; }
  if (n < dockTook) return;
  dockTook = n;
  if (!v || (force !== true && JSON.stringify(v) === JSON.stringify(S.dock))) return;   // force: a just-opened window's time ran out
  // the chat's website shown, when the last look had it (a window just opened counts until the mirror has it: never "gone"
  // before it came)
  const was = DOCK.where === "chat" && DOCK.showing !== null && dockSplit().chat.some((w) => w.id === DOCK.showing) ? DOCK.showing : null;
  S.dock = v;
  dockWins();   // the just-opened windows the mirror lists now are its own (the list is pruned there)
  dockWatch();
  if (typeof calNowApply === "function") calNowApply();   // a call tab that opened stops its meeting's blinking (CFG-1374)
  const doc = Dock.docKey(activeTab);   // a docked document whose window he closed (CFG-1348): the chat goes back too
  if (doc && !(v.docs || []).some((d) => d.key === doc)) { OFFICE.shown = null; return openTab(S.coordinator); }
  // the chat on the browser with no website of its own left, or the one it showed closed (its window, or its last tab) while
  // others stay: the chat goes back to Home, as when he closes any tab he is on — no other website pops up by itself (CFG-1401
  // part 2). The pane's websites are the pane's: a pane with none left shows its launcher (CFG-1440)
  const chat = dockSplit().chat;
  if (Dock.isDock(activeTab) && !(DOCK.opening && DOCK.opening.where === "chat") && (!chat.length || (was !== null && !chat.some((w) => w.id === was)))) return dockLeave();
  dockRedraw();
  requestAnimationFrame(() => { dockFit(); dockSync(); });   // a document that became ready is placed now
}
Quiet.every(30000, () => { if (!dockFast) dockTabsLoad(); });   // the slow look; the 2-s one runs while something is docked (dockWatch). Never while hidden
// what a slot says behind the window — seen only while it opens, or when it cannot — and, CFG-1440, when its place shows no
// website: its launcher (the user: "closing the last browser in this tab made the whole tab unusable because it show no favorites
// and provides no other way to add new chrome windows") — why it is empty, "+ Website" and the favourites, each opening there
function dockSlotEl(where) {   // where: "chat" (the chat's body while the browser is its tab) or "pane" (the browser's pane, CFG-1373)
  return el("div", { class: "dockslot", "data-where": where }, el("div", { class: "docknote" }), el("div", { class: "dockidle", hidden: true }));
}
function dockSlotFill() {
  if (typeof S === "undefined" || !S) return;
  const w = dockWhere();
  for (const slot of document.querySelectorAll(".area.chat .dockslot, #desk .area.pane[data-tab='web:dock'] .dockslot")) {
    const where = slot.closest(".area.pane") ? "pane" : "chat", n = slot.querySelector(".docknote"), idle = slot.querySelector(".dockidle");
    if (!n || !idle) continue;
    if (where === "chat" && Dock.isDoc(activeTab)) {   // a docked LibreOffice document (CFG-1348) uses the chat's slot too
      const doc = typeof officeDoc === "function" ? officeDoc(Dock.docKey(activeTab)) : null;
      Quiet.text(n, `Opening ${doc ? doc.name : "the document"} in LibreOffice here …`); n.classList.remove("err"); idle.hidden = true;
      continue;
    }
    const here = w.host === where && (!!DOCK.opening || !!w.pick);   // its place shows a website (or opens one)
    Quiet.text(n, DOCK.error ? `The browser: ${DOCK.error}` : here ? "Opening the browser here …" : "");
    n.classList.toggle("err", !!DOCK.error);
    n.hidden = !n.textContent;
    dockIdleFill(idle, where, here ? null : w.sp[where].length);
  }
}
function dockIdleFill(idle, where, have) {   // have: how many websites the place has (null: it shows one — no launcher)
  const favs = (APPS.favourites || []).filter((f) => f && f.url);
  const sig = have === null ? "" : `${where}|${have}|${favs.map((f) => f.id + f.icon).join(",")}`;
  if (idle._sig === sig) return;
  idle._sig = sig;
  idle.hidden = have === null;
  if (have === null) { idle.replaceChildren(); return; }
  const why = have ? (where === "pane" ? "Its websites step aside while the chat shows one — click one above to show it here, or open another:"
    : "The docked website shows in the pane now — click a website above to show it here, or open another:")
    : "No website here — open one:";
  idle.replaceChildren(el("div", { class: "di-note", text: why }),
    el("button", { class: "solid di-add", text: "+ Website", title: "your new-tab page, a website of its own here",
      onclick: (e) => { e.stopPropagation(); openBlank(where); } }),
    favs.length ? el("div", { class: "di-favs" }, favs.map((f) => el("button", { class: "di-fav", "data-url": f.url, title: `${f.folder ? f.folder + " / " : ""}${f.name} — ${f.url}`,
      onclick: (e) => { e.stopPropagation(); touch(f.id); openSite(f.url, where); } }, el("img", { src: f.icon ? `/api/icon/${f.id}.png` : WEB_GLOBE, alt: "" }), el("span", { text: f.name }))))
      : el("div", { class: "di-note", text: "No bookmarks found in the browser — type an address with \"+ Website\"." }));
}
function dockArea() {   // the chat's body while the browser is its tab: the slot the window covers
  const slot = dockSlotEl("chat");
  requestAnimationFrame(() => { dockSlotFill(); dockSync(); });
  return slot;
}
// a new website, a docked window of its own: {text} (an address or words) or {blank: true} (his new-tab page). CFG-1440: where —
// "chat" (the chat's tab row: from the chat's "+", a bookmark, the YouTube button), or "pane" (the browser's pane: its "+", its
// launcher); with no pane on the desk, the chat
function dockOpen(what, where = "chat") {
  const at = where === "pane" && dockPaned() ? "pane" : "chat";
  DOCK.opening = { ...what, where: at, body: null }; DOCK.error = null; DOCK.focus = at;
  if (at === "pane" || Dock.isDock(activeTab)) { dockRedraw(); dockSync(); } else openTab(Dock.TAB);
}
const openSite = (text, where) => dockOpen({ text }, where);
const openBlank = (where) => dockOpen({ blank: true }, where);
// a website button: its window in its place — the chat's slot (the chat on the browser) or the pane's — and the one shown steps aside
function dockActivate(win, where = "chat") {
  DOCK.focus = where; DOCK.last[where] = win; DOCK.ask = true;
  dockSetCurrent(win);
  if (where === "pane" || Dock.isDock(activeTab)) dockSync(); else openTab(Dock.TAB);
}
const dockClose = (ids) => dockPost({ op: "close", tabs: ids });
// a line typed below the docked browser goes to the Coordinator session as usual, with the Chrome tab he is viewing (the
// active tab of the window shown: its id is the hands broker's tab id; the server adds its host) — "fill the rest of this
// form" has its target. The line and the answer are in the Coordinator's tab: CFG-1442, the line leaves the box at once and
// waits in the Coordinator's queue, never drawn here (app.js toCoordinator). CFG-1440: the page of the place it was typed in
// (the chat, or the browser's pane) — while that place shows one; under a place whose website stepped aside, no page
async function sendFromDock(text, files, from = activeTab, area = "chat") {   // from: the tab it was typed under — the browser's pane passes its own (CFG-1373), and its key as area
  const where = area === "chat" ? "chat" : "pane", w = dockWhere(), shown = w.host === where && w.pick ? w.pick : null;
  const doc = Dock.docKey(from), t = doc || !shown ? null : Dock.activeOf([shown], shown.id);   // a document: its key
  const page = doc ? { doc } : t ? { tab: t.id } : null;
  return toCoordinator(text, files, { key: Dock.TAB, chips: from, page, area,
    said: `Sent to the Coordinator${doc ? " — about this document" : t ? " — about the page you are viewing" : ""}; its answer comes in its tab` });
}
addEventListener("resize", dockSync);
addEventListener("scroll", dockSync, true);
document.addEventListener("visibilitychange", dockSync);
addEventListener("pagehide", () => {   // AFOS reloads or closes: its window must not stay on screen without it
  if (DOCK.shown) navigator.sendBeacon("/api/dock", new Blob([JSON.stringify({ op: "hide" })], { type: "application/json" }));
});

// ---- the website buttons in the chat's tab row ----------------------------------------------------------------------------
// Q-1328-11 / Q-1328-11-WHERE (the DEV): a tab the fleet's hands are stopped in carries a red "stopped" mark and a Resume; only his
// click on it lifts the stop — POST /api/hands/resume from this page, and the extension wants his press on this very button
// (the data-afos-resume attribute: guard.js relays a trusted press on it from the AFOS tab) before it lets the fleet act again
async function dockResume(tab) {
  let r;
  try { r = await api("/api/hands/resume", { tab }); } catch { r = { ok: false, error: "AFOS did not answer" }; }
  toast(r && r.ok ? "Resumed — the fleet may act in that tab again" : `Not resumed: ${(r && r.error) || "no answer"}`, r && r.ok ? 2600 : 6000);
  dockTabsLoad();
}
function dockStopMark(tab) {
  return [el("span", { class: "stopmark", text: "stopped", title: "The fleet's hands stopped in this tab — only your Resume lets them act here again" }),
    el("button", { class: "resume", text: "Resume", "data-afos-resume": String(tab), title: "Let the fleet act in this tab again",
      onclick: (e) => { e.stopPropagation(); dockResume(tab); } })];
}
// CFG-1401 (the DEV: "chrome has its own control for sub-tabs"; part 2, Q-1401-WINDOWS "One window per AFOS tab"): one per website
// AFOS opened (Dock.buttons) — each a docked window of its own, never merged by site; what a site opened itself is in that
// window's own tab strip, so no ▾ here — the tooltip counts it; × closes the website: its window with every tab in it.
// CFG-1440: the buttons of one place — the chat's tab row ("chat") or the browser's pane's header ("pane"); lit: the one that
// place shows now; a click shows it there
function dockButtons(where = "chat") {
  const w = dockWhere(), lit = w.host === where && w.pick && (where === "pane" || Dock.isDock(activeTab)) ? w.pick.id : null;
  // the mirror's windows: one just opened gets its button once the extension reported it (its page, its address)
  return Dock.buttons(Dock.split(Dock.windows(S && S.dock), dockPaned())[where], lit).map((g) => {
    const on = g.active, t0 = g.tabs[0], n = g.tabs.length - 1;
    const title = `${t0.title || g.label} — ${t0.url || "new tab"}` + (n ? ` · ${n} more tab${n > 1 ? "s" : ""} it opened, in its window's own tab strip` : "") +
      (g.max ? " · maximized within AFOS — maximize it again to put it back here" : "");
    const halt = Dock.stoppedTab(g, S.dock && S.dock.stopped);
    return el("div", { class: "tab site-tab" + (on ? " on" : "") + (halt !== null ? " stopped" : ""), "data-site": g.site, "data-dtab": String(g.key), title,
      onclick: () => dockActivate(g.key, where) },
      el("img", { src: dockIcon(t0.url), alt: "" }), el("span", { class: "tname", text: ChatHead.short(g.label, []) }),
      ...(halt !== null ? dockStopMark(halt) : []),
      el("button", { class: "x", text: "×", title: n ? `close this website — its window and the ${n > 1 ? n + " tabs" : "tab"} it opened` : "close this website",
        onclick: (e) => { e.stopPropagation(); dockClose(g.tabs.map((t) => t.id)); } }));
  });
}
// the browser's pane's header (CFG-1373; CFG-1440): its websites' buttons, and its own "+" — a new website in the pane
const dockPaneButtons = () => [...dockButtons("pane"), el("button", { class: "tab tab-add pane-add", text: "+",
  title: "a new website in this pane — your new-tab page", onclick: (e) => { e.stopPropagation(); openBlank("pane"); } })];
const dockGroupOf = (btn) => dockGroups().find((g) => String(g.key) === btn?.dataset.dtab) || null;   // a website button's AFOS tab
function dockMenu(head, list, anchor) {   // the buttons that did not fit (id: the website's window): a click shows that website
  let m = $("#webmenu");
  if (!m) { m = el("div", { id: "webmenu", class: "dmenu webmenu", hidden: true }); document.body.append(m); }
  if (!m.hidden && m._anchor === anchor) { m.hidden = true; return; }
  m._anchor = anchor;
  m.replaceChildren(el("div", { class: "dm-hd", text: head }), ...list.map((t) => el("button", { class: "dm", "data-tab": t.id, title: t.url || "new tab",
    onclick: (e) => { e.stopPropagation(); m.hidden = true; dockActivate(t.id); } }, el("img", { src: dockIcon(t.url), alt: "" }), el("span", { text: t.title || t.url || "New tab" }))));
  m.hidden = false;
  const r = anchor.getBoundingClientRect();
  m.style.left = `${Math.max(8, Math.min(r.left, innerWidth - m.offsetWidth - 8))}px`;
  m.style.top = `${r.bottom + 6}px`;
  dockSync();
}
document.addEventListener("click", (e) => { const m = $("#webmenu"); if (m && !m.hidden && !m.contains(e.target)) m.hidden = true; });
// "open tabs show up to a certain number" (the DEV): as many website buttons as the row has room for, the rest under "+N ▾"
function dockFit() {
  const row = document.querySelector(".area.chat .tabs");
  if (!row || !row.clientWidth) return;
  row.querySelector(".site-more")?.remove();
  const btns = [...row.querySelectorAll(":scope > .site-tab")];
  btns.forEach((b) => { b.hidden = false; });
  if (row.scrollWidth <= row.clientWidth || !btns.length) return;
  const gap = parseFloat(getComputedStyle(row).columnGap) || 0;
  const others = [...row.children].filter((c) => !btns.includes(c)).reduce((a, c) => a + c.getBoundingClientRect().width + gap, 0);
  const n = Dock.fit(btns.map((b) => b.getBoundingClientRect().width + gap), row.clientWidth - others, 64);
  const rest = btns.slice(n), keys = rest.map((b) => b.dataset.dtab);
  rest.forEach((b) => { b.hidden = true; });
  // one entry per hidden website tab (CFG-1401): its own page's title, a click shows its window
  const tabsOf = dockGroups().filter((g) => keys.includes(String(g.key))).map((g) => ({ ...g.tabs[0], id: g.key }));
  const more = el("button", { class: "tab site-more", text: `+${rest.length} ▾`, title: `${rest.length} more website(s)`,
    onclick: (e) => { e.stopPropagation(); dockMenu("More websites", tabsOf, e.currentTarget); } });
  rest[0].before(more);
}
