// CFG-1380 (CFG-1378 inside) — the DEV: "try to get to a point where the afos console and the agent fleet / claude code console show
// the same information in the same way"; "make better tests. these obvious differences should have been easy to catch".
// static/conview.js draws one console entry (aos/ccconsole.py) as Claude Code 2.1.280's NORMAL view draws it. Rendered here
// with a stub of app.js's el(), then read back as the text a reader sees — hidden parts (a fold's rest, a collapsed line's
// members) excluded, a gutter (● ⎿ ❯) prefixing its lines as the CSS grid shows it — and compared with the hand-written
// drawing tests/fixtures/cc_console_golden.txt of tests/ccfixture.py's transcript, whose entries the Python side commits as
// tests/fixtures/cc_console_entries.json. The golden's expectations come from Claude Code's bundled source and from the real
// captures behind tests/fixtures/cc_real_pairs.json (tests/test_ccconsole_real.py): rows of the fleet's own cfg session and the
// lines Claude Code 2.1.280 drew for them, read from a terminal log — the committed entries of those pairs
// (tests/fixtures/cc_real_entries.json) must draw into exactly those lines here too.
// node --test prototypes/aos-shell/tests/conview.test.mjs (tests/test_conview_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { readFileSync } from "node:fs";

const require = createRequire(import.meta.url);
globalThis.MdTable = require("../static/mdtable.js");
const C = require("../static/conview.js");
const ENTRIES = JSON.parse(readFileSync(new URL("./fixtures/cc_console_entries.json", import.meta.url), "utf8"));
const GOLDEN = readFileSync(new URL("./fixtures/cc_console_golden.txt", import.meta.url), "utf8").replace(/\n$/, "").split("\n");
const PAIRS = JSON.parse(readFileSync(new URL("./fixtures/cc_real_pairs.json", import.meta.url), "utf8"));
const REAL = JSON.parse(readFileSync(new URL("./fixtures/cc_real_entries.json", import.meta.url), "utf8"));

// a stub of app.js's el(tag, attrs, ...kids): the same flattening and skipping
const h = (tag, attrs = {}, ...kids) => ({ tag, attrs: attrs || {}, kids: kids.flat(Infinity).filter((k) => k != null && k !== false) });
const cls = (n) => (n && typeof n === "object" ? String(n.attrs.class || "").split(/\s+/).filter(Boolean) : []);
const BLOCK = new Set(["div", "p", "pre", "table", "thead", "tbody", "tr", "ul", "ol", "li"]);
function inlineText(n) {
  if (typeof n === "string" || typeof n === "number") return String(n);
  if (!n || n.attrs.hidden) return "";
  return (n.attrs.text != null ? String(n.attrs.text) : "") + n.kids.map(inlineText).join("");
}
function toLines(n) {   // the lines a reader sees: blocks break lines, a .gut child prefixes its parent's lines, hidden is skipped
  const out = []; let cur = null;
  const flush = () => { if (cur !== null) out.push(cur); cur = null; };
  const walk = (x) => {
    if (x == null || x === false) return;
    if (typeof x === "string" || typeof x === "number") { cur = (cur ?? "") + x; return; }
    if (x.attrs.hidden) return;
    const gut = x.kids.find((k) => cls(k).includes("gut"));
    if (gut) {
      flush();
      const g = inlineText(gut), body = toLines({ tag: "div", attrs: {}, kids: x.kids.filter((k) => k !== gut) });
      (body.length ? body : [""]).forEach((l, i) => out.push((i ? " ".repeat(g.length) : g) + l));
      return;
    }
    if (x.tag === "tr") { flush(); out.push(x.kids.map(inlineText).join(" | ")); return; }
    const block = BLOCK.has(x.tag);
    if (block) flush();
    if (x.attrs.text != null) {
      const parts = String(x.attrs.text).split("\n");
      parts.forEach((p, i) => { if (i) flush(); cur = (cur ?? "") + p; });
    }
    x.kids.forEach(walk);
    if (block) flush();
  };
  walk(n); flush();
  return out;
}
const draw = (m) => C.line(m, h);
const find = (n, pred) => { if (!n || typeof n !== "object") return null; if (pred(n)) return n; for (const k of n.kids) { const f = find(k, pred); if (f) return f; } return null; };
const all = (n, pred, acc = []) => { if (!n || typeof n !== "object") return acc; if (pred(n)) acc.push(n); n.kids.forEach((k) => all(k, pred, acc)); return acc; };
const entry = (pred) => ENTRIES.find(pred);
const after = (text) => ENTRIES[ENTRIES.findIndex((e) => e.kind === "tool" && e.text === text) + 1];
const PYTEST = "Bash(pytest -q --color=yes tests || true)";

