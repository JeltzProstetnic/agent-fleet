"use strict";
// The docked browser on the desk (CFG-1328, the DEV Q-1328-9; fix round 2026-12-07) — the DOM half: static/dock.js is the logic,
// aos/dock.py the server's, the afos-hands extension opens and places the windows (extension/afos-hands/geom.js). In the chat
// the browser is one tab (Dock.TAB) whose content area is a slot a docked Chrome window covers; the website buttons in the
// chat's tab row are the docked windows — since CFG-1401 one per website AFOS opened, never merged by site, and since its
// part 2 (the DEV Q-1401-WINDOWS "One window per AFOS tab") each a Chrome window of its own whose tab strip holds what that site
// opened; an overflow ▾ for what does not fit. The page sends CSS pixels only — the slot's rect, innerWidth/innerHeight, where its
// window starts, and AFOS's area between its bars, where a pseudo-maximized window goes (CFG-1409) — on every redraw, resize,
// scroll and visibility change and 4×/s while a browser slot is on the desk (moving the AFOS window fires no event). A window
// steps aside when its place is not on the screen (another chat tab, another desktop, the place in a closed edge panel), an AFOS
// menu or panel opens over its slot (over the area, while it is pseudo-maximized), a top-bar menu or panel is open (wherever it
// lies, CFG-1587), the Ctrl map is up, or the AFOS page is
// hidden. A window or tab he closes takes its button along (the DEV: "the websites i already closed should not stay in the tabs").
// CFG-1440 (the user: "closing the last browser in this tab made the whole tab unusable because it show no favorites and provides
// no other way to add new chrome windows"): a place with no website shows its launcher — the favourites and "+ Website".
// CFG-1449 (the user: "having two or more websites open side by side is something every user will expect to work"; "web pages
// should NOT move between layout elements except if dragged by the user"; "we need to keep track of which website was opened in
// which widget, taking into account the possibility of multiple browser widgets and multiple chat widgets and on a fresh start
// we need to reconstruct what was open where it was open"; Q-1449-REMOVE "Close them"): every docked window lives in a PLACE of
// a desktop — the chat ("chat") or one of its browser widgets (a pane key) — and the server keeps that (aos/dock.py homes). Every
// place on the screen shows its own website at the same time (Dock.planAll): a slot per place, each window kept on its own slot,
// only a covered slot's window steps aside. A website opened from a place lives there; only his drag moves it (dnd-ui.js); a
// browser widget removed closes its websites. After a fresh start the buttons come back where they were, and a website Chrome
// did not bring back is reopened in its place (its front one by itself, the others on a click). Loads before app.js and touches
// its globals (S, el, api, activeTab, openTab, …) only when called.
// opening: the website being opened ({text} | {blank}, place, body: the request once sent) until its answer; last: per place, the
// window he showed there last; shown: the windows this page shows now (window → {place, sig}); fresh: the windows just opened
// that the mirror does not list yet; ask: the window of his click — shown again whatever is shown; restoring: the sleeping
// websites being reopened; taken: the windows the server took back that this page acted on (window → its mark, CFG-1808)
const DOCK = { error: null, failAt: 0, timer: 0, opening: null, focus: "chat", last: {}, shown: new Map(), fresh: [], ask: null,
  restoring: new Map(), taken: new Map() };
const DOCK_Q = [];
const DOCK_FRESH_MS = 5000;   // a window just opened counts this long before the mirror lists it
const DOCK_RESTORE_MS = 15000;   // a reopen that did not come back is asked again after this
let dockBusy = false;
// what AFOS draws over the desk: while one of them overlaps a slot that slot's window steps aside, or it would hide it
const DOCK_COVERS = "#tabmenu, #webmenu, #bmmenu, #powermenu, #startmenu, #personamenu, #brainmenu, #drawer, #overlay, #infra, #deskmenu, " +
  "#deskpick, #deskedit, #nightmenu, #loopmenu, #conpop, #peek, #edgemenu, #askdup, #edges .epanel.open, " +   // an open edge panel (CFG-1346); the second-window question (CFG-1455)
  "html.tb-shown #taskbar";   // the auto-hidden taskbar while it is in (CFG-1714)
// CFG-1587 (the user: "the top bar drop down menus show (are partially covered) behind the browser window, except for the
// settings one, all should behave like the settings one and hide the browser first"): what the top bar opens — every control
// in #bar names its menu or panel in aria-controls — puts every docked window aside while it is open, wherever it lies, and
// they come back when it closes; one rule for all of them, read from the bar, so a new top-bar menu only declares its own
const dockBarMenus = () => [...new Set([...document.querySelectorAll("#bar [aria-controls]")]
  .flatMap((n) => n.getAttribute("aria-controls").split(/\s+/)).filter(Boolean))].map((id) => document.getElementById(id)).filter(Boolean);
const dockBarMenuOpen = () => dockBarMenus().some((n) => !n.hidden && n.getClientRects().length > 0);
const DOCK_RETRY_MS = 5000;   // a show that failed (no paired browser) is asked again this often, not 4×/s
const dockTabs = () => (S && S.dock && Array.isArray(S.dock.tabs) ? S.dock.tabs : []);   // every docked tab, flat
const dockDesk = () => (S && S.desktops && S.desktops.active) || null;
// the browser widgets on this desktop (CFG-1449: several at once) — the panes whose tab is the docked browser
const dockPaneKeys = () => Object.entries((S && S.panes) || {}).filter(([, r]) => r && Dock.isDock(r.tab)).map(([k]) => k);
// CFG-1455: each chat widget is a place too — its websites are its own, as the chat's are the chat's
const dockPlaces = () => ["chat", ...dockPaneKeys(), ...chatwIds()];
// the place shows its website now — a browser widget unless it shows the Z8 browser (CFG-1678, viewer-ui.js)
const dockOnBrowser = (place) => (place === "chat" ? Dock.isDock(activeTab) : isChatW(place) ? Dock.isDock(chatwRec(place).active)
  : !(typeof viewerIn === "function" && viewerIn(place)));
