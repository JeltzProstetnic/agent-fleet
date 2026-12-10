"use strict";
// Website widgets on the desk (UN-094, CFG-1230) — the DOM half; static/web.js is the logic, aos/websites.py the server's.
// The DEV Q-WEB-WIDGET "Many, each with its own address" and Q-1230: the header shows the site's own icon and title; right below
// it a slim bar that is always there — ◀ back (in this widget only), ⟳ reload, the address, ↗ open in Chrome — and below
// that the site at full size. Words that are no address search Google (the server decides: POST /api/web). A site that
// cannot show here (it refuses framing and the AFOS frames extension, CFG-1229, is off) opens in a Chrome tab by itself,
// at most once per address entered, and the widget says so in one line.
//
// A redraw of the desk (every load()) must not reload the sites: before the desk is torn down every live frame is moved
// into a parking place that stays attached, and afterwards into its widget again — with Element.moveBefore, which keeps a
// moved iframe's document alive (Chrome 133+; without it a redraw reloads the site). Loads before app.js and touches its
// globals (S, el, api, load, toast, …) only when called.
let WEB_EXT;                     // the AFOS frames extension on in this browser? undefined until the probe answered
let WEB_PROBE = null, WEB_KEEP = null;
const WEB_FRAMES = new Map();    // "<desktop>:<widget>" → { frame, url, loads }
const WEB_SITES = {};            // address → the server's answer (title, icon, can it be framed), or its promise
const WEB_TRIED = new Set();     // "<desktop>:<widget> <address>": this page already asked Chrome to open it by itself
const WEB_DRAFT = {};            // what is typed in an address field and not sent yet, per widget (survives redraws)
const isWebW = (k) => Web.isWeb(k);
const webOf = (k) => S?.web?.widgets?.[k];
const webKey = (k) => `${S?.desktops?.active || "default"}:${k}`;
const webInfo = (url) => (WEB_SITES[url] instanceof Promise ? null : WEB_SITES[url] || null);
const webTitle = (k) => { const w = webOf(k); return w ? Web.label(w.url, webInfo(w.url), S.web.presets) : "Website"; };
// the icons drawn when a site gives none: a globe, and Home Assistant's own mark for its preset (mdi:home-assistant)
const svgURI = (s) => "data:image/svg+xml," + encodeURIComponent(s);
const WEB_GLOBE = svgURI('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16" fill="none" stroke="#9aa6b8" stroke-width="1.2">' +
  '<circle cx="8" cy="8" r="6.4"/><path d="M1.6 8h12.8M8 1.6c-2.4 2.3-2.4 10.5 0 12.8M8 1.6c2.4 2.3 2.4 10.5 0 12.8"/></svg>');
const WEB_PRESET_ICON = { ha: svgURI('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path fill="#41bdf5" d="M21.8,13H20V21H13V17.67' +
  'L15.79,14.88L16.5,15C17.66,15 18.6,14.06 18.6,12.9C18.6,11.74 17.66,10.8 16.5,10.8A2.1,2.1 0 0,0 14.4,12.9L14.5,13.61L13,15.13V9.65' +
  'C13.66,9.29 14.1,8.6 14.1,7.8A2.1,2.1 0 0,0 12,5.7A2.1,2.1 0 0,0 9.9,7.8C9.9,8.6 10.34,9.29 11,9.65V15.13L9.5,13.61L9.6,12.9' +
  'A2.1,2.1 0 0,0 7.5,10.8A2.1,2.1 0 0,0 5.4,12.9A2.1,2.1 0 0,0 7.5,15L8.21,14.88L11,17.67V21H4V13H2.25C1.83,13 1.42,13 1.42,12.79' +
  'C1.43,12.57 1.85,12.15 2.28,11.72L11,3C11.33,2.67 11.67,2.33 12,2.33C12.33,2.33 12.67,2.67 13,3L17,7V6H19V9L21.78,11.78' +
  'C22.18,12.18 22.59,12.59 22.6,12.8C22.6,13 22.2,13 21.8,13M7.5,12A0.9,0.9 0 0,1 8.4,12.9A0.9,0.9 0 0,1 7.5,13.8A0.9,0.9 0 0,1 6.6,12.9' +
  'A0.9,0.9 0 0,1 7.5,12M16.5,12C17,12 17.4,12.4 17.4,12.9C17.4,13.4 17,13.8 16.5,13.8A0.9,0.9 0 0,1 15.6,12.9A0.9,0.9 0 0,1 16.5,12' +
  'M12,6.9C12.5,6.9 12.9,7.3 12.9,7.8C12.9,8.3 12.5,8.7 12,8.7C11.5,8.7 11.1,8.3 11.1,7.8C11.1,7.3 11.5,6.9 12,6.9Z"/></svg>') };

