"use strict";
// The embedded office's tab (CFG-1507 C3; the owner 2026-12-13 "lets use collabora instead …", Q-1507-GO, Q-1507-RETIRE "Yes to
// both") — the page's half; static/officedocs.js is the pure half, aos/officedocs.py (/api/office-doc) and aos/wopi.py the server's.
// A document opened in Collabora Online (CODE on the Z8, relayed under /office/) is a tab "office:<id>" with its button in the tab
// row of its place — the presentation widget (roles-ui.js; the server converts a browser widget first, Q-1715-DOCOPEN) or the chat
// widget whose "+" made it — beside the websites, the desktop dock's documents and the scratchpads. The tab's body is a slot;
// the editor's iframe lives in a layer of its own (#odocs) and is laid over that slot on every sync (odocSync, from dockSync), so a
// redraw of the desk never reloads it; it is hidden while its tab is not on the screen. The frame loads the editor from AFOS's
// OFFICE LISTENER (S.office.origin, http://127.0.0.1:8435 — /office/ and nothing else; review 2026-12-31): an origin of its own,
// never the page's, so the editor's scripts can neither touch this page nor call AFOS's /api as it; the SDK's form post carries the
// token (never a URL). Its postMessages are taken only from our frames' windows, from that origin, in the editor's vocabulary
// (OfficeDocs.accept), and ours go to that origin alone; Host_PostmessageReady goes back at Frame_Ready; Doc_ModifiedStatus
// dots the button; the × posts Action_Save and Action_Close before the record goes. A new document (Q-1507-NAME) asks its name
// and folder first (default the project's docs/) — the taskbar's Writer/Calc, "+" › Office document. With the office not running
// (or a document it may not take) one line in the presentation widget says so and NOTHING falls back to the desktop LibreOffice
// (Q-1507-RETIRE; office-ui.js routes here). Loads after office-ui.js, before opens-ui.js; touches app.js's globals (S, api,
// activeTab, openTab, render, …), chatw-ui.js's and roles-ui.js's only when called.
const ODOC = { tokens: {}, frames: new Map(), err: {}, notice: null, timer: 0, renewing: new Set() };
// tokens: id → {token, ttl, editor} from an open, new or renew answer — kept apart from S, never in a URL; frames: id → {frame, state, rect}
const ODOC_CLOSE_MS = 700;      // the editor gets this long to save after Action_Save before the record goes
const ODOC_NOTICE_MS = 9000;    // the one-line notice stays this long
const odocRecs = () => (typeof S !== "undefined" && S && S.office && Array.isArray(S.office.docs) ? S.office.docs : []);
const odocRec = (id) => odocRecs().find((d) => d.id === id) || null;
const odocOrigin = () => OfficeDocs.originOk(typeof S !== "undefined" && S && S.office ? S.office.origin : null);   // the editor's origin, as the page reaches it
async function odocPost(body) { try { return await api("/api/office-doc", body); } catch { return { ok: false, error: "AFOS did not answer" }; } }
function odocAdd(doc) {   // the server's answer, before the next state poll lists it: its button at once; the token kept apart
  if (doc.token) ODOC.tokens[doc.id] = { token: doc.token, ttl: doc.ttl, editor: doc.editor };
  const rec = { id: doc.id, name: doc.name || "document", place: doc.place || "chat", project: doc.project ?? null, write: doc.write !== false,
    remote: !!doc.remote, pending: !!doc.pending };
  (S.office ||= {}).docs ||= [];
  const i = S.office.docs.findIndex((d) => d.id === doc.id);
  if (i < 0) S.office.docs.push(rec); else S.office.docs[i] = { ...S.office.docs[i], ...rec };
}
function odocShow(id, place) {   // its tab in its place — the chat, or the chat widget — his click puts the caret into its input box
  const tab = OfficeDocs.tabOf(id);
  if (isChatW(place) && chatwIds().includes(place)) chatwShow(place, tab, true); else tabClick(tab);
}
async function odocLanded(r) {   // an open's or new's answer: a converted browser widget drawn first (roles-ui.js placeReady), the record, the tab shown
  const place = await placeReady(r.doc.place, r.was);
  odocAdd({ ...r.doc, place });
  odocShow(r.doc.id, place);
}
const odocWhere = (where) => (typeof where === "string" && where ? where : presentationOf() || "chat");   // where a notice goes: the presentation widget

