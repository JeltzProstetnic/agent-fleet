"use strict";
// What a session opens for the user lands in AFOS (CFG-1474) — the page's half; static/opens.js is the pure half, aos/opens.py the
// server's. open-file.sh handed a file or an address to AFOS for the session that ran it; the fleet-state poll (night-ui.js loadFS)
// carries the pending opens, this page takes each one (POST /api/opens take — the first page wins) and shows it where the server
// said (Q-1474-TAB: the chat widget showing that session, else the primary chat widget): a web page, PDF, image or HTML file as a
// docked website there — exactly what "+" › Website does (dock-ui.js dockOpen) — and an office document, already opened in
// LibreOffice by the server, as its document tab in the main chat (office-ui.js, the document dock's only home today). A hidden
// page takes nothing: the docked windows step aside while it is hidden, so the open waits for the page he can see.
// Loads after dock-ui.js and office-ui.js; touches app.js's globals (S, api, openTab, …) only when called.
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
  const place = Opens.placeOn(o.place, ["chat", ...(typeof chatwIds === "function" ? chatwIds() : [])]);
  if (o.kind === "web") {
    const url = Opens.href(o.href, location.origin);
    if (url) dockOpen({ text: url }, place);
  } else if (o.kind === "office" && typeof o.key === "string") {   // LibreOffice already has it: its button and tab, as the Documents widget's click
    if (!officeDoc(o.key)) ((S.dock ||= {}).docs ||= []).push({ key: o.key, name: o.name || "document", ready: false });
    openTab("office:" + o.key);
    setTimeout(dockTabsLoad, 500);
  }
}