// CFG-1689: the desktop's central browser widget — the largest on the screen, else the first (Dock.central); null: none on the desk
function dockCentral() {
  const keys = dockPaneKeys(), areas = {};
  const flag = S && S.roles ? S.roles.presentation : null;   // CFG-1715 S2: the browser widget he made the presentation widget (its ▾)
  if (keys.includes(flag)) return (DOCK.central = flag);
  for (const k of keys) {
    const n = document.querySelector(`#desk .area.pane[data-w='${k}']`);
    const r = n && !n.closest(".epanel:not(.open)") ? slotRect(n) : null;
    if (r) areas[k] = r.width * r.height;
  }
  // nothing measured (the desk is being drawn anew): the last pick while it is still on the desk, so the Z8 browser never hops
  if (!Object.keys(areas).length && keys.includes(DOCK.central)) return DOCK.central;
  return (DOCK.central = Dock.central(keys, areas));
}
function dockWins() {   // the docked windows: one per website AFOS opened (CFG-1401 part 2) — and those just opened, until the mirror has them
  const ws = Dock.windows(S && S.dock), now = Date.now();
  // one the mirror listed is the mirror's from then on (closed later, it is simply gone); one never listed counts DOCK_FRESH_MS
  if (DOCK.fresh.length) DOCK.fresh = DOCK.fresh.filter((f) => now - f.at <= DOCK_FRESH_MS && !ws.some((w) => w.id === f.id));
  return [...ws, ...DOCK.fresh.map((f) => ({ id: f.id, tabs: [{ id: Number.isInteger(f.tab) ? f.tab : 0, url: "", title: "", active: true }], max: false,
    home: { desk: dockDesk(), place: f.place }, front: true }))];
}
const dockCurrent = () => (S && S.dock && Number.isInteger(S.dock.current) ? S.dock.current : null);   // the one AFOS showed last
const dockByPlace = () => Dock.places(dockWins(), dockDesk(), dockPlaces());   // CFG-1449: this desktop's websites by place
// the websites that sleep in a place (CFG-1449: left after a fresh start — Chrome did not bring them back), on this desktop
const dockSleepers = (place) => ((S && S.dock && S.dock.asleep) || []).filter((z) => z && z.place === place && (dockDesk() == null || z.desk === dockDesk()));
const dockPick = (place, by = dockByPlace()) => Dock.pick(by[place], DOCK.last[place], dockSleepers(place));
const dockHas = (place) => (dockByPlace()[place] || []).length > 0 || dockSleepers(place).length > 0;
const dockShownIn = (place) => { for (const [w, s] of DOCK.shown) if (s.place === place) return w; return null; };
function dockSetCurrent(win) {   // his click, an open's answer: that window is the one shown — its button lit before the next look
  if (!Number.isInteger(win) || !S) return;
  S.dock = { ...(S.dock || {}), current: win };
  dockRedraw();
}
// the website buttons where they are — the chat's tab row, each browser widget's header — and what each slot says (CFG-1440: whenever
// the mirror changes, not only when the desk is drawn again)
function dockRedraw() {
  const row = document.querySelector(".area.chat .tabs");
  if (row) row.replaceWith(tabBar());
  for (const k of dockPaneKeys()) {
    const ps = document.querySelector(`#desk .area.pane[data-w='${k}'] .psites`);
    if (ps) ps.replaceChildren(...dockPaneButtons(k));
  }
  for (const k of chatwIds()) {   // each chat widget's tab row carries its own website buttons (CFG-1455)
    const r = document.querySelector(`.area.chatw[data-w='${k}'] .chatw-tabs`);
    if (r) r.replaceWith(chatwTabs(k));
  }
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
function dockSlot() {   // the chat's slot in CSS px, or null when the chat shows no browser slot
  return slotRect(document.querySelector(".area.chat .dockslot"));
}
// a browser widget's slot (CFG-1373, CFG-1449: each its own) — none while the widget is folded into a closed edge panel
function dockPaneSlot(key) {
  const s = document.querySelector(`#desk .area.pane[data-w='${key}'] .dockslot`);
  return s && !s.closest(".epanel:not(.open)") ? slotRect(s) : null;
}
function dockChatwSlot(key) {   // a chat widget's slot while its website shows (CFG-1455) — none folded into a closed edge panel
  const s = dockOnBrowser(key) ? document.querySelector(`.area.chatw[data-w='${key}'] .dockslot`) : null;
  return s && !s.closest(".epanel:not(.open)") ? slotRect(s) : null;
}
const dockSlotOf = (place) => (place === "chat" ? (Dock.isDock(activeTab) ? dockSlot() : null) : isChatW(place) ? dockChatwSlot(place) : dockPaneSlot(place));
function dockCovered(slot) {
  if (!slot) return false;
  if (document.body.classList.contains("ctrl")) return true;   // the Ctrl map: widgets are being arranged
  if (document.body.classList.contains("dnd")) return true;   // a drag with its placeholders (CFG-1373, dnd-ui.js)
  if (dockBarMenuOpen()) return true;   // a menu or panel of the top bar (CFG-1587)
  const rects = [...document.querySelectorAll(DOCK_COVERS)].filter((n) => !n.hidden && n.getClientRects().length)
    .map((n) => n.getBoundingClientRect());
  return Dock.covered(slot, rects);
}
// CFG-1409 (the DEV: "maximizing (p3) should pseudo maximize the chrome tab ... within afos, so that only top and bottom bar remain
// visible"): AFOS's area between its top bar and its bottom bar, where a pseudo-maximized docked window goes
function dockAreaRect() {
  const r = (sel) => { const n = document.querySelector(sel); return n && !n.hidden && n.getClientRects().length ? n.getBoundingClientRect() : null; };
  // CFG-1714: the taskbar auto-hides and overlays — the area ends on its reveal band, which stays free to bring it in
  return Dock.area(r("#bar"), r("#tb-reveal") || r("#taskbar"), { width: innerWidth, height: innerHeight });
}
function dockGeo(slot) {
  const area = dockAreaRect();
  return { slot, inner: { width: innerWidth, height: innerHeight }, at: { x: screenX, y: screenY }, ...(area ? { area } : {}) };
}
// CFG-1449: a pseudo-maximized website covers AFOS's area — the other places' slots are under it, so their windows step aside
function dockMaxedOver(byPlace, places) {
  for (const p of places) if (p.room && p.pick && p.pick.win && p.pick.win.max === true) return p.key;
  return null;
}

// CFG-1676 (the user 2026-12-22: "screenshot only the browser, not the page within. the page within becomes a symbol or something
// on widget background color, the browser controls and title bar etc appear to stay"; Q-1676-FRAME "Drawn frame"): a docked
// window that steps aside ONLY because an AFOS menu, panel or the Ctrl map covers its place used to leave the place empty — the
// browser seemed to vanish. Now its place shows a drawn Chrome-like frame in the window's exact place and size: its tabs (a
// bookmark's icon, else the globe — never a fetch from the site), the active one lit, the address with the host emphasised, the
// page area in the widget's colour with one quiet symbol. Drawn from the mirror this page already has: no capture, no request,
// nothing logged. A pseudo-maximized window's frame lies over AFOS's area, where that window lies; while one is, the other
// places' frames are not drawn (its window covers them). None while a show failed (no window on the screen to stand in for).
const dockSlotNode = (place) => document.querySelector(place === "chat" ? ".area.chat .dockslot"
  : isChatW(place) ? `.area.chatw[data-w='${place}'] .dockslot` : `#desk .area.pane[data-w='${place}'] .dockslot`);
function dockFrames(places, maxed, vis) {
  for (const p of places) {
    const f = DOCK.error ? null : Dock.frame({ win: p.pick && p.pick.win, covered: p.cov && (!maxed || p.key === maxed), visible: vis, slot: p.slot });
    dockFrameDraw(p.slot ? dockSlotNode(p.key) : null, f, f && f.max ? dockAreaRect() : null);
  }
}
function dockFrameDraw(slot, f, area) {   // f: Dock.frame's model, or null (none: the one drawn goes); area: where a maximized one lies
  const n0 = slot && slot.querySelector(":scope > .dockframe");
  if (!f) { n0?.remove(); return; }
  if (!slot) return;
  const n = n0 || slot.appendChild(el("div", { class: "dockframe", "aria-hidden": "true" }));
  n.classList.toggle("max", !!area);
  n.style.cssText = area ? `left:${area.left}px;top:${area.top}px;width:${area.width}px;height:${area.height}px` : "";
  const sig = JSON.stringify([f, (APPS.favourites || []).length]);
  if (n._sig === sig) return;
  n._sig = sig;
  n.replaceChildren(
    el("div", { class: "df-strip" }, el("div", { class: "df-tabs" }, f.tabs.map((t) => el("div", { class: "df-tab" + (t.active ? " on" : "") },
      el("img", { src: dockIcon(t.url), alt: "" }), el("span", { text: t.title })))), el("span", { class: "df-caps", text: "–  □  ✕" })),
    el("div", { class: "df-bar" }, el("span", { class: "df-nav", text: "←  →  ↻" }),
      el("div", { class: "df-addr" }, el("span", { class: "df-pre", text: f.pre }), el("span", { class: "df-host", text: f.host }), el("span", { class: "df-rest", text: f.rest }))),
    el("div", { class: "df-page" }, el("img", { class: "df-sym", src: dockIcon(f.url), alt: "" })));
}

// a new website where it is being opened (a place not on the screen yet waits for its slot) — out of dockSync for its
// 50-line limit (CFG-1676)
function dockOpenPending(places) {
  const op = places.find((p) => p.opening);
  if (!op || op.opening.body || !op.room) return;
  const geo = dockGeo(op.slot);
  op.opening.body = { op: "open", ...(op.opening.blank ? { blank: true } : { text: op.opening.text }), place: op.key, ...geo, owner: document.title,
    ...(Array.isArray(op.opening.tabs) && op.opening.tabs.length ? { tabs: op.opening.tabs } : {}) };   // Chrome's further startup pages (CFG-1469)
  const was = dockShownIn(op.key);   // the server steps it aside; this page counts it as hidden
  if (was !== null) DOCK.shown.delete(was);
  dockPost(op.opening.body);
}

// CFG-1808 (the owner 2026-12-29: "take back it's old windows after a crash or new windows started from the already pseudo-embedded
// browser, just not hide them"; "Always inside it's source widget"): a window the server took back is shown in its widget as his
// click there would be. Counted as shown by this page meanwhile, so the plan below either places it on its widget's slot or —
// its widget not on the screen, or a newer one taken into the same widget — puts it aside like any other website there
function dockTakeBack() {
  for (const t of Dock.takenBack(dockWins(), DOCK.taken, dockDesk(), dockPlaces())) {
    DOCK.taken.set(t.win, t.taken);
    DOCK.last[t.place] = t.win;
    if (!DOCK.shown.has(t.win)) DOCK.shown.set(t.win, { place: t.place, sig: "" });
  }
}

function dockSync() {
  if (typeof S === "undefined" || !S) return;   // app.js (S, activeTab) has not run yet: a resize during the load
  dockTakeBack();
  const chatSlot = dockSlot();
  // TODO CFG-1676: a covered LibreOffice document could leave a drawn frame too (officeSync knows its slot and cover) — out of scope
  if (typeof officeSync === "function") officeSync(chatSlot, dockCovered(chatSlot));   // a docked LibreOffice document (CFG-1348, office-ui.js)
  if (typeof odocSync === "function") odocSync();   // the embedded office's frames over their slots (CFG-1507 C3, officedocs-ui.js)
  // CFG-1449: every place on the screen — the chat while it is on the browser, each browser widget — with its slot and its pick
  const vis = document.visibilityState === "visible", by = dockByPlace(), o = DOCK.opening;
  const places = dockPlaces().map((key) => {
    const slot = dockSlotOf(key), opening = o && o.place === key ? o : null, pick = opening ? null : dockPick(key, by);
    const cov = dockCovered(pick && pick.win && pick.win.max === true ? dockAreaRect() || slot : slot);
    return { key, slot, pick, opening, cov, room: Dock.hasRoom({ slot, visible: vis, covered: cov }) };
  });
  const maxed = dockMaxedOver(by, places);   // a pseudo-maximized one lies over the others' slots: they step aside
  if (maxed) for (const p of places) if (p.key !== maxed) p.room = false;
  dockFrames(places, maxed, vis);   // CFG-1676: a window that steps aside for a cover leaves its drawn frame in its place
  dockOpenPending(places);
  const plan = Dock.planAll({ places, shown: [...DOCK.shown.keys()] });
  const before = [...DOCK.shown].map(([w, s]) => `${w}@${s.place}`).sort().join();
  // CFG-1409 reopened: hidden only because this page is (why: hidden) — the extension asks whether AFOS is gone or only covered
  // (his maximize of the docked window covers AFOS on Windows); covered, nothing is hidden
  for (const w of plan.hide) { DOCK.shown.delete(w); dockPost({ op: "hide", win: w, ...(vis ? {} : { why: "hidden" }) }); }
  const retry = DOCK.error && Date.now() - DOCK.failAt < DOCK_RETRY_MS;
  for (const s of plan.show) {   // each on its own slot; posted again only when its slot moved, or on his click
    const p = places.find((x) => x.key === s.place), geo = dockGeo(p.slot), sig = JSON.stringify(geo), had = DOCK.shown.get(s.win);
    if (had && had.sig === sig && had.place === s.place && DOCK.ask !== s.win) continue;
    if (!had && retry && DOCK.ask !== s.win) continue;   // only the automatic re-show waits after a failure
    DOCK.shown.set(s.win, { place: s.place, sig });
    DOCK.last[s.place] = s.win;
    if (DOCK.ask === s.win) DOCK.ask = null;
    dockPost({ op: "show", ...geo, owner: document.title, win: s.win });
  }
  for (const r of plan.restore) {   // a website Chrome did not bring back: reopened in its place, once (again only after a while)
    const at = DOCK.restoring.get(r.key);
    if (at && Date.now() - at < DOCK_RESTORE_MS) continue;
    DOCK.restoring.set(r.key, Date.now());
    const p = places.find((x) => x.key === r.place);
    dockPost({ op: "open", restore: r.key, place: r.place, ...dockGeo(p.slot), owner: document.title });
  }
  // another window shown somewhere, or one gone from a place: the lit buttons follow at once
  if ([...DOCK.shown].map(([w, s]) => `${w}@${s.place}`).sort().join() !== before) dockRedraw(); else dockSlotFill();
  dockPoll(Dock.isDock(activeTab) || Dock.isDoc(activeTab) || Viewer.isViewer(activeTab) || dockPaneKeys().length > 0 || chatwIds().some(dockOnBrowser));
  if (typeof viewerSync === "function") viewerSync();   // the Z8 browser's viewer plays only while its tab shows (CFG-1302 S3)
  dockWatch();
}
// CFG-1392 (the DEV 2026-12-09: "dockSync 250 ms while docked — needed only while the slot moves/resizes?"): what moves or covers
// the docked windows arrives as events — the page's redraws (render calls dockSync), a resize, a scroll, the page hidden or
// shown (the listener below: the windows hide once and come back once, nothing meanwhile), a slot resized (a ResizeObserver), an
// AFOS menu or panel opening over one and the Ctrl map (a MutationObserver on their hidden / class / style), the docked windows'
// tabs or documents changing (dockTabsLoad). Only the AFOS window itself moved across the screen fires nothing in a page: for that
// alone a look at screenX / screenY / the inner size 4×/s while a browser slot is on the desk — two numbers, no layout — and the
// full sync only when they changed, or when a failed show is due again (DOCK_RETRY_MS).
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
  for (const n of dockBarMenus()) dockMO.observe(n, { attributes: true, attributeFilter: ["hidden", "class", "style"] });   // CFG-1587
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
  const d = typeof S !== "undefined" && S ? S.dock || {} : {}, live = dockTabs().length > 0 || !!d.window || (d.docs || []).length > 0 || (d.asleep || []).length > 0;
  if (live && !dockFast) dockFast = Quiet.every(2000, dockTabsLoad);
  else if (!live && dockFast) { dockFast.stop(); dockFast = null; }
}
// one request at a time (the browser's /api/dock and the documents' /api/office); a newer show of the same window replaces
// one still waiting (a window dragged across the screen) — CFG-1449: of the SAME window only, never another place's
function dockPost(body, path = "/api/dock") {
  DOCK_Q.splice(0, DOCK_Q.length, ...Dock.enqueue(DOCK_Q, { path, body }));   // CFG-1628: the latest show runs last, never before a later hide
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
    if (path === "/api/dock" && (body.op === "show" || body.op === "open")) dockAnswer(r, body);
    if (path === "/api/dock" && (body.op === "open" || body.op === "close" || body.op === "forget")) setTimeout(dockTabsLoad, 400);   // its new or closed tab, soon
  }
  dockBusy = false;
}
function dockOpened(body, r) {   // an open's answer: the new window lives in its place (CFG-1449), the one shown there, its button lit at once
  if (DOCK.opening && DOCK.opening.body === body) DOCK.opening = null;
  if (!r || !r.ok || !Number.isInteger(r.window)) { dockSlotFill(); return; }
  if (body.restore) DOCK.restoring.delete(body.restore);
  const place = typeof body.place === "string" ? body.place : "chat";
  DOCK.fresh = [...DOCK.fresh.filter((f) => f.id !== r.window), { id: r.window, tab: r.tab, place, at: Date.now() }];
  DOCK.shown.set(r.window, { place, sig: JSON.stringify(dockGeo(body.slot)) });
  DOCK.last[place] = r.window; DOCK.focus = place;
  dockSetCurrent(r.window);
  requestAnimationFrame(dockSync);   // a slot that moved meanwhile: the window follows
  setTimeout(() => { if (S && !Dock.windows(S.dock).some((w) => w.id === r.window)) dockTabsLoad(true); }, DOCK_FRESH_MS + 200);   // never listed: its button goes
}
function dockAnswer(r, body) {
  if (r && r.gone) {   // he closed the window shown: its button goes — in the chat, the chat back to Home
    const place = DOCK.shown.get(body.win)?.place;
    DOCK.shown.delete(body.win);
    if (place === "chat") dockLeave();
    dockTabsLoad();
    return;
  }
  const err = r && r.ok ? null : (r && r.error) || "the browser could not be opened";
  if (err) { DOCK.failAt = Date.now(); if (body.op === "show") DOCK.shown.delete(body.win); }
  if (err !== DOCK.error) { DOCK.error = err; dockSlotFill(); }
}
function dockLeave() {   // the chat's website is gone: the chat goes back to the Coordinator, the buttons are redrawn
  for (const [w, s] of DOCK.shown) if (s.place === "chat") DOCK.shown.delete(w);
  if (Dock.isDock(activeTab) && !(DOCK.opening && DOCK.opening.place === "chat")) openFallback(activeTab);   // Home, wherever it is (CFG-1720)
  else dockRedraw();
}
let dockAsked = 0, dockTook = 0;   // the looks asked and the newest one taken: an older answer that comes after a newer one is dropped
async function dockTabsLoad(force) {   // the windows' tabs as the extension reported them — the website buttons (dockWatch: how often)
  if (typeof S === "undefined" || !S || document.visibilityState !== "visible") return;
  const n = ++dockAsked;
  let v;
  try { v = await (await fetch("/api/dock")).json(); } catch { return; }
  if (n < dockTook) return;
  dockTook = n;
  if (!v || (force !== true && JSON.stringify(v) === JSON.stringify(S.dock))) return;   // force: a just-opened window's time ran out
  // the chat's website shown, when the last look had it (a window just opened counts until the mirror has it: never "gone"
  // before it came)
  const chatWas = dockShownIn("chat");
  S.dock = v;
  dockWins();   // the just-opened windows the mirror lists now are its own (the list is pruned there)
  dockWatch();
  if (typeof calNowApply === "function") calNowApply();   // a call tab that opened stops its meeting's blinking (CFG-1374)
  const doc = Dock.docKey(activeTab);   // a docked document whose window he closed (CFG-1348): the chat goes back too
  if (doc && !(v.docs || []).some((d) => d.key === doc)) { delete OFFICE.shown[doc]; return openFallback(activeTab); }
  // a chat widget on a document whose window he closed (CFG-1469): back to its first tab, as the chat goes back to Home
  const docGone = chatwIds().filter((k) => Dock.isDoc(chatwRec(k).active) && !(v.docs || []).some((d) => d.key === Dock.docKey(chatwRec(k).active)));
  for (const k of docGone) { const r = chatwRec(k); delete OFFICE.shown[Dock.docKey(r.active)]; chatwSet(k, { ...r, active: r.tabs.includes(S.coordinator) ? S.coordinator : r.tabs[0] ?? null }, false); }   // Home where it is (CFG-1720)
  if (docGone.length) { render(); return; }
  // a window that closed is shown nowhere any more
  const live = new Set(dockWins().map((w) => w.id));
  for (const w of [...DOCK.shown.keys()]) if (!live.has(w)) DOCK.shown.delete(w);
  // the chat on the browser with no website of its own left, or the one it showed closed (its window, or its last tab) while
  // others stay: the chat goes back to Home, as when he closes any tab he is on — no other website pops up by itself (CFG-1401
  // part 2). A browser widget's websites are its own: one whose shown website closed shows its next; with none left, its launcher
  const chat = dockByPlace().chat || [];
  if (Dock.isDock(activeTab) && !(DOCK.opening && DOCK.opening.place === "chat") &&
      (!dockHas("chat") || (chatWas !== null && !live.has(chatWas) && chat.length))) return dockLeave();
  // a chat widget on its website with none left: back to its first tab, as the chat goes back to Home (CFG-1455)
  const bare = chatwIds().filter((k) => dockOnBrowser(k) && !dockHas(k) && !(DOCK.opening && DOCK.opening.place === k));
  for (const k of bare) { const r = chatwRec(k); chatwSet(k, { ...r, active: r.tabs.includes(S.coordinator) ? S.coordinator : r.tabs[0] ?? null }, false); }   // Home where it is (CFG-1720)
  if (bare.length) { render(); return; }
  dockRedraw();
  requestAnimationFrame(() => { dockFit(); dockSync(); });   // a document that became ready is placed now
}
Quiet.every(30000, () => { if (!dockFast) dockTabsLoad(); });   // the slow look; the 2-s one runs while something is docked (dockWatch). Never while hidden
// what a slot says behind the window — seen only while it opens, or when it cannot — and, CFG-1440, when its place shows no
// website: its launcher (the user: "closing the last browser in this tab made the whole tab unusable because it show no favorites
// and provides no other way to add new chrome windows") — why it is empty, "+ Website" and the favourites, each opening there
function dockSlotEl(place) {   // place: "chat" (the chat's body while the browser is its tab) or a browser widget's pane key (CFG-1449)
  return el("div", { class: "dockslot", "data-where": place }, el("div", { class: "docknote" }), el("div", { class: "dockidle", hidden: true }));
}
function dockSlotFill() {
  if (typeof S === "undefined" || !S) return;
  const by = dockByPlace();
  for (const slot of document.querySelectorAll(".area.chat .dockslot, #desk .area.pane[data-tab='web:dock'] .dockslot, .area.chatw .dockslot")) {
    const pane = slot.closest(".area.pane, .area.chatw"), place = pane ? pane.dataset.w : "chat";   // a chat widget's own slot (CFG-1455)
    const n = slot.querySelector(".docknote"), idle = slot.querySelector(".dockidle");
    if (!n || !idle) continue;
    const docTab = place === "chat" ? activeTab : isChatW(place) ? chatwRec(place).active : null;   // a chat widget's own document (CFG-1469)
    if (Dock.isDoc(docTab)) {   // a docked LibreOffice document (CFG-1348) uses the place's slot too
      const doc = typeof officeDoc === "function" ? officeDoc(Dock.docKey(docTab)) : null;
      Quiet.text(n, `Opening ${doc ? doc.name : "the document"} in LibreOffice here …`); n.classList.remove("err"); idle.hidden = true;
      continue;
    }
    const pick = dockPick(place, by), opening = DOCK.opening && DOCK.opening.place === place;
    const here = opening || !!pick;   // its place shows a website (or opens one, or brings one back)
    const what = pick && pick.sleeper ? (pick.sleeper.ready ? `Bringing back ${pick.sleeper.title || pick.sleeper.url || "the website"} …`
      : `Waiting for the browser to bring back ${pick.sleeper.title || pick.sleeper.url || "the website"} …`) : "Opening the browser here …";
    Quiet.text(n, DOCK.error ? `The browser: ${DOCK.error}` : here ? what : "");
    n.classList.toggle("err", !!DOCK.error);
    n.hidden = !n.textContent;
    dockIdleFill(idle, place, here ? null : 0);
  }
}
function dockIdleFill(idle, place, have) {   // have: null — it shows one (no launcher); 0 — none here: the launcher
  const favs = (APPS.favourites || []).filter((f) => f && f.url);
  const sig = have === null ? "" : `${place}|${favs.map((f) => f.id + f.icon).join(",")}`;
  if (idle._sig === sig) return;
  idle._sig = sig;
  idle.hidden = have === null;
  if (have === null) { idle.replaceChildren(); return; }
  idle.replaceChildren(el("div", { class: "di-note", text: "No website here — open one:" }),
    el("button", { class: "solid di-add", text: "+ Website", title: "your new-tab page, a website of its own here",
      onclick: (e) => { e.stopPropagation(); openBlank(place); } }),
    favs.length ? el("div", { class: "di-favs" }, favs.map((f) => el("button", { class: "di-fav", "data-url": f.url, title: `${f.folder ? f.folder + " / " : ""}${f.name} — ${f.url}`,
      onclick: (e) => { e.stopPropagation(); touch(f.id); openSite(f.url, place); } }, el("img", { src: f.icon ? `/api/icon/${f.id}.png` : WEB_GLOBE, alt: "" }), el("span", { text: f.name }))))
      : el("div", { class: "di-note", text: "No bookmarks found in the browser — type an address with \"+ Website\"." }));
}
function dockArea() {   // the chat's body while the browser is its tab: the slot the window covers
  const slot = dockSlotEl("chat");
  requestAnimationFrame(() => { dockSlotFill(); dockSync(); });
  return slot;
}
// a new website, a docked window of its own: {text} (an address or words) or {blank: true} (his new-tab page). Where (CFG-1449):
// "chat" (the chat's tab row: from the chat's "+", a bookmark, the YouTube button), or a browser widget's pane key (its "+", its
// launcher); a widget that is not on the desk: the chat
function dockOpen(what, where = "chat") {
  const at = dockPlaceOf(where);
  // CFG-1302 S3 (the DEV, Q-1302-3: "a switch so I don't get asked every time I open a site"): the chat's new website goes to the Z8
  // browser when the switch says so — always away from the PC, where there is no docked Chrome (viewer-ui.js); CFG-1678: so does
  // one opened in the central browser widget, where the Z8 browser and its switch live now
  if (dockOpensZ8(at)) return viewerOpen(what);
  if (typeof viewerLeave === "function" && viewerLeave(at)) render();   // the widget showed the Z8 browser: its new website shows now
  DOCK.opening = { ...what, place: at, body: null }; DOCK.error = null; DOCK.focus = at;
  if (isChatW(at) && !dockOnBrowser(at)) chatwSet(at, { ...chatwRec(at), active: Dock.TAB });   // a chat widget shows its website now (CFG-1455)
  else if (at !== "chat" || Dock.isDock(activeTab)) { dockRedraw(); dockSync(); } else openTab(Dock.TAB);
}
const dockPlaceOf = (where) => (where !== "chat" && (dockPaneKeys().includes(where) || chatwIds().includes(where)) ? where : "chat");
// a new website in this place goes to the Z8 browser: the switch says so (or the page is away from the PC) and the place is the chat
// or the central browser widget (CFG-1678; never another browser widget or a chat widget)
const dockOpensZ8 = (place) => typeof viewerOpensIn === "function" && viewerOpensIn() === "z8" && (place === "chat" || place === viewerHome());
const openSite = (text, where) => dockOpen({ text }, where);
const openBlank = (where) => dockOpen({ blank: true }, where);
// a website button: its window in its place — the chat's slot (the chat on the browser) or its browser widget's — and the one shown
// there steps aside; every other place keeps its website (CFG-1449)
function dockActivate(win, place = "chat") {
  DOCK.focus = place; DOCK.last[place] = win; DOCK.ask = win;
  if (typeof viewerLeave === "function" && viewerLeave(place)) render();   // CFG-1678: the widget showed the Z8 browser; its website now
  dockSetCurrent(win);
  if (isChatW(place) && !dockOnBrowser(place)) chatwSet(place, { ...chatwRec(place), active: Dock.TAB });   // CFG-1455
  else if (place !== "chat" || Dock.isDock(activeTab)) dockSync(); else openTab(Dock.TAB);
}
function dockRestore(z) {   // a sleeping website's button: reopened in its place now
  DOCK.focus = z.place; DOCK.restoring.delete(z.key);
  const slot = dockSlotOf(z.place);
  if (!slot) { if (z.place === "chat") openTab(Dock.TAB); return; }
  DOCK.restoring.set(z.key, Date.now());
  dockPost({ op: "open", restore: z.key, place: z.place, ...dockGeo(slot), owner: document.title });
}
const dockClose = (ids) => dockPost({ op: "close", tabs: ids });
// a line typed below a docked browser goes to the Coordinator session as usual, with the Chrome tab he is viewing THERE (the
// active tab of the window shown in that place: its id is the hands broker's tab id; the server adds its host) — "fill the rest of
// this form" has its target. The line and the answer are in the Coordinator's tab: CFG-1442, the line leaves the box at once and
// waits in the Coordinator's queue, never drawn here (app.js toWebQueue; CFG-1751: the caretaker's while care is on). CFG-1449: the place it was typed in — the chat, or a
// browser widget — names its own page; a place showing none names none
const dockSeen = (place) => dockShownIn(place) ?? (dockPick(place)?.win?.id ?? null);   // the window that place shows (or would: a show still on its way)
async function sendFromDock(text, files, from = activeTab, area = "chat") {   // from: the tab it was typed under — a browser widget passes its own (CFG-1373), and its key as area
  const place = area === "chat" ? "chat" : area, win = dockSeen(place);
  const shown = win === null ? null : dockWins().find((w) => w.id === win) || null;
  const doc = Dock.docKey(from) || OfficeDocs.keyOf(from), t = doc || !shown ? null : Dock.activeOf([shown], shown.id);   // a document: its key (the dock's, or the embedded office's — CFG-1507 C3)
  const page = doc ? { doc } : t ? { tab: t.id } : null;
  return toWebQueue(text, files, { key: place === "chat" ? Dock.TAB : paneDraftOf(place, Dock.TAB), chips: from, page, area,
    about: doc ? " — about this document" : t ? " — about the page you are viewing" : "" });
}
// CFG-1441 B3 (the user: "Name them"): the site a place shows — its page's host first (a long title cut short keeps it), then its
// title: "mail.google.com: Inbox"; his new-tab page by that name; nothing shown: null
function dockSiteName(place) {
  const win = dockSeen(place);
  const w = win === null ? null : dockWins().find((x) => x.id === win);
  const t = w ? Dock.activeOf([w], w.id) || w.tabs[0] : null;
  if (!t) return null;
  let host = "";
  try { host = t.url ? new URL(t.url).hostname : ""; } catch { host = ""; }
  const title = (t.title || "").trim();
  return host && title ? `${host}: ${title}` : host || title || "his new-tab page";
}
addEventListener("resize", dockSync);
addEventListener("scroll", dockSync, true);
document.addEventListener("visibilitychange", dockSync);
addEventListener("pagehide", () => {   // AFOS reloads or closes: its windows must not stay on screen without it
  if (DOCK.shown.size) navigator.sendBeacon("/api/dock", new Blob([JSON.stringify({ op: "hide" })], { type: "application/json" }));
});

