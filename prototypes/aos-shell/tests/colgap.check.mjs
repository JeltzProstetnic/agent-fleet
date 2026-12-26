// CFG-1714 follow-up in a real headless Chrome (tests/test_colgap_chrome.py): since the taskbar auto-hides, the desk reaches to
// the window's bottom edge, and the left column's last widget (Entertainment) must end on the column's bottom — never a band of
// blank desk below it, neither right after the page loads nor while the extension's notice shows (which the old desk-wide
// padding kept free in every column). Prints one JSON line. Usage: node tests/colgap.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-colgap-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1600, height: 1000 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const wait = (ms) => page.waitForTimeout(ms);
const out = { errors, setup: {}, samples: [] };

out.setup.mode = await post("/api/mosaic", { mode: "columns" });
out.setup.side = await post("/api/layout", { sides: { entertainment: "left" } });
// heights dragged for Projects and People: their tiles no longer cap them, so the column is full by design (with few tiles a
// tile widget stops at its tiles and the rest of the column stays free — UN-054)
out.setup.heights = await post("/api/layout", { heights: { projects: 1, people: 1 } });

// the left column's last widget against the column's and the window's bottom
const measure = (label) => page.evaluate((label) => {
  const col = document.querySelector("#col-left");
  const kids = col ? [...col.querySelectorAll(":scope > .area[data-w]")] : [];
  if (!kids.length) return { label, kids: [] };
  const last = kids[kids.length - 1], lb = last.getBoundingClientRect().bottom, cb = col.getBoundingClientRect().bottom;
  const desk = document.querySelector("#desk").getBoundingClientRect().bottom;
  const note = document.querySelector("#extnote"), nr = note && !note.hidden ? note.getBoundingClientRect() : null;
  return { label, kids: kids.map((a) => a.dataset.w), last: last.dataset.w, toCol: Math.round(cb - lb), toWindow: Math.round(innerHeight - lb),
    toDesk: Math.round(desk - lb), note: nr && { left: Math.round(nr.left), right: Math.round(nr.right), top: Math.round(nr.top), bottom: Math.round(nr.bottom) } };
}, label);

// 1. right after the page loads, every 100 ms for 3 s: the first layout is already right
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#col-left > .area[data-w]", { timeout: 30000 });
for (let i = 0; i < 30; i++) { out.samples.push(await measure(`load+${i * 100}ms`)); await wait(100); }
out.rest = await measure("rest");

// 2. the extension's notice shows (as the poll brings it): the left column still ends at its bottom; the chat's column keeps
// the notice's band free, so the notice covers no widget
// (CFG-1772: two polls agreeing show or hide it — one odd poll never)
const polls = (h) => page.evaluate((h) => { handsCheck(h); handsCheck(h); }, h);
await polls({ notice: "afos-hands 0.12 is loaded, 0.13 ships — reload it: chrome://extensions → afos-hands → Reload" });
await wait(300);
out.noted = await measure("notice");
out.covered = await page.evaluate(() => {
  const n = document.querySelector("#extnote").getBoundingClientRect();
  return [...document.querySelectorAll("#desk > .col:not([hidden]) > .area[data-w]")].filter((a) => {
    const r = a.getBoundingClientRect();
    return r.left < n.right && r.right > n.left && r.top < n.bottom && r.bottom > n.top;
  }).map((a) => a.dataset.w);
});
// 3. a reload while the notice still shows: the poll brings it again, the left column still reaches its bottom
await page.reload({ waitUntil: "domcontentloaded" });
await page.waitForSelector("#col-left > .area[data-w]", { timeout: 30000 });
await polls({ notice: "afos-hands 0.12 is loaded, 0.13 ships — reload it" });
for (let i = 0; i < 10; i++) { out.samples.push(await measure(`reload+notice+${i * 100}ms`)); await wait(100); }
// 4. the notice gone (the extension reloaded): back to the plain desk
await polls({ loaded: "0.13", shipped: "0.13", notice: null });   // only a poll saying it ships hides it (CFG-1772)
await wait(300);
out.cleared = await measure("cleared");

// 5. the quiet look redraws Projects alone (app.js renderArea, when only its counters moved) and the 60-s quiet load runs:
// every animation frame for 1.5 s around each, no left-column widget's height changes (no dip to zero and back)
const frames = (what) => page.evaluate(async (what) => {
  const hs = () => Object.fromEntries([...document.querySelectorAll("#col-left > .area[data-w]")].map((a) => [a.dataset.w, Math.round(a.getBoundingClientRect().height)]));
  const before = hs(), seen = [];
  if (what === "projects") renderArea("projects"); else load(true);
  const t0 = performance.now();
  while (performance.now() - t0 < 1500) { await new Promise((r) => requestAnimationFrame(r)); seen.push(hs()); }
  const worst = {};
  for (const s of seen) for (const [k, h] of Object.entries(s)) if (before[k] != null) worst[k] = Math.max(worst[k] || 0, Math.abs(h - before[k]));
  return { before, frames: seen.length, worst, sized: [...document.querySelectorAll("#col-left > .area[data-w]")].filter((a) => a.classList.contains("sized")).map((a) => a.dataset.w) };
}, what);
out.redrawProjects = await frames("projects");
out.quietLoad = await frames("quiet");

// 6. the desk left alone for 130 s — two of the 60-s quiet loads, six of the 20-s apps polls, four of the 30-s dock polls and
// the 5-s fleet-state polls — with the quiet look's Projects redraw every 7 s in between: the gap and the heights sampled every
// 250 ms never move (AOS_COLGAP_LONG_S shortens it for a quick run)
const longMs = 1000 * Number(process.env.AOS_COLGAP_LONG_S || 130);
out.long = await page.evaluate(async (ms) => {
  const col = document.querySelector("#col-left"), t0 = performance.now(), res = { samples: 0, worstGap: 0, worstMove: {}, at: null };
  const hs = () => Object.fromEntries([...col.querySelectorAll(":scope > .area[data-w]")].map((a) => [a.dataset.w, Math.round(a.getBoundingClientRect().height)]));
  const base = hs();
  let next = 7000;
  while (performance.now() - t0 < ms) {
    await new Promise((r) => setTimeout(r, 250));
    if (performance.now() - t0 > next) { next += 7000; renderArea("projects"); }
    const kids = [...col.querySelectorAll(":scope > .area[data-w]")];
    if (!kids.length) continue;
    res.samples++;
    const gap = Math.round(col.getBoundingClientRect().bottom - kids[kids.length - 1].getBoundingClientRect().bottom);
    if (gap > res.worstGap) { res.worstGap = gap; res.at = Math.round(performance.now() - t0); }
    for (const [k, h] of Object.entries(hs())) if (base[k] != null) res.worstMove[k] = Math.max(res.worstMove[k] || 0, Math.abs(h - base[k]));
  }
  return res;
}, longMs);

console.log(JSON.stringify(out));
await ctx.close();