test("the whole console of the fixture draws exactly as Claude Code's normal view (golden)", () => {
  const got = ENTRIES.flatMap((m) => { const n = draw(m); assert.ok(n, `no drawing for ${m.kind} ${m.id}`); return toLines(n); }).map((l) => l.trimEnd());
  console.log(`golden: ${GOLDEN.length} lines, drawn: ${got.length}, first difference at line ${got.findIndex((l, i) => l !== GOLDEN[i]) + 1}`);
  for (let i = 0; i < Math.max(got.length, GOLDEN.length); i++) assert.equal(got[i], GOLDEN[i], `line ${i + 1}`);
});

test("the real pairs: the committed entries of real transcript rows draw exactly the lines Claude Code drew (captured)", () => {
  assert.deepEqual(Object.keys(REAL), PAIRS.map((p) => p.name), "one set of entries per pair");
  for (const p of PAIRS) {
    const got = REAL[p.name].flatMap((m) => { const n = draw(m); assert.ok(n, `${p.name}: no drawing for ${m.kind} ${m.id}`); return toLines(n); }).map((l) => l.trimEnd());
    const want = p.cc.map((l) => l.trimEnd());
    const first = got.findIndex((l, i) => l !== want[i]);
    console.log(`${p.name}: drawn ${got.length}, Claude Code ${want.length}, first difference at line ${first + 1}`);
    assert.deepEqual(got, want, p.name);
  }
});

test("every entry kind and every row type has its own drawing; an unknown kind draws nothing, never plain text", () => {
  const every = [...ENTRIES, ...Object.values(REAL).flat()];
  const kinds = new Set(every.map((m) => m.kind)), rows = new Set(every.flatMap((m) => [...(m.rows || []), ...(m.rest || [])].map((r) => r.t)));
  console.log("kinds:", [...kinds].join(","), "rows:", [...rows].join(","));
  for (const k of kinds) assert.ok(C.KINDS.includes(k), `no drawing for the kind ${k}`);
  for (const r of rows) assert.ok(C.ROWS.includes(r), `no drawing for the row type ${r}`);
  for (const m of every) assert.ok(cls(draw(m)).includes("cl") && cls(draw(m)).includes(m.kind), `${m.kind}: drawn as .cl.${m.kind}`);
  assert.ok(kinds.has("event") && kinds.has("wait") && kinds.has("group"), [...kinds].join(","));
  assert.equal(draw({ kind: "from-a-newer-server", id: "x", text: "raw" }), null);
  assert.equal(draw({ kind: "result", id: "x", rows: [{ t: "unknown-row", x: "raw" }], more: 0 }).kids.flat().some((k) => inlineText(k).includes("raw")), false);
});

test("Claude Code's glyphs: ● for a reply and a tool, ⎿ for its result, ❯ for his line, ! for the bash mode — never ▸ or └", () => {
  const g = (m) => inlineText(find(draw(m), (x) => cls(x).includes("gut")));
  assert.equal(g(entry((e) => e.kind === "assistant")), "● ");
  assert.equal(g(entry((e) => e.kind === "tool")), "● ");
  assert.equal(g(entry((e) => e.kind === "result")), "  ⎿  ");
  assert.equal(g(entry((e) => e.kind === "user" && !e.mode)), "❯ ");
  assert.equal(g(entry((e) => e.kind === "user" && e.mode === "bash")), "! ");
  assert.equal(g(entry((e) => e.kind === "group")), "  ", "a finished collapsed line has no dot");
  const real = Object.values(REAL).flat();
  assert.equal(g(real.find((e) => e.kind === "event")), "● ", "a task notification is a ● line");
  assert.equal(g(real.find((e) => e.kind === "wait")), "✻ ", "the wait for background agents has Claude Code's spinner glyph");
  const text = JSON.stringify([...ENTRIES, ...real].map(draw));
  assert.ok(!text.includes("▸") && !text.includes("└"));
  assert.ok(!text.includes("ctrl+o") && !text.includes("click to expand"), "no key hint in the text: a fold line reads as Claude Code's");
});

