// CFG-1587 (the user 2026-12-18: "the top bar drop down menus show (are partially covered) behind the browser window, except for
// the settings one, all should behave like the settings one and hide the browser first"). A docked website's window is an OS
// window lying on the page, so nothing of the page is drawn over it: every menu or panel the top bar opens must make the docked
// window step aside first, and bring it back when it closes — as Settings does. The menus are not listed here: every control of
// the top bar (#bar) is clicked in turn, and whatever it opens outside the bar counts as its menu.
// A real headless Chrome against a throwaway AFOS server (tests/test_topmenus_chrome.py), without the extension: the mirror
// (GET /api/dock) is answered with one docked window in the chat, and every POST /api/dock is recorded instead of relayed.
// Usage: node tests/topmenus.check.mjs <afos-base>   → prints one JSON line
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const errors = [], out = { controls: [] };
setTimeout(() => { console.log(JSON.stringify({ ...out, errors: [...errors, "watchdog: the check ran out of time"] })); process.exit(0); }, 150000).unref();
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-topmenus-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1800, height: 1000 } });
const page = await ctx.newPage();
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const WIN = 7;
const ops = [];
await page.route("**/api/dock", async (route) => {
  const r = route.request();
  if (r.method() === "GET") {
    const desk = await page.evaluate(() => (typeof dockDesk === "function" ? dockDesk() : null)).catch(() => null);
    return route.fulfill({ json: { windows: [{ id: WIN, tabs: [{ id: 1, url: "https://example.org/", title: "Example", active: true }],
      max: false, front: true, home: { desk, place: "chat" } }], current: WIN } });
  }
  let b = {};
  try { b = JSON.parse(r.postData() || "{}"); } catch {}
  ops.push(b);
  return route.fulfill({ json: { ok: true, win: WIN } });
});
const sleep = (ms) => new Promise((res) => setTimeout(res, ms));
const until = async (f, ms = 3000) => { const t0 = Date.now(); for (;;) { if (f()) return true; if (Date.now() - t0 > ms) return false; await sleep(50); } };
const last = () => { for (let i = ops.length - 1; i >= 0; i--) if (ops[i].win === WIN && (ops[i].op === "show" || ops[i].op === "hide")) return ops[i].op; return null; };

try {
  await page.goto(base + "/", { waitUntil: "domcontentloaded" });
  await page.waitForSelector("#taskbar", { timeout: 30000 });
  await page.waitForFunction(() => typeof S !== "undefined" && S && typeof FS !== "undefined" && FS && document.querySelector("#chat-in"), null, { timeout: 30000 });
  await page.waitForTimeout(800);
  await page.evaluate(async () => { await dockTabsLoad(true); openTab(Dock.TAB); });
  out.shown_first = await until(() => last() === "show", 5000);
  // every control of the top bar, in its order: its selector, so a redraw between clicks does not lose it
  const controls = await page.evaluate(() => [...document.querySelectorAll("#bar button, #bar [role='button'], #bar #brand-mark")]
    .filter((n) => n.getClientRects().length && !n.closest("[hidden]"))
    .map((n, i) => { n.dataset.cfg1587 = String(i); return { i, label: (n.getAttribute("aria-label") || n.title || n.textContent || n.id).trim().slice(0, 40) }; }));
  for (const c of controls) {
    const sel = `[data-cfg1587='${c.i}']`;
    // what is on the screen outside the bar before the click: what appears after it is what the control opened
    const before = await page.evaluate(() => [...document.body.querySelectorAll("body > *:not(script):not(#bar):not(#desk):not(#taskbar)")]
      .filter((n) => !n.hidden && n.getClientRects().length && n.getBoundingClientRect().height > 0).map((n) => n.id || n.className));
    const n0 = ops.length;
    const ok = await page.locator(sel).first().click({ timeout: 3000 }).then(() => true, () => false);
    await sleep(600);
    const opened = await page.evaluate((before) => [...document.body.querySelectorAll("body > *:not(script):not(#bar):not(#desk):not(#taskbar)")]
      .filter((n) => !n.hidden && n.getClientRects().length && n.getBoundingClientRect().height > 0)
      // a notice that takes no click (a toast, the "not yet implemented" pill) is no menu
      .filter((n) => !before.includes(n.id || n.className) && !/toast/.test(n.className) && getComputedStyle(n).pointerEvents !== "none")
      .map((n) => n.id || n.className), before);
    const names = await page.evaluate((sel) => (document.querySelector(sel)?.getAttribute("aria-controls") || "").split(/\s+/).filter(Boolean), sel);
    const rec = { ...c, clicked: ok, opened, controls: names };
    if (opened.length) {
      rec.hid = await until(() => ops.slice(n0).some((o) => o.win === WIN && o.op === "hide") && last() === "hide", 2000);
      await page.keyboard.press("Escape");
      await sleep(200);
      // still open after Escape (a panel): the control again closes it, as the user does
      const still = await page.evaluate((ids) => ids.some((id) => { const n = document.getElementById(id); return n && !n.hidden; }), opened);
      if (still) { await page.locator(sel).first().click({ timeout: 3000 }).catch(() => {}); await sleep(300); }
      if (await page.evaluate((ids) => ids.some((id) => { const n = document.getElementById(id); return n && !n.hidden; }), opened))
        await page.mouse.click(900, 700);
      rec.closed = await page.evaluate((ids) => !ids.some((id) => { const n = document.getElementById(id); return n && !n.hidden; }), opened);
      rec.back = await until(() => last() === "show", 3000);
    }
    out.controls.push(rec);
    // the chat back on its website for the next control (one that switched the tab, the night mode)
    await page.evaluate(() => { if (!Dock.isDock(activeTab)) openTab(Dock.TAB); });
    await until(() => last() === "show", 2000);
  }
} catch (e) { errors.push(String(e.stack || e).slice(0, 500)); }
console.log(JSON.stringify({ ...out, errors }));
await ctx.close();
process.exit(0);