// ---- the website buttons in the chat's tab row and in each browser widget's header ----------------------------------------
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
// CFG-1449: the buttons of one place — the chat's tab row ("chat") or a browser widget's header (its pane key); lit: the one that
// place shows now; a click shows it there. A website that sleeps there (Chrome did not bring it back) has its button too, dimmed:
// a click reopens it there, its × forgets it.
function dockButtons(place = "chat") {
  const shown = dockShownIn(place), pick = dockPick(place);
  const lit = shown !== null && dockOnBrowser(place) ? shown : null;
  // the mirror's windows: one just opened gets its button once the extension reported it (its page, its address)
  const mirrored = Dock.places(Dock.windows(S && S.dock), dockDesk(), dockPlaces())[place] || [];
  const live = Dock.buttons(mirrored, lit).filter((g) => g.key !== null || place === "chat").map((g) => {
    const on = g.active, t0 = g.tabs[0], n = g.tabs.length - 1;
    const title = `${t0.title || g.label} — ${t0.url || "new tab"}` + (n ? ` · ${n} more tab${n > 1 ? "s" : ""} it opened, in its window's own tab strip` : "") +
      (g.max ? " · maximized within AFOS — maximize it again to put it back here" : "") + " · drag it to another widget to move it there";
    const halt = Dock.stoppedTab(g, S.dock && S.dock.stopped);
    return el("div", { class: "tab site-tab" + (on ? " on" : "") + (halt !== null ? " stopped" : ""), "data-site": g.site, "data-dtab": String(g.key),
      "data-place": place, title, onclick: () => { dockActivate(g.key, place); focusInput(dockInputSel(place)); } },   // CFG-1450: its input box focused
      el("img", { src: dockIcon(t0.url), alt: "" }), el("span", { class: "tname", text: ChatHead.short(g.label, []) }),
      ...(halt !== null ? dockStopMark(halt) : []),
      el("button", { class: "x", text: "×", title: n ? `close this website — its window and the ${n > 1 ? n + " tabs" : "tab"} it opened` : "close this website",
        onclick: (e) => { e.stopPropagation(); dockClose(g.tabs.map((t) => t.id)); } }));
  });
  const asleep = dockSleepers(place).map((z) => {
    const s = Dock.site(z.url) || "New tab", on = pick && pick.sleeper && pick.sleeper.key === z.key && dockOnBrowser(place);
    // CFG-1753: a background tab a session opened (bg) — its click opens it here, its × closes it unopened
    const why = z.bg ? "a session opened it in the background: click to open it here" : z.ready ? "the browser did not bring it back: click to open it here again" : "waiting for the browser to bring it back";
    return el("div", { class: "tab site-tab asleep" + (z.bg ? " bg" : "") + (on ? " on" : ""), "data-site": s, "data-sleep": z.key, "data-place": place,
      title: `${z.title || s} — ${z.url || "new tab"} · ${why}`,
      onclick: () => { if (z.ready) { dockRestore(z); focusInput(dockInputSel(place)); } else toast("Waiting for the browser to bring it back — a moment", 3000); } },
      el("img", { src: dockIcon(z.url), alt: "" }), el("span", { class: "tname", text: ChatHead.short(s, []) }),
      el("button", { class: "x", text: "×", title: "forget this website — it does not come back",
        onclick: (e) => { e.stopPropagation(); dockPost({ op: "forget", key: z.key }); } }));
  });
  return [...live, ...asleep];
}
const dockInputSel = (place) => (place === "chat" ? "#chat-in" : isChatW(place) ? chatwInput(place) : `#desk .area.pane[data-w='${place}'] .pane-in`);   // the input box below a place's website
// a browser widget's header (CFG-1373; CFG-1440; CFG-1449: each its own): its websites' buttons, and its own "+" — since CFG-1715
// (UN-140) the chat widgets' "+" menu: a website there as before; a session, a document or a scratchpad makes it a chat widget;
// CFG-1678 (Q-1678-WHERE "Into the browser widget"): the central one also carries the Z8 browser's tabs, "Z8 +" and the switch
const dockPaneButtons = (key) => [...dockButtons(key), ...(typeof viewerTabButtons === "function" ? viewerTabButtons(key) : []),
  el("button", { class: "tab tab-add pane-add", text: "+", title: "a new tab in this widget — a website, a project's session, a document, a scratchpad",
    onclick: (e) => { e.stopPropagation(); newTabMenu(e.currentTarget, key); } }),
  ...(typeof viewerControls === "function" ? viewerControls(key) : [])];