function webProbe() {   // a page of AFOS's own that refuses framing: readable in a frame only when the extension removed that
  if (WEB_PROBE) return WEB_PROBE;
  WEB_PROBE = new Promise((res) => {
    const f = document.createElement("iframe");
    let done = false;
    const fin = (v) => { if (done) return; done = true; WEB_EXT = v; f.remove(); res(v); webAdopt(); };
    f.hidden = true; f.title = "AFOS frames probe";
    f.addEventListener("load", () => { let ok = false; try { ok = !!f.contentDocument?.getElementById("afos-probe"); } catch { ok = false; } fin(ok); });
    setTimeout(() => fin(false), 5000);
    f.src = "/api/frame-probe";
    document.body.append(f);
  });
  return WEB_PROBE;
}
function webSite(url, fresh) {   // the server's answer about an address, asked once per address (⟳ asks again)
  if (!fresh && WEB_SITES[url]) return webInfo(url);
  WEB_SITES[url] = api("/api/site", { url, fresh: !!fresh }).catch(() => ({ frame: "unreachable", title: null, icon: null }))
    .then((r) => { WEB_SITES[url] = r; webAdopt(); return r; });
  return null;
}
function webDecide(k) {
  const w = webOf(k);
  if (!w) return { show: "wait", open: false, note: "" };
  if (WEB_EXT === undefined) webProbe();
  const site = webSite(w.url);   // null until the server answered; then everything is drawn again
  return Web.decide({ url: w.url, ext: WEB_EXT, site, opened: w.opened, tried: WEB_TRIED.has(`${webKey(k)} ${w.url}`),
    name: Web.label(w.url, site, S.web.presets) });
}

function webHead(k) {   // the site's own icon and its title (a preset's own name on its own site)
  const w = webOf(k), name = webTitle(k), p = w && Web.presetOf(w.url, S.web.presets);
  const icon = (w && webInfo(w.url)?.icon) || (p && WEB_PRESET_ICON[p]) || WEB_GLOBE;
  return el("span", { class: "webhead", "data-web": k, title: w ? `${name} — ${w.url}` : name }, el("img", { src: icon, alt: "" }), el("span", { text: name }));
}
function webBody(k) {   // the bar, always there, and the site below it
  const w = webOf(k);
  if (!w) return el("p", { class: "w", text: "This website widget is gone." });
  const live = WEB_FRAMES.get(webKey(k)), moved = !!live && live.url === w.url && live.loads > 1;
  const input = el("input", { class: "weburl", "data-web": k, spellcheck: "false", autocomplete: "off", "data-act": "input",
    placeholder: "an address, or words to search", title: "an address, or words to search Google",
    onfocus: (e) => e.target.select(), oninput: (e) => { WEB_DRAFT[k] = e.target.value; },
    onkeydown: (e) => {
      if (e.key === "Enter") { e.preventDefault(); webGo(k, e.target.value); }
      else if (e.key === "Escape") { delete WEB_DRAFT[k]; e.target.value = w.url; e.target.blur(); }
    } });
  input.value = WEB_DRAFT[k] ?? w.url;
  if (WEB_KEEP && WEB_KEEP.k === k) {   // a redraw while typing keeps the cursor where it was
    const [s, e] = WEB_KEEP.sel;
    requestAnimationFrame(() => { if (input.isConnected) { input.focus({ preventScroll: true }); input.setSelectionRange(s, e); } });
  }
  const b = (act, text, title, fn, off) => el("button", { class: "mini", "data-act": act, text, title, disabled: off, onclick: fn });
  return [el("div", { class: "webbar" },
    b("back", "◀", w.back ? "back — in this widget only" : "back to the address this widget opened", () => webBack(k), !w.back && !moved),
    b("reload", "⟳", "reload", () => webReload(k)),
    input,
    b("browser", "↗", "open in Chrome", () => webOpen(k, w.url))),
    el("div", { class: "webview", "data-web": k })];
}