test("a tool's dot says how it ended: green ok, red error, grey while it runs; the name is bold", () => {
  const dot = (m) => cls(find(draw(m), (x) => cls(x).includes("gut")));
  assert.ok(dot(entry((e) => e.kind === "tool" && e.status === "error")).includes("err"));
  assert.ok(dot(entry((e) => e.kind === "tool" && e.status === "ok")).includes("ok"));
  assert.ok(dot({ kind: "tool", id: "p", name: "Bash", arg: "sleep 9", status: "pending", text: "Bash(sleep 9)" }).includes("run"));
  const n = draw(entry((e) => e.kind === "tool" && e.name === "Bash"));
  assert.equal(inlineText(find(n, (x) => cls(x).includes("tn"))), "Bash");
  assert.equal(find(n, (x) => cls(x).includes("tn")).tag, "b");
});

test("colours: SGR runs become spans with the colour's class or its exact rgb, attributes as classes — no escape, nothing dropped", () => {
  const r = after(PYTEST), n = draw(r);
  const row = all(n, (x) => cls(x).includes("ln"))[0];
  const spans = all(row, (x) => x.tag === "span" && cls(x).some((c) => c.startsWith("a-")));
  assert.deepEqual(spans.map((s) => [inlineText(s), cls(s).join(" ")]), [["F", "a-f1"], [".", "a-f2"], [" ".repeat(71) + "[100%]", "a-f1"]]);
  assert.ok(!cls(n).includes("err"), "the command ended well (|| true): plain result colour");
  assert.ok(cls(draw(after("Update(src/missing.py)"))).includes("err"), "an errored result: its uncoloured text in the error colour");
  const ex = draw(after("Bash(make colours)")), exSpans = all(ex, (x) => x.tag === "span" && (x.attrs.style || cls(x).some((c) => c.startsWith("a-"))));
  const by = Object.fromEntries(exSpans.map((s) => [inlineText(s), { c: cls(s).join(" "), s: s.attrs.style || null }]));
  assert.deepEqual(by["SHOWN-orange256"], { c: "", s: { color: "#ff8700" } });
  assert.deepEqual(by["SHOWN-claude"], { c: "", s: { color: "#d77757" } });
  assert.deepEqual(by["SHOWN-dim"], { c: "a-d", s: null });
  assert.deepEqual(by["SHOWN-italic"], { c: "a-i", s: null });
  assert.deepEqual(by["SHOWN-under"], { c: "a-u", s: null });
  assert.deepEqual(by["SHOWN-bg"], { c: "", s: { backgroundColor: "#005f00" } });
  const ls = draw(after("Bash(touch tests/__init__.py && ls --color=always -F tests)"));
  assert.deepEqual(all(ls, (x) => x.tag === "span" && cls(x).some((c) => c.startsWith("a-"))).map((s) => [inlineText(s), cls(s).join(" ")]),
    [["__pycache__", "a-f4 a-b"], ["test_guard.py", "a-f2 a-b"]]);
  assert.deepEqual(C.runAttrs({ fg: 9, bg: 0, b: 1, d: 1, i: 1, u: 1, s: 1 }), { class: "a-f9 a-g0 a-b a-d a-i a-u a-s", style: null });
  assert.deepEqual(C.runAttrs({ fg: "#010203", bg: "#ff0000" }), { class: null, style: { color: "#010203", backgroundColor: "#ff0000" } });
  assert.deepEqual(C.runAttrs({ fg: "red;background:url(x)" }), { class: null, style: null }, "only #rrggbb reaches a style");
  assert.ok(!JSON.stringify(ENTRIES.map(draw)).includes("\u001b"));
});

test("the fold: three lines, '… +N lines' as Claude Code says it (the click is the title), the rest hidden until clicked", () => {
  const n = draw(after(PYTEST));
  const more = find(n, (x) => cls(x).includes("more")), rest = find(n, (x) => cls(x).includes("rest"));
  assert.equal(inlineText(more), "… +10 lines");
  assert.equal(typeof more.attrs.onclick, "function", "a click opens it");
  assert.match(String(more.attrs.title), /click/i, "the hint lives in the title, not in the text");
  assert.equal(rest.attrs.hidden, true);
  assert.equal(all(rest, (x) => cls(x).includes("ln")).length, 10);
  const diff = draw({ kind: "result", id: "d", rows: [{ t: "s", r: [["Updated ", null], ["a.py", { b: 1 }], [" (+41 -0)", null]] }, { t: "d", op: "+", n: 1, w: 3, x: "x" }], rest: [], more: 1, cut: 0, fold: "more" });
  assert.equal(inlineText(find(diff, (x) => cls(x).includes("more"))), "… 1 more lines", "a diff folds as Claude Code's '… N more lines'");
});

