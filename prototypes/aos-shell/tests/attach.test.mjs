// What a drag or a paste brings to a chat or a basket (CFG-1265, CFG-1273, Q-ATTACH-HOW): files and AFOS items to a chat,
// also text and links to a basket, never a project/person tile; an AFOS item travels as a ref the server listed, never a
// path. static/attach.js is pure; node --test prototypes/aos-shell/tests/attach.test.mjs (tests/test_attach_js.py runs it
// inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const A = createRequire(import.meta.url)("../static/attach.js");
const dt = (data, files = []) => ({ types: [...Object.keys(data), ...(files.length ? ["Files"] : [])], files, getData: (t) => data[t] ?? "" });

test("a chat takes files and AFOS items; a basket also text and links; a tile is never basket content", () => {
  assert.equal(A.accepts(["Files"], "chat"), true);
  assert.equal(A.accepts([A.REF, "text/plain"], "chat"), true);
  assert.equal(A.accepts(["text/plain"], "chat"), false);              // typed text into the input stays the browser's
  assert.equal(A.accepts(["text/uri-list", "text/plain"], "basket"), true);
  assert.equal(A.accepts(["text/plain"], "basket"), true);
  assert.equal(A.accepts([A.TILE, "text/plain"], "basket"), false);    // a project tile dragged over a basket
  assert.equal(A.accepts([], "basket"), false);
});

test("an AFOS item arrives as its ref; anything that is not one of the four ref shapes is ignored", () => {
  const good = A.refPayload({ doc: "doc:0000aaaa1111" }, "plan.docx", "document", 12);
  assert.deepEqual(A.read(dt({ [A.REF]: good, "text/plain": "doc:0000aaaa1111" }), "chat"),
    { files: [], refs: [{ ref: { doc: "doc:0000aaaa1111" }, name: "plan.docx", kind: "document", size: 12 }], extra: [] });
  for (const bad of [{ path: "/etc/passwd" }, { up: "" }, { doc: "x", path: "/y" }, { basket: "b-1" }, null, "x"]) {
    assert.equal(A.read(dt({ [A.REF]: JSON.stringify({ ref: bad, name: "n" }) }), "chat").refs.length, 0, JSON.stringify(bad));
  }
  assert.equal(A.read(dt({ [A.REF]: "{not json" }), "basket").refs.length, 0);
  assert.equal(A.validRef({ basket: "b-1", item: "i-00000001" }), true);
});

test("files win over their text; a basket takes a lone address as a link and anything else as a snippet", () => {
  const f = { name: "a.pdf", size: 3 };
  assert.deepEqual(A.read(dt({ "text/plain": "a.pdf" }, [f]), "chat").files, [f]);
  assert.deepEqual(A.read(dt({ "text/uri-list": "# c\nhttps://x.org/a\n", "text/plain": "https://x.org/a" }), "basket").extra, [{ url: "https://x.org/a" }]);
  assert.deepEqual(A.read(dt({ "text/plain": "  remember the milk " }), "basket").extra, [{ text: "remember the milk" }]);
  assert.deepEqual(A.read(dt({ "text/plain": "https://x.org/a b" }), "basket").extra, [{ text: "https://x.org/a b" }]);
  assert.deepEqual(A.read(dt({ "text/plain": "words" }), "chat").extra, []);   // the chat leaves dropped words to the input
  assert.deepEqual(A.read(dt({ "text/plain": "javascript:alert(1)" }), "basket").extra, [{ text: "javascript:alert(1)" }]);
});

test("a pasted screenshot gets a name that says when; a real name stays", () => {
  const at = new Date(2026, 11, 4, 3, 15, 22);
  assert.equal(A.pastedName("image.png", "image/png", at), "pasted-20261204-031522.png");
  assert.equal(A.pastedName("", "image/jpeg", at), "pasted-20261204-031522.jpg");
  assert.equal(A.pastedName("report.pdf", "application/pdf", at), "report.pdf");
});

test("chips: a size people read, a long name shortened in the middle with its extension kept", () => {
  assert.equal(A.size(0), ""); assert.equal(A.size(512), "512 B"); assert.equal(A.size(12 * 1024), "12 KB");
  assert.equal(A.size(3.4 * 1024 * 1024), "3.4 MB"); assert.equal(A.size(42 * 1024 * 1024), "42 MB");
  const s = A.short("a-very-long-report-name-for-the-board-final.pdf", 24);
  console.log("short:", s);
  assert.equal(s.length, 24); assert.ok(s.endsWith(".pdf") && s.startsWith("a-very") && s.includes("…"));
  assert.equal(A.short("plan.md"), "plan.md");
  assert.equal(A.tooBig({ size: A.UPLOAD_MAX + 1 }), true); assert.equal(A.tooBig({ size: 10 }), false);
});

