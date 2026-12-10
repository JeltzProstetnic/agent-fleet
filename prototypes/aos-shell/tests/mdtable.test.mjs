// Markdown tables in the AFOS chat and console view (CFG-1243, the DEV: "tables dont render nicely in the agenticos chat.
// neiuther console view nor chat view."): static/mdtable.js splits a message into text and table blocks.
// node --test prototypes/aos-shell/tests/mdtable.test.mjs (tests/test_mdtable_js.py runs it inside the pytest suite).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const M = createRequire(import.meta.url)("../static/mdtable.js");

test("a GFM table between two paragraphs becomes text, table, text", () => {
  const out = M.blocks("Before:\n\n| ID | What |\n|---|---|\n| CFG-1 | one |\n| CFG-2 | two |\n\nAfter.");
  console.log("kinds:", out.map((b) => b.kind).join(","));
  assert.deepEqual(out.map((b) => b.kind), ["text", "table", "text"]);
  assert.equal(out[0].text, "Before:\n\n");
  assert.deepEqual(out[1].head, ["ID", "What"]);
  assert.deepEqual(out[1].rows, [["CFG-1", "one"], ["CFG-2", "two"]]);
  assert.equal(out[2].text, "\nAfter.");
});

test("alignment comes from the colons of the separator row", () => {
  const t = M.blocks("| a | b | c |\n|:--|:-:|--:|\n| 1 | 2 | 3 |")[0];
  console.log("align:", t.align.join(","));
  assert.deepEqual(t.align, ["left", "center", "right"]);
});

test("rows without outer pipes, short rows padded, long rows cut to the header", () => {
  const t = M.blocks("a | b\n--- | ---\n1\n2 | 3 | 4")[0];
  console.log("rows:", JSON.stringify(t.rows));
  assert.equal(t.kind, "table");
  assert.deepEqual(t.rows, [["1", ""], ["2", "3"]]);
});

test("an escaped pipe and a pipe inside code stay inside the cell", () => {
  const t = M.blocks("| cmd | note |\n|---|---|\n| `a | b` | x \\| y |")[0];
  console.log("cells:", JSON.stringify(t.rows[0]));
  assert.deepEqual(t.rows[0], ["`a | b`", "x | y"]);
});

test("no separator row means no table, and a table inside a code fence stays text", () => {
  const plain = M.blocks("| not | a table |\n| just | pipes |");
  const fenced = M.blocks("```\n| a | b |\n|---|---|\n| 1 | 2 |\n```");
  console.log("plain:", plain.map((b) => b.kind).join(","), "fenced:", fenced.map((b) => b.kind).join(","));
  assert.deepEqual(plain.map((b) => b.kind), ["text"]);
  assert.deepEqual(fenced.map((b) => b.kind), ["text"]);
});

test("text without any table comes back as one text block, unchanged", () => {
  const s = "Hello **there**, `code` and a | pipe.";
  const out = M.blocks(s);
  console.log("blocks:", out.length);
  assert.deepEqual(out, [{ kind: "text", text: s }]);
});

test("two tables back to back, separated by a blank line", () => {
  const out = M.blocks("| a |\n|---|\n| 1 |\n\n| b |\n|---|\n| 2 |");
  console.log("kinds:", out.map((b) => b.kind).join(","));
  assert.deepEqual(out.map((b) => b.kind), ["table", "text", "table"]);
  assert.deepEqual([out[0].rows, out[2].rows], [[["1"]], [["2"]]]);
});
