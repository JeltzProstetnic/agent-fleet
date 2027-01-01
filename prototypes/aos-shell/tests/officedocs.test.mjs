// The embedded office's tab on the page (static/officedocs.js, CFG-1507 C3; the owner 2026-12-13 "lets use collabora instead …",
// Q-1507-GO "Build it now", Q-1507-RETIRE "Yes to both"): the pure half — the tab kind, the editor iframe's sandbox and form post,
// the postMessage gate (the frame's window and origin, the WOPI vocabulary only), the editor's state from its messages, where a
// session's open lands (CFG-1753), the one-line notice while the office is not running.
// node --test prototypes/aos-shell/tests/officedocs.test.mjs (tests/test_officedocs_js.py runs it inside pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const O = createRequire(import.meta.url)("../static/officedocs.js");
const DOC = { id: "a1b2c3d4e5f60718", name: "Angebot Müller.docx", place: "chatw-2", project: "cfg-agent-fleet", write: true, remote: false, pending: false,
  token: "tok-secret", ttl: 1767225600000, wopisrc: "http://127.0.0.1:8434/wopi/files/a1b2c3d4e5f60718",
  editor: "/office/browser/abc1234/cool.html?WOPISrc=http%3A%2F%2F127.0.0.1%3A8434%2Fwopi%2Ffiles%2Fa1b2c3d4e5f60718" };

test("the tab kind: office:<id> of the embedded office, never the desktop dock's office:lo-N", () => {
  assert.equal(O.tabOf("a1b2c3d4e5f60718"), "office:a1b2c3d4e5f60718");
  assert.ok(O.isTab("office:a1b2c3d4e5f60718") && O.isTab("office:x_Y-9"));
  assert.ok(!O.isTab("office:lo-1") && !O.isTab("office:lo-12345"), "the legacy dock's tabs are Dock.isDoc's");
  for (const bad of ["office:", "pad:x", "web:dock", "alpha", null, 7, "office:" + "x".repeat(41), "office:a b"]) assert.ok(!O.isTab(bad), String(bad));
  assert.equal(O.keyOf("office:a1b2c3d4e5f60718"), "a1b2c3d4e5f60718");
  assert.equal(O.keyOf("office:lo-1"), null);
  assert.equal(O.keyOf("alpha"), null);
});

const OFFICE = "http://127.0.0.1:8435";   // the office listener's origin as the page reaches it (S.office.origin)

test("the iframe runs in the office listener's origin, never the page's: sandboxed, no top navigation", () => {
  const toks = O.SANDBOX.split(" ");
  for (const t of ["allow-scripts", "allow-same-origin", "allow-forms", "allow-popups", "allow-popups-to-escape-sandbox", "allow-modals", "allow-downloads"]) assert.ok(toks.includes(t), t);
  assert.ok(!toks.some((t) => t.startsWith("allow-top-navigation")), "a compromised editor cannot move AFOS away");
  assert.match(O.ALLOW, /clipboard-write/);
  assert.equal(O.frameName(DOC.id), "odoc-a1b2c3d4e5f60718");
  assert.equal(O.originOk(OFFICE), OFFICE);
  for (const bad of ["http://127.0.0.1:8435/", "http://127.0.0.1:8435/office", "javascript:x", "127.0.0.1:8435", "", null, "http://a b"]) assert.equal(O.originOk(bad), null, String(bad));
});

test("the editor is loaded by the form post the SDK expects: the office origin + the relay path, the token in the body, never in the address", () => {
  const f = O.form(DOC, OFFICE);
  assert.equal(f.action, OFFICE + DOC.editor);
  assert.equal(f.target, "odoc-a1b2c3d4e5f60718");
  assert.deepEqual(f.fields, { access_token: "tok-secret", access_token_ttl: "1767225600000" });
  assert.ok(!f.action.includes("tok-secret"));
  assert.equal(O.form({ ...DOC, editor: null }, OFFICE), null, "no editor address: nothing to post");
  assert.equal(O.form({ ...DOC, editor: "http://127.0.0.1:8431/office/x" }, OFFICE), null, "an absolute address from the server is not taken: the relay path only");
  assert.equal(O.form({ ...DOC, token: "" }, OFFICE), null);
  assert.equal(O.form(DOC, null), null, "no office origin known: no frame");
  assert.equal(O.form(DOC, "http://127.0.0.1:8431/"), null);
});