// ---- the ways in: the Documents widget, "+" › Office document and the taskbar's Writer/Calc, a session's open ----------------------
async function odocOpen(d) {   // the Documents widget: an office document (by its extension) in the embedded office → true; false: not an office file, open it as before
  if (!OfficeDocs.isOffice(d.name)) return false;
  const r = await odocPost({ op: "open", id: d.id });
  if (r.ok) { await odocLanded(r); return true; }
  odocNotice(odocWhere(null), OfficeDocs.notice(r.error, d.name));   // Q-1507-RETIRE: never the desktop LibreOffice, never /api/open
  return true;
}
function odocProject(where) {   // whose docs/ is the default folder: the project the place's tab shows (Home: the coordinator's), else the coordinator's project
  const tab = where === "chat" || where == null ? activeTab : isChatW(where) ? chatwRec(where).active : null;
  const names = (S.items.projects || []).map((p) => p.name), base = typeof tab === "string" ? Machines.project(tab) : null;
  if (names.includes(base)) return base;
  const coord = typeof S.coordinator === "string" ? Machines.project(S.coordinator) : null;
  return names.includes(coord) ? coord : null;
}
// Q-1507-NAME: a new document asks its name and folder first (default the project's docs/). kind: writer | calc | impress | draw (the
// taskbar's soffice.exe itself: Writer); where: the "+"'s place — a chat widget: there; the chat, a browser widget (made a chat
// widget once the document is coming, CFG-1715) or the taskbar (null): the presentation widget, which the server picks when it
// creates the file — never before, so a cancelled dialog changes no widget
async function odocNew(kind, where = null, project) {
  kind = OfficeDocs.kindOf(kind);
  if (project === undefined) project = odocProject(where);
  const own = isChatW(where) ? { place: where } : {}, browser = !own.place && PlusMenu.kindOf(where, S.panes) === "browser";
  let r = await odocPost({ op: "new", kind, ...(project ? { project } : {}), ...own });   // the first ask: the default folder — or the office down
  if (!r.need) return odocNotice(odocWhere(where), OfficeDocs.notice(r.error, null));
  let name = "", folder = r.folder || "", error = null, at = own.place || null;
  for (;;) {
    const a = await odocNameAsk({ kind, name, folder, error });
    if (!a) return;
    ({ name, folder } = a);
    if (browser && !at) { at = await browserToChat(where); if (!at) return; }   // converted ONCE: a retry (409, a bad folder) goes to that chat widget
    r = await odocPost({ op: "new", kind, name, folder, ...(project ? { project } : {}), ...(at ? { place: at } : {}) });
    if (r.ok) return odocLanded(r);
    if (OfficeDocs.offline(r.error)) return odocNotice(odocWhere(where), OfficeDocs.notice(r.error, name));
    error = r.error || "the document could not be made";
  }
}
function odocNameAsk({ kind, name, folder, error }) {   // the small dialog over the desk: Name, Folder, Cancel / Create; Enter creates, Esc cancels → {name, folder} | null
  let d = document.querySelector("#odocask");
  if (!d) { d = el("div", { id: "odocask", class: "askdup odocask", role: "dialog", "aria-modal": "true", hidden: true }); document.body.append(d); }
  return new Promise((done) => {
    const end = (v) => { d.hidden = true; d.replaceChildren(); removeEventListener("keydown", key, true); dockSync(); done(v); };
    const go = () => { const n = nameIn.value.trim(); if (!n) { nameIn.focus(); return; } end({ name: n, folder: folderIn.value.trim() }); };
    const key = (e) => { if (e.key === "Escape") { e.preventDefault(); end(null); } else if (e.key === "Enter") { e.preventDefault(); go(); } };
    const nameIn = el("input", { class: "odoc-in", "data-field": "name", value: name || "", placeholder: "its name — the file takes it", autocomplete: "off", spellcheck: "false" });
    const folderIn = el("input", { class: "odoc-in", "data-field": "folder", value: folder || "", placeholder: "a folder under a project checkout", autocomplete: "off", spellcheck: "false" });
    d.replaceChildren(el("div", { class: "dupbox odoc-box" }, el("p", { class: "dupq", text: `New ${OfficeDocs.kindLabel(kind)} document` }),
      el("label", { class: "odoc-row" }, el("span", { text: "Name" }), nameIn),
      el("label", { class: "odoc-row" }, el("span", { text: "Folder" }), folderIn),
      el("div", { class: "odoc-err", hidden: !error, text: error || "" }),
      el("div", { class: "duprow" }, el("button", { class: "soft odoc-cancel", text: "Cancel", onclick: () => end(null) }),
        el("button", { class: "solid odoc-create", text: "Create", onclick: go }))));
    d.hidden = false;
    addEventListener("keydown", key, true);
    nameIn.focus({ preventScroll: true });
    dockSync();   // a docked website's window under it steps aside
  });
}
function odocArrived(o, place, front) {   // a session's open (opens-ui.js): its tab in its place — shown when he asked for it, else its button only (CFG-1753); no record: the notice
  if (!o.key) return odocNotice(place, OfficeDocs.notice(o.notice, o.name));
  if (place !== o.place) odocPost({ op: "place", id: o.key, place });   // the widget chosen for it closed before this page took it: the record follows
  odocAdd({ id: o.key, name: o.name || "document", place, project: o.project || null });
  if (front) odocShow(o.key, place); else { render(); opensNote(o.name, place); }
}

