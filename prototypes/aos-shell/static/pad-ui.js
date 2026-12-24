"use strict";
// Scratchpads (CFG-1214, UN-087) — the page's half; static/pad.js is the pure half, aos/scratchpad.py the server's. The user,
// 2026-12-03: "when you present markdowns or similar stuff to me in notepad, that behavior must be implemented differently in the
// agenticos: it becomes a scratchpad feature, a chat tab on the same level as session chat, person chat, mixed chat should be
// scratchpad tabs named like the markdown or txt or whatever text file is their persistence layer, but live". A text file a
// session opens for him (open-file.sh → POST /api/opens, taken by opens-ui.js) is a tab "pad:<id>" with its button in the tab row
// of its place — the chat widget showing that session, else the chat (Q-1474-TAB) — beside the session, persona and document
// tabs; the tab is an editor on the file's text. His edits go to the file PAD_SAVE_MS after the last keystroke (and on blur, on the
// way out of the page); a save made outside (Notepad, the session) comes back through the file's version on the fleet-state
// poll (Q-087-NOTEPAD "Sync yes") — with nothing unsaved here the tab takes the disk text; with his edits unsaved too it is a
// CONFLICT: nothing overwritten, his text stays in the editor, the disk version is shown below it, and he picks Merge (slice 2:
// the opening session's LLM — said so for now), Fork (his text as <name>.fork-<n><ext> beside the file, a scratchpad of its own,
// shown; this tab takes the disk version) or Overwrite (the file gets his text). The session's own edits are never such a
// conflict: they arrive as typing into the pad (Q-1214-CONFLICT, the user: "you should type into it not edit it in background") — the
// primitive padTypeIn below (slice 2 calls it): text typed above his caret leaves his caret on the same text and where it is on
// screen, so he types on. Versions (Q-1214-SAVE): every autosave is a minor version, his Ctrl+S or the Save control a major one
// (aos/scratchpad.py keeps majors, and minors since the last major; a temporary pad's history goes with its tab). × closes the
// tab; the file stays. Slice 1 sends nothing to a session: the record names the session that opened the file (project, words).
// Loads after office-ui.js, before opens-ui.js; touches app.js's globals (S, activeTab, openTab, render, …) and chatw-ui.js's only when called.
const PAD_SAVE_MS = 600;   // after the last keystroke
const PADS = {};           // pad id → the tab's state: text (as saved, LF), base (its version), dirty, conflict, state, theirs, note, missing, error, major, timer, ta, inflight
let PAD_VERS = {};         // pad id → {etag, missing}: the files' versions from the last fleet-state poll
const padRecs = () => (typeof S !== "undefined" && S && Array.isArray(S.pads) ? S.pads : []);
const padRec = (id) => padRecs().find((p) => p.id === id) || null;
const padState = () => ({ text: null, base: null, dirty: false, conflict: false, state: "loading", theirs: null, note: null, missing: false, error: null, major: null,
  timer: 0, ta: null, inflight: null, loading: false, naming: false, ti: null });
const padUrl = (id, op, q = {}) => `/api/scratchpad/${encodeURIComponent(id)}?op=${op}` + Object.entries(q).map(([k, v]) => `&${k}=${encodeURIComponent(v ?? "")}`).join("");
const PAD_ICON = '<svg viewBox="0 0 24 24" width="15" height="15" aria-hidden="true"><path d="M6 2.5h8l4.5 4.5v14a.5.5 0 0 1-.5.5H6a.5.5 0 0 1-.5-.5V3A.5.5 0 0 1 6 2.5z" ' +
  'fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"/><path d="M14 2.5V7h4.5M8.5 12h7M8.5 15.5h4" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/>' +
  '<path d="M13.2 20.6l4.6-4.6 1.6 1.6-4.6 4.6H13.2z" fill="currentColor"/></svg>';
const padIcon = () => { const s = el("span", { class: "padicon" }); s.innerHTML = PAD_ICON; return s; };   // a constant, no user text

