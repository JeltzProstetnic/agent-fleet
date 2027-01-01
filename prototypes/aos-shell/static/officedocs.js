"use strict";
// The embedded office's tab (CFG-1507 C3; design docs/design/cfg1507-collabora-in-afos.md §2 "Page"; the owner 2026-12-13 "lets use
// collabora instead …", 2026-12-24 "i'd anyways prefer an embedded libreoffice", Q-1507-GO "Build it now", Q-1507-RETIRE "Yes to
// both": AFOS never opens his desktop LibreOffice for a document any more) — the pure half; static/officedocs-ui.js draws it,
// aos/officedocs.py and aos/wopi.py are the server's. A document opened in Collabora Online (CODE, on the Z8 behind /office/) is a
// tab "office:<id>" of the presentation widget (static/roles.js), its editor an iframe that this page loads by the form post the
// SDK expects (access_token + access_token_ttl to the editor's address; the token never in a URL). Security (review 2026-12-31,
// C3 design note "sandbox without allow-same-origin, or its own origin"): the editor is served from AFOS's OFFICE LISTENER
// (server.make_office, http://127.0.0.1:8435 — /office/ and nothing else), so the iframe runs in an origin of its own, never the
// page's: a compromised editor's scripts cannot read this page, and calling :8431's /api as the page is impossible (a foreign
// origin to it — CORS lets it read nothing, every origin check refuses it). Its own origin was chosen over an opaque (sandboxed)
// one because the editor's own XHR, clipboard and storage need a real origin to work; the frame is sandboxed all the same, with
// allow-same-origin for that origin and never top navigation. Its messages (the WOPI postMessage API) are taken only from one of
// our frames' windows, from that configured office origin, in the editor→host vocabulary. No DOM; loaded as a classic script
// (global `OfficeDocs`) and required by node for tests/officedocs.test.mjs.
const OfficeDocs = (() => {
  const PREFIX = "office:";
  const EXT = [".docx", ".xlsx", ".pptx", ".odt", ".ods", ".odp", ".odg", ".doc", ".xls", ".ppt", ".rtf", ".csv"];   // aos/office.py OFFICE_EXT
  const isOffice = (name) => typeof name === "string" && EXT.some((e) => name.toLowerCase().endsWith(e));
  const LEGACY = /^office:lo-\d+$/;   // the desktop dock's tabs (static/dock.js Dock.isDoc, retired for documents): not ours
  const isTab = (t) => typeof t === "string" && /^office:[0-9A-Za-z_-]{1,40}$/.test(t) && !LEGACY.test(t);
  const tabOf = (id) => PREFIX + id;
  const keyOf = (t) => (isTab(t) ? t.slice(PREFIX.length) : null);
  // the iframe: scripts, its own (office listener's) origin — storage, XHR, clipboard — its forms (uploads), popups that leave the
  // sandbox (a hyperlink, Help), dialogs, downloads (Download as); never top navigation (a frame-buster cannot move AFOS away)
  const SANDBOX = "allow-scripts allow-same-origin allow-forms allow-popups allow-popups-to-escape-sandbox allow-modals allow-downloads";
  const ALLOW = "clipboard-read; clipboard-write; fullscreen";   // for the frame's own origin
  const frameName = (id) => "odoc-" + id;
  // the office listener's origin as the page reaches it (S.office.origin): a bare http(s) origin, else null — no frame without one
  function originOk(o) {
    if (typeof o !== "string" || !/^https?:\/\/[^/?#\s]+$/.test(o)) return null;
    try { return new URL(o).origin === o ? o : null; } catch { return null; }
  }
  // the editor → host messages this page acts on or tolerates (SDK postmessage_api); a host → editor verb or anything else is dropped
  const FROM_EDITOR = new Set(["App_LoadingStatus", "Doc_ModifiedStatus", "Action_Save_Resp", "Action_Load_Resp", "UI_Close", "UI_Save",
    "Close_Session", "Session_Closed", "App_TokenExpiring", "App_TokenExpired", "Views_List", "Get_Views_Resp", "View_Added", "View_Removed",
    "User_Idle", "User_Active", "Clicked_Button", "Download_As", "Iframe_Height", "Action_Copy_Resp", "Get_Export_Formats_Resp",
    "Get_User_State_Resp", "FollowUser_Changed", "Inserted_Comment", "App_VersionRestore", "UI_SaveAs", "UI_InsertGraphic", "UI_Hyperlink", "UI_Paste"]);
  // the SDK's form post: the editor's address on the office listener (origin + the server's page-relative path under /office/), the
  // token and its expiry as fields, the frame as target; null without an origin, an editor address or a token
  function form(doc, origin) {
    const o = originOk(origin);
    if (!o || !doc || typeof doc.editor !== "string" || !doc.editor.startsWith("/office/") || typeof doc.token !== "string" || !doc.token) return null;
    return { action: o + doc.editor, target: frameName(doc.id), fields: { access_token: doc.token, access_token_ttl: String(doc.ttl ?? "") } };
  }
  // a message event → {id, msg} when it comes from one of our frames' windows (windows: id → contentWindow), from the office
  // origin, as JSON (or an object) whose MessageId is the editor's vocabulary; anything else null
  function accept(ev, windows, origin) {
    if (!ev || !originOk(origin) || ev.origin !== origin || !ev.source || !windows) return null;
    let id = null;
    for (const [k, w] of windows instanceof Map ? windows : Object.entries(windows)) if (w === ev.source) { id = k; break; }
    if (id === null) return null;
    let msg = ev.data;
    if (typeof msg === "string") { try { msg = JSON.parse(msg); } catch { return null; } }
    if (!msg || typeof msg !== "object" || !FROM_EDITOR.has(msg.MessageId)) return null;
    return { id, msg: { MessageId: msg.MessageId, Values: msg.Values && typeof msg.Values === "object" ? msg.Values : {} } };
  }
  const envelope = (MessageId, Values = {}) => JSON.stringify({ MessageId, SendTime: Date.now(), Values });
  const hostReady = () => envelope("Host_PostmessageReady");
  // the tab's ×: the editor saves what changed and closes its session before the record goes
  const saveClose = () => [envelope("Action_Save", { DontTerminateEdit: true, DontSaveIfUnmodified: true, Notify: true }), envelope("Action_Close")];
  const state = () => ({ status: "loading", modified: false });
  // the editor's messages → the tab's state and what to answer: "ready" (Host_PostmessageReady at Frame_Ready), "renew" (a fresh token)
  function next(s, msg) {
    const v = msg.Values || {}, same = { state: s, reply: null };
    if (msg.MessageId === "App_LoadingStatus") {
      if (v.Status === "Frame_Ready") return { state: { ...s, status: "frame" }, reply: "ready" };
      if (v.Status === "Document_Loaded") return { state: { ...s, status: "loaded" }, reply: null };
      if (v.Status === "Failed") return { state: { ...s, status: "failed" }, reply: null };
      return same;
    }
    if (msg.MessageId === "Doc_ModifiedStatus") return { state: { ...s, modified: v.Modified === true || v.Modified === "true" }, reply: null };
    if (msg.MessageId === "Action_Save_Resp") return { state: { ...s, modified: v.success === false ? s.modified : false }, reply: null };
    if (msg.MessageId === "UI_Close" || msg.MessageId === "Close_Session" || msg.MessageId === "Session_Closed") return { state: { ...s, status: "closed" }, reply: null };
    if (msg.MessageId === "App_TokenExpired") return { state: { ...s, status: "expired" }, reply: null };
    // App_TokenExpiring: one more token from the server (op renew), into the running editor by Reset_Access_Token — posted to the
    // office listener's concrete origin only, never "*" (C3 review finding 2); should that fail, App_TokenExpired says so (status)
    if (msg.MessageId === "App_TokenExpiring") return { state: s, reply: "renew" };
    return same;
  }
  // the host → editor message carrying a fresh token into the running editor (no reload, nothing of his edits lost)
  const resetToken = (token, ttl) => envelope("Reset_Access_Token", { token, token_ttl: String(ttl ?? "") });
  // what the slot says over the frame: while it loads, and when it could not
  function status(s, name) {
    const n = name || "the document";
    if (!s || s.status === "loading" || s.status === "frame") return `Opening ${n} in the embedded office …`;
    if (s.status === "failed") return `The embedded office could not load ${n}`;
    if (s.status === "expired") return `The session for ${n} expired — close the tab and open it again`;
    if (s.status === "closed") return `${n} was closed in the editor`;
    return "";
  }
  // CFG-1753 (the user 2026-12-24: "always do it in the background except if told explicitly sth like open xy for me"): only an open
  // he asked for (open-file.sh --ordered, its words) is shown in front; a session's own open is a tab in the background
  const front = (o) => !!o && typeof o.words === "string" && o.words.trim() !== "";
  // Q-1507-RETIRE: with the office unconfigured or down — or a document it may not take — nothing falls back to the desktop
  // LibreOffice: one line in the presentation widget says so
  const offline = (v) => v === 503 || (typeof v === "string" && /embedded office/.test(v) && /(not reachable|configured)/.test(v));
  function notice(error, name) {
    if (error && !offline(error)) return `Embedded office could not open ${name || "the document"}: ${error}`;
    return `Embedded office not running — ${name ? name + " was not opened" : "nothing opened"}${error ? ": " + error : ""}`;
  }
  const KINDS = [["writer", "Writer"], ["calc", "Calc"], ["impress", "Impress"], ["draw", "Draw"]];
  const kindOf = (k) => (KINDS.some(([x]) => x === k) ? k : "writer");   // the taskbar's soffice.exe itself ("start"): a Writer document
  const kindLabel = (k) => (KINDS.find(([x]) => x === kindOf(k)) || KINDS[0])[1];
  const label = (rec) => (rec && rec.name ? `document ${rec.name}` : "document");   // his view's name of the tab (CFG-1441 B3)
  const stem = (name) => String(name || "").replace(/\.[^.]+$/, "");
  function title(rec) {   // the button's tooltip
    if (!rec) return "document";
    return rec.name + (rec.project ? ` — ${rec.project}` : "") + (rec.remote ? " · from the PC" : "") + (rec.pending ? " · a save is waiting for the PC" : "")
      + (rec.write === false ? " · read-only" : "");
  }
  return { PREFIX, EXT, isOffice, isTab, tabOf, keyOf, SANDBOX, ALLOW, frameName, originOk, form, accept, hostReady, saveClose, resetToken, state, next, status, front,
    notice, offline, KINDS, kindOf, kindLabel, label, stem, title };
})();
if (typeof module !== "undefined") module.exports = OfficeDocs;
