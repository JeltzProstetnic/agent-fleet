"use strict";
// LibreOffice docked like the browser (CFG-1348; the DEV 2026-12-07: "also make my libreoffice integrate the same way as chrome does
// now, whenever i open a office document from the documents widget") — the page's half; aos/office.py and its Windows helper
// (tools/office-dock.ps1) do the window work. An office document clicked in the Documents widget opens in his LibreOffice
// (POST /api/office open; anything else, or no LibreOffice here, opens as before) and gets a button in the chat's tab row —
// a document icon, three letters of its name, the full name in the tooltip, × asks LibreOffice to close it. Its chat tab
// ("office:<key>") shows the same slot as the browser, between the tab row and the chat input; while it is the tab, its window
// is placed there (the slot in CSS px, the inner size, devicePixelRatio: the helper turns them into physical px) and follows
// every move, and it is hidden as soon as anything else is shown. Loads after dock-ui.js; touches app.js's globals only when called.
// CFG-1469 (the user 2026-12-12: "starting chrome or libreoffice apps through our duplicated taskbar should also launch the windows in
// the primary chat widget"; "plus must have a menu item 'office document' with calc and writer etc as submenu entries"): every
// document has a PLACE — the chat, or the chat widget (CFG-1455) whose "+" › Office document opened it — with its button in that
// place's tab row and its window over that place's slot; several places show their documents at once (Dock.planDocs). The taskbar's
// Chrome and LibreOffice apps dock in the chat (app.js launch → dockedFront / dockFromTaskbar below).
const OFFICE = { shown: {}, sig: {} };   // doc key → the place its window is shown in, and the geometry last sent for it
const officeDocs = () => (S && S.dock && Array.isArray(S.dock.docs) ? S.dock.docs : []);
const officeDoc = (key) => officeDocs().find((d) => d.key === key) || null;
const officePlace = (d) => (d && typeof d.place === "string" && d.place ? d.place : "chat");   // an older server's document: the chat
const DOC_ICON = '<svg viewBox="0 0 24 24" width="15" height="15" aria-hidden="true"><path d="M6 2.5h8l4.5 4.5v14a.5.5 0 0 1-.5.5H6a.5.5 0 0 1-.5-.5V3A.5.5 0 0 1 6 2.5z" ' +
  'fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"/><path d="M14 2.5V7h4.5M8.5 12h7M8.5 15.5h7M8.5 19h4.5" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>';
const docIcon = () => { const s = el("span", { class: "docicon" }); s.innerHTML = DOC_ICON; return s; };   // a constant, no user text

