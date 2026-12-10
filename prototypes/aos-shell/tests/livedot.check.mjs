// CFG-1344 in a real headless Chrome against a test server (tests/test_livedot_chrome.py): a project tile, a sub-project in a
// tile's cloud and a session tab draw the state the persona dots draw (aos/pstate.py) — error over the record's "idle", the
// question, the GPU queue, the automatic cls — and say why in their tooltip ("alpha · error — Voice batch … exited 1"); a
// confidential session says only "a job failed". The DEV: "but then <that project> should have shown the error dot as well".
// Prints one JSON line of what it measured. Usage: node tests/livedot.check.mjs <afos-base> [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-livedot-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".tile[data-id='project:alpha']", { timeout: 30000 });
await page.waitForSelector(".area.chat .tabs .tab[data-tab='alpha']", { timeout: 30000 });   // the tabs come with the fleet-state poll
await page.waitForSelector(".area.chat .team-strip .persona[data-id='persona:coordinator'] .pdots .sdot", { timeout: 30000 });
await page.waitForTimeout(400);
out.measured = await page.evaluate(() => {
  const css = (e) => e && { bg: getComputedStyle(e).backgroundColor, color: getComputedStyle(e).color, anim: getComputedStyle(e).animationName };
  const liveCls = (e) => [...e.classList].filter((c) => c.startsWith("live-"));
  const dotCls = (d) => d && [...d.classList].filter((c) => c !== "dot")[0] || null;
  const tiles = {}, subs = {}, tabs = {};
  for (const t of document.querySelectorAll(".tile[data-id^='project:']")) {
    const st = t.querySelector(":scope > .txt .st");
    tiles[t.dataset.id.slice(8)] = { live: liveCls(t), title: t.title, st: st?.textContent || null, stColor: css(st)?.color || null };
  }
  for (const s of document.querySelectorAll(".cloud .sub[data-id^='project:']")) {
    const d = s.querySelector(".dot");
    subs[s.dataset.id.slice(8)] = { live: liveCls(s), title: s.title, color: css(s).color, dot: dotCls(d), dotBg: css(d)?.bg || null };
  }
  for (const t of document.querySelectorAll(".area.chat .tabs .tab[data-tab]")) {
    const d = t.querySelector(":scope > .dot");
    tabs[t.dataset.tab] = { title: t.title, dot: dotCls(d), dotBg: css(d)?.bg || null, dotAnim: css(d)?.anim || null };
  }
  const coordinator = document.querySelector(".area.chat .team-strip .persona[data-id='persona:coordinator'] .pdots")?.title || "";
  return { tiles, subs, tabs, coordinator };
});
if (shot) await page.screenshot({ path: shot });
console.log(JSON.stringify(out));
await ctx.close();
