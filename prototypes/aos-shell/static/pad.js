"use strict";
// Scratchpads (CFG-1214, UN-087) — the pure half; static/pad-ui.js acts, aos/scratchpad.py is the server's. The user, 2026-12-03:
// "it becomes a scratchpad feature, a chat tab on the same level as session chat, person chat, mixed chat should be scratchpad tabs
// named like the markdown or txt or whatever text file is their persistence layer, but live". A text file a session opens is a tab
// "pad:<id>" in the chat area — its button in the tab row of its place (the chat or the session's chat widget), like a docked
// document's — whose text is the file's: his edits go to the file, a save made outside comes back to the tab (Q-087-NOTEPAD "Sync
// yes"), and when both changed nothing is overwritten silently: a conflict with merge / fork / overwrite.
// Loaded as a classic script (global `Pad`) and required by node for tests/pad.test.mjs.
const Pad = (() => {
  const PREFIX = "pad:";
  const CHAT = "chat";
  const isTab = (t) => typeof t === "string" && /^pad:[0-9A-Za-z_-]{1,40}$/.test(t);
  const keyOf = (t) => (isTab(t) ? t.slice(PREFIX.length) : null);
  const tabOf = (id) => PREFIX + id;
  // what a textarea holds: LF only — a Windows file's text compares equal to the box's (the server keeps the file's own ending)
  const norm = (s) => String(s ?? "").replace(/\r\n?/g, "\n");
  // a poll's version (rec.etag, the file now) against the tab: base — the version it loaded or saved; dirty — unsaved edits here
  //   "gone": the pad was closed elsewhere — the tab goes; "load": the tab has nothing yet; "same": nothing to do;
  //   "reload": the file changed outside and nothing is unsaved here — the tab takes the disk text;
  //   "conflict": both changed — keep both, ask (once: a conflict already shown stays shown)
  function next(tab, rec) {
    if (!rec) return "gone";
    if (!tab || tab.base == null) return "load";
    if (rec.etag == null || rec.etag === tab.base || tab.conflict) return "same";
    return tab.dirty ? "conflict" : "reload";
  }
  const label = (rec) => (rec && rec.name ? `scratchpad ${rec.name}` : "scratchpad");
  // the button's tooltip: the file, where it lives, who opened it (slice 2's LLM is that session's) and with what words
  function title(rec) {
    const who = rec.made ? (rec.project ? `a new scratchpad in the ${rec.project} project` : "a new scratchpad")
      : rec.project ? `opened by the ${rec.project} session` : "opened by a shell";
    return `${rec.name}\n${rec.path || ""}\n${who}${rec.words ? ` — “${rec.words}”` : ""}`;
  }
  const STATUS = { saved: "saved", dirty: "unsaved — saving shortly", saving: "saving …", outside: "updated from disk",
    conflict: "changed on disk while you edited here", loading: "loading …" };
  // Q-1214-SAVE: after his save (Ctrl+S, Save) the status names the major version; an autosave (a minor version) says saved alone
  function status(t) {
    if (!t) return STATUS.loading;
    if (t.state === "error") return t.error || "could not save";
    if (t.missing && t.state !== "conflict") return "the file is gone from disk — your next edit writes it again";
    if (t.state === "saved" && Number.isInteger(t.major) && t.major > 0) return `saved — version ${t.major}`;
    return STATUS[t.state] || STATUS.loading;
  }
  // his save: Ctrl+S (⌘S on a Mac) in the editor — a major version (Q-1214-SAVE); nothing else is
  const isSaveKey = (e) => !!e && !!(e.ctrlKey || e.metaKey) && !e.altKey && String(e.key || "").toLowerCase() === "s";
  // Q-1214-CONFLICT, the user: "you should type into it not edit it in background. if you type above the user, it must scroll up
  // accordingly so that the cursor of the user doesnt scroll away due to your typing and he can type simultaneously with you" —
  // text typed into the pad (slice 2: the session's words) at `pos`: the new value and his selection — moved by the text's length
  // when it landed at or above his caret, so his caret stays on the same text; `above` says so (the view then scrolls by what grew,
  // scrollFor). Inside a selection only its end moves; below it nothing of his moves
  function applyInsert(value, sel, ins) {
    const v = String(value ?? ""), text = String((ins && ins.text) ?? ""), pos = Math.max(0, Math.min(v.length, Number((ins && ins.pos) || 0) | 0));
    const start = Math.max(0, Number((sel && sel.start) || 0) | 0), end = Math.max(start, Number((sel && sel.end) ?? start) | 0);
    const shift = (p) => (pos <= p ? p + text.length : p);
    return { value: v.slice(0, pos) + text + v.slice(pos), selStart: shift(start), selEnd: shift(end), above: pos <= start };
  }
  // the editor's scrollTop after an insertion: moved down by what grew above his caret (the textarea's scrollHeight difference, so
  // wrapped lines count right), so his caret stays where it is on screen
  const scrollFor = (scrollTop, above, grow) => Math.max(0, (Number(scrollTop) || 0) + (above ? Math.max(0, Number(grow) || 0) : 0));
  // the fleet-state list: the records (for the buttons — without the versions, which move with every save) and the versions by id
  function split(list) {
    const pads = [], vers = {};
    for (const r of Array.isArray(list) ? list : []) {
      if (!r || typeof r.id !== "string") continue;
      const { etag = null, missing = false, ...rec } = r;
      pads.push(rec);
      vers[r.id] = { etag, missing: !!missing };
    }
    return { pads, vers };
  }
  const sig = (list) => JSON.stringify((Array.isArray(list) ? list : []).map((r) => [r.id, r.name, r.place]));
  const changed = (a, b) => sig(a) !== sig(b);   // the buttons: a pad came, went, moved or was renamed
  // the server's place while it is a chat widget on the desk now, else the chat
  const placeOn = (place, chatws) => (typeof place === "string" && Array.isArray(chatws) && chatws.includes(place) ? place : CHAT);
  // CFG-1713 (Q-1713-FILE: "if opened by or fromwithin a session then in the sesions project, else" ~/scratchpads): the session a
  // "+" belongs to — the tab its chat or chat widget shows, when that is a project's session and not the coordinator (Home); else null
  const sessionOf = (tab, projects, coordinator) =>
    (typeof tab === "string" && tab !== coordinator && Array.isArray(projects) && projects.includes(tab) ? tab : null);
  // the title box's first text: a made pad's file name without .md, empty while it is still the dated name
  const stem = (name) => { const s = String(name || "").replace(/\.md$/i, ""); return /^\d{4}-\d{2}-\d{2}-\d{4}(-\d+)?$/.test(s) ? "" : s; };
  return { PREFIX, CHAT, isTab, keyOf, tabOf, norm, next, label, title, status, isSaveKey, applyInsert, scrollFor, split, changed, placeOn, sessionOf, stem };
})();
if (typeof module !== "undefined") module.exports = Pad;
