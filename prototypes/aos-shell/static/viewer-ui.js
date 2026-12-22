"use strict";
// The Z8 browser's viewer, the drawing half (CFG-1302 S3, design §2.2–2.4; the pure half is static/viewer.js, the stream static/
// neko.js, the server aos/viewer.py + aos/browserproxy.py). The screenless browser on the Z8 is one chat tab (Viewer.TAB): its body
// is a <video> of the browser's one screen, his mouse and keys go to it, and below it the Coordinator's input (a line names the
// Z8 tab he looks at — the hands act there). Its tabs are website buttons in the chat's tab row with a "Z8" chip: a click brings
// that tab to the front there (op show) and the viewer shows; × closes it; "Z8 +" opens his new-tab page there. Another chat tab
// pauses the video and stops the stream. Where a NEW website opens is the DEV's switch (Q-1302-3), the chip at the end of the row.
// CFG-1678 (Q-1678-WHERE "Into the browser widget": the Z8 controls in the chat's tab row looked like broken tabs) and CFG-1689
// (the user 2026-12-22: the central browser widget is "the presentation surface of the mixed desktop"): while the desktop has a
// browser widget, the Z8 browser lives in the central one (viewerHome, Dock.central) — its tabs as website buttons with the Z8 chip
// in that widget's header beside its own websites, "Z8 +" and the switch there, the video in its body while a Z8 tab is the one it
// shows (on: that widget's key) — and nothing of it in any chat tab row. No browser widget on the desk: the chat, as before.
const VIEW = { z8: null, client: null, video: null, screen: null, playing: false, note: "", pendingTab: null, on: null };
const VIEW_KEY = "afos.websitesOpenIn";   // the switch, per device (this browser's localStorage)
const viewerSetting = () => { try { return localStorage.getItem(VIEW_KEY) || "pc"; } catch { return "pc"; } };
const viewerZ8 = () => (S && S.dock && S.dock.z8) || { tabs: [], paired: false, stream: false, stopped: [] };
// where a new website opens from this page now: "pc" — his docked Chrome (dock-ui.js); "z8" — the Z8 browser
const viewerOpensIn = () => Viewer.opensIn(viewerSetting(), location.origin, !!viewerZ8().paired);
function viewerToggle() {
  const next = viewerSetting() === "z8" ? "pc" : "z8";
  try { localStorage.setItem(VIEW_KEY, next); } catch { /* private mode: this page only */ }
  toast(next === "z8" ? "New websites open in the Z8 browser" : "New websites open in this PC's Chrome", 3000);
  render();
}
// the chat's "+" › Website, a bookmark, the launcher: into the Z8 browser when the switch says so (dock-ui.js dockOpen asks first).
// what: {text} (an address or words — the Website widget's rules on the server) or {blank: true} (his new-tab page)
async function viewerOpen(what) {
  let r;
  try { r = await api("/api/dock", { browser: "z8", op: "open", ...(what && what.text ? { text: what.text } : { blank: true }) }); }
  catch { r = { ok: false, error: "AFOS did not answer" }; }
  if (!r || r.ok !== true) { toast(`The Z8 browser: ${(r && r.error) || "no answer"}`, 6000); return; }
  if (Number.isInteger(r.tab)) VIEW.pendingTab = r.tab;
  viewerToFront();
  setTimeout(dockTabsLoad, 400);
}
// the viewer to the front where it lives: the central browser widget shows it (the chat's tab stays the one he is in — CFG-1689:
// never switch his chat tab), else the chat's viewer tab as before
function viewerToFront() {
  const home = viewerHome();
  if (home) { VIEW.on = home; render(); return; }
  if (!Viewer.isViewer(activeTab)) openTab(Viewer.TAB); else render();
}
const viewerHome = () => (typeof dockCentral === "function" ? dockCentral() : null);
const viewerIn = (place) => !!place && VIEW.on === place && place === viewerHome();   // that browser widget shows the Z8 browser now
const viewerShowing = () => (viewerHome() ? viewerIn(viewerHome()) : Viewer.isViewer(activeTab));
function viewerLeave(place) {   // one of that widget's own websites (or a new one) is shown there now: the viewer steps back
  if (VIEW.on !== place) return false;
  VIEW.on = null;
  return true;
}
async function viewerShowTab(tab) {
  VIEW.pendingTab = tab;
  viewerToFront();
  let r;
  try { r = await api("/api/dock", { browser: "z8", op: "show", tab }); } catch { r = { ok: false }; }
  if (!r || r.ok !== true) toast(`The Z8 browser: ${(r && r.error) || "that tab is not there any more"}`, 5000);
  setTimeout(dockTabsLoad, 300);
}
const viewerClose = (tab) => api("/api/dock", { browser: "z8", op: "close", tabs: [tab] }).then(() => setTimeout(dockTabsLoad, 300), () => {});
// the Z8 controls belong to this place: the central browser widget while the desk has one (CFG-1678), else the chat as before
const viewerHere = (place) => (viewerHome() ? place === viewerHome() : place === "chat");
// one button per Z8 tab (a "Z8" chip, the hands' stop mark) — in the chat's tab row, or in the central browser widget's header
function viewerTabButtons(place = "chat") {
  const z = viewerZ8();
  if (!viewerHere(place) || (!z.paired && !(z.tabs || []).length)) return [];
  const shown = place === "chat" ? Viewer.isViewer(activeTab) : viewerIn(place);
  return Viewer.buttons(z, shown).map((b) => el("div", { class: "tab site-tab z8-tab" + (b.on ? " on" : "") + (b.stopped ? " stopped" : ""),
    "data-ztab": String(b.tab), "data-place": place, title: `${b.title || b.label} — ${b.url || "new tab"} · in the Z8 browser`,
    onclick: () => { viewerShowTab(b.tab); focusInput(dockInputSel(place)); } },
    el("span", { class: "mchip", text: "Z8" }), el("img", { src: dockIcon(b.url), alt: "" }), el("span", { class: "tname", text: ChatHead.short(b.label, []) }),
    ...(b.stopped ? dockStopMark(b.tab) : []),
    el("button", { class: "x", text: "×", title: "close this tab in the Z8 browser", onclick: (e) => { e.stopPropagation(); viewerClose(b.tab); } })));
}
// "Z8 +" and the switch (Q-1302-3) while the Z8 browser is paired — in a browser widget's header a small chip, no tab look (CFG-1678)
function viewerControls(place = "chat") {
  const z = viewerZ8();
  if (!viewerHere(place) || !z.paired) return [];
  const pane = place !== "chat", where = viewerOpensIn();
  const sw = Viewer.atPc(location.origin) ? [el("button", { class: (pane ? "mini" : "tab") + " z8-switch", "data-opens": where,
    text: where === "z8" ? "new: Z8" : "new: PC", title: `New websites open in ${where === "z8" ? "the Z8 browser" : "this PC's Chrome"} — click to switch`,
    onclick: (e) => { e.stopPropagation(); viewerToggle(); } })] : [];
  const add = el("button", { class: "tab tab-add z8-add" + (pane ? " pane-add" : ""), text: "Z8 +", title: "a new tab in the Z8 browser — your new-tab page",
    onclick: (e) => { e.stopPropagation(); viewerOpen({ blank: true }); } });
  return [add, ...sw];
}
const viewerButtons = (place = "chat") => [...viewerTabButtons(place), ...viewerControls(place)];
// the chat's body while the viewer is its tab: the video, its note, the Coordinator's input below
function viewerChat(tabbar) {
  return el("div", { class: "chat site z8", style: { display: "flex", flexDirection: "column", height: "100%" } }, tabbar, viewerBox("chat"), viewerChatBar());
}
// the screen as video and its note; the same video element across redraws of the same place, so the stream's picture stays
function viewerBox(place) {
  const z = viewerZ8(), keep = VIEW.video && VIEW.video.dataset.place === place ? VIEW.video : null;
  const video = keep || el("video", { class: "z8-video", autoplay: true, playsinline: true, tabindex: "0", "data-place": place });
  video.dataset.ztab = String(z.active ?? "");
  if (!keep) viewerInput(video);
  else if (keep.srcObject) requestAnimationFrame(() => keep.play().catch(() => {}));   // back on the page after a redraw: the picture goes on
  VIEW.video = video;
  requestAnimationFrame(viewerSync);
  return el("div", { class: "z8-view" }, video, el("div", { class: "docknote z8-note" }));
}
// CFG-1678: the central browser widget's body while it shows the Z8 browser — the video, the Coordinator's input below (a line
// names the Z8 tab, as below the chat's viewer)
function viewerPaneBody(key) {
  const draft = "z8:" + key;   // its own draft: never the chat viewer's, never the widget's own websites' box
  const input = paneInput(Viewer.TAB, `Tell ${coordName()} what to do on this page in the Z8 browser …`, () => paneSend(input, Viewer.TAB, null), draft);
  return el("div", { class: "chat site z8" }, viewerBox(key), el("div", { class: "chatbar" }, input, sendButton(draft, () => paneSend(input, Viewer.TAB, null))));
}
function viewerChatBar() {   // below the viewer: the Coordinator's input; its line names the Z8 tab he looks at (send → sendFromViewer)
  const tab = Viewer.TAB, go = () => goSend(input, tab);
  const input = el("input", { id: "chat-in", autocomplete: "off", "data-draft": tab, placeholder: `Tell ${coordName()} what to do on this page in the Z8 browser …`,
    oninput: () => { drafts[tab] = input.value; }, onkeydown: (e) => { if (e.key === "Enter") go(); } });
  input.value = drafts[tab] || "";
  return el("div", { class: "chatbar" }, input, micButton(), sendButton(tab, go));
}
async function sendFromViewer(text, files, key = Viewer.TAB, area = "chat") {   // key, area: the browser widget's box (CFG-1678)
  const z = viewerZ8(), t = z.active;
  return toCoordinator(text, files, { key, chips: Viewer.TAB, page: Number.isInteger(t) ? { ztab: t } : null, area,
    said: `Sent to the Coordinator${Number.isInteger(t) ? " — about the page you are viewing in the Z8 browser" : ""}; its answer comes in its tab` });
}
// play or pause by the plan; the stream starts with the first play and stops with the first pause (no picture costs nothing)
function viewerSync() {
  const z = viewerZ8(), v = VIEW.video && VIEW.video.isConnected ? VIEW.video : null;
  const slot = v ? slotRect(v) : null;
  const p = Viewer.plan({ active: viewerShowing() ? Viewer.TAB : null, visible: document.visibilityState === "visible", slot, covered: dockCovered(slot), stream: !!z.stream, paired: !!z.paired });
  const n = document.querySelector(".z8-note");
  if (n) { Quiet.text(n, p.note || (VIEW.playing ? "" : p.play ? "Connecting to the Z8 browser …" : "")); n.hidden = !n.textContent; }
  if (p.play && v) {
    if (!VIEW.client && Date.now() >= (VIEW.retryAt || 0)) {
      const url = `${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/browser/ws`;
      const c = new NekoClient.Client({ url, WebSocket, RTCPeerConnection,
        onTrack: (track, stream) => { const vv = VIEW.video; if (!vv) return; if (stream) vv.srcObject = stream; else { vv.srcObject ||= new MediaStream(); vv.srcObject.addTrack(track); } vv.play().catch(() => {}); },
        onState: (s, d) => {
          if (VIEW.client !== c) return;   // a client already let go says nothing any more
          VIEW.playing = s === "playing";
          if (s === "closed" || s === "error") { VIEW.client = null; VIEW.note = d; VIEW.retryAt = Date.now() + 5000; }   // a look 5 s on tries again
          const n = document.querySelector(".z8-note");
          if (n && (s === "closed" || s === "error")) { Quiet.text(n, `The Z8 browser's stream: ${d || s}`); n.hidden = false; }
          else if (n && s === "playing") n.hidden = true;
        },
        onScreen: (sc) => { VIEW.screen = sc; } });
      VIEW.client = c;
      c.start();
    }
  } else if (VIEW.client && !viewerShowing()) {   // another chat tab (or the widget's own website): the video pauses, the stream goes
    viewerStop();
  }
}
function viewerStop() { const c = VIEW.client; VIEW.client = null; VIEW.playing = false; if (c) c.stop(); }
// his mouse and keys on the video → the Z8 screen (the pointer through the letterbox; keys as keysyms); Esc reaches the page there,
// where the hands' guard stops a fill (design §5 S3 live proof: "his Esc in the viewer stops it")
function viewerInput(video) {
  const at = (e) => Viewer.point(e.clientX, e.clientY, video.getBoundingClientRect(), VIEW.screen);
  const c = () => VIEW.client;
  video.addEventListener("mousemove", (e) => { const p = at(e); if (p && c()) c().move(p.x, p.y); });
  video.addEventListener("mousedown", (e) => { const p = at(e), b = Viewer.button(e.button); video.focus(); if (p && b && c()) { e.preventDefault(); c().down(b, p.x, p.y); } });
  video.addEventListener("mouseup", (e) => { const p = at(e), b = Viewer.button(e.button); if (p && b && c()) { e.preventDefault(); c().up(b, p.x, p.y); } });
  video.addEventListener("contextmenu", (e) => e.preventDefault());
  video.addEventListener("wheel", (e) => { const p = at(e); if (p && c()) { e.preventDefault(); c().scroll(Math.round(e.deltaX), Math.round(e.deltaY), p.x, p.y, e.ctrlKey); } }, { passive: false });
  const key = (down) => (e) => { const k = Viewer.keysym(e.key); if (k !== null && c()) { e.preventDefault(); e.stopPropagation(); c().key(k, down); } };
  video.addEventListener("keydown", key(true));
  video.addEventListener("keyup", key(false));
}
addEventListener("resize", () => { if (viewerShowing()) viewerSync(); });
document.addEventListener("visibilitychange", () => { if (VIEW.client && document.visibilityState !== "visible") viewerStop(); else viewerSync(); });
