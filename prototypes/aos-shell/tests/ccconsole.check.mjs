// CFG-1380 in a real headless Chrome (tests/test_ccconsole_chrome.py): the console view of a session whose transcript is
// tests/ccfixture.py's. Measures what the reader sees — the console's innerText (hidden folds excluded by the browser itself),
// the computed colours of pytest's coloured output and of the Edit's diff, the glyphs, the fold opening on a click — and takes
// one screenshot. Prints one JSON line.
// Usage: node tests/ccconsole.check.mjs <afos-base> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, shotPath = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-ccconsole-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });   // the desk of tests/condiff.check.mjs
const page = await ctx.newPage();
await page.addInitScript(() => { try { localStorage.setItem("aos.expert", "1"); } catch {} });   // the console view
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
await fetch(base + "/api/mosaic", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ mode: "columns" }) });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".tile[data-id='project:waity']", { timeout: 30000 });
await page.click(".tile[data-id='project:waity']");
await page.waitForSelector("#chat-log .console .cl.result", { timeout: 15000 });
await page.waitForTimeout(400);

const out = { errors };
out.text = await page.evaluate(() => document.querySelector("#chat-log .console").innerText);
// the drawing line by line, read the way tests/conview.test.mjs reads its stub (a .gut prefixes its parent's lines, blocks
// break lines, a table row is its cells joined by " | "), but from the live DOM and with the browser's own idea of hidden
out.drawing = await page.evaluate(() => {
  const BLOCK = new Set(["DIV", "P", "PRE", "TABLE", "THEAD", "TBODY", "TR", "UL", "OL", "LI"]);
  const shown = (x) => !x.hidden && getComputedStyle(x).display !== "none";
  const inl = (x) => x.nodeType === 3 ? x.data : x.nodeType === 1 && shown(x) ? [...x.childNodes].map(inl).join("") : "";
  function linesOf(nodes) {   // a run of sibling nodes as one flow
    const out = []; let cur = null;
    const flush = () => { if (cur !== null) out.push(cur); cur = null; };
    const walk = (x) => {
      if (x.nodeType === 3) { const p = x.data.split("\n"); p.forEach((s, i) => { if (i) flush(); cur = (cur ?? "") + s; }); return; }
      if (x.nodeType !== 1 || !shown(x)) return;
      const gut = [...x.children].find((k) => k.classList.contains("gut"));
      if (gut) {
        flush();
        const g = inl(gut), body = linesOf([...x.childNodes].filter((k) => k !== gut));
        (body.length ? body : [""]).forEach((l, i) => out.push((i ? " ".repeat(g.length) : g) + l));
        return;
      }
      if (x.tagName === "TR") { flush(); out.push([...x.children].map(inl).join(" | ")); return; }
      const block = BLOCK.has(x.tagName);
      if (block) flush();
      [...x.childNodes].forEach(walk);
      if (block) flush();
    };
    nodes.forEach(walk); flush();
    return out;
  }
  const lines = [];
  // the transcript's lines: not the status line, not the working / idle line above it (CFG-1717, tests/test_busy_chrome.py)
  for (const c of document.querySelectorAll("#chat-log .console > .cl:not(.status):not(.busy):not(.idle)")) lines.push(...linesOf([c]));
  return lines.map((l) => l.replace(/\s+$/, ""));
});
const rowOf = (header) => page.evaluate((header) => {
  const cls = [...document.querySelectorAll("#chat-log .console .cl")];
  const i = cls.findIndex((n) => n.classList.contains("tool") && n.innerText.trim() === "● " + header);
  return i < 0 ? null : i + 1;
}, header);
const PYTEST = "Bash(pytest -q --color=yes tests || true)";
out.pytest = await page.evaluate(async (i) => {
  if (i == null) return null;   // no Claude Code header found (the old ▸ console): the Python side says what is missing
  const r =document.querySelectorAll("#chat-log .console .cl")[i], lns = [...r.querySelectorAll(":scope > .ln")];
  const spans = [...lns[0].querySelectorAll("span[class^='a-']")].map((s) => ({ t: s.textContent, cls: s.className, color: getComputedStyle(s).color }));
  const dot = document.querySelectorAll("#chat-log .console .cl")[i - 1].querySelector(".gut");
  const next = document.querySelectorAll("#chat-log .console .cl")[i + 1];   // the file the command changed, under its output
  return { first: lns[0].innerText, spans, dot: getComputedStyle(dot).color, more: r.querySelector(".more")?.innerText || null,
    restHidden: r.querySelector(".rest")?.hidden, color: getComputedStyle(lns[0]).color,
    changed: next && next.classList.contains("result") ? [...next.querySelectorAll(":scope > .ln")].map((l) => l.innerText) : null };
}, await rowOf(PYTEST));
// an Edit that failed: red dot, its error text red
out.editErr = await page.evaluate(async (i) => {
  if (i == null) return null;
  const r = document.querySelectorAll("#chat-log .console .cl")[i], lns = [...r.querySelectorAll(":scope > .ln")];
  const dot = document.querySelectorAll("#chat-log .console .cl")[i - 1].querySelector(".gut");
  return { first: lns[0].innerText, dot: getComputedStyle(dot).color, errColor: getComputedStyle(lns[0]).color };
}, await rowOf("Update(src/missing.py)"));
out.diff = await page.evaluate(async (i) => {
  if (i == null) return null;
  const r =document.querySelectorAll("#chat-log .console .cl")[i];
  return [...r.querySelectorAll(".dl")].map((d) => ({ cls: d.className, text: d.innerText, bg: getComputedStyle(d).backgroundColor,
    num: d.querySelector(".dn")?.textContent }));
}, await rowOf("Update(src/guard.py)"));
// the gutters as drawn: no page style may turn a glyph into a badge (the tiles' .dot did), and the text after "● " / "  ⎿  "
// starts 2 / 5 character cells in, as in a terminal
out.gutters = await page.evaluate(() => {
  const con = document.querySelector("#chat-log .console"), probe = document.createElement("span");
  probe.textContent = "0000000000"; probe.style.cssText = "position:absolute;visibility:hidden;white-space:pre"; con.append(probe);
  const ch = probe.getBoundingClientRect().width / 10; probe.remove();
  const at = (sel) => {
    const g = con.querySelector(sel), ln = g.parentElement, next = g.nextSibling;
    const r = document.createRange(); r.selectNodeContents(next.nodeType === 3 ? next : next.firstChild || next);
    return { bg: getComputedStyle(g).backgroundColor, cells: Math.round((r.getBoundingClientRect().left - ln.getBoundingClientRect().left) / ch * 10) / 10 };
  };
  return { tool: at(".cl.tool .gut"), result: at(".cl.result .gut"), user: at(".cl.user .gut") };
});
// the status line: the statusline's marks (CFG-1380: persona, [AFK], the GPI job) in their colours, on one row, 5h last
out.status = await page.evaluate(() => {
  const st = document.querySelector("#chat-log .console .cl.status"), segs = [...st.querySelectorAll(".ss")];
  const five = st.querySelector(".ss.five");
  return { box: Math.round(st.getBoundingClientRect().width), segs: segs.map((n) => ({ key: n.dataset.seg, text: n.textContent.replace(/\s+/g, " ").trim(),
    color: getComputedStyle(n).color, w: Math.round(n.getBoundingClientRect().width) })),
    rows: Math.round((st.clientHeight - parseFloat(getComputedStyle(st).paddingTop) - parseFloat(getComputedStyle(st).paddingBottom))
      / (parseFloat(getComputedStyle(st).lineHeight) || 20)),
    tops: [...new Set(segs.map((n) => Math.round(n.getBoundingClientRect().top)))].length,
    fiveLast: !!five && segs.every((n) => n === five || n.getBoundingClientRect().right <= five.getBoundingClientRect().left + 1),
    inView: Object.fromEntries(segs.map((n) => { const r = n.getBoundingClientRect(), b = st.getBoundingClientRect();
      return [n.dataset.seg, r.width > 0 && r.left >= b.left - 1 && r.right <= b.right + 1]; })) };
});
// the fold opens on a click, in place, and the opened lines keep their colours
out.opened = await page.evaluate(async (i) => {
  if (i == null) return null;
  const r =document.querySelectorAll("#chat-log .console .cl")[i];
  r.querySelector(".more").click();
  await new Promise((res) => setTimeout(res, 50));
  const rest = r.querySelector(".rest"), lns = [...rest.querySelectorAll(".ln")];
  const failed = lns.find((l) => (l.querySelector(".out")?.textContent || "").startsWith("FAILED"));
  return { hidden: rest.hidden, lines: lns.length, failedColor: failed ? getComputedStyle(failed.querySelector("span[class^='a-']")).color : null,
    hint: r.querySelector(".more")?.innerText || null };
}, await rowOf(PYTEST));
await page.waitForTimeout(150);
if (shotPath) {   // the picture: the top of the console — his line, the coloured pytest run (opened), the collapsed searches, the Update
  await page.evaluate(() => { document.querySelector("#chat-log").scrollTop = 0; });
  await page.waitForTimeout(100);
  const r = await page.$eval(".area.chat", (n) => { const b = n.getBoundingClientRect(); return { x: b.x, y: b.y, width: b.width, height: b.height }; });
  await page.screenshot({ path: shotPath, clip: { x: Math.max(0, r.x - 8), y: Math.max(0, r.y - 8), width: r.width + 16, height: Math.min(r.height + 16, 1300 - r.y) } });
}
await ctx.close();
console.log(JSON.stringify(out));
