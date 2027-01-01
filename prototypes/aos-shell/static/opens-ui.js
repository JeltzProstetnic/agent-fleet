"use strict";
// What a session opens for the user lands in AFOS (CFG-1474) — the page's half; static/opens.js is the pure half, aos/opens.py the
// server's. open-file.sh handed a file or an address to AFOS for the session that ran it; the fleet-state poll (night-ui.js loadFS)
// carries the pending opens, this page takes each one (POST /api/opens take — the first page wins) and shows it where the server
// said (Q-1474-TAB: the chat widget showing that session, else the primary chat widget): a web page, PDF, image or HTML file as a
// docked website there — exactly what "+" › Website does (dock-ui.js dockOpen) — and an office document, already opened in
// LibreOffice by the server, as its document tab there too: that chat widget's own document dock (CFG-1469, office-ui.js), the
// main chat's only when the session's chat is open nowhere. A hidden page takes nothing: the docked windows step aside while it
// is hidden, so the open waits for the page he can see. CFG-1689: web content goes to the desktop's central browser widget instead,
// as a new website shown there, while the desk has one (opensShow). CFG-1753 (Q-1753-BG): only when he asked for it (its words);
// an open a session makes on its own is a background tab in its place — not shown, nothing focused (opensPark). CFG-1214: a text file is a scratchpad tab in that place (pad-ui.js).
// Loads after dock-ui.js and office-ui.js; touches app.js's globals (S, api, openTab, …) and chatw-ui.js's only when called.
const OPENS_TAKEN = new Set();   // the ids this page took or tried: never asked twice

function opensApply(list) {   // from every fleet-state poll: the pending opens, each taken and shown once
  if (typeof S === "undefined" || !S || document.visibilityState !== "visible") return;
  for (const o of Opens.fresh(list, OPENS_TAKEN)) { OPENS_TAKEN.add(o.id); opensTake(o); }
}
async function opensTake(o) {
  let r;
  try { r = await api("/api/opens", { op: "take", id: o.id }); } catch { r = null; }
  // not ok: another page took it. CFG-1715 S2: a browser widget the server made a chat widget for a document is drawn first
  if (r && r.ok && r.open) { await placeReady(r.open.place, r.open.was); opensShow(r.open); }
}
function opensShow(o) {
  // CFG-1753 (the user 2026-12-24: "always do it in the background except if told explicitly sth like open xy for me"; Q-1753-BG
  // replaced Q-1689-TAB for the opens he did not ask for): only an open with his words (open-file.sh --ordered) is shown in front;
  // every other one arrives as a tab in its place that is not shown — nothing it shows (a YouTube video) is covered, paused or
  // reloaded, no tab switches, the keyboard focus stays — and a quiet notice says it is there
  const front = Opens.ordered(o);
  const pane = front ? Opens.paneOf(o, typeof dockPaneKeys === "function" ? dockPaneKeys() : []) : null;
  if (pane) { dockActivate(o.win, pane); setTimeout(dockTabsLoad, 500); return; }   // CFG-1563: that pane's window, reloaded there by the server
  // CFG-1689 (the user 2026-12-22: "open pdfs and all review content in the central website/bhrowser widget"): web content as a
  // new website in the desktop's central browser widget — whatever plays there keeps its own tab; the chat's tab he is in is never
  // switched (Q-1689-TAB "New tab, shown": the ordered ones). No browser widget: today's place
  const panes = typeof dockPaneKeys === "function" ? dockPaneKeys() : [];
  // CFG-1715 S2 (CFG-1741): the presentation widget — his flag in a widget's ▾, else that central browser widget (roles-ui.js)
  const place = Opens.target(o, { chatws: typeof chatwIds === "function" ? chatwIds() : [], panes, central: presentationOf() });
  if (o.kind === "web") {
    // CFG-1689 B: the Z8 browser cannot reach this page's origin (on the PC the forward to the Z8's AFOS): AFOS's loopback there.
    // A background tab is the PC's docked browser's (a sleeping website: its click reopens it there), so it gets the PC's address
    const url = Opens.hrefFor(o, location.origin, front && dockOpensZ8(dockPlaceOf(place)) ? "z8" : "pc");
    if (url && front) dockOpen({ text: url }, place);
    else if (url) opensPark(o, url, dockPlaceOf(place));
  } else if (o.kind === "office") odocArrived(o, place, front);   // CFG-1507 C3: the embedded office's tab — or its notice (no record: the office is not running)
  else if (o.kind === "text" && typeof o.key === "string") opensPad(o, place, front);   // CFG-1214: a scratchpad tab in the session's chat widget (pad-ui.js)
}
const opensWhere = (place) => (place === "chat" ? "the chat" : isChatW(place) ? "its chat widget" : "the browser widget");
function opensNote(name, place) {   // CFG-1753: the quiet notice of a tab that arrived in the background — no sound, no focus
  toast(`${name || "A session's result"} arrived as a tab in ${opensWhere(place)} — click it to open it`, 5000);
}
async function opensPark(o, url, place) {   // CFG-1753: a website he did not ask for — a background button in its place (aos/dock.py park)
  let r;
  try { r = await api("/api/dock", { op: "park", text: url, place, title: o.name || "" }); } catch { r = null; }
  if (!r || !r.ok) { toast(`${o.name || "A session's result"} could not be added as a tab: ${(r && r.error) || "AFOS did not answer"}`, 5000); return; }
  dockTabsLoad(true);
  opensNote(o.name, place);
}
function opensPad(o, place, front) {   // a scratchpad: shown when he asked for it, else only its button in that place (CFG-1753)
  if (front) { padOpened(o, place); return; }
  const rec = padRec(o.key);
  if (!rec) (S.pads ||= []).push({ id: o.key, name: o.name || "scratchpad", place, project: o.project || null, words: "", path: null, ts: 0 });
  else if ((rec.place || "chat") !== place) { rec.place = place; padPost(o.key, "place", "", { place }); }
  render();
  opensNote(o.name, place);
}
function opensDoc(o, place, front = true) {   // LibreOffice already has it: its button in that place's tab row and its tab there (as "+" › Office document)
  if (place !== o.place) {   // the chat widget chosen for it closed before this page took it: the chat shows it, its button with it
    api("/api/office", { op: "place", key: o.key, place });
    const d = officeDoc(o.key);
    if (d) d.place = place;
  }
  officeAdd(o.key, o.name || "document", place);
  if (!front) { render(); opensNote(o.name, place); }   // CFG-1753: not asked for — its button only, the tab he looks at stays
  else if (isChatW(place)) chatwShow(place, "office:" + o.key);   // the widget's tab, as dockOpen shows a website there: the caret stays where it is
  else openTab("office:" + o.key);
  setTimeout(dockTabsLoad, 500);
}
