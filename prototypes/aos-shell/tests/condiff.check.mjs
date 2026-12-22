// CFG-1271 in a real headless Chrome (tests/test_condiff_chrome.py): the console view of a session whose transcript has an Edit
// and a Write, with a full statusline sidecar and cswap's status.json. Measures the diff lines (class, colour, tint), the
// status line's segments, where it sits, whether it stays in view when the reader scrolls up, and whether a result colour set
// under the gear colours the diff's unchanged lines. Prints one JSON line.
// Usage: node tests/condiff.check.mjs <afos-base> [columns|mosaic] [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns", shotPath = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-condiff-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
await page.addInitScript(() => { try { localStorage.setItem("aos.expert", "1"); } catch {} });   // the console view
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = (p, body) => fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
await post("/api/mosaic", { mode: layout });

const open = async () => {
  await page.goto(base + "/", { waitUntil: "domcontentloaded" });
  await page.waitForSelector(".tile[data-id='project:waity']", { timeout: 30000 });
  await page.click(".tile[data-id='project:waity']");
  await page.waitForSelector("#chat-log .console .cl.result .dl", { timeout: 15000 });
  await page.waitForSelector("#chat-log .console .cl.status .ss[data-seg='five']", { timeout: 15000 });
  await page.waitForTimeout(300);
};
// CFG-1380: the Edit's diff and the Write's lines are drawn inside their ⎿ result, as Claude Code draws them (static/conview.js)
const diffAt = (i) => page.evaluate((i) => {
  const d = [...document.querySelectorAll("#chat-log .console .cl.result")].filter((r) => r.querySelector(".dl, .cd"))[i];
  return { summary: d.querySelector(".sum")?.textContent || null,
    lines: [...d.querySelectorAll(".dl, .cd")].map((n) => { const cs = getComputedStyle(n); return { cls: n.className, text: n.textContent, color: cs.color, bg: cs.backgroundColor }; }) };
}, i);

await open();
const out = { errors, layout: await page.evaluate(() => S.layout.mode), consoleView: await page.evaluate(() => !!document.querySelector("#chat-log .console")) };
out.kinds = await page.evaluate(() => [...document.querySelectorAll("#chat-log .console .cl")].map((n) => n.className.replace("cl ", "")));
out.diff = await diffAt(0);
out.write = await diffAt(1);
out.status = await page.evaluate(() => {
  const log = document.querySelector("#chat-log"), con = log.querySelector(".console"), st = con.querySelector(".cl.status");
  const r = st.getBoundingClientRect(), c = con.getBoundingClientRect();
  const segs = [...st.querySelectorAll(".ss")].map((n) => ({ key: n.dataset.seg, text: n.textContent.replace(/\s+/g, " ").trim(), band: n.dataset.band || null, title: n.title }));
  const five = st.querySelector(".ss[data-seg='five']"), others = [...st.querySelectorAll(".ss")].filter((n) => n !== five);
  return { inConsole: st.parentElement === con, atBottom: Math.abs(r.bottom - c.bottom) <= 14, segs,
    fiveAtRight: five && others.every((n) => n.getBoundingClientRect().right <= five.getBoundingClientRect().left + 1) };
});
out.status.stickyVisible = await page.evaluate(() => {   // the reader at the top of the log (where the Edit's diff is): the line still in view
  const log = document.querySelector("#chat-log"), st = log.querySelector(".console .cl.status");
  log.scrollTop = 0;
  const r = st.getBoundingClientRect(), l = log.getBoundingClientRect();
  return { top: Math.round(log.scrollTop), visible: r.top >= l.top - 1 && r.bottom <= l.bottom + 1 && r.height > 0 };
});
out.narrow = await page.evaluate(() => {   // CFG-1659: the console squeezed to 900 px, as a narrow pane on his desk
  const log = document.querySelector("#chat-log"), con = log.querySelector(".console"), st = con.querySelector(".cl.status");
  con.style.width = "900px";
  const g = st.querySelector(".ss[data-seg='gpi']"), f = st.querySelector(".ss[data-seg='five']");
  const probe = document.createElement("span"); probe.textContent = "0"; probe.style.cssText = "position:absolute;visibility:hidden"; st.appendChild(probe);
  const ch = probe.getBoundingClientRect().width; probe.remove();
  const w = st.querySelector(".ss[data-seg='week']");
  const out = { ch, gpiWidth: g ? g.getBoundingClientRect().width : 0, weekWidth: w ? w.getBoundingClientRect().width : 0,
    fiveVisible: !!f && f.getBoundingClientRect().width > 0 };
  con.style.width = "";
  return out;
});
if (shotPath) {   // the picture: the diffs at the top of the log and the status line sticky at the console's bottom
  await page.waitForTimeout(150);
  const r = await page.$eval(".area.chat", (n) => { const b = n.getBoundingClientRect(); return { x: b.x, y: b.y, width: b.width, height: b.height }; });
  await page.screenshot({ path: shotPath, clip: { x: Math.max(0, r.x - 8), y: Math.max(0, r.y - 8), width: r.width + 16, height: Math.min(r.height + 16, 1300 - r.y) } });
}
await page.evaluate(() => { const log = document.querySelector("#chat-log"); log.scrollTop = log.scrollHeight; });
// the gear's result colour (CFG-1324): the unchanged lines of a diff follow it, red and green stay — set as the gear sets it,
// on this device (CFG-1362: kept in its localStorage, the server's copy is only a new device's starting point), then reloaded
await page.evaluate(() => conSave({ result: "#888888" }));
await open();
const d2 = await diffAt(0);
out.followsResultColour = { ctx: d2.lines[0].color, del: d2.lines[1].color, add: d2.lines[2].color, delBg: d2.lines[1].bg, addBg: d2.lines[2].bg };
await page.evaluate(() => conSave({ reset: true }));
await ctx.close();
console.log(JSON.stringify(out));
