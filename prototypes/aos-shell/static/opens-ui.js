"use strict";
// What a session opens for the user lands in AFOS (CFG-1474) — the page's half; static/opens.js is the pure half, aos/opens.py the
// server's. open-file.sh handed a file or an address to AFOS for the session that ran it; the fleet-state poll (night-ui.js loadFS)
// carries the pending opens, this page takes each one (POST /api/opens take — the first page wins) and shows it where the server
// said (Q-1474-TAB: the chat widget showing that session, else the primary chat widget): a web page, PDF, image or HTML file as a
// docked website there — exactly what "+" › Website does (dock-ui.js dockOpen) — and an office document, already opened in
// LibreOffice by the server, as its document tab there too: that chat widget's own document dock (CFG-1469, office-ui.js), the
// main chat's only when the session's chat is open nowhere. A hidden page takes nothing: the docked windows step aside while it
// is hidden, so the open waits for the page he can see. CFG-1689: web content goes to the desktop's central browser widget instead,
// as a new website shown there, while the desk has one (opensShow). CFG-1214: a text file is a scratchpad tab in that place (pad-ui.js).
// Loads after dock-ui.js and office-ui.js; touches app.js's globals (S, api, openTab, …) and chatw-ui.js's only when called.
const OPENS_TAKEN = new Set();   // the ids this page took or tried: never asked twice

function opensApply(list) {   // from every fleet-state poll: the pending opens, each taken and shown once
  if (typeof S === "undefined" || !S || document.visibilityState !== "visible") return;
  for (const o of Opens.fresh(list, OPENS_TAKEN)) { OPENS_TAKEN.add(o.id); opensTake(o); }
}
async function opensTake(o) {
  let r;
  try { r = await api("/api/opens", { op: "take", id: o.id }); } catch { r = null; }
  if (r && r.ok && r.open) opensShow(r.open);   // not ok: another page took it
}
function opensShow(o) {
  const pane = Opens.paneOf(o, typeof dockPaneKeys === "function" ? dockPaneKeys() : []);
  if (pane) { dockActivate(o.win, pane); setTimeout(dockTabsLoad, 500); return; }   // CFG-1563: that pane's window, reloaded there by the server
  // CFG-1689 (the user 2026-12-22: "open pdfs and all review content in the central website/bhrowser widget"; Q-1689-TAB "New
  // tab, shown"): web content as a new website in the desktop's central browser widget — whatever plays there keeps its own tab;
  // the chat's tab he is in is never switched. No browser widget: today's place
  const panes = typeof dockPaneKeys === "function" ? dockPaneKeys() : [];
  const place = Opens.target(o, { chatws: typeof chatwIds === "function" ? chatwIds() : [], panes, central: panes.length ? dockCentral() : null });
  if (o.kind === "web") {
    // CFG-1689 B: the Z8 browser cannot reach this page's origin (on the PC the forward to the Z8's AFOS): AFOS's loopback there
    const url = Opens.hrefFor(o, location.origin, dockOpensZ8(dockPlaceOf(place)) ? "z8" : "pc");
    if (url) dockOpen({ text: url }, place);
  } else if (o.kind === "office" && typeof o.key === "string") opensDoc(o, place);
  else if (o.kind === "text" && typeof o.key === "string") padOpened(o, place);   // CFG-1214: a scratchpad tab in the session's chat widget (pad-ui.js)
}
function opensDoc(o, place) {   // LibreOffice already has it: its button in that place's tab row and its tab there (as "+" › Office document)
  if (place !== o.place) {   // the chat widget chosen for it closed before this page took it: the chat shows it, its button with it
    api("/api/office", { op: "place", key: o.key, place });
    const d = officeDoc(o.key);
    if (d) d.place = place;
  }
  officeAdd(o.key, o.name || "document", place);
  if (isChatW(place)) chatwShow(place, "office:" + o.key);   // the widget's tab, as dockOpen shows a website there: the caret stays where it is
  else openTab("office:" + o.key);
  setTimeout(dockTabsLoad, 500);
}
