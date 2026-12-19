"use strict";
// The Z8 browser's viewer, the drawing half (CFG-1302 S3, design §2.2–2.4; the pure half is static/viewer.js, the stream static/
// neko.js, the server aos/viewer.py + aos/browserproxy.py). The screenless browser on the Z8 is one chat tab (Viewer.TAB): its body
// is a <video> of the browser's one screen, his mouse and keys go to it, and below it the Coordinator's input (a line names the
// Z8 tab he looks at — the hands act there). Its tabs are website buttons in the chat's tab row with a "Z8" chip: a click brings
// that tab to the front there (op show) and the viewer shows; × closes it; "Z8 +" opens his new-tab page there. Another chat tab
// pauses the video and stops the stream. Where a NEW website opens is the DEV's switch (Q-1302-3), the chip at the end of the row.
const VIEW = { z8: null, client: null, video: null, screen: null, playing: false, note: "", pendingTab: null };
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
  openTab(Viewer.TAB);
  setTimeout(dockTabsLoad, 400);
}
async function viewerShowTab(tab) {
  VIEW.pendingTab = tab;
  if (!Viewer.isViewer(activeTab)) openTab(Viewer.TAB); else render();
  let r;
  try { r = await api("/api/dock", { browser: "z8", op: "show", tab }); } catch { r = { ok: false }; }
  if (!r || r.ok !== true) toast(`The Z8 browser: ${(r && r.error) || "that tab is not there any more"}`, 5000);
  setTimeout(dockTabsLoad, 300);
}
const viewerClose = (tab) => api("/api/dock", { browser: "z8", op: "close", tabs: [tab] }).then(() => setTimeout(dockTabsLoad, 300), () => {});
// the chat's tab row: one button per Z8 tab (a "Z8" chip, the hands' stop mark), then the switch while the Z8 browser is paired
function viewerButtons() {
  const z = viewerZ8();
  if (!z.paired && !(z.tabs || []).length) return [];
  const shown = Viewer.isViewer(activeTab);
  const btns = Viewer.buttons(z, shown).map((b) => el("div", { class: "tab site-tab z8-tab" + (b.on ? " on" : "") + (b.stopped ? " stopped" : ""),
    "data-ztab": String(b.tab), title: `${b.title || b.label} — ${b.url || "new tab"} · in the Z8 browser`,
    onclick: () => { viewerShowTab(b.tab); focusInput("#chat-in"); } },
    el("span", { class: "mchip", text: "Z8" }), el("img", { src: dockIcon(b.url), alt: "" }), el("span", { class: "tname", text: ChatHead.short(b.label, []) }),
    ...(b.stopped ? dockStopMark(b.tab) : []),
    el("button", { class: "x", text: "×", title: "close this tab in the Z8 browser", onclick: (e) => { e.stopPropagation(); viewerClose(b.tab); } })));
  const sw = Viewer.atPc(location.origin) && z.paired ? [el("button", { class: "tab z8-switch", "data-opens": viewerOpensIn(),
    text: viewerOpensIn() === "z8" ? "new: Z8" : "new: PC",
    title: `New websites open in ${viewerOpensIn() === "z8" ? "the Z8 browser" : "this PC's Chrome"} — click to switch`,
    onclick: (e) => { e.stopPropagation(); viewerToggle(); } })] : [];
  const add = z.paired ? [el("button", { class: "tab tab-add z8-add", text: "Z8 +", title: "a new tab in the Z8 browser — your new-tab page",
    onclick: (e) => { e.stopPropagation(); viewerOpen({ blank: true }); } })] : [];
  return [...btns, ...add, ...sw];
}
// the chat's body while the viewer is its tab: the video, its note, the Coordinator's input below
function viewerChat(tabbar) {
  const z = viewerZ8();
  const video = el("video", { class: "z8-video", autoplay: true, playsinline: true, tabindex: "0", "data-ztab": String(z.active ?? "") });
  const note = el("div", { class: "docknote z8-note" });
  const box = el("div", { class: "z8-view" }, video, note);
  VIEW.video = video;
  viewerInput(video);
  requestAnimationFrame(viewerSync);
  return el("div", { class: "chat site z8", style: { display: "flex", flexDirection: "column", height: "100%" } }, tabbar, box, viewerChatBar());
}
function viewerChatBar() {   // below the viewer: the Coordinator's input; its line names the Z8 tab he looks at (send → sendFromViewer)
  const tab = Viewer.TAB, go = () => goSend(input, tab);
  const input = el("input", { id: "chat-in", autocomplete: "off", "data-draft": tab, placeholder: `Tell ${coordName()} what to do on this page in the Z8 browser …`,
    oninput: () => { drafts[tab] = input.value; }, onkeydown: (e) => { if (e.key === "Enter") go(); } });
  input.value = drafts[tab] || "";
  return el("div", { class: "chatbar" }, input, micButton(), sendButton(tab, go));
}
async function sendFromViewer(text, files) {
  const z = viewerZ8(), t = z.active;
  return toCoordinator(text, files, { key: Viewer.TAB, chips: Viewer.TAB, page: Number.isInteger(t) ? { ztab: t } : null, area: "chat",
    said: `Sent to the Coordinator${Number.isInteger(t) ? " — about the page you are viewing in the Z8 browser" : ""}; its answer comes in its tab` });
}
// play or pause by the plan; the stream starts with the first play and stops with the first pause (no picture costs nothing)
function viewerSync() {
  const z = viewerZ8(), v = VIEW.video && VIEW.video.isConnected ? VIEW.video : null;
  const slot = v ? slotRect(v) : null;
  const p = Viewer.plan({ active: activeTab, visible: document.visibilityState === "visible", slot, covered: dockCovered(slot), stream: !!z.stream, paired: !!z.paired });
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
  } else if (VIEW.client && !Viewer.isViewer(activeTab)) {   // another chat tab: the video pauses, the stream goes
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
addEventListener("resize", () => { if (Viewer.isViewer(activeTab)) viewerSync(); });
document.addEventListener("visibilitychange", () => { if (VIEW.client && document.visibilityState !== "visible") viewerStop(); else viewerSync(); });