test("a shell command that changed files: its header on two lines like Claude Code's, the second under the parenthesis", () => {
  const n = draw({ kind: "tool", id: "t", name: "Bash", arg: "python3 - <<'EOF'\np='x.md'…", status: "ok", text: "Bash(python3 - <<'EOF'\np='x.md'…)" });
  assert.deepEqual(toLines(n), ["● Bash(python3 - <<'EOF'", "      p='x.md'…)"]);
  const w = draw({ kind: "result", id: "r", rows: [{ t: "s", r: [["Wrote ", null], ["2", { b: 1 }], [" lines to a.md", null]] }, { t: "c", n: 1, w: 2, x: "one" }, { t: "c", n: 2, w: 2, x: "two" }], rest: [], more: 0, cut: 0 });
  assert.deepEqual(toLines(w), ["  ⎿  Wrote 2 lines to a.md", "      1 one", "      2 two"], "a Write's preview: the number, one space, the line");
});

test("an Update: the summary with bold counts, then the numbered diff — removed red, added green, unchanged dim", () => {
  const n = draw(after("Update(src/guard.py)"));
  const sum = all(n, (x) => cls(x).includes("ln"))[0];
  assert.deepEqual(all(sum, (x) => x.tag === "b").map(inlineText), ["1", "1"]);
  const dl = all(n, (x) => cls(x).includes("dl"));
  assert.deepEqual(dl.map((x) => [cls(x).join(" "), inlineText(x)]),
    [["dl ctx", " 1  def ok(n):"], ["dl del", " 2 -    return n > 0"], ["dl add", " 2 +    return n >= 0"]]);
  assert.deepEqual(dl.map((x) => inlineText(find(x, (y) => cls(y).includes("dn")))), [" 1", " 2", " 2"], "the line number is its own span");
});

test("todos, a collapsed line, a Write preview, the markdown of a reply", () => {
  const t = draw(after("Update Todos"));
  assert.deepEqual(all(t, (x) => cls(x).includes("td")).map((x) => [cls(x).join(" "), inlineText(x)]),
    [["td done", "☒ Write the failing test"], ["td doing", "☐ Fix the guard"], ["td", "☐ Run the suite"]]);
  const g = draw(entry((e) => e.kind === "group"));
  assert.ok(cls(g).includes("group"));
  assert.deepEqual(all(g, (x) => x.tag === "b").map(inlineText), ["3", "1", "1", "1"]);
  assert.deepEqual(toLines(g), ["  Searched for 3 patterns, read 1 file, listed 1 directory, ran 1 shell command"], "the dim line as Claude Code's, no hint in its text");
  const mem = find(g, (x) => cls(x).includes("members"));
  assert.equal(mem.attrs.hidden, true);
  assert.equal(all(mem, (x) => cls(x).includes("ln")).length, 6);
  const run = draw({ kind: "group", id: "g", parts: [["Running ", null], ["1", { b: 1 }], [" shell command…", null]], active: true, members: ["Bash(sleep 9)"], cmds: ["$ sleep 9"], text: "Running 1 shell command…" });
  assert.deepEqual(toLines(run), ["● Running 1 shell command…", "  ⎿  $ sleep 9"], "while it runs: a dot and the commands under it, as Claude Code shows them");
  const w = draw(after("Write(NOTE.md)")), wrest = find(w, (x) => cls(x).includes("rest"));
  assert.equal(all(w, (x) => cls(x).includes("cd")).length - all(wrest, (x) => cls(x).includes("cd")).length, 10, "ten lines shown");
  assert.equal(all(wrest, (x) => cls(x).includes("cd")).length, 2, "the other two behind the click");
  const md = draw(ENTRIES.at(-1));
  assert.equal(inlineText(find(md, (x) => cls(x).includes("md-h"))), "SHOWN-Heading");
  assert.ok(find(md, (x) => x.tag === "b" && inlineText(x) === "strong") && find(md, (x) => x.tag === "i" && inlineText(x) === "em"));
  assert.ok(find(md, (x) => x.tag === "code" && inlineText(x) === "code"));
  assert.equal(find(md, (x) => x.tag === "pre").attrs.text, "print('SHOWN-code')");
  assert.ok(find(md, (x) => x.tag === "table"), "a table is a table (MdTable, CFG-1243)");
  const user = draw(entry((e) => e.kind === "user" && e.text.startsWith("run")));
  assert.equal(toLines(user)[0], "❯ run the failing test SHOWN-PROMPT");
});

test("the CFG-1369 notice keeps its label", () => {
  const n = draw(entry((e) => e.kind === "notice"));
  assert.deepEqual(cls(n), ["cl", "notice"]);
  assert.equal(inlineText(find(n, (x) => cls(x).includes("nl"))), "command output");
});
