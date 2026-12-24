// CFG-1714 follow-up in a real headless Chrome (tests/test_colgap_chrome.py): a tab switch in a chat widget (Chat 2) redraws that
// widget alone, as the chat's own tab switch does — the left column's widgets (Projects, People, Entertainment) stay the nodes
// they are and keep their heights in every animation frame; the same for the widget's chat | console switch. Prints one JSON
// line. Usage: node tests/chatwswitch.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-chatwswitch-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1600, height: 1000 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const wait = (ms) => page.waitForTimeout(ms);
const out = { errors };

await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chatw .chatw-tabs .tab[data-tab]", { timeout: 30000 });
await wait(1200);

// the act, then every animation frame for 1.2 s: the left widgets' heights, and whether they are still the same nodes
const watch = (act) => page.evaluate(async (act) => {
  const left = () => [...document.querySelectorAll("#col-left > .area[data-w]")];
  const nodes = left(), hs = () => Object.fromEntries(left().map((a) => [a.dataset.w, Math.round(a.getBoundingClientRect().height)]));
  const before = hs(), worst = {};
  const w = document.querySelector(".area.chatw[data-w]");
  if (act === "tab") {
    const other = [...w.querySelectorAll(".chatw-tabs > .tab[data-tab]")].find((t) => !t.classList.contains("on"));
    other.click();
  } else {
    const b = [...w.querySelectorAll(".seg.expert button")].find((x) => !x.classList.contains("on"));
    b.click();
  }
  const t0 = performance.now();
  let frames = 0;
  while (performance.now() - t0 < 1200) {
    await new Promise((r) => requestAnimationFrame(r)); frames++;
    for (const [k, h] of Object.entries(hs())) if (before[k] != null) worst[k] = Math.max(worst[k] || 0, Math.abs(h - before[k]));
  }
  const ww = document.querySelector(".area.chatw[data-w]");
  return { before, frames, worst, same: left().length === nodes.length && left().every((a, i) => a === nodes[i]),
    on: ww.querySelector(".chatw-tabs > .tab.on[data-tab]")?.dataset.tab || null,
    view: ww.querySelector(".seg.expert button.on")?.textContent || null };
}, act);

out.firstOn = await page.evaluate(() => document.querySelector(".area.chatw .chatw-tabs > .tab.on[data-tab]")?.dataset.tab || null);
out.tab = await watch("tab");
await wait(500);
out.tabBack = await watch("tab");
await wait(500);
out.view = await watch("view");
console.log(JSON.stringify(out));
await ctx.close();
