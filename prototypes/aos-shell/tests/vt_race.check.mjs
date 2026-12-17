// CFG-1494 (the renderer crash on the Z8, "Target crashed" at the step where a closed chat widget's document lands in the chat):
// a redraw of the desk (render()) that runs while a desk morph (load() → document.startViewTransition(render)) is still capturing
// the old desk made headless Chromium 1200's renderer main thread stop for good — blocked, 0 CPU, inside the task posted by
// cc/trees/layer_tree_host.cc NotifyTransitionRequestsFinished (a Chrome trace of a hung run); the page answers nothing from then
// on (page.evaluate never returns), and the browser then reports the target as crashed. Measured on the test server of
// tests/test_qpin_chrome.py: a tab opened (openTab → render) right after a load() whose morph had just captured the desk hangs
// the renderer in one or two rounds, every run. This script forces the order the race produced by chance — load(), the capture
// frame, then the redraw a few ms later — ten times, asks the page a question with a deadline each time and reads the desk
// afterwards. Prints one JSON line. Usage: node tests/vt_race.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-vt-race-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors, crashed: false };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
page.on("crash", () => { out.crashed = true; });
const bounded = (p, ms, what) => Promise.race([p, new Promise((_, rej) => setTimeout(() => rej(new Error(`HUNG: ${what} gave no answer in ${ms} ms`)), ms))]);
const look = () => bounded(page.evaluate(() => ({ active: activeTab, tabs: [...document.querySelectorAll(".area.chat .tabs > .tab[data-tab]")].map((t) => t.dataset.tab),
  lit: document.querySelector(".area.chat .tabs > .tab.on")?.dataset.tab ?? null, cols: document.querySelectorAll("#desk .area[data-w]").length })), 8000, "look");

await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await page.waitForTimeout(900);
out.before = await look();
// ten rounds: load() — the state fetched, the morph begun; the old desk is captured at the next frame; `d` ms after that frame —
// while the morph waits for its captures and the page has no rendering opportunity — a tab is opened (openTab → render, what the
// take of a session's document does when its answer lands): the race, with the order fixed
const DELAYS = [0, 0, 8, 8, 16, 16, 32, 32, 64, 64];
for (let i = 0; i < DELAYS.length && !out.crashed; i++) {
  const tab = i % 2 ? "waity" : "alpha", d = DELAYS[i];
  try {
    await bounded(page.evaluate(({ t, d }) => load().then(() => new Promise((res) => {
      requestAnimationFrame(() => setTimeout(() => { openTab(t); res(); }, d));
    })), { t: tab, d }), 8000, `round ${i} (d=${d}) evaluate`);
    // the desk shows the tab within the morph's time (the redraw may wait for the morph's own callback, CFG-1494)
    const t0 = Date.now();
    let l = await look();
    while (l.lit !== tab && Date.now() - t0 < 2000) { await page.waitForTimeout(50); l = await look(); }
    out["round" + i] = { ...l, ms: Date.now() - t0 };
    if (l.lit !== tab) errors.push(`round ${i} (d=${d}): the desk shows ${l.lit}, not ${tab}, 2 s after the tab was opened`);
  } catch (e) { errors.push(`round ${i} (d=${d}): ${String(e.message || e).slice(0, 200)}`); break; }
  await page.waitForTimeout(600);   // the morph ends (style.css: .45 s) before the next round
}
// the morph settled: the desk shows the last tab opened, the tab row holds both
await page.waitForTimeout(700);
try { out.after = await look(); } catch (e) { errors.push(`after: ${String(e.message || e).slice(0, 200)}`); }
console.log(JSON.stringify(out));
await bounded(ctx.close(), 15000, "ctx.close").catch(() => process.exit(0));
