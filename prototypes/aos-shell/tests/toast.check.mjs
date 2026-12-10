// The notice spot in a real Chrome (the DEV 2026-12-04 ~02:3x: "i assume when i click a not yet implemented feature the partial
// orange thing i see is covered by the taskbar", then "but topmost, not behind taskbar"): a toast must sit fully above the
// taskbar mirror and be the topmost element where it is drawn. Prints one JSON line with both rectangles and what
// elementFromPoint finds at the toast's centre and corners.
// Usage: node tests/toast.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-toast-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1600, height: 1000 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#taskbar", { timeout: 30000 });
await page.waitForTimeout(1500);
const out = await page.evaluate(async () => {
  toast("not yet implemented — a long enough line to measure", 60000);
  // a redraw runs inside a view transition (app.js), during which every point hits <html>: measure once it has settled
  for (let i = 0; i < 40 && document.elementFromPoint(innerWidth / 2, innerHeight / 2) === document.documentElement; i++)
    await new Promise((res) => setTimeout(res, 100));
  const t = document.querySelector("#toast"), bar = document.querySelector("#taskbar");
  const r = t.getBoundingClientRect(), b = bar.getBoundingClientRect();
  const inToast = (x, y) => t.contains(document.elementFromPoint(x, y));
  // the toast is a pill (border-radius 999px): sample its centre, the centres of its round ends and just inside its top and
  // bottom edges, all inside the drawn shape
  const cx = r.left + r.width / 2, cy = r.top + r.height / 2, h = r.height / 2;
  const pts = [[cx, cy], [r.left + h, cy], [r.right - h, cy], [cx, r.top + 2], [cx, r.bottom - 2]];
  const name = (e) => (e ? e.tagName.toLowerCase() + (e.id ? "#" + e.id : "") + (e.className && typeof e.className === "string" ? "." + e.className.split(" ")[0] : "") : null);
  const chain = []; for (let e = t; e; e = e.parentElement) chain.push(name(e) + ":" + getComputedStyle(e).zIndex + ":" + getComputedStyle(e).pointerEvents);
  return { toast: [r.top, r.bottom, r.left, r.right], taskbar: [b.top, b.bottom], visible: !t.hidden && r.height > 0,
    topmost: pts.map(([x, y]) => inToast(x, y)), at: name(document.elementFromPoint(...pts[0])), chain };
});
console.log(JSON.stringify({ ...out, errors }));
await ctx.close();