test("a message is taken only from one of our frames' windows, from the office origin, in the WOPI vocabulary", () => {
  const w1 = {}, w2 = {}, stranger = {};
  const windows = new Map([["doc1", w1], ["doc2", w2]]);
  const msg = (MessageId, Values = {}) => JSON.stringify({ MessageId, SendTime: 1, Values });
  assert.deepEqual(O.accept({ origin: OFFICE, source: w2, data: msg("Doc_ModifiedStatus", { Modified: true }) }, windows, OFFICE),
    { id: "doc2", msg: { MessageId: "Doc_ModifiedStatus", Values: { Modified: true } } });
  assert.equal(O.accept({ origin: OFFICE, source: stranger, data: msg("Doc_ModifiedStatus") }, windows, OFFICE), null, "not one of our frames");
  assert.equal(O.accept({ origin: "http://127.0.0.1:8431", source: w1, data: msg("Doc_ModifiedStatus") }, windows, OFFICE), null, "the page's own origin is not the frame's");
  assert.equal(O.accept({ origin: "null", source: w1, data: msg("Doc_ModifiedStatus") }, windows, OFFICE), null, "an opaque origin is not the office's");
  assert.equal(O.accept({ origin: "https://evil.example", source: w1, data: msg("Doc_ModifiedStatus") }, windows, OFFICE), null);
  assert.equal(O.accept({ origin: OFFICE, source: w1, data: msg("Action_Paste", { Data: "x" }) }, windows, OFFICE), null, "a host→editor verb, not the editor's vocabulary");
  assert.equal(O.accept({ origin: OFFICE, source: w1, data: msg("Run_Anything") }, windows, OFFICE), null);
  assert.equal(O.accept({ origin: OFFICE, source: w1, data: "not json" }, windows, OFFICE), null);
  assert.equal(O.accept({ origin: OFFICE, source: w1, data: { MessageId: "UI_Close" } }, windows, OFFICE)?.msg.MessageId, "UI_Close", "an object body is fine too");
  assert.equal(O.accept(null, windows, OFFICE), null);
  assert.equal(O.accept({ origin: OFFICE, source: w1, data: msg("UI_Close") }, windows, null), null, "no office origin known: nothing is taken");
  assert.equal(O.accept({ origin: OFFICE, source: w1, data: msg("UI_Close") }, windows, undefined), null);
});

test("the host's own messages: Host_PostmessageReady, Action_Save then Action_Close on the tab's ×", () => {
  const ready = JSON.parse(O.hostReady());
  assert.equal(ready.MessageId, "Host_PostmessageReady");
  assert.ok(Number.isFinite(ready.SendTime) && typeof ready.Values === "object");
  const [save, close] = O.saveClose().map((s) => JSON.parse(s));
  assert.equal(save.MessageId, "Action_Save");
  assert.deepEqual(save.Values, { DontTerminateEdit: true, DontSaveIfUnmodified: true, Notify: true });
  assert.equal(close.MessageId, "Action_Close");
  const reset = JSON.parse(O.resetToken("tok-1", 1767225600000));
  assert.equal(reset.MessageId, "Reset_Access_Token", "the SDK's verb for a fresh token in the running editor (no reload)");
  assert.deepEqual(reset.Values, { token: "tok-1", token_ttl: "1767225600000" });
});

test("the editor's state from its messages: loading → frame ready (answered) → loaded; modified dots the tab; closed, failed, expired", () => {
  let s = O.state();
  assert.deepEqual(s, { status: "loading", modified: false });
  let r = O.next(s, { MessageId: "App_LoadingStatus", Values: { Status: "Frame_Ready" } });
  assert.equal(r.state.status, "frame");
  assert.equal(r.reply, "ready", "Host_PostmessageReady goes back at Frame_Ready");
  r = O.next(r.state, { MessageId: "App_LoadingStatus", Values: { Status: "Document_Loaded" } });
  assert.deepEqual(r, { state: { status: "loaded", modified: false }, reply: null });
  r = O.next(r.state, { MessageId: "Doc_ModifiedStatus", Values: { Modified: true } });
  assert.deepEqual(r.state, { status: "loaded", modified: true });
  r = O.next(r.state, { MessageId: "Doc_ModifiedStatus", Values: { Modified: "false" } });
  assert.equal(r.state.modified, false);
  assert.equal(O.next(r.state, { MessageId: "Action_Save_Resp", Values: { success: true } }).state.modified, false);
  assert.equal(O.next(r.state, { MessageId: "App_LoadingStatus", Values: { Status: "Failed" } }).state.status, "failed");
  assert.equal(O.next(r.state, { MessageId: "UI_Close" }).state.status, "closed");
  assert.equal(O.next(r.state, { MessageId: "Session_Closed", Values: { Reason: "x" } }).state.status, "closed");
  assert.equal(O.next(r.state, { MessageId: "App_TokenExpired" }).state.status, "expired");
  assert.deepEqual(O.next(r.state, { MessageId: "App_TokenExpiring", Values: { Timeout: 900 } }), { state: r.state, reply: "renew" },
    "a token about to expire is renewed (C3 review finding 2): the page asks the server for one more, the frame gets it by Reset_Access_Token");
  assert.deepEqual(O.next(r.state, { MessageId: "User_Idle" }), { state: r.state, reply: null }, "anything else changes nothing");
});

