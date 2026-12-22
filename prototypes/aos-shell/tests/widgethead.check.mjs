// A widget's header in a real headless Chrome (tests/test_widgethead_chrome.py): the People / Projects / Documents header
// (static/app.js area(): title, its tab strip .seg, the "why" note, the hover tools) drawn with AFOS's own static/style.css in
// a widget of the given width. the user 2026-12-22 13:10: "the tabs of people and projects widgets are no longer usable atm because
// too much space is reserved for all the top lef mini buttons shrinking the tabs away … make two header lines … the what's
// next widget does it niocely". Prints one JSON line: each tab's visible vs needed width, the strip's top vs the title's bottom.
// Usage: node tests/widgethead.check.mjs <style.css path> <widget width px> [screenshot path]
import { mkdtempSync, existsSync, readdirSync, readFileSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [css, width = "320", shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-widgethead-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 900, height: 400 } });
const page = await ctx.newPage();
const tools = ["−", "+", "↑", "↓", "⇄", "⤢", "✕"].map((t) => `<button title="t${t}">${t}</button>`).join("");
await page.setContent(`<!doctype html><html><head></head><body><div id="desk">
<section class="area people" style="width:${+width}px"><h2>People<span class="seg"><button class="on">all</button><button>work</button><button>family</button><button>researchers</button></span>
<span class="why">sized by how much you use it</span><span class="tools">${tools}</span></h2><div>body</div></section>
<section class="area chat" style="width:${+width}px"><h2>Coordinator<span class="why">sized by how much you use it</span><span class="tools">${tools}</span></h2></section>
</div></body></html>`, { waitUntil: "load" });
await page.addStyleTag({ content: readFileSync(css, "utf8") });   // inline: a file:// link from about:blank is not loaded
const r = await page.evaluate(() => {
  const h2 = document.querySelector(".area.people > h2");
  const range = document.createRange(); range.setStart(h2.firstChild, 0); range.setEnd(h2.firstChild, h2.firstChild.length);
  const title = range.getBoundingClientRect(), seg = h2.querySelector(".seg").getBoundingClientRect();
  const tabs = [...h2.querySelectorAll(".seg button")].map((b) => ({ shown: Math.round(b.getBoundingClientRect().width), needs: b.scrollWidth }));
  const plain = document.querySelector(".area.chat > h2").getBoundingClientRect();
  return { styled: getComputedStyle(h2).display, tabs, segTop: Math.round(seg.top), titleBottom: Math.round(title.bottom),
           segRight: Math.round(seg.right), segLeft: Math.round(seg.left), h2Right: Math.round(h2.getBoundingClientRect().right), plainHeight: Math.round(plain.height),
           titleHeight: Math.round(title.height) };
});
if (shot) await page.locator(".area.people > h2").screenshot({ path: shot });
console.log(JSON.stringify(r));
await ctx.close();