// ---- the tab: its buttons, its body, the frame in the layer -------------------------------------------------------------------------
function odocButtons(place = "chat") {   // one per open document of that place, beside the websites' buttons: the icon, three letters, the name in the tooltip; × closes it
  const on = (id) => (place === "chat" ? activeTab === OfficeDocs.tabOf(id) : chatwRec(place).active === OfficeDocs.tabOf(id));
  return odocRecs().filter((d) => (d.place || "chat") === place).map((d) => el("div", { class: "tab doc-tab odoc-tab" + (on(d.id) ? " on" : "") + (ODOC.frames.get(d.id)?.state.modified ? " mod" : ""),
    "data-doc": d.id, title: OfficeDocs.title(d), onclick: () => odocShow(d.id, place) },
    docIcon(), el("span", { class: "tname", text: ChatHead.short(OfficeDocs.stem(d.name), []) }),
    el("button", { class: "x", text: "×", title: "close the document — the editor saves what changed first", onclick: (e) => { e.stopPropagation(); odocClose(d.id); } })));
}
function odocBody(tab, place) {   // the tab's body: the slot the editor's frame is laid over (odocSync), its note while it loads or could not
  const id = OfficeDocs.keyOf(tab);
  const slot = el("div", { class: "dockslot odoc-slot", "data-doc": id, "data-place": place }, el("div", { class: "docknote odoc-note" }));
  requestAnimationFrame(() => { if (!ODOC.frames.has(id)) odocFrame(id); odocPaint(id); odocSync(); });
  return slot;
}
function odocBar(tab, place) {   // the input below the document: its line goes to the Coordinator about this document (sendFromDock; CFG-1751 names its target)
  // the box is the place's docked-page box (the chat's Dock.TAB draft, a widget's "pane:<key>"), as below a docked website or the
  // dock's document: sendFromDock clears that draft once the line is in the queue (toWebQueue → clearSent)
  const draft = place === "chat" ? Dock.TAB : paneDraftOf(place, Dock.TAB), go = () => (place === "chat" ? goSend(input, draft) : paneSend(input, tab, null));
  const input = place === "chat"
    ? keptInput(draft, { id: "chat-in", autocomplete: "off", "data-draft": draft, oninput: () => { drafts[draft] = input.value; }, onkeydown: (e) => { if (e.key === "Enter") go(); } })
    : paneInput(Dock.TAB, "", go, draft);
  webInput(input, "doc");
  return el("div", { class: "chatbar" }, input, place === "chat" ? micButton() : null, sendButton(draft, go));
}
const odocChat = (tabbar) => el("div", { class: "chat site odoc", style: { display: "flex", flexDirection: "column", height: "100%" } }, tabbar, odocBody(activeTab, "chat"), odocBar(activeTab, "chat"));
const odocPaneBody = (key) => el("div", { class: "chat site odoc" }, odocBody(chatwRec(key).active, key), odocBar(chatwRec(key).active, key));   // a chat widget on one of its documents
function odocLayer() { let l = document.getElementById("odocs"); if (!l) { l = el("div", { id: "odocs" }); document.body.append(l); } return l; }
function odocFrame(id) {   // the editor's iframe for a document, made once: the office listener's origin, sandboxed, loaded by the SDK's form post
  if (ODOC.frames.has(id)) return ODOC.frames.get(id);
  const tok = ODOC.tokens[id], rec = odocRec(id);
  if (!tok) { odocRenew(id); return null; }   // a reload: the record is the server's, its token is asked for
  const form = OfficeDocs.form({ id, ...tok }, odocOrigin());
  if (!form) { ODOC.err[id] = OfficeDocs.notice(null, rec && rec.name); return null; }
  const frame = el("iframe", { class: "odoc-frame", name: form.target, title: rec ? rec.name : "document", sandbox: OfficeDocs.SANDBOX, allow: OfficeDocs.ALLOW,
    referrerpolicy: "no-referrer", hidden: true });
  odocLayer().append(frame);
  const post = el("form", { method: "post", action: form.action, target: form.target, hidden: true },
    Object.entries(form.fields).map(([n, v]) => el("input", { type: "hidden", name: n, value: v })));
  document.body.append(post);
  post.submit();
  post.remove();
  const f = { frame, state: OfficeDocs.state(), rect: "" };
  ODOC.frames.set(id, f);
  return f;
}
async function odocRenew(id) {   // no token on this page (a reload): one more from the server, then the frame
  if (ODOC.renewing.has(id)) return;
  ODOC.renewing.add(id);
  const r = await odocPost({ op: "renew", id });
  ODOC.renewing.delete(id);
  if (!r.ok) { if (r.error === "no such document") return odocGone(id); ODOC.err[id] = OfficeDocs.notice(r.error, odocRec(id)?.name); return odocPaint(id); }
  delete ODOC.err[id];
  odocAdd(r.doc);
  odocFrame(id);
  odocPaint(id);
  odocSync();
}
async function odocRefresh(id) {   // App_TokenExpiring: one more token into the RUNNING editor (Reset_Access_Token, to the office origin only) — no reload
  const r = await odocPost({ op: "renew", id }), f = ODOC.frames.get(id), origin = odocOrigin();
  if (!r.ok || !r.doc || !r.doc.token || !f || !origin) return;   // App_TokenExpired follows and says so
  ODOC.tokens[id] = { token: r.doc.token, ttl: r.doc.ttl, editor: r.doc.editor };
  f.frame.contentWindow.postMessage(OfficeDocs.resetToken(r.doc.token, r.doc.ttl), origin);
}
const odocWindows = () => new Map([...ODOC.frames].map(([id, f]) => [id, f.frame.contentWindow]));
addEventListener("message", (ev) => {   // the editor's messages: from one of our frames, from the office origin, in its vocabulary — else dropped
  const origin = odocOrigin(), hit = origin ? OfficeDocs.accept(ev, odocWindows(), origin) : null;
  const f = hit && ODOC.frames.get(hit.id);
  if (!f) return;
  const { state, reply } = OfficeDocs.next(f.state, hit.msg);
  f.state = state;
  if (reply === "ready") f.frame.contentWindow.postMessage(OfficeDocs.hostReady(), origin);
  if (reply === "renew") odocRefresh(hit.id);
  if (state.status === "expired") odocNotice(odocRec(hit.id)?.place || "chat", OfficeDocs.status(state, odocRec(hit.id)?.name));   // the frame stays shown (odocSync)
  if (state.status === "closed") odocPost({ op: "close", id: hit.id }).then(() => odocGone(hit.id));   // closed in the editor: the tab goes
  else odocPaint(hit.id);
});
function odocPaint(id) {   // the slot's note and the button's modified dot from the state
  const f = ODOC.frames.get(id), rec = odocRec(id), s = f ? f.state : OfficeDocs.state();
  const text = ODOC.err[id] || OfficeDocs.status(s, rec && rec.name), bad = !!ODOC.err[id] || s.status === "failed" || s.status === "expired";
  for (const n of document.querySelectorAll(`.odoc-slot[data-doc='${id}'] .odoc-note`)) { Quiet.text(n, text); n.classList.toggle("err", bad); n.hidden = !text; }
  for (const b of document.querySelectorAll(`.tab.odoc-tab[data-doc='${id}']`)) b.classList.toggle("mod", !!s.modified);
  odocSync();
}
function odocSlotRect(id) {   // where the tab's slot is on the screen — none while its tab is not shown, its widget folded into a closed edge panel, the page hidden
  const s = document.querySelector(`.odoc-slot[data-doc='${id}']`);
  return s && !s.closest(".epanel:not(.open)") && document.visibilityState === "visible" ? slotRect(s) : null;
}
function odocSync() {   // every frame laid over its slot, hidden while its tab is off the screen or its editor failed; a record gone: its frame too
  // an EXPIRED session keeps its frame shown: the editor's own save-failed / Download as is how his unsaved edits survive (C3 review)
  if (typeof S === "undefined" || !S) return;
  let shown = false;
  for (const [id, f] of ODOC.frames) {
    if (!odocRec(id)) { odocGone(id, false); continue; }
    const r = odocSlotRect(id), bad = f.state.status === "failed";
    if (!r || bad) { f.frame.hidden = true; f.rect = ""; continue; }
    shown = true;
    const sig = `${r.left},${r.top},${r.width},${r.height}`;
    if (sig !== f.rect) { f.rect = sig; Object.assign(f.frame.style, { left: `${r.left}px`, top: `${r.top}px`, width: `${r.width}px`, height: `${r.height}px` }); }
    f.frame.hidden = false;
  }
  if (shown && !ODOC.timer) ODOC.timer = Quiet.every(250, odocSync);   // the AFOS window moved, a widget resized: the frame follows (as the docked browser's probe)
  else if (!shown && ODOC.timer) { ODOC.timer.stop(); ODOC.timer = 0; }
  odocNoticeDraw();
}