const dockGroupOf = (btn) => dockGroups().find((g) => String(g.key) === btn?.dataset.dtab) || null;   // a website button's AFOS tab
function dockMenu(head, list, anchor) {   // the buttons that did not fit (id: the website's window): a click shows that website
  let m = $("#webmenu");
  if (!m) { m = el("div", { id: "webmenu", class: "dmenu webmenu", hidden: true }); document.body.append(m); }
  if (!m.hidden && m._anchor === anchor) { m.hidden = true; return; }
  m._anchor = anchor;
  m.replaceChildren(el("div", { class: "dm-hd", text: head }), ...list.map((t) => el("button", { class: "dm", "data-tab": t.id, title: t.url || "new tab",
    onclick: (e) => { e.stopPropagation(); m.hidden = true; if (Number.isInteger(t.ztab)) viewerShowTab(t.ztab); else dockActivate(t.id); } }, el("img", { src: dockIcon(t.url), alt: "" }), el("span", { text: t.title || t.url || "New tab" }))));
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
  const btns = [...row.querySelectorAll(":scope > .site-tab:not(.asleep)")];
  btns.forEach((b) => { b.hidden = false; });
  if (row.scrollWidth <= row.clientWidth || !btns.length) return;
  const gap = parseFloat(getComputedStyle(row).columnGap) || 0;
  const others = [...row.children].filter((c) => !btns.includes(c)).reduce((a, c) => a + c.getBoundingClientRect().width + gap, 0);
  const n = Dock.fit(btns.map((b) => b.getBoundingClientRect().width + gap), row.clientWidth - others, 64);
  const rest = btns.slice(n), keys = rest.map((b) => b.dataset.dtab);
  rest.forEach((b) => { b.hidden = true; });
  // one entry per hidden website tab (CFG-1401): its own page's title, a click shows its window
  const tabsOf = dockGroups().filter((g) => keys.includes(String(g.key))).map((g) => ({ ...g.tabs[0], id: g.key }));
  // …and the Z8 browser's tabs that did not fit (CFG-1302 S3, design §2.3: "Website button or ▾ entry: dock.show {tab}")
  const zkeys = rest.map((b) => b.dataset.ztab).filter(Boolean);
  if (zkeys.length && typeof viewerZ8 === "function") {
    for (const b of Viewer.buttons(viewerZ8(), false)) if (zkeys.includes(String(b.tab))) tabsOf.push({ id: `z8:${b.tab}`, ztab: b.tab, url: b.url, title: `Z8 · ${b.title || b.label}` });
  }
  const more = el("button", { class: "tab site-more", text: `+${rest.length} ▾`, title: `${rest.length} more website(s)`,
    onclick: (e) => { e.stopPropagation(); dockMenu("More websites", tabsOf, e.currentTarget); } });
  rest[0].before(more);
}
// CFG-1449: his drag of a website button to another place — the chat (its tab row), another browser widget — moves it there and
// shows it there; nothing else ever moves a website. A drag onto the desk makes a browser widget of its own (panes-ui.js paneOut).
async function dockMoveTo(win, place) {
  const r = await post("/api/dock", { op: "home", win, place });
  if (!r.ok) { toast(r.error || "That website could not go there"); return; }
  // still on the screen where it was: the next sync shows it on its new slot, or hides it when that place is not on the screen
  for (const [k, w] of Object.entries(DOCK.last)) if (w === win && k !== place) delete DOCK.last[k];
  DOCK.last[place] = win; DOCK.ask = win; DOCK.focus = place;
  await dockTabsLoad(true);
  if (place === "chat" && !Dock.isDock(activeTab)) openTab(Dock.TAB); else { dockRedraw(); dockSync(); }
}