async function padPost(id, op, text = "", q = {}) {   // the tab's text to the server as text/plain (op, base, place in the query)
  try {
    const r = await fetch(padUrl(id, op, q), { method: "POST", headers: { ...pageHeaders(), "Content-Type": "text/plain; charset=utf-8" }, body: text });
    return await r.json();
  } catch { return { ok: false, error: "AFOS did not answer" }; }
}
function padsApply(list) {   // from every fleet-state poll (night-ui.js loadFS): the records (the buttons) and the files' versions (each shown tab's sync)
  if (typeof S === "undefined" || !S) return;
  const { pads, vers } = Pad.split(list);
  PAD_VERS = vers;
  const redraw = Pad.changed(S.pads, pads);   // a pad came, went or moved (another page, a session): the tab rows anew
  S.pads = pads;
  for (const [id, t] of Object.entries(PADS)) padSync(id, t, pads.some((p) => p.id === id) ? vers[id] : null);
  if (redraw && PADS && typeof render === "function") render();
}
function padSync(id, t, ver) {
  const act = Pad.next(t, ver ? { id, ...ver } : null);
  if (act === "gone") return padGone(id, false);
  if (act === "load" || !ver) return;
  t.missing = ver.missing;
  if (act === "reload") padLoad(id, "outside");
  else if (act === "conflict") padConflict(id, null);
  else padPaint(id);
}
async function padLoad(id, why = "first") {   // the file's text and version into the tab: the first look, an outside save with nothing unsaved here, after a fork
  const t = (PADS[id] ||= padState());
  if (t.loading) return;
  t.loading = true;
  const r = await getJSON(`/api/scratchpad/${encodeURIComponent(id)}`, null);
  t.loading = false;
  if (!r || !r.ok) { if (r && r.error) { t.state = "error"; t.error = r.error; padPaint(id); } return; }
  if (t.dirty && why === "outside") return;   // he typed meanwhile: the next poll sees the conflict
  t.text = Pad.norm(r.text); t.base = r.etag; t.missing = !!r.missing; t.dirty = false; t.conflict = false; t.theirs = null; t.note = null;
  t.state = why === "outside" ? "outside" : "saved";
  if (t.ta && t.ta.value !== t.text) t.ta.value = t.text;
  padPaint(id);
}
function padEdited(id) {   // his keystrokes: unsaved until the save PAD_SAVE_MS after the last one; in a conflict his text waits for his pick
  const t = PADS[id];
  if (!t || !t.ta || t.text == null) return;
  t.dirty = Pad.norm(t.ta.value) !== t.text;
  t.major = null;   // typed since his save: the status says saved alone again
  clearTimeout(t.timer);
  if (!t.dirty) { if (!t.conflict) t.state = "saved"; padPaint(id); return; }   // typed back to the saved text: nothing to save
  if (!t.conflict) { t.state = "dirty"; t.timer = setTimeout(() => padSave(id), PAD_SAVE_MS); }
  padPaint(id);
}
// the tab's text to the file while the file is still the version the tab loaded; a file changed meanwhile is the conflict.
// major (Q-1214-SAVE): his save — Ctrl+S or the Save control — recorded as a major version, dirty or not; an autosave is a minor one
async function padSave(id, major = false) {
  const t = PADS[id];
  if (!t || !t.ta || t.base == null) return;
  if (t.conflict) { if (major) toast("this scratchpad changed on disk while you edited here — Overwrite or Fork first", 5000); return; }
  if (!major && (!t.dirty || t.inflight)) return;
  if (t.inflight) await t.inflight;   // his save waits for the autosave on its way
  const text = t.ta.value, base = t.base;
  t.state = "saving"; padPaint(id);
  t.inflight = padPost(id, major ? "major" : "save", text, { base });
  const r = await t.inflight;
  t.inflight = null;
  if (r.ok) {
    t.text = Pad.norm(text); t.base = r.etag; t.missing = false; t.error = null; PAD_VERS[id] = { etag: r.etag, missing: false };
    t.major = major && r.version && r.version.kind === "major" ? r.version.n : null;
    t.dirty = Pad.norm(t.ta.value) !== t.text; t.state = t.dirty ? "dirty" : "saved";
    if (t.dirty) { clearTimeout(t.timer); t.timer = setTimeout(() => padSave(id), PAD_SAVE_MS); }   // typed on while it saved
  } else if (r.conflict) padConflict(id, r);
  else { t.state = "error"; t.error = r.error || "could not save"; }
  padPaint(id);
}
// Q-1214-CONFLICT (slice 2's way in; the user: "if you type above the user, it must scroll up accordingly so that the cursor of the user
// doesnt scroll away due to your typing and he can type simultaneously with you"): `text` typed into the pad at `pos` — above his
// caret, his caret stays on the same text and the editor scrolls by exactly what grew above it (the scrollHeight difference, so
// wrapped lines count), so his caret stays where it is on screen and his next keys land there; the text is his to save as any edit.
// → {value, selStart, selEnd, above}, or null when the tab is not on the page yet
function padTypeIn(id, pos, text) {
  const t = PADS[id];
  if (!t || !t.ta || t.text == null) return null;
  const ta = t.ta, before = ta.scrollHeight, top = ta.scrollTop;
  const r = Pad.applyInsert(ta.value, { start: ta.selectionStart, end: ta.selectionEnd }, { pos, text });
  ta.value = r.value;
  ta.setSelectionRange(r.selStart, r.selEnd);
  ta.scrollTop = Pad.scrollFor(top, r.above, ta.scrollHeight - before);
  padEdited(id);
  return r;
}
async function padConflict(id, r) {   // both changed: his text stays in the editor, the disk version below it, three ways out
  const t = PADS[id];
  if (!t) return;
  if (!r) { r = await getJSON(`/api/scratchpad/${encodeURIComponent(id)}`, null); if (!r || !r.ok) return; }
  t.conflict = true; t.state = "conflict"; t.theirs = Pad.norm(r.theirs ?? r.text ?? ""); t.theirsTag = r.etag; t.note = null;
  padPaint(id);
}
async function padResolve(id, how) {   // overwrite: his text to the file; fork: his text beside it as a tab of its own, this tab takes the disk version; merge: slice 2's
  const t = PADS[id];
  if (!t || !t.ta) return;
  const text = t.ta.value;
  const r = await padPost(id, how, text);
  if (!r.ok) { t.note = r.error || `${how} failed`; padPaint(id); return; }
  if (how === "overwrite") {
    t.text = Pad.norm(text); t.base = r.etag; t.missing = false; t.dirty = false; t.conflict = false; t.theirs = null; t.note = null; t.state = "saved";
    PAD_VERS[id] = { etag: r.etag, missing: false };
    return padPaint(id);
  }
  if (how === "fork") {
    const rec = padRec(id), place = rec ? rec.place || "chat" : "chat";
    t.conflict = false; t.dirty = false; t.theirs = null; t.note = null; t.text = null; t.base = null;
    if (r.pad && !padRec(r.pad.id)) (S.pads ||= []).push({ ...r.pad, place });
    await padLoad(id, "fork");
    toast(`your text is in ${r.name}, beside the file`, 5000);
    if (r.pad) padShow(r.pad.id, place);
  }
}
async function padClose(id) {   // the × on its button: a pending save first; the record goes, the file stays — a conflict is his to settle first
  const t = PADS[id];
  if (t && t.conflict) return toast("this scratchpad changed on disk while you edited here — Overwrite or Fork first", 5000);
  if (t) { clearTimeout(t.timer); if (t.dirty) await padSave(id); if (t.inflight) await t.inflight; }
  const r = await padPost(id, "close");
  if (!r.ok && r.error !== "no such scratchpad") return toast(r.error || "could not close the scratchpad", 4500);
  padGone(id);
}
function padGone(id, redraw = true) {   // closed here or elsewhere: its button and tab leave every place
  delete PADS[id];
  if (S) S.pads = padRecs().filter((p) => p.id !== id);
  const tab = Pad.tabOf(id);
  if (activeTab === tab) { activeTab = chatFallback(tab); saveTabs(); }   // Home, wherever it is (CFG-1720)
  for (const k of chatwIds()) if (chatwRec(k).active === tab) { const r = chatwRec(k); chatwSet(k, { ...r, active: r.tabs.includes(S.coordinator) ? S.coordinator : r.tabs[0] || null }, false); }
  if (redraw) render();
}
function padOpened(o, place) {   // from opensShow (opens-ui.js): a text file a session opened, taken by this page — its record, its tab in its place
  const rec = padRec(o.key);
  if (!rec) (S.pads ||= []).push({ id: o.key, name: o.name || "scratchpad", place, project: o.project || null, words: o.words || "", path: null, ts: 0 });
  else if ((rec.place || "chat") !== place) { rec.place = place; padPost(o.key, "place", "", { place }); }   // the widget chosen for it closed before this page took it: shown in the chat, its button follows
  padShow(o.key, place);
}
// CFG-1713 (the user: "the chat plus menu has an item alerady, which should bring up an empty scratchpad"; Q-1713-FILE): "+" ›
// Scratchpad — a new, empty file as a scratchpad tab right here, the caret in it: in the project of the session this chat or chat
// widget shows, else (Home, a persona or person chat) in ~/scratchpads — the server picks the folder, the page names none
async function padNew(where = "chat") {
  const place = isChatW(where) ? where : "chat";
  const tab = place === "chat" ? activeTab : chatwRec(place).active;
  const session = Pad.sessionOf(tab, (S.items.projects || []).map((p) => p.name), S.coordinator);
  let r;
  try { r = await api("/api/scratchpads", { op: "new", place, session }); } catch { r = { ok: false, error: "AFOS did not answer" }; }
  if (!r || !r.ok) return toast((r && r.error) || "could not make a scratchpad", 4500);
  if (!padRec(r.id)) (S.pads ||= []).push({ id: r.id, name: r.name, place: r.place, project: r.project, words: "", path: r.path, ts: 0, keep: false, made: true });
  padShow(r.id, r.place);
  const t = (PADS[r.id] ||= padState());
  requestAnimationFrame(() => t.ta && t.ta.focus());
}
// "renamed when you give it a title" (Q-1713-FILE): a made pad's name in its head is a click away from a title box; Enter renames
// the file in its folder (the server's slug, never over another file), Escape keeps the name
function padTitleStart(id) {
  const t = PADS[id], rec = padRec(id);
  if (!t || !rec) return;
  t.naming = true;
  t.ti = el("input", { class: "pad-title", value: Pad.stem(rec.name), placeholder: "a title — the file takes its name", spellcheck: "false", "aria-label": "the scratchpad's title",
    onkeydown: (e) => {
      if (e.key === "Escape") { e.preventDefault(); padTitleEnd(id); }
      else if (e.key === "Enter") { e.preventDefault(); padRename(id, t.ti.value); }
    } });
  render();
  requestAnimationFrame(() => { t.ti && t.ti.focus(); t.ti && t.ti.select(); });
}
function padTitleEnd(id) {
  const t = PADS[id];
  if (!t) return;
  t.naming = false; t.ti = null;
  render();
  requestAnimationFrame(() => t.ta && t.ta.focus());
}
async function padRename(id, title) {
  if (!String(title || "").trim()) return padTitleEnd(id);
  const r = await padPost(id, "rename", String(title));
  if (!r.ok) return toast(r.error || "could not rename the scratchpad", 4500);
  const rec = padRec(id);
  if (rec) { rec.name = r.name; rec.path = r.path; }
  padTitleEnd(id);
}
function padShow(id, place = (padRec(id) || {}).place || "chat") {   // its tab in its place — the chat, or the chat widget — as a document's (office-ui.js officeShow)
  if (isChatW(place) && chatwIds().includes(place)) chatwShow(place, Pad.tabOf(id), false); else openTab(Pad.tabOf(id));
}
function padButtons(place = "chat") {   // one per scratchpad of that place, in the tab row beside the documents' buttons: the file's name, × closes it
  const on = (id) => (place === "chat" ? activeTab === Pad.tabOf(id) : chatwRec(place).active === Pad.tabOf(id));
  return padRecs().filter((p) => (p.place || "chat") === place).map((p) => el("div", { class: "tab pad-tab" + (on(p.id) ? " on" : ""), "data-pad": p.id,
    title: Pad.title(p), onclick: () => padShow(p.id, place) },
    padIcon(), el("span", { class: "tname", text: p.name }),
    el("button", { class: "x", text: "×", title: "close the scratchpad — the file stays as it is", onclick: (e) => { e.stopPropagation(); padClose(p.id); } })));
}
function padChat(tabbar) {   // the chat's body while a scratchpad is its tab (app.js BUILD.chat)
  return el("div", { class: "chat pad", style: { display: "flex", flexDirection: "column", height: "100%" } }, tabbar, padBody(activeTab, "chat"));
}
function padBody(tab, place) {   // the editor: the file's name, its opener and its state above; the text; in a conflict the disk version below with the three ways out
  const id = Pad.keyOf(tab), rec = padRec(id), t = (PADS[id] ||= padState()), name = rec ? rec.name : "scratchpad";
  if (!t.ta) {   // the same textarea across redraws: his caret and selection stay (as app.js keptInput keeps the input boxes)
    t.ta = el("textarea", { class: "pad-editor", spellcheck: "false", "aria-label": `${name} — a scratchpad` });
    t.ta.addEventListener("input", () => padEdited(id));
    t.ta.addEventListener("keydown", (e) => { if (Pad.isSaveKey(e)) { e.preventDefault(); padSave(id, true); } });   // Ctrl+S: his save, a major version
    t.ta.addEventListener("blur", () => { if (t.dirty && !t.conflict) { clearTimeout(t.timer); padSave(id); } });
  }
  if (t.base == null) padLoad(id);
  const body = el("div", { class: "pad-body" + (t.conflict ? " conflict" : ""), "data-pad": id, "data-place": place },
    el("div", { class: "pad-head" },
      t.naming && t.ti ? t.ti
        : rec && rec.made ? el("button", { class: "pad-name pad-rename", text: name, title: "give it a title — the file is renamed in its folder\n" + Pad.title(rec), onclick: () => padTitleStart(id) })
        : el("span", { class: "pad-name", text: name, title: rec ? Pad.title(rec) : "" }),
      el("span", { class: "pad-who", text: rec && rec.made ? (rec.project ? `new in ${rec.project}` : "new in ~/scratchpads")
        : rec && rec.project ? `opened by ${rec.project}${rec.words ? ` — “${rec.words}”` : ""}` : "" }),
      el("span", { class: "pad-status", "data-state": t.state, text: Pad.status(t) }),
      el("button", { class: "mini pad-save", text: "Save", title: "save a version (Ctrl+S) — your saves are major versions; the autosaves are minor ones until your next save",
        onclick: () => padSave(id, true) })),
    t.ta,
    el("div", { class: "pad-conflict", hidden: !t.conflict },
      el("div", { class: "pad-cline" },
        el("span", { text: `${name} changed on disk while you edited here — your text stays above, the disk version is below. Merge, keep both as two files, or let yours win:` }),
        el("button", { class: "soft pad-merge", text: "Merge", title: "the opening session's LLM merges both — CFG-1214 slice 2; for now it says so", onclick: () => padResolve(id, "merge") }),
        el("button", { class: "soft pad-fork", text: "Fork", title: "your text as a new file beside this one (<name>.fork-<n>), a scratchpad of its own; this tab takes the disk version", onclick: () => padResolve(id, "fork") }),
        el("button", { class: "soft pad-overwrite", text: "Overwrite", title: "the file gets your text; the disk version is gone", onclick: () => padResolve(id, "overwrite") })),
      el("div", { class: "pad-note", hidden: !t.note, text: t.note || "" }),
      el("textarea", { class: "pad-theirs", readonly: true, spellcheck: "false", "aria-label": `${name} — the version on disk` })));
  const th = body.querySelector(".pad-theirs");
  if (t.theirs != null) th.value = t.theirs;
  return body;
}
function padPaint(id) {   // the tab's state into what is on the page: the status line, the conflict block, the disk version
  const t = PADS[id];
  if (!t) return;
  for (const b of document.querySelectorAll(`.pad-body[data-pad='${id}']`)) {
    const st = b.querySelector(".pad-status");
    if (st) { st.textContent = Pad.status(t); st.dataset.state = t.state; }
    const c = b.querySelector(".pad-conflict");
    if (c) c.hidden = !t.conflict;
    b.classList.toggle("conflict", !!t.conflict);
    const th = b.querySelector(".pad-theirs");
    if (th && th.value !== (t.theirs || "")) th.value = t.theirs || "";
    const n = b.querySelector(".pad-note");
    if (n) { n.textContent = t.note || ""; n.hidden = !t.note; }
  }
}
addEventListener("pagehide", () => {   // AFOS reloads or closes: nothing he typed is lost — the unsaved text goes out as the save would (a conflict waits for his pick)
  for (const [id, t] of Object.entries(PADS)) {
    if (!t.dirty || t.conflict || !t.ta || t.base == null) continue;
    try { navigator.sendBeacon(padUrl(id, "save", { base: t.base }), new Blob([t.ta.value], { type: "text/plain" })); } catch { /* no beacon */ }
  }
});