function officeChatwSlot(key) {   // a chat widget's slot while its tab is a document — none folded into a closed edge panel
  const s = Dock.isDoc(chatwRec(key).active) ? document.querySelector(`.area.chatw[data-w='${key}'] .dockslot`) : null;
  return s && !s.closest(".epanel:not(.open)") ? slotRect(s) : null;
}
function officeSync(slot, covered) {   // from dockSync: the chat's slot and the same reasons to step aside; each chat widget's own (CFG-1469)
  const places = [{ key: "chat", active: activeTab, slot, covered }];
  for (const k of chatwIds()) { const s = officeChatwSlot(k); places.push({ key: k, active: chatwRec(k).active, slot: s, covered: s ? dockCovered(s) : false }); }
  const p = Dock.planDocs({ places, visible: document.visibilityState === "visible", shown: OFFICE.shown });
  for (const k of p.hide) { dockPost({ op: "hide", key: k }, "/api/office"); delete OFFICE.shown[k]; delete OFFICE.sig[k]; }
  for (const s of p.show) {
    if (!officeDoc(s.doc)?.ready) continue;   // still opening: placed once LibreOffice's window is there
    const pl = places.find((x) => x.key === s.place);
    const geo = { slot: pl.slot, inner: { width: innerWidth, height: innerHeight }, at: { x: screenX, y: screenY }, dpr: devicePixelRatio };
    const sig = JSON.stringify(geo);
    if (OFFICE.shown[s.doc] !== s.place || sig !== OFFICE.sig[s.doc]) {
      OFFICE.shown[s.doc] = s.place; OFFICE.sig[s.doc] = sig;
      dockPost({ op: "show", key: s.doc, ...geo }, "/api/office");
    }
  }
}
function officeAdd(key, name, place = "chat") {   // the server's answer, before the mirror lists it: its button at once
  if (!officeDoc(key)) ((S.dock ||= {}).docs ||= []).push({ key, name, ready: false, place });
}
function officeShow(key, place = "chat") {   // its tab in its place — the chat, or the chat widget (the caret in its input box, CFG-1450)
  if (isChatW(place) && chatwIds().includes(place)) chatwShow(place, "office:" + key, true); else tabClick("office:" + key);
}
// CFG-1507 C3 (the owner's Q-1507-RETIRE "Yes to both"): the desktop dock is retired for documents — the Documents widget's office
// document and "+" › Office document go to the embedded office (officedocs-ui.js); the server's /api/office open and new answer
// `retired`. The dock's own code below stays for the windows it has (show, hide, close, its buttons), routed away from
async function officeOpen(d, place = "chat") {   // the Documents widget: an office document → the embedded office's tab (odocOpen) → true; false: open it as before
  if (typeof odocOpen === "function") return odocOpen(d);
  const r = await api("/api/office", { op: "open", id: d.id, ...(isChatW(place) ? { place } : {}) });   // the chat needs no place
  if (r.ok && typeof r.place === "string") place = await placeReady(r.place, r.was);   // CFG-1715 S2: no place named → the presentation widget
  if (r.ok) {
    officeAdd(r.key, d.name, officeDoc(r.key)?.place || place);
    officeShow(r.key, officeDoc(r.key)?.place || place);
    setTimeout(dockTabsLoad, 500);
    return true;
  }
  if (!r.fallback) toast(r.error || "LibreOffice could not open it", 4500);
  return !r.fallback;
}
// CFG-1469: "+" › Office document › Writer | Calc | Impress | Draw — a new blank document of that kind, docked in the chat widget
// whose "+" was clicked (or the chat)
async function officeNew(kind, where = "chat") {
  if (typeof odocNew === "function") return odocNew(kind, where);   // CFG-1507 C3: in the embedded office, its name asked first (Q-1507-NAME)
  const place = isChatW(where) ? where : "chat";
  const r = await api("/api/office", { op: "new", kind, place });
  if (!r.ok) return toast(r.error || "LibreOffice could not be started", 4500);
  officeAdd(r.key, r.name, place); officeShow(r.key, place);
  setTimeout(dockTabsLoad, 500);
}
// CFG-1469 (1–3): the taskbar's Chrome or LibreOffice app — /api/launch's answer: `docked` names the window already docked (its
// button to the front), `dock` what to open docked in the chat: Chrome's startup pages, its new-tab page, or the new document
function dockedFront(d) {
  if (d.kind === "web") dockActivate(d.window, d.place || "chat");
  else if (d.kind === "office") officeShow(d.key, d.place || "chat");
}
// CFG-1715 S2 (CFG-1741): in the place the server names — the presentation widget (aos/roles.py), else the chat as before
async function dockFromTaskbar(d) {
  const place = await placeReady(d.place || "chat", d.was);
  if (d.office) { officeAdd(d.office, d.name, place); officeShow(d.office, place); setTimeout(dockTabsLoad, 500); return; }
  if (Array.isArray(d.urls) && d.urls.length) return dockOpen({ text: d.urls[0], tabs: d.urls.slice(1) }, place);
  openBlank(place);
}
function officeButtons(place = "chat") {   // one per docked document of that place; they always show (the browser's buttons give way first)
  const on = (key) => (place === "chat" ? activeTab === "office:" + key : chatwRec(place).active === "office:" + key);
  return officeDocs().filter((d) => officePlace(d) === place).map((d) => el("div", { class: "tab doc-tab" + (on(d.key) ? " on" : ""), "data-doc": d.key,
    title: `${d.name}${d.ready ? "" : " — opening in LibreOffice …"}`, onclick: () => officeShow(d.key, place) },   // CFG-1450: its input box focused
    docIcon(), el("span", { class: "tname", text: ChatHead.short(d.name.replace(/\.[^.]+$/, ""), []) }),
    el("button", { class: "x", text: "×", title: "close the document — LibreOffice asks about unsaved changes",
      onclick: (e) => { e.stopPropagation(); dockPost({ op: "close", key: d.key }, "/api/office"); setTimeout(dockTabsLoad, 600); } })));
}
addEventListener("pagehide", () => {   // AFOS reloads or closes: no document's window may stay on screen without it
  for (const key of Object.keys(OFFICE.shown)) navigator.sendBeacon("/api/office", new Blob([JSON.stringify({ op: "hide", key })], { type: "application/json" }));
});
