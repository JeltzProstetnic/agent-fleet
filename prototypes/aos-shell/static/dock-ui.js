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
const DOCK = { shown: false, sig: null, error: null, failAt: 0, timer: 0, opening: null, want: null };   // want: the window his click asked for
const DOCK_Q = [];
let dockBusy = false;
// what AFOS draws over the desk: while one of them overlaps the slot the window steps aside, or it would hide it
const DOCK_COVERS = "#tabmenu, #webmenu, #bmmenu, #powermenu, #startmenu, #personamenu, #brainmenu, #drawer, #overlay, #infra, #deskmenu, " +
  "#deskpick, #deskedit, #nightmenu, #loopmenu, #conpop, #peek, #edgemenu, #edges .epanel.open";   // an open edge panel (CFG-1346)
const DOCK_RETRY_MS = 5000;   // a show that failed (no paired browser) is asked again this often, not 4×/s
const dockTabs = () => (S && S.dock && Array.isArray(S.dock.tabs) ? S.dock.tabs : []);   // every docked tab, flat
const dockWins = () => Dock.windows(S && S.dock);   // the docked windows: one per website AFOS opened (CFG-1401 part 2)
const dockCurrent = () => (S && S.dock && Number.isInteger(S.dock.current) ? S.dock.current : null);   // the one AFOS shows
function dockSetCurrent(win) {   // his click, an open's answer: that window is the one shown — its button lit before the next look
  if (!Number.isInteger(win) || !S) return;
  S.dock = { ...(S.dock || {}), current: win };
  const row = document.querySelector(".area.chat .tabs");
  if (row) { row.replaceWith(tabBar()); requestAnimationFrame(dockFit); }
}
try { localStorage.removeItem("aos.dockOwn"); } catch {}   // part 1's list of the tabs AFOS opened: each is a window of its own now
const dockGroups = () => Dock.buttons(dockWins(), dockCurrent());   // the website buttons, in the order he opened them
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
  const slot = paned ? dockPaneSlot() : chatSlot;   // the browser as a pane: its pane's slot (CFG-1373)
  // pseudo-maximized (CFG-1409): it covers AFOS's area between the bars — what AFOS opens there makes it step aside
  const cov = dockCovered(slot && Dock.maxed(dockWins(), dockCurrent()) ? dockAreaRect() || slot : slot);
  const p = Dock.plan({ active: paned ? Dock.TAB : activeTab, visible: document.visibilityState === "visible", slot, covered: cov, shown: DOCK.shown });
  if (p.hide) { dockPost({ op: "hide" }); DOCK.shown = false; DOCK.sig = null; }
  // what he clicked (an open, a button) always goes; only the automatic re-show waits after a failure
  if (p.show && (DOCK.opening || DOCK.want !== null || !(DOCK.error && Date.now() - DOCK.failAt < DOCK_RETRY_MS))) {
    const geo = dockGeo(slot), sig = JSON.stringify(geo);
    if (DOCK.opening) { dockPost({ op: "open", ...DOCK.opening, ...geo, owner: document.title }); DOCK.opening = null; }
    else if (!DOCK.shown || sig !== DOCK.sig || DOCK.want !== null) {
      dockPost({ op: "show", ...geo, owner: document.title, ...(DOCK.want !== null ? { win: DOCK.want } : {}) });   // his click: that website's window
      DOCK.want = null;
    }
    DOCK.shown = true; DOCK.sig = sig;
  }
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
    if (path === "/api/dock" && body.op === "open" && r && r.ok) dockSetCurrent(r.window);   // CFG-1401: a chat tab of its own, the one shown
    if (path === "/api/dock" && (body.op === "show" || body.op === "open")) dockAnswer(r);
    if (path === "/api/dock" && (body.op === "open" || body.op === "close")) setTimeout(dockTabsLoad, 400);   // its new or closed tab, soon
  }
  dockBusy = false;
}
function dockAnswer(r) {
  if (r && r.gone) { dockLeave(); dockTabsLoad(); return; }   // he closed the window shown: its button goes, the chat back to Home
  const err = r && r.ok ? null : (r && r.error) || "the browser could not be opened";
  if (err) { DOCK.failAt = Date.now(); DOCK.sig = null; }
  if (err !== DOCK.error) { DOCK.error = err; dockNote(); }
}
function dockLeave() {   // no docked window any more: the chat goes back to the Coordinator, the buttons are redrawn
  DOCK.shown = false; DOCK.sig = null;
  if (Dock.isDock(activeTab) && !DOCK.opening) openTab(S.coordinator);
  else document.querySelector(".area.chat .tabs")?.replaceWith(tabBar());
}
async function dockTabsLoad() {   // the window's tabs as the extension reported them — the website buttons (dockWatch: how often)
  if (typeof S === "undefined" || !S || document.visibilityState !== "visible") return;
  let v;
  try { v = await (await fetch("/api/dock")).json(); } catch { return; }
  if (!v || JSON.stringify(v) === JSON.stringify(S.dock)) return;
  // the website shown, when the last look had it (a window just opened may come in the next one: never "gone" before it came)
  const had = dockTabs().length, cur = dockCurrent(), was = cur !== null && dockWins().some((w) => w.id === cur) ? cur : null;
  S.dock = v;
  dockWatch();
  if (typeof calNowApply === "function") calNowApply();   // a call tab that opened stops its meeting's blinking (CFG-1374)
  const doc = Dock.docKey(activeTab);   // a docked document whose window he closed (CFG-1348): the chat goes back too
  if (doc && !(v.docs || []).some((d) => d.key === doc)) { OFFICE.shown = null; return openTab(S.coordinator); }
  if (had && !v.tabs.length) return dockLeave();
  // the website shown in the chat closed (its window, or its last tab) while others stay: the chat goes back to Home, as when he
  // closes any tab he is on — no other website pops up by itself (CFG-1401 part 2)
  if (Dock.isDock(activeTab) && !dockPaned() && was !== null && !DOCK.opening && !dockWins().some((w) => w.id === was)) return dockLeave();
  document.querySelector(".area.chat .tabs")?.replaceWith(tabBar());
  requestAnimationFrame(() => { dockFit(); dockSync(); });   // a document that became ready is placed now
}
Quiet.every(30000, () => { if (!dockFast) dockTabsLoad(); });   // the slow look; the 2-s one runs while something is docked (dockWatch). Never while hidden
function dockNote() {   // what the slot says behind the window — seen only while it opens, or when it cannot
  const n = document.querySelector(dockPaned() ? "#desk .area.pane .dockslot .docknote" : ".area.chat .dockslot .docknote");   // the browser as a pane (CFG-1373)
  if (!n) return;
  const doc = typeof officeDoc === "function" ? officeDoc(Dock.docKey(activeTab)) : null;
  if (Dock.isDoc(activeTab) && !dockPaned()) { n.textContent = `Opening ${doc ? doc.name : "the document"} in LibreOffice here …`; n.classList.remove("err"); return; }
  n.textContent = DOCK.error ? `The browser: ${DOCK.error}` : "Opening the browser here …";
  n.classList.toggle("err", !!DOCK.error);
}
function dockArea() {   // the chat's body while the browser is its tab: the slot the window covers
  const slot = el("div", { class: "dockslot" }, el("div", { class: "docknote" }));
  requestAnimationFrame(() => { dockNote(); dockSync(); });
  return slot;
}
function dockOpen(what) {   // a new website, a docked window of its own: {text} (an address or words) or {blank: true} (his new-tab page)
  DOCK.opening = what; DOCK.error = null;
  if (Dock.isDock(activeTab) || dockPaned()) dockSync(); else openTab(Dock.TAB);   // the browser as a pane opens it there (CFG-1373)
}
const openSite = (text) => dockOpen({ text });
const openBlank = () => dockOpen({ blank: true });
function dockActivate(win) {   // a website button: the browser in the chat (or its pane, CFG-1373), that website's window in the slot
  DOCK.want = win;
  dockSetCurrent(win);
  if (Dock.isDock(activeTab) || dockPaned()) dockSync(); else openTab(Dock.TAB);
}
const dockClose = (ids) => dockPost({ op: "close", tabs: ids });
// a line typed below the docked browser goes to the Coordinator session as usual, with the Chrome tab he is viewing (the
// active tab of the window shown: its id is the hands broker's tab id; the server adds its host) — "fill the rest of this
// form" has its target. The line and the answer are in the Coordinator's tab.
async function sendFromDock(text, files, from = activeTab) {   // from: the tab it was typed under — the browser's pane passes its own (CFG-1373)
  const doc = Dock.docKey(from), t = doc ? null : Dock.activeOf(dockWins(), dockCurrent()), c = S.coordinator;   // a document: its key
  const page = doc ? { doc } : t ? { tab: t.id } : null;
  const r = await post("/api/chat", { text, ...(files.length ? { files } : {}), ...(page ? { page } : {}) });
  if (r.ok === false || !r.pending) { toast(r.error || r.reply || "Not sent", 6000); return false; }   // the line stays in the box
  attClear(Dock.TAB, files);
  SendQ.took(SENDQ[c] ||= [], SendQ.add(SENDQ[c], text, seenOf(c)).id, r.sent || text);   // waits in the Coordinator's tab (CFG-1366)
  toast(`Sent to the Coordinator${doc ? " — about this document" : t ? " — about the page you are viewing" : ""}; its answer comes in its tab`, 4500);
  return true;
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
// window's own tab strip, so no ▾ here — the tooltip counts it; × closes the website: its window with every tab in it
function dockButtons() {
  return dockGroups().map((g) => {
    const on = Dock.isDock(activeTab) && g.active, t0 = g.tabs[0], n = g.tabs.length - 1;
    const title = `${t0.title || g.label} — ${t0.url || "new tab"}` + (n ? ` · ${n} more tab${n > 1 ? "s" : ""} it opened, in its window's own tab strip` : "") +
      (g.max ? " · maximized within AFOS — maximize it again to put it back here" : "");
    const halt = Dock.stoppedTab(g, S.dock && S.dock.stopped);
    return el("div", { class: "tab site-tab" + (on ? " on" : "") + (halt !== null ? " stopped" : ""), "data-site": g.site, "data-dtab": String(g.key), title,
      onclick: () => dockActivate(g.key) },
      el("img", { src: dockIcon(t0.url), alt: "" }), el("span", { class: "tname", text: ChatHead.short(g.label, []) }),
      ...(halt !== null ? dockStopMark(halt) : []),
      el("button", { class: "x", text: "×", title: n ? `close this website — its window and the ${n > 1 ? n + " tabs" : "tab"} it opened` : "close this website",
        onclick: (e) => { e.stopPropagation(); dockClose(g.tabs.map((t) => t.id)); } }));
  });
}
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
