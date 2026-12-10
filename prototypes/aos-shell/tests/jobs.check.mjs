// CFG-1402 in a real headless Chrome against tests/test_jobs_chrome.py's offline server (five entries: two GPI jobs, a held
// GPU lease, two queued ones): the top bar's order, the Jobs block (title, "+n", up to three bars), its dropdown with every
// entry's details, quiet polls (no DOM work, the focus kept, no timer started), a poll that moves a job updating the open
// dropdown in place, Esc / an outside click / a second click closing it. Prints one JSON line of what it measured.
// Usage: node tests/jobs.check.mjs <afos-base> <gpi-state-path> <gpi-state-json-for-the-update> <screenshot.png>
import { mkdtempSync, existsSync, readdirSync, writeFileSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, gpiPath, gpiNext, shot] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-jobs-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForFunction(() => document.querySelectorAll("#focus .jbar").length === 3, null, { timeout: 30000 });
await page.waitForSelector("#chat-in", { timeout: 15000 });
const out = { errors };

// the top bar, left to right: what is drawn, each item's box
out.nav = await page.evaluate(() => {
  const items = [...document.querySelectorAll("#topnav > *")].filter((e) => e.getClientRects().length)
    .map((e) => ({ k: e.dataset.p || (e.id === "focus" ? "jobs" : e.id || e.className), r: e.getBoundingClientRect().toJSON() }));
  const hit = (a, b) => a.left < b.right - 0.5 && b.left < a.right - 0.5 && a.top < b.bottom && b.top < a.bottom;
  return { order: items.map((i) => i.k), leftToRight: items.every((i, n) => !n || i.r.left >= items[n - 1].r.right - 0.5),
    overlaps: items.flatMap((a, i) => items.slice(i + 1).filter((b) => hit(a.r, b.r)).map((b) => `${a.k}/${b.k}`)) };
});
out.order = out.nav.order; out.leftToRight = out.nav.leftToRight; out.overlaps = out.nav.overlaps;

// the block: its title, "+n", the bars below it
out.strip = await page.evaluate(() => {
  const f = document.querySelector("#focus"), h = f.querySelector(".jh"), hb = h.getBoundingClientRect(), bar = document.querySelector("#bar").getBoundingClientRect();
  const bars = [...f.querySelectorAll(".jbar")].map((b) => { const r = b.getBoundingClientRect(), i = b.querySelector("i");
    return { state: b.dataset.state, fill: i ? 100 * i.getBoundingClientRect().width / r.width : 0, top: r.top, h: r.height }; });
  const fr = f.getBoundingClientRect();
  return { head: [...h.childNodes].filter((n) => n.nodeType === 3).map((n) => n.data).join("").trim(), more: h.querySelector(".jn")?.textContent || "",
    text: f.textContent.trim(), title: f.title, bars, barsBelow: bars.every((b) => b.top >= hb.bottom - 1 && b.h >= 2),
    inBar: fr.top >= bar.top && fr.bottom <= bar.bottom };
});
const timersBefore = await page.evaluate(() => JSON.stringify(Quiet.active()));

// a click opens the dropdown under the block: every entry's details
await page.click("#focus");
await page.waitForSelector("#jobsmenu:not([hidden]) .jm", { timeout: 5000 });
const menu = () => page.evaluate(() => {
  const m = document.querySelector("#jobsmenu"), f = document.querySelector("#focus").getBoundingClientRect(), r = m.getBoundingClientRect();
  return { open: !m.hidden, head: m.querySelector(".dm-hd")?.textContent, under: r.top >= f.bottom - 1,
    rows: [...m.querySelectorAll(".jm .tx")].map((t) => t.textContent), states: [...m.querySelectorAll(".jm")].map((x) => x.dataset.state),
    gpu: [...m.querySelectorAll(".jm")].map((x) => !!x.querySelector("svg")),
    fills: [...m.querySelectorAll(".jm .jbar")].map((b) => { const i = b.querySelector("i"); return i ? 100 * i.getBoundingClientRect().width / b.getBoundingClientRect().width : 0; }) };
});
out.menu = await menu();

// quiet (CFG-1392): two polls with nothing changed — no node touched in the block or the dropdown, the chat box keeps the focus
out.quiet = await page.evaluate(async (before) => {
  document.querySelector("#chat-in").focus();
  let n = 0;
  const mo = new MutationObserver((l) => { n += l.length; });
  for (const id of ["#focus", "#jobsmenu"]) mo.observe(document.querySelector(id), { subtree: true, childList: true, attributes: true, characterData: true });
  await loadFS(); await loadFS();
  await new Promise((r) => setTimeout(r, 50));
  mo.disconnect();
  return { mutations: n, focus: document.activeElement?.id || null, open: !document.querySelector("#jobsmenu").hidden, timers: JSON.stringify(Quiet.active()) === before };
}, timersBefore);

// a poll that moves a job: the first bar and the open dropdown follow, in place
writeFileSync(gpiPath, gpiNext);
out.update = await page.evaluate(async () => {
  document.querySelector("#chat-in").focus();
  await loadFS();
  const b = document.querySelector("#focus .jbar"), i = b.querySelector("i");
  return { open: !document.querySelector("#jobsmenu").hidden, focus: document.activeElement?.id || null,
    fill: 100 * i.getBoundingClientRect().width / b.getBoundingClientRect().width, row: document.querySelector("#jobsmenu .jm .tx")?.textContent };
});
out.menuAfter = await menu();

// the screenshot: the top bar with its three bars and the dropdown open
const clip = await page.evaluate(() => {
  const n = document.querySelector("#topnav").getBoundingClientRect(), m = document.querySelector("#jobsmenu").getBoundingClientRect();
  const x = Math.max(0, Math.min(n.left, m.left) - 40);
  return { x, y: 0, width: Math.min(innerWidth, Math.max(n.right, m.right) + 40) - x, height: Math.min(innerHeight, m.bottom + 16) };
});
await page.screenshot({ path: shot, clip });

// Esc closes it; a click elsewhere in the bar closes it; a second click on the block closes it
await page.keyboard.press("Escape");
out.esc = await page.$eval("#jobsmenu", (m) => m.hidden);
await page.click("#focus");
await page.waitForSelector("#jobsmenu:not([hidden])", { timeout: 5000 });
const empty = await page.evaluate(() => { const n = document.querySelector("#topnav").getBoundingClientRect(); return { x: n.left - 60, y: n.top + n.height / 2 }; });
await page.mouse.click(empty.x, empty.y);
out.outside = await page.$eval("#jobsmenu", (m) => m.hidden);
await page.click("#focus");
await page.waitForSelector("#jobsmenu:not([hidden])", { timeout: 5000 });
await page.click("#focus");
out.toggle = await page.$eval("#jobsmenu", (m) => m.hidden);
console.log(JSON.stringify(out));
await ctx.close();