test("a basket's label counts its items; an item's icon follows what it is", () => {
  assert.equal(A.basketLabel({ name: "Basket 1", items: [{}, {}, {}] }), "Basket 1 · 3 items");
  assert.equal(A.basketLabel({ name: "Basket 2", items: [{}] }), "Basket 2 · 1 item");
  assert.equal(A.basketLabel({ name: "Basket 3", items: [] }), "Basket 3 · empty");
  assert.equal(A.iconOf({ kind: "link" }), "link"); assert.equal(A.iconOf({ kind: "text", type: "text" }), "text");
  assert.equal(A.iconOf({ kind: "file", type: "pdf" }), "pdf"); assert.equal(A.iconOf({ kind: "file" }), "file");
  assert.equal(A.key({ basket: "b-1", item: "i-1" }), A.key({ item: "i-1", basket: "b-1" }));
  assert.equal(A.kindOf("Report.PDF"), "pdf"); assert.equal(A.kindOf("shot.png"), "image"); assert.equal(A.kindOf("notes.md"), "text");
  assert.equal(A.kindOf("archive.zip"), "file"); assert.equal(A.kindOf("noext"), "file"); assert.equal(A.kindOf(""), "file");
});

test("the line a session got is drawn as its text with chips for the paths and links", () => {
  assert.deepEqual(A.splitLine("read these [attached: `/a/b c.pdf`, https://x.org/y, \"/odd/`t`.txt\"]"), {
    text: "read these", files: [{ path: "/a/b c.pdf", name: "b c.pdf" }, { url: "https://x.org/y", name: "x.org/y" }, { path: "/odd/`t`.txt", name: "`t`.txt" }] });
  assert.deepEqual(A.splitLine("[attached: `/a`]"), { text: "", files: [{ path: "/a", name: "a" }] });
  // a file AFOS saved shows its own name, not the id that keeps it unique
  assert.deepEqual(A.splitLine("x [attached: `/s/state/attachments/2026-12-04/0a1b2c3d-shot.png`, `/home/0a1b2c3d-keep.md`]").files.map((f) => f.name),
    ["shot.png", "0a1b2c3d-keep.md"]);
  assert.deepEqual(A.splitLine("no files here"), { text: "no files here", files: [] });
  assert.deepEqual(A.splitLine("odd [attached: nothing]"), { text: "odd [attached: nothing]", files: [] });
});

// CFG-1441: the machine lines AFOS adds at the end of a line — the view line (aos/uictx.py) and the docked page's or
// document's line — are for the session, never drawn in his chat: his words and his chips only
test("the view line and the docked page's line at the end of a line are not drawn", () => {
  const v = "[AFOS view: desktop Work · typed in pane Home (alpha) · chat tab waity]";
  const pg = "[AFOS: he is looking at \"A form\" https://example.org/form?a=1 (the docked browser's tab 101 — the hands act there: tools/hands.py read 101)]";
  const doc = "[AFOS: he is looking at the document Plan [draft].odt in LibreOffice (/d/Plan [draft].odt)]";
  assert.deepEqual(A.splitLine(`close this tab ${v}`), { text: "close this tab", files: [] });
  assert.deepEqual(A.splitLine(`fill this [attached: \`/a/b.png\`] ${pg} ${v}`), { text: "fill this", files: [{ path: "/a/b.png", name: "b.png" }] });
  assert.deepEqual(A.splitLine(`summarize ${doc} ${v}`), { text: "summarize", files: [] });
  assert.deepEqual(A.splitLine(`fill the form ${pg}`), { text: "fill the form", files: [] });
  // the page line without the title (CFG-1441 follow-up: "full url yes, title no"), as lines carry it now; old lines keep theirs
  const pg2 = "[AFOS: he is looking at https://example.org/form?a=1 (the docked browser's tab 101 — the hands act there: tools/hands.py read 101)]";
  assert.deepEqual(A.splitLine(`fill the form ${pg2} ${v}`), { text: "fill the form", files: [] });
  // only at the end, where AFOS puts them: his own words quoting one stay as he wrote them
  assert.deepEqual(A.splitLine(`why does ${v} say Work?`), { text: `why does ${v} say Work?`, files: [] });
});
