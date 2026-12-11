"use strict";
// LibreOffice docked like the browser (CFG-1348; the DEV 2026-12-07: "also make my libreoffice integrate the same way as chrome does
// now, whenever i open a office document from the documents widget") — the page's half; aos/office.py and its Windows helper
// (tools/office-dock.ps1) do the window work. An office document clicked in the Documents widget opens in his LibreOffice
// (POST /api/office open; anything else, or no LibreOffice here, opens as before) and gets a button in the chat's tab row —
// a document icon, three letters of its name, the full name in the tooltip, × asks LibreOffice to close it. Its chat tab
// ("office:<key>") shows the same slot as the browser, between the tab row and the chat input; while it is the tab, its window
// is placed there (the slot in CSS px, the inner size, devicePixelRatio: the helper turns them into physical px) and follows
// every move, and it is hidden as soon as anything else is shown. Loads after dock-ui.js; touches app.js's globals only when called.
const OFFICE = { shown: null, sig: null };
const officeDocs = () => (S && S.dock && Array.isArray(S.dock.docs) ? S.dock.docs : []);
const officeDoc = (key) => officeDocs().find((d) => d.key === key) || null;
const DOC_ICON = '<svg viewBox="0 0 24 24" width="15" height="15" aria-hidden="true"><path d="M6 2.5h8l4.5 4.5v14a.5.5 0 0 1-.5.5H6a.5.5 0 0 1-.5-.5V3A.5.5 0 0 1 6 2.5z" ' +
  'fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"/><path d="M14 2.5V7h4.5M8.5 12h7M8.5 15.5h7M8.5 19h4.5" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>';
const docIcon = () => { const s = el("span", { class: "docicon" }); s.innerHTML = DOC_ICON; return s; };   // a constant, no user text

function officeSync(slot, covered) {   // from dockSync: the same slot, the same reasons to step aside
  const p = Dock.planDoc({ active: activeTab, visible: document.visibilityState === "visible", slot, covered, shown: OFFICE.shown });
  for (const k of p.hide) dockPost({ op: "hide", key: k }, "/api/office");
  if (p.hide.length || !p.show) { OFFICE.shown = null; OFFICE.sig = null; }
  if (!p.show || !officeDoc(p.show)?.ready) return;   // still opening: placed once LibreOffice's window is there
  const geo = { slot, inner: { width: innerWidth, height: innerHeight }, at: { x: screenX, y: screenY }, dpr: devicePixelRatio };
  const sig = JSON.stringify(geo);
  if (p.show !== OFFICE.shown || sig !== OFFICE.sig) {
    OFFICE.shown = p.show; OFFICE.sig = sig;
    dockPost({ op: "show", key: p.show, ...geo }, "/api/office");
  }
}
async function officeOpen(d) {   // the Documents widget: an office document in LibreOffice, docked → true; false: open it as before
  const r = await api("/api/office", { op: "open", id: d.id });
  if (r.ok) {
    if (!officeDoc(r.key)) ((S.dock ||= {}).docs ||= []).push({ key: r.key, name: d.name, ready: false });
    openTab("office:" + r.key);
    setTimeout(dockTabsLoad, 500);
    return true;
  }
  if (!r.fallback) toast(r.error || "LibreOffice could not open it", 4500);
  return !r.fallback;
}
function officeButtons() {   // one per docked document; they always show (the browser's buttons give way first)
  return officeDocs().map((d) => el("div", { class: "tab doc-tab" + (activeTab === "office:" + d.key ? " on" : ""), "data-doc": d.key,
    title: `${d.name}${d.ready ? "" : " — opening in LibreOffice …"}`, onclick: () => tabClick("office:" + d.key) },   // CFG-1450: its input box focused
    docIcon(), el("span", { class: "tname", text: ChatHead.short(d.name.replace(/\.[^.]+$/, ""), []) }),
    el("button", { class: "x", text: "×", title: "close the document — LibreOffice asks about unsaved changes",
      onclick: (e) => { e.stopPropagation(); dockPost({ op: "close", key: d.key }, "/api/office"); setTimeout(dockTabsLoad, 600); } })));
}
addEventListener("pagehide", () => {   // AFOS reloads or closes: the document's window must not stay on screen without it
  if (OFFICE.shown) navigator.sendBeacon("/api/office", new Blob([JSON.stringify({ op: "hide", key: OFFICE.shown })], { type: "application/json" }));
});
