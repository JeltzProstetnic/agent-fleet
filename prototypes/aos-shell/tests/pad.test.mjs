// Scratchpads (CFG-1214, UN-087) — the page's pure half (static/pad.js): the tab key, what a poll's version means for a tab
// (take the disk text, a conflict, nothing), the button's words, the fleet-state list split into the records and their versions.
// node --test prototypes/aos-shell/tests/pad.test.mjs (tests/test_pad_js.py runs it inside pytest).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const P = createRequire(import.meta.url)("../static/pad.js");

test("a scratchpad's tab is pad:<id>; nothing else is one", () => {
  assert.equal(P.tabOf("ab12"), "pad:ab12");
  assert.equal(P.isTab("pad:ab12"), true);
  assert.equal(P.keyOf("pad:ab12"), "ab12");
  for (const t of ["pad:", "pads:x", "office:lo-1", "web:dock", "alpha", "", null, undefined, 7]) {
    assert.equal(P.isTab(t), false, String(t));
    assert.equal(P.keyOf(t), null, String(t));
  }
});

test("norm: what a textarea holds — LF only; a Windows file's text compares equal to the box's", () => {
  assert.equal(P.norm("a\r\nb\r\n"), "a\nb\n");
  assert.equal(P.norm("a\rb"), "a\nb");
  assert.equal(P.norm(null), "" );
  assert.equal(P.norm("x"), "x");
});

test("next: a poll's version against what the tab loaded — same, reload (no edits here), conflict (edits here too), load, gone", () => {
  const rec = { id: "a", etag: "v2" };
  assert.equal(P.next({ base: "v2", dirty: false }, rec), "same");
  assert.equal(P.next({ base: "v2", dirty: true }, rec), "same");          // his unsaved edits over the version on disk: nothing to do yet
  assert.equal(P.next({ base: "v1", dirty: false }, rec), "reload");        // Notepad saved: the tab takes the disk text
  assert.equal(P.next({ base: "v1", dirty: true }, rec), "conflict");       // both changed: keep both, ask
  assert.equal(P.next({ base: "v1", dirty: true, conflict: true }, rec), "same", "a conflict already shown is not raised again");
  assert.equal(P.next(null, rec), "load");                                  // the tab has nothing yet
  assert.equal(P.next({ base: null }, rec), "load");
  assert.equal(P.next({ base: "v1" }, null), "gone");                       // closed elsewhere: the tab goes
  assert.equal(P.next({ base: "v1" }, { id: "a", etag: null }), "same", "no version known (the file gone before it was ever read): nothing moves");
});

test("the button names the file; the tooltip names the file, where it lives and who opened it", () => {
  const r = { id: "a", name: "plan notes.md", path: "/home/u/proj/docs/plan notes.md", project: "aiware", words: "have a look at the plan" };
  assert.equal(P.label(r), "scratchpad plan notes.md");
  assert.equal(P.label(null), "scratchpad");
  const t = P.title(r);
  assert.match(t, /^plan notes\.md\n/);
  assert.match(t, /\/home\/u\/proj\/docs\/plan notes\.md/);
  assert.match(t, /opened by the aiware session/);
  assert.match(t, /“have a look at the plan”/);
  assert.equal(P.title({ id: "b", name: "x.txt", path: "/x.txt" }), "x.txt\n/x.txt\nopened by a shell");
  assert.equal(P.title({ id: "c", name: "x.txt", path: "/x.txt", project: "life" }), "x.txt\n/x.txt\nopened by the life session");
});

test("applyInsert (Q-1214-CONFLICT): text typed above his caret keeps his caret on the same text; at or below it, his caret stays put", () => {
  // the user: "if you type above the user, it must scroll up accordingly so that the cursor of the user doesnt scroll away due to your
  // typing and he can type simultaneously with you"
  const v = "line 1\nline 2\nline 3\n";
  const caret = v.indexOf("line 3");   // his caret before "line 3"
  const r = P.applyInsert(v, { start: caret, end: caret }, { pos: v.indexOf("line 2"), text: "typed\n" });
  assert.equal(r.value, "line 1\ntyped\nline 2\nline 3\n");
  assert.equal(r.value.slice(r.selStart), "line 3\n", "his caret is still before line 3");
  assert.equal(r.selEnd, r.selStart);
  assert.equal(r.above, true);
  // at his caret: the typed text lands before his caret, so he goes on typing after it
  const at = P.applyInsert(v, { start: caret, end: caret }, { pos: caret, text: "X" });
  assert.equal(at.value.slice(at.selStart), "line 3\n");
  assert.equal(at.above, true);
  // below his caret: nothing moves for him
  const below = P.applyInsert(v, { start: 0, end: 0 }, { pos: caret, text: "X" });
  assert.deepEqual([below.selStart, below.selEnd, below.above], [0, 0, false]);
  assert.equal(below.value, "line 1\nline 2\nXline 3\n");
  // his selection: both ends move when the text lands above; only the end when it lands inside the selection
  const sel = P.applyInsert(v, { start: 7, end: 14 }, { pos: 0, text: "ab" });
  assert.deepEqual([sel.selStart, sel.selEnd], [9, 16]);
  const inside = P.applyInsert(v, { start: 7, end: 14 }, { pos: 10, text: "ab" });
  assert.deepEqual([inside.selStart, inside.selEnd, inside.above], [7, 16, false]);
  // a position past the end lands at the end; nothing to insert changes nothing
  assert.equal(P.applyInsert("ab", { start: 1, end: 1 }, { pos: 99, text: "c" }).value, "abc");
  assert.deepEqual(P.applyInsert("ab", { start: 1, end: 1 }, { pos: 0, text: "" }), { value: "ab", selStart: 1, selEnd: 1, above: true });
});

