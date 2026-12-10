"use strict";
// Markdown tables in the chat and console view (CFG-1243, the DEV 2026-12-03: "tables dont render nicely in the agenticos
// chat. neiuther console view nor chat view."): blocks(text) splits a message into text blocks and GFM table blocks —
// a header row, a separator row (---, :--, :-:, --:) with as many cells, and the body rows below it up to a blank line.
// Lines inside a ``` fence are never tables. Pure, no DOM; loaded as a classic script (global `MdTable`) and required
// by node for tests/mdtable.test.mjs.
const MdTable = (() => {
  const SEP = /^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/;

  function cells(line) {   // split on pipes that are neither escaped nor inside `code`
    const out = [];
    let cur = "", code = false;
    for (let i = 0; i < line.length; i++) {
      const c = line[i];
      if (c === "\\" && line[i + 1] === "|") { cur += "|"; i++; continue; }
      if (c === "`") code = !code;
      if (c === "|" && !code) { out.push(cur); cur = ""; continue; }
      cur += c;
    }
    out.push(cur);
    if (out.length > 1 && !out[0].trim()) out.shift();
    if (out.length > 1 && !out[out.length - 1].trim()) out.pop();
    return out.map((s) => s.trim());
  }

  const isHeader = (line, next) => next !== undefined && line.includes("|") && SEP.test(next) && next.includes("-")
    && cells(next).length === cells(line).length;
  const align = (sep) => cells(sep).map((s) =>
    s.startsWith(":") && s.endsWith(":") ? "center" : s.endsWith(":") ? "right" : s.startsWith(":") ? "left" : "");

  function blocks(text) {
    const lines = String(text).split("\n"), out = [];
    let buf = [], fence = false;
    for (let i = 0; i < lines.length; i++) {
      if (/^\s*```/.test(lines[i])) fence = !fence;
      if (fence || !isHeader(lines[i], lines[i + 1])) { buf.push(lines[i]); continue; }
      if (buf.length) out.push({ kind: "text", text: buf.join("\n") + "\n" });   // keeps the break before the table
      buf = [];
      const head = cells(lines[i]), rows = [];
      let j = i + 2;
      for (; j < lines.length && lines[j].trim() && !/^\s*```/.test(lines[j]); j++) {
        const r = cells(lines[j]).slice(0, head.length);
        while (r.length < head.length) r.push("");
        rows.push(r);
      }
      out.push({ kind: "table", head, align: align(lines[i + 1]), rows });
      i = j - 1;
    }
    if (buf.length && buf.join("\n")) out.push({ kind: "text", text: buf.join("\n") });
    return out;
  }

  return { blocks, cells };
})();
if (typeof module !== "undefined") module.exports = MdTable;
