"use strict";
// The console view's drawing (CFG-1380, CFG-1378 inside — the DEV 2026-12-08: "try to get to a point where the afos console and the
// agent fleet / claude code console show the same information in the same way"; "some code excerpts that the original console
// shows diff colored are shown black and white in the afos console"). line(m, h) draws one entry of aos/ccconsole.py as Claude
// Code 2.1.280's NORMAL view draws it (measured on its real screen, tests/test_ccconsole_real.py): ❯ his line (! in the bash
// mode), ● a reply with its markdown, ● Name(arg) a tool with its dot green / red / grey (a two-line command continues under
// the parenthesis), ⎿ its result — the output's SGR colours as spans (a-f<n> / a-g<n> classes for the sixteen terminal
// colours, an exact rgb for 256 and truecolour, a-b a-d a-i a-u a-s for the attributes), folded to three lines with
// "… +N lines" ("… N more lines" under a diff) — the text is Claude Code's, the click that opens it is AFOS's, named in the
// title — an Update's numbered diff, a Write's first lines, ☐/☒ todos; a run of reads, searches and shell commands as one dim
// line ("Ran 2 shell commands"), its calls behind a click, with a dot and "⎿ $ <command>" while it runs; ● a task
// notification's summary (event); ✻ "Waiting for N background agents to finish" (wait). Every visual line is a .ln whose first
// child is a .gut (the glyph, or the spaces under it), so the text a reader selects and copies is the terminal's text. An entry
// of a kind this page does not know draws nothing (null); a row of an unknown type draws nothing. h is app.js's el (a stub in
// tests/conview.test.mjs). Pure, no DOM of its own; loaded as a classic script (global ConView) after mdtable.js and before app.js.
const ConView = (() => {
  const KINDS = ["user", "assistant", "notice", "tool", "result", "group", "event", "wait"];
  const ROWS = ["o", "s", "d", "c", "t", "sep"];
  const G_RES = "  ⎿  ", G_IND = "     ", G_ARG = "      ", OPEN = "click to show them here", CLOSE = "click to hide them again";
  const HEX = /^#[0-9a-fA-F]{6}$/;
  const STATUS = { ok: "ok", error: "err", pending: "run" };
  const MdT = () => (typeof MdTable !== "undefined" ? MdTable : null);

  function runAttrs(st) {   // a run's style → {class, style}: named colours and attributes as classes, an exact colour inline
    if (!st || typeof st !== "object") return { class: null, style: null };
    const c = [], s = {};
    const col = (v, key, pre) => {
      if (typeof v === "number" && v >= 0 && v < 16) c.push(pre + v);
      else if (typeof v === "string" && HEX.test(v)) s[key] = v;
    };
    col(st.fg, "color", "a-f");
    col(st.bg, "backgroundColor", "a-g");
    for (const [k, name] of [["b", "a-b"], ["d", "a-d"], ["i", "a-i"], ["u", "a-u"], ["s", "a-s"], ["inv", "a-inv"]]) if (st[k]) c.push(name);
    return { class: c.length ? c.join(" ") : null, style: Object.keys(s).length ? s : null };
  }
  const str = (v) => (v == null ? "" : String(v));
  const runs = (h, rs) => (Array.isArray(rs) ? rs : []).map((r) => {
    const t = str(r && r[0]), a = runAttrs(r && r[1]);
    return a.class || a.style ? h("span", { class: a.class, style: a.style }, t) : t;
  });
  const strong = (h, rs) => (Array.isArray(rs) ? rs : []).map((r) => (r && r[1] && r[1].b ? h("b", {}, str(r[0])) : str(r && r[0])));
  // the gutter is exactly as many character cells wide as it has characters, whatever font draws ● or ⎿ (a fallback font
  // drew ⎿ 1.7 cells wide, which pushed the first line off the ones under it)
  const gut = (h, text, extra) => h("span", { class: "gut" + (extra ? " " + extra : ""), text, style: { width: `${text.length}ch` } });
  const ln = (h, g, ...content) => h("div", { class: "ln" }, gut(h, g), ...content);

  function row(h, r, g) {   // one row of a result under the gutter g
    if (!r || typeof r !== "object") return null;
    switch (r.t) {
      case "o": return ln(h, g, h("span", { class: "out" + (r.e ? " err" : "") }, runs(h, r.r)));
      case "s": return ln(h, g, h("span", { class: "sum" }, strong(h, r.r)));
      case "d": {
        const op = r.op === "+" || r.op === "-" ? r.op : " ";
        return ln(h, g, h("span", { class: "dl " + (op === "+" ? "add" : op === "-" ? "del" : "ctx") },
          h("span", { class: "dn", text: str(r.n).padStart(Number(r.w) || 0) }), " ", h("span", { class: "dm", text: op }), h("span", { class: "dx", text: str(r.x) })));
      }
      case "c": return ln(h, g, h("span", { class: "cd" }, h("span", { class: "dn", text: str(r.n).padStart(Number(r.w) || 0) }), " ", h("span", { class: "dx", text: str(r.x) })));
      case "t": {
        const done = r.st === "completed";
        return ln(h, g, h("span", { class: "td" + (done ? " done" : r.st === "in_progress" ? " doing" : ""), text: (done ? "☒ " : "☐ ") + str(r.x) }));
      }
      case "sep": return ln(h, g, h("span", { class: "sep", text: "..." }));
      default: return null;
    }
  }
  function open(ev) {   // "… +N lines" clicked: the rest shows where it is, the fold line goes
    const cl = ev.currentTarget.closest(".cl"), rest = cl && cl.querySelector(".rest");
    if (rest) rest.hidden = false;
    ev.currentTarget.closest(".ln").remove();
  }
  function result(m, h) {
    const tone = m.tone === "error" ? " err" : m.tone === "dim" ? " dim" : "";
    const shown = (m.rows || []).map((r) => r).filter((r) => r && ROWS.includes(r.t));
    const kids = shown.map((r, i) => row(h, r, i ? G_IND : G_RES));
    const foldText = m.fold === "more" ? `… ${m.more} more lines` : `… +${m.more} lines`;   // Claude Code's words; the click is AFOS's
    if (m.more > 0) kids.push(ln(h, G_IND, h("span", { class: "more", text: foldText, title: OPEN, onclick: open })));
    if ((m.rest || []).length || m.cut > 0) kids.push(h("div", { class: "rest", hidden: true }, (m.rest || []).map((r) => row(h, r, G_IND)),
      m.cut > 0 ? ln(h, G_IND, h("span", { class: "cutnote", text: `… +${m.cut} lines more in the session's own console` })) : null));
    return h("div", { class: "cl result" + tone }, kids);
  }
  function group(m, h) {
    const toggle = (ev) => {
      const cl = ev.currentTarget.closest(".cl"), mem = cl && cl.querySelector(".members"), head = cl && cl.querySelector(".ln");
      if (!mem) return;
      mem.hidden = !mem.hidden;
      if (head) head.title = mem.hidden ? OPEN : CLOSE;
    };
    const members = (m.members || []).map((t, i) => ln(h, i ? G_IND : G_RES, h("span", { class: "mem", text: str(t) })));
    const cmds = m.active ? (m.cmds || []).map((t, i) => ln(h, i ? G_IND : G_RES, h("span", { class: "cmd", text: str(t) }))) : [];
    return h("div", { class: "cl group" + (m.active ? " active" : "") },
      h("div", { class: "ln", onclick: m.active ? null : toggle, title: m.active ? null : OPEN },
        gut(h, m.active ? "● " : "  ", m.active ? "cdot run" : null), h("span", { class: "gtx" }, strong(h, m.parts))),
      cmds, h("div", { class: "members", hidden: true }, members));
  }
  function tool(m, h) {   // a command of two lines continues under the parenthesis, as Claude Code draws it
    const lines = m.arg ? str(m.arg).split("\n") : [];
    const close = (i) => (i === lines.length - 1 ? ")" : "");
    return h("div", { class: "cl tool" }, h("div", { class: "ln" }, gut(h, "● ", "cdot " + (STATUS[m.status] || "run")),   // not .dot: the tiles' status dot
      h("b", { class: "tn", text: str(m.name) }), lines.length ? ["(", h("span", { class: "ta", text: lines[0] }), close(0)] : null,
      m.mcp && lines.length <= 1 ? h("span", { class: "mcpx", text: " (MCP)" }) : null),
      lines.slice(1).map((l, i) => ln(h, G_ARG, h("span", { class: "ta", text: l }), close(i + 1), m.mcp && i + 1 === lines.length - 1 ? h("span", { class: "mcpx", text: " (MCP)" }) : null)));
  }
  function event(m, h) {   // a task notification: its summary as a ● line, nothing under it
    return h("div", { class: "cl event" }, ln(h, "● ", h("span", { class: "ev", text: str(m.text) })));
  }
  function wait(m, h) {   // the turn's end with background agents still running
    return h("div", { class: "cl wait" }, ln(h, "✻ ", h("span", { class: "wt", text: str(m.text) })));
  }
  function user(m, h) {
    const bash = m.mode === "bash", lines = str(m.text).split("\n");
    return h("div", { class: "cl user" + (bash ? " bash" : "") }, lines.map((l, i) => ln(h, i ? "  " : bash ? "! " : "❯ ", l)));
  }

  // ---- markdown as Claude Code's terminal draws it: no # or ** or ` left, "-" and "N." lists, code without fences ----
  function inline(h, text) {
    const out = [], re = /(\*\*[^*]+\*\*|__[^_]+__|`[^`]+`|~~[^~]+~~|\*[^*\s][^*]*\*|\b_[^_\s][^_]*_\b|\[[^\]]+\]\([^)\s]+\))/g;
    let pos = 0, m;
    while ((m = re.exec(text))) {
      if (m.index > pos) out.push(text.slice(pos, m.index));
      const s = m[0];
      if (s.startsWith("**") || s.startsWith("__")) out.push(h("b", {}, s.slice(2, -2)));
      else if (s.startsWith("`")) out.push(h("code", { class: "md-c" }, s.slice(1, -1)));
      else if (s.startsWith("~~")) out.push(h("s", {}, s.slice(2, -2)));
      else if (s.startsWith("[")) {
        const [, label, url] = /^\[([^\]]+)\]\(([^)\s]+)\)$/.exec(s);
        out.push(/^https?:\/\//.test(url) ? h("a", { href: url, target: "_blank", rel: "noopener", title: url }, label) : label);
      } else out.push(h("i", {}, s.slice(1, -1)));
      pos = m.index + s.length;
    }
    if (pos < text.length) out.push(text.slice(pos));
    return out;
  }
  function mdBlocks(h, text) {   // → [content of one line, …]: each becomes a .ln under the reply's gutter
    const out = [], T = MdT();
    const parts = T ? T.blocks(text) : [{ kind: "text", text }];
    for (const b of parts) {
      if (b.kind === "table") {
        const cell = (tag, s, i) => h(tag, { style: b.align[i] ? { textAlign: b.align[i] } : null }, inline(h, s));
        out.push(h("div", { class: "mdt-wrap" }, h("table", { class: "mdt" },
          h("thead", {}, h("tr", {}, b.head.map((s, i) => cell("th", s, i)))),
          h("tbody", {}, b.rows.map((r) => h("tr", {}, r.map((s, i) => cell("td", s, i))))))));
        continue;
      }
      const lines = str(b.text).split("\n");
      for (let i = 0; i < lines.length; i++) {
        const l = lines[i];
        const fence = /^\s*```\s*([\w.+#-]*)/.exec(l);
        if (fence) {
          const code = [];
          for (i++; i < lines.length && !/^\s*```/.test(lines[i]); i++) code.push(lines[i]);
          out.push(h("pre", { class: "md-code", "data-lang": fence[1] || null, text: code.join("\n") }));
          continue;
        }
        if (!l.trim()) continue;
        let x;
        if ((x = /^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$/.exec(l))) out.push(h("span", { class: "md-h md-h" + x[1].length }, h("b", {}, inline(h, x[2]))));
        else if ((x = /^(\s*)([-*+])\s+(.*)$/.exec(l))) out.push(h("span", { class: "md-li" }, x[1] + "- ", inline(h, x[3])));
        else if ((x = /^(\s*)(\d+)[.)]\s+(.*)$/.exec(l))) out.push(h("span", { class: "md-li" }, `${x[1]}${x[2]}. `, inline(h, x[3])));
        else if ((x = /^\s*>\s?(.*)$/.exec(l))) out.push(h("span", { class: "md-q" }, "▎ ", h("i", {}, inline(h, x[1]))));
        else if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(l)) out.push(h("span", { class: "md-hr", text: "---" }));
        else out.push(h("span", { class: "md-p" }, inline(h, l)));
      }
    }
    return out;
  }
  function assistant(m, h) {
    const blocks = mdBlocks(h, str(m.text));
    return h("div", { class: "cl assistant" }, (blocks.length ? blocks : [""]).map((b, i) => ln(h, i ? "  " : "● ", b)));
  }
  function notice(m, h) {   // CFG-1369: the harness's own turn — dim and labelled, never in his prompt colour with the ❯
    return h("div", { class: "cl notice", title: m.label || "" }, h("span", { class: "nl", text: m.label || "notice" }), " ", str(m.text));
  }

  const DRAW = { user, assistant, notice, tool, result, group, event, wait };
  function line(m, h) {   // one entry, or null for a kind this page does not know
    if (!m || typeof m !== "object" || !Object.hasOwn(DRAW, m.kind)) return null;
    return DRAW[m.kind](m, h);
  }
  return { KINDS, ROWS, line, runAttrs };
})();
if (typeof module !== "undefined") module.exports = ConView;
