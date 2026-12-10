// The Website widget in a real Chrome, offline (CFG-1230, UN-094): AFOS (a test server the pytest side started, with one
// Website widget on a local site that refuses framing: X-Frame-Options DENY + frame-ancestors 'none', a frame-busting
// script, localStorage and a fetch like Home Assistant's) is opened with or without the AFOS frames extension.
// Prints one JSON line: whether the probe saw the extension, what the site's frame shows, where the top page is, the
// widget's one-line note, its header, whether a redraw kept the site's own state, and the note after a page reload.
// Usage: node tests/web_widget.check.mjs <afos-base> <site-url> [--no-extension]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const ext = join(here, "..", "extension", "afos-frames");
const [base, site] = process.argv.slice(2);
const withExt = !process.argv.includes("--no-extension");
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);

const args = withExt ? [`--disable-extensions-except=${ext}`, `--load-extension=${ext}`] : [];
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-web-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, args, viewport: { width: 1600, height: 1000 } });
if (withExt && !ctx.serviceWorkers().length) await ctx.waitForEvent("serviceworker", { timeout: 10000 }).catch(() => {});
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));

const settle = async () => {
  await page.waitForSelector(".area.web", { timeout: 30000 });
  await page.waitForFunction(() => typeof WEB_EXT === "boolean" && (document.querySelector(".area.web .webview iframe")
    || document.querySelector(".area.web .webnote")?.textContent), null, { timeout: 30000 });
  await page.waitForTimeout(2500);   // the site's scripts run
};
const siteFrame = () => page.frames().find((f) => f.url().startsWith(site));
const look = async () => {
  const f = siteFrame();
  return {
    ext: await page.evaluate(() => WEB_EXT),
    text: f ? await f.$eval("#t", (e) => e.textContent).catch(() => null) : null,
    mark: f ? await f.evaluate(() => window.mark).catch(() => null) : null,
    note: await page.$eval(".area.web .webnote", (e) => e.textContent).catch(() => null),
    header: await page.$eval(".area.web > h2 .webhead", (e) => e.textContent).catch(() => null),
    icon: await page.$eval(".area.web > h2 .webhead img", (e) => e.getAttribute("src").slice(0, 22)).catch(() => null),
    bar: await page.$$eval(".area.web .webbar > *", (b) => b.map((x) => x.getAttribute("data-act") || x.tagName.toLowerCase())),
    address: await page.$eval(".area.web .weburl", (e) => e.value).catch(() => null),
  };
};

await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await settle();
const first = await look();
const top = page.url();
// a redraw of the whole desk (every load() does one) keeps the site as it is: same document, same state
await page.evaluate(async () => { await load(); render(); });
await page.waitForTimeout(1200);
const redrawn = await look();
await page.reload({ waitUntil: "domcontentloaded" });
await settle();
const reloaded = await look();
console.log(JSON.stringify({ extension: withExt, ext: first.ext, text: first.text, top, note: first.note, header: first.header, icon: first.icon,
  bar: first.bar, address: first.address, kept: first.mark !== null && first.mark === redrawn.mark, note_after_reload: reloaded.note,
  text_after_reload: reloaded.text, errors }));
await ctx.close();