function webFrame(k, url) {
  const live = { url, loads: 0 };
  live.frame = el("iframe", { class: "webframe", "data-web": k, title: url, src: url, referrerpolicy: "strict-origin-when-cross-origin",
    // everything a web app needs — scripts, its own storage, forms, popups (as normal tabs), dialogs, downloads — but no
    // top navigation: a site's frame-buster cannot move AFOS away (Q-1230)
    sandbox: "allow-scripts allow-same-origin allow-forms allow-popups allow-popups-to-escape-sandbox allow-modals allow-downloads",
    allow: "fullscreen; clipboard-write; autoplay; encrypted-media; picture-in-picture" });
  live.frame.addEventListener("load", () => {   // a second load: a page opened inside it — ◀ can go back to the widget's address
    live.loads++;
    if (live.loads === 2) document.querySelectorAll(`.webbar [data-act='back']`).forEach((x) => { if (x.closest(".area")?.dataset.w === k) x.disabled = false; });
  });
  return live;
}
const webMove = (parent, node) => (node.isConnected && parent.moveBefore ? parent.moveBefore(node, null) : parent.append(node));
function webPark(root = document) {   // before a redraw tears the desk down: the live frames wait off-screen, still attached
  const ae = document.activeElement;
  if (root === document) WEB_KEEP = ae?.classList?.contains("weburl") ? { k: ae.dataset.web, sel: [ae.selectionStart, ae.selectionEnd] } : null;
  let park = document.getElementById("webpark");
  if (!park) { park = document.createElement("div"); park.id = "webpark"; document.body.append(park); }
  for (const live of WEB_FRAMES.values())
    if (live.frame.isConnected && live.frame.parentElement !== park && root.contains(live.frame)) webMove(park, live.frame);
}
// every website widget drawn: its line, its header, its frame — the same frame as before when it shows the same address;
// frames no widget shows any more (closed, another desktop) are dropped
function webAdopt() {
  if (!S?.web) return;
  const seen = new Set();
  for (const view of document.querySelectorAll(".webview[data-web]")) {
    const k = view.dataset.web, w = webOf(k), fk = webKey(k), d = webDecide(k);
    view.dataset.show = d.show;
    const note = view.querySelector(":scope > .webnote");
    if (d.note && note) { note.textContent = d.note; note.title = d.note; }
    else if (d.note) view.prepend(el("div", { class: "webnote", text: d.note, title: d.note }));
    else note?.remove();
    document.querySelectorAll(`.webhead[data-web='${k}']`).forEach((h) => { if (h.closest(".area")?.dataset.w === k) h.replaceWith(webHead(k)); });
    if (d.open) webAutoOpen(k, w.url);
    if (!w || d.show !== "frame") continue;
    seen.add(fk);
    let live = WEB_FRAMES.get(fk);
    if (!live || live.url !== w.url) { live?.frame.remove(); live = webFrame(k, w.url); WEB_FRAMES.set(fk, live); }
    if (live.frame.parentElement !== view) webMove(view, live.frame);
  }
  for (const [fk, live] of WEB_FRAMES) if (!seen.has(fk)) { live.frame.remove(); WEB_FRAMES.delete(fk); }
}
const webDrop = (k) => { const fk = webKey(k); WEB_FRAMES.get(fk)?.frame.remove(); WEB_FRAMES.delete(fk); };

// ---------- the bar ----------
async function webGo(k, text) {   // an address or words: the server makes it an address, remembers it, logs it (UN-110)
  const r = await api("/api/web", { op: "go", id: k, text });
  delete WEB_DRAFT[k];
  if (!r.ok) { toast(r.error || "That is not an address"); return; }
  document.activeElement?.blur?.();
  await load();
}
async function webBack(k) {   // its own way back; with none left, the address it opened (after pages opened inside it)
  const r = await api("/api/web", { op: "back", id: k });
  if (!r.ok) return;
  webDrop(k);
  await load();
}
function webReload(k) {
  const w = webOf(k);
  if (!w) return;
  api("/api/web", { op: "reload", id: k });   // logged (UN-110)
  webDrop(k);
  webSite(w.url, true);   // asked again: a site may have changed its mind
  webAdopt();
}
async function webOpen(k, url) {   // ↗: Chrome (the shell's host action); if the shell cannot, this browser's own new tab
  const r = await api("/api/open-url", { url, id: k });
  if (!r.ok) window.open(url, "_blank", "noopener,noreferrer");
}
async function webAutoOpen(k, url) {   // the site cannot show here: Chrome opens it by itself, once per address (the server checks too)
  const t = `${webKey(k)} ${url}`;
  if (WEB_TRIED.has(t)) return;
  WEB_TRIED.add(t);
  const r = await api("/api/open-url", { url, id: k, auto: true });
  const w = webOf(k);
  if (r.ok && w && w.url === url) {
    w.opened = url;
    await api("/api/web", { op: "opened", id: k, url });   // remembered even where the open never reached the server (the tour)
  }
  webAdopt();
}
