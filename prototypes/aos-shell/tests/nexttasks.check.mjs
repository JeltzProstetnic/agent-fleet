// What's next › Tasks in a real headless Chrome (tests/test_nexttasks_chrome.py): a task card (static/app.js nextCard) drawn
// with AFOS's own static/style.css in a list of the given width. the user 2026-12-22 13:04: "their line breaks after very word leave a
// lot of horitontal space blank" — the three buttons (flex: none) took the row and left the text a sliver.
// Prints one JSON line: the text column's width, the card's width, the title's line count, the buttons' top vs the text's bottom.
// Usage: node tests/nexttasks.check.mjs <style.css path> <list width px> [screenshot path]
import { mkdtempSync, existsSync, readdirSync, readFileSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [css, width = "360", shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-nexttasks-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 900, height: 600 } });
const page = await ctx.newPage();
await page.setContent(`<!doctype html><html><head></head><body>
<div class="wk-tasks" style="width:${+width}px"><div class="nextlist"><div class="nx">
  <img alt="" style="background:#555">
  <div class="grow"><div class="t" id="t">Review the quarterly backlog for the fleet before the meeting<span class="badge">backlog</span></div>
    <div class="w">cfg-agent-fleet · P1, waiting since Monday</div></div>
  <div class="acts"><button class="y">That's next</button><button>Later</button><button>Not mine</button></div>
</div></div></div></body></html>`, { waitUntil: "load" });
await page.addStyleTag({ content: readFileSync(css, "utf8") });   // inline: a file:// link from about:blank is not loaded
const r = await page.evaluate(() => {
  const box = (s) => document.querySelector(s).getBoundingClientRect();
  const t = document.getElementById("t");
  const lh = parseFloat(getComputedStyle(t).lineHeight) || 17;
  return { styled: getComputedStyle(document.querySelector(".nx")).display, grow: Math.round(box(".nx .grow").width), card: Math.round(box(".nx").width), lines: Math.round(box("#t").height / lh),
           actsTop: Math.round(box(".nx .acts").top), textBottom: Math.round(box(".nx .grow").bottom) };
});
if (shot) await page.locator(".nx").screenshot({ path: shot });
console.log(JSON.stringify(r));
await ctx.close();
