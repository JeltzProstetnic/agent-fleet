// CFG-1340 in a real headless Chrome (tests/test_deskfit_chrome.py): the window is resized narrower and wider again, across
// the phone's 820 px too, and after each step the desk's widgets are measured against the window — the rightmost column must
// never reach past it, nor the page scroll sideways. Optional: dragged column widths first (argv[3] "dragged"), and a
// screenshot at 2560 after the back and forth (argv[4]). Prints one JSON line.
// Usage: node tests/deskfit.check.mjs <afos-base> [columns|mosaic] [default|dragged] [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns", widths = "default", shotPath = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const H = 1300;
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-deskfit-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 5120, height: H } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = (p, body) => fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
await post("/api/mosaic", { mode: layout });
if (widths === "dragged") await post("/api/layout", { widths: { left: 0.21, center: 0.53, right: 0.26 } });   // as a dragged Mixed desk
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await page.waitForTimeout(800);

// the widgets on the desk (the columns, or the mosaic's cells) against the window's width
const measure = () => page.evaluate(() => {
  const vw = document.documentElement.clientWidth, rect = (e) => e.getBoundingClientRect();
  const boxes = [...document.querySelectorAll("#desk > .col, #mosaic .mcell")].filter((c) => !c.hidden && c.getClientRects().length)
    .map((c) => ({ id: c.id || c.dataset.w, l: Math.round(rect(c).left), r: Math.round(rect(c).right), w: Math.round(rect(c).width) }));
  return { vw, phone: document.documentElement.classList.contains("phone"), wsized: document.querySelector("#desk").classList.contains("wsized"),
    docOverflowX: document.documentElement.scrollWidth - vw, past: Math.max(...boxes.map((b) => b.r)) - vw, boxes };
});
const seq = [2560, 1900, 1280, 2560, 900, 700, 2560, 5120, 1600, 5120, 2560];
const out = { errors, layout, widths, steps: [{ w: 5120, ...(await measure()) }] };
for (const [i, w] of seq.entries()) {
  await page.setViewportSize({ width: w, height: H });
  await page.waitForTimeout(450);
  out.steps.push({ w, ...(await measure()) });
  if (shotPath && i === 6) await page.screenshot({ path: shotPath });   // 2560 again, after 1900, 1280, 900 and the phone's 700
}
await ctx.close();
console.log(JSON.stringify(out));