test("scrollFor: the view moves down by what grew above his caret, so his caret stays where it is on screen; never below zero", () => {
  assert.equal(P.scrollFor(300, true, 195), 495);
  assert.equal(P.scrollFor(300, false, 195), 300);
  assert.equal(P.scrollFor(300, true, -5), 300);
  assert.equal(P.scrollFor(0, true, 0), 0);
});

test("isSaveKey: Ctrl+S (or ⌘S) is his save — a major version; nothing else is", () => {
  assert.equal(P.isSaveKey({ key: "s", ctrlKey: true }), true);
  assert.equal(P.isSaveKey({ key: "S", ctrlKey: true, shiftKey: true }), true);
  assert.equal(P.isSaveKey({ key: "s", metaKey: true }), true);
  assert.equal(P.isSaveKey({ key: "s" }), false);
  assert.equal(P.isSaveKey({ key: "s", ctrlKey: true, altKey: true }), false);
  assert.equal(P.isSaveKey({ key: "a", ctrlKey: true }), false);
  assert.equal(P.isSaveKey(null), false);
});

test("status: one plain line per state", () => {
  assert.equal(P.status({ state: "saved" }), "saved");
  assert.equal(P.status({ state: "saved", major: 3 }), "saved — version 3");   // after his save; an autosave says saved alone
  assert.equal(P.status({ state: "dirty" }), "unsaved — saving shortly");
  assert.equal(P.status({ state: "saving" }), "saving …");
  assert.equal(P.status({ state: "outside" }), "updated from disk");
  assert.equal(P.status({ state: "conflict" }), "changed on disk while you edited here");
  assert.equal(P.status({ state: "saved", missing: true }), "the file is gone from disk — your next edit writes it again");
  assert.equal(P.status({ state: "error", error: "could not write the file: Permission denied" }), "could not write the file: Permission denied");
  assert.equal(P.status({ state: "loading" }), "loading …");
  assert.equal(P.status(null), "loading …");
});

test("split: the fleet-state list is the records (for the buttons, without the versions) and the versions by id", () => {
  const list = [{ id: "a", name: "a.md", place: "chat", project: "p", words: "", path: "/a.md", ts: 1, etag: "v1", missing: false },
    { id: "b", name: "b.md", place: "chatw-1", project: null, words: "", path: "/b.md", ts: 2, etag: "v9", missing: true }, null, { id: 7 }];
  const s = P.split(list);
  assert.deepEqual(s.pads, [{ id: "a", name: "a.md", place: "chat", project: "p", words: "", path: "/a.md", ts: 1 },
    { id: "b", name: "b.md", place: "chatw-1", project: null, words: "", path: "/b.md", ts: 2 }]);
  assert.deepEqual(s.vers, { a: { etag: "v1", missing: false }, b: { etag: "v9", missing: true } });
  assert.deepEqual(P.split(null), { pads: [], vers: {} });
});

test("changed: the buttons are redrawn when a pad came, went, moved or was renamed — never for a version alone", () => {
  const a = [{ id: "a", name: "a.md", place: "chat" }], b = [{ id: "a", name: "a.md", place: "chatw-1" }];
  assert.equal(P.changed(a, a.map((x) => ({ ...x }))), false);
  assert.equal(P.changed(a, b), true);
  assert.equal(P.changed(a, []), true);
  assert.equal(P.changed([], [{ id: "c", name: "c.md", place: "chat" }]), true);
  assert.equal(P.changed(null, []), false);
  assert.equal(P.changed(a, [{ id: "a", name: "a.md", place: "chat", project: "other" }]), false, "the opener's name is a tooltip, not a button");
});

test("CFG-1713 sessionOf: a '+' belongs to the project session its tab shows — never the coordinator (Home), a persona or a pad", () => {
  const projects = ["alpha", "cfg-agent-fleet"];
  assert.equal(P.sessionOf("alpha", projects, "cfg-agent-fleet"), "alpha");
  assert.equal(P.sessionOf("cfg-agent-fleet", projects, "cfg-agent-fleet"), null, "Home: ~/scratchpads");
  for (const t of ["Companion", "pad:ab12", "web:dock", "office:lo-1", null, undefined, ""]) assert.equal(P.sessionOf(t, projects, "cfg-agent-fleet"), null, String(t));
  assert.equal(P.sessionOf("alpha", null, "x"), null);
});

test("CFG-1713 stem and title: the title box starts empty on a dated name, a made pad's tooltip says it is new", () => {
  assert.equal(P.stem("2026-12-23-2351.md"), "");
  assert.equal(P.stem("2026-12-23-2351-2.md"), "");
  assert.equal(P.stem("plan-for-monday.md"), "plan-for-monday");
  assert.match(P.title({ name: "a.md", path: "/h/alpha/scratchpads/a.md", project: "alpha", made: true }), /a new scratchpad in the alpha project/);
  assert.match(P.title({ name: "a.md", path: "/h/scratchpads/a.md", project: null, made: true }), /a new scratchpad/);
  assert.match(P.title({ name: "a.md", path: "/x/a.md", project: "alpha" }), /opened by the alpha session/);
});

test("placeOn: the pad's place while it is a chat widget on the desk, else the chat", () => {
  assert.equal(P.placeOn("chatw-1", ["chatw-1", "chatw-2"]), "chatw-1");
  assert.equal(P.placeOn("chatw-3", ["chatw-1"]), "chat");
  assert.equal(P.placeOn("chat", ["chatw-1"]), "chat");
  assert.equal(P.placeOn(null, []), "chat");
});