test("which recent documents are office documents (aos/office.py's extensions): the Documents widget routes those here, a PDF as before", () => {
  for (const n of ["Angebot.docx", "PLAN.ODG", "x.xlsx", "deck.pptx", "old.doc", "data.csv", "notes.rtf"]) assert.ok(O.isOffice(n), n);
  for (const n of ["Rechnung.pdf", "a.png", "notes.md", "", null, "docx"]) assert.ok(!O.isOffice(n), String(n));
});

test("what the slot says while the editor loads, and when it could not", () => {
  assert.equal(O.status({ status: "loading", modified: false }, "Angebot.docx"), "Opening Angebot.docx in the embedded office …");
  assert.equal(O.status({ status: "frame", modified: false }, "Angebot.docx"), "Opening Angebot.docx in the embedded office …");
  assert.equal(O.status({ status: "loaded", modified: false }, "Angebot.docx"), "");
  assert.equal(O.status({ status: "failed", modified: false }, "Angebot.docx"), "The embedded office could not load Angebot.docx");
  assert.equal(O.status({ status: "expired", modified: false }, "Angebot.docx"), "The session for Angebot.docx expired — close the tab and open it again");
  assert.equal(O.status({ status: "closed", modified: false }, "Angebot.docx"), "Angebot.docx was closed in the editor");
});

test("CFG-1753: a session's open is shown in front only when he asked for it (its words); the rest arrive as a tab in the background", () => {
  assert.equal(O.front({ kind: "office", key: "a1", words: "open the offer for me" }), true);
  assert.equal(O.front({ kind: "office", key: "a1", words: "" }), false);
  assert.equal(O.front({ kind: "office", key: "a1" }), false);
  assert.equal(O.front(null), false);
});

test("the one-line notice while the embedded office is not running (Q-1507-RETIRE: never the desktop LibreOffice)", () => {
  assert.equal(O.notice("the embedded office (Collabora Online) is not reachable", "Angebot.docx"),
    "Embedded office not running — Angebot.docx was not opened: the embedded office (Collabora Online) is not reachable");
  assert.equal(O.notice("no embedded office is configured (AOS_OFFICE_URL)", null),
    "Embedded office not running — nothing opened: no embedded office is configured (AOS_OFFICE_URL)");
  assert.equal(O.notice("", "x.docx"), "Embedded office not running — x.docx was not opened");
  assert.ok(O.offline(503) && O.offline("the embedded office (Collabora Online) is not reachable") && O.offline("no embedded office is configured (AOS_OFFICE_URL)"));
  assert.ok(!O.offline(400) && !O.offline("a document of that name is already there"));
  // the office up but the document refused (outside the roots, no editor for its kind): the line says why — still nothing on the PC
  assert.equal(O.notice("not a file AFOS may open: it lies outside the project checkouts and the AFOS folders", "x.docx"),
    "Embedded office could not open x.docx: not a file AFOS may open: it lies outside the project checkouts and the AFOS folders");
});

test("the kinds of a new document; the taskbar's soffice.exe itself (start) is a Writer document", () => {
  assert.deepEqual(O.KINDS.map(([k]) => k), ["writer", "calc", "impress", "draw"]);
  assert.equal(O.kindOf("calc"), "calc");
  assert.equal(O.kindOf("start"), "writer");
  assert.equal(O.kindOf(undefined), "writer");
  assert.equal(O.kindLabel("impress"), "Impress");
});

test("the button and its tooltip: the name, the project, from the PC, a save waiting for the PC, read-only", () => {
  assert.equal(O.label(DOC), "document Angebot Müller.docx");
  assert.equal(O.label(null), "document");
  assert.equal(O.stem("Angebot Müller.docx"), "Angebot Müller");
  assert.equal(O.stem("README"), "README");
  assert.equal(O.title(DOC), "Angebot Müller.docx — cfg-agent-fleet");
  assert.equal(O.title({ ...DOC, project: null, remote: true, pending: true }), "Angebot Müller.docx · from the PC · a save is waiting for the PC");
  assert.equal(O.title({ ...DOC, write: false }), "Angebot Müller.docx — cfg-agent-fleet · read-only");
});