// ---- closing, and the one-line notice ------------------------------------------------------------------------------------------------
async function odocClose(id) {   // the ×: the editor saves what changed and closes its session, then the record goes and the tab falls back
  const f = ODOC.frames.get(id), origin = odocOrigin();
  if (f && f.state.status === "expired" && !f.closeAsked) {   // the editor can no longer save: the first × only says so, the second closes
    f.closeAsked = true;
    const rec = odocRec(id);
    return odocNotice(rec?.place || "chat", `The session for ${rec?.name || "the document"} expired — the editor can no longer save it; keep your changes with its File › Download as, then × again closes it`);
  }
  if (f && origin && f.state.status === "loaded") {
    for (const m of OfficeDocs.saveClose()) f.frame.contentWindow.postMessage(m, origin);
    await new Promise((res) => setTimeout(res, ODOC_CLOSE_MS));
  }
  const r = await odocPost({ op: "close", id });
  if (!r.ok && r.error !== "no such document") return toast(r.error || "the document could not be closed", 4500);
  odocGone(id);
}
function odocGone(id, redraw = true) {   // closed here, in the editor or elsewhere: its frame, its record and its tab leave every place
  ODOC.frames.get(id)?.frame.remove();
  ODOC.frames.delete(id); delete ODOC.tokens[id]; delete ODOC.err[id];
  if (S && S.office) S.office.docs = odocRecs().filter((d) => d.id !== id);
  const tab = OfficeDocs.tabOf(id);
  if (activeTab === tab) { activeTab = chatFallback(tab); saveTabs(); }   // Home, wherever it is (CFG-1720)
  for (const k of chatwIds()) if (chatwRec(k).active === tab) { const r = chatwRec(k); chatwSet(k, { ...r, active: r.tabs.includes(S.coordinator) ? S.coordinator : r.tabs[0] || null }, false); }
  if (redraw) render();
}
function odocNotice(place, text) {   // Q-1507-RETIRE: one line at the top of that widget's body for a while; a redraw keeps it (odocNoticeDraw from odocSync)
  ODOC.notice = { place: place || "chat", text, until: Date.now() + ODOC_NOTICE_MS };
  odocNoticeDraw();
  setTimeout(odocNoticeDraw, ODOC_NOTICE_MS + 50);
}
function odocNoticeDraw() {
  const n = ODOC.notice, old = document.querySelector(".onote");
  if (!n || Date.now() > n.until) { ODOC.notice = null; old?.remove(); return; }
  const area = document.querySelector(`#desk .area[data-w='${n.place}'], #edges .area[data-w='${n.place}']`), body = area && area.querySelector(":scope > .body");
  if (!body) { ODOC.notice = null; old?.remove(); toast(n.text, 6000); return; }   // the place is not on the desk: the toast says it
  if (old && old.parentElement === body && old.textContent === n.text) return;
  old?.remove();
  body.prepend(el("div", { class: "onote", role: "status", text: n.text, title: n.text }));
}
