// The taskbar icon's loading cue (CFG-1729) in a real Chromium, offline: the pytest side runs AFOS with a fake taskbar — Notepad
// runs once it was started, Paint never comes up. A click marks the icon at once (.launching, a spinning ring); the page reloads
// the taskbar right after the launch call and the cue ends when the app is reported running; Paint's cue ends at the timeout
// (shortened to 2.5 s here) with a toast. Env: AOS_CUE_BASE. Prints one JSON line; exit 0.
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const base = process.env.AOS_CUE_BASE;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const errors = [], out = {}, seen = [];
const step = async (name, f) => { try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 400)}`); } };
const until = async (f, ms = 8000) => { const t0 = Date.now(); for (;;) { const v = await f(); if (v) return v; if (Date.now() - t0 > ms) return v; await sleep(100); } };

const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-cue-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1800, height: 1000 } });
const page = await ctx.newPage();
page.on("pageerror", (e) => errors.push("page: " + String(e.message || e).slice(0, 200)));
page.on("response", (r) => { const p = new URL(r.url()).pathname; if (p === "/api/apps" || p === "/api/launch") seen.push([r.request().method(), p]); });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#tb-apps .tb-app[title='Notepad']", { timeout: 30000 });
const btn = (name) => `#tb-apps .tb-app[title='${name}']`;
const look = (name) => page.$eval(btn(name), (b) => ({ launching: b.classList.contains("launching"), run: b.classList.contains("run") }));
// click and read the button in the same tick: the cue is drawn before the launch call is even sent
const click = (name) => page.evaluate((sel) => {
  document.querySelector(sel).click();
  const b = document.querySelector(sel), s = getComputedStyle(b, "::before");
  return { on: b.classList.contains("launching"), animation: s.animationName, content: s.content };
}, btn(name));
// the first GET /api/apps answered after the launch call's answer
const reloadAfterLaunch = (from) => until(async () => { const s = seen.slice(from), i = s.findIndex(([m, p]) => m === "POST" && p === "/api/launch");
  return i >= 0 && s.slice(i + 1).some(([m, p]) => m === "GET" && p === "/api/apps"); });

await step("Notepad: the cue at the click, gone once the reload reports it running", async () => {
  const from = seen.length;
  const at = await click("Notepad");
  out.notepad = { at_click: at.on, cue_look: { animation: at.animation, content: at.content } };
  out.notepad.reload_after_launch = !!(await reloadAfterLaunch(from));
  out.notepad.after_reload = await until(async () => { const l = await look("Notepad"); return l.run ? l : null; }) || await look("Notepad");
});
await step("Paint: the cue stays while it is not running, the timeout ends it with a toast", async () => {
  await page.evaluate(() => { LaunchCue.TIMEOUT_MS = 2500; });
  const from = seen.length;
  const at = await click("Paint");
  out.paint = { at_click: at.on };
  await reloadAfterLaunch(from);
  await sleep(300);
  out.paint.after_reload = await look("Paint");
  out.paint.after_timeout = (await until(async () => ((await look("Paint")).launching ? null : "gone"), 6000)) === "gone" ? false : true;
  out.paint.toast = await page.$eval("#toast", (t) => (t.hidden ? null : t.textContent));
});
console.log(JSON.stringify({ ...out, errors }));
await ctx.close();
