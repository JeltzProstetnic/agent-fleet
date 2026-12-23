// CFG-1676 (the user 2026-12-22: "screenshot only the browser, not the page within. the page within becomes a symbol or something
// on widget background color, the browser controls and title bar etc appear to stay"; Q-1676-FRAME "Drawn frame"). A docked
// website's window is an OS window over the page; while a top-bar menu is open it steps aside (CFG-1587) and, before this, the
// place simply went empty — "the browser vanishes". Now AFOS draws the frame in its place from the mirror it has: here, in a real
// headless Chrome against a throwaway AFOS server (tests/test_dockframe_chrome.py), without the extension — GET /api/dock is
// answered with one docked window of three tabs in the chat, every POST /api/dock recorded instead of relayed.
//   shown   — the window on the screen: no frame drawn
//   covered — a top-bar menu open: the window hidden, the frame exactly over the slot, its tabs, the active one lit, the address
//             with the host emphasised, the page area the widget's colour with one symbol in its middle; a screenshot
//   back    — the menu closed: the window shown again, the frame gone
// Usage: node tests/dockframe.check.mjs <afos-base> <screenshot.png>   → prints one JSON line
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, shot] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const errors = [], out = {};
setTimeout(() => { console.log(JSON.stringify({ ...out, errors: [...errors, "watchdog: the check ran out of time"] })); process.exit(0); }, 120000).unref();
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-dockframe-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1800, height: 1000 } });
const page = await ctx.newPage();
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const WIN = 7;
const TABS = [{ id: 1, url: "https://mail.example.org/inbox?x=1", title: "Inbox — Mail", active: false },
  { id: 2, url: "https://www.example.org/docs/page", title: "Example docs", active: true },
  { id: 3, url: "", title: "", active: false }];
const ops = [];
await page.route("**/api/dock", async (route) => {
  const r = route.request();
  if (r.method() === "GET") {
    const desk = await page.evaluate(() => (typeof dockDesk === "function" ? dockDesk() : null)).catch(() => null);
    return route.fulfill({ json: { windows: [{ id: WIN, tabs: TABS, max: false, front: true, home: { desk, place: "chat" } }], current: WIN } });
  }
  let b = {};
  try { b = JSON.parse(r.postData() || "{}"); } catch {}
  ops.push(b);
  return route.fulfill({ json: { ok: true, win: WIN } });
});
const sleep = (ms) => new Promise((res) => setTimeout(res, ms));
const until = async (f, ms = 3000) => { const t0 = Date.now(); for (;;) { if (await f()) return true; if (Date.now() - t0 > ms) return false; await sleep(50); } };
const last = () => { for (let i = ops.length - 1; i >= 0; i--) if (ops[i].win === WIN && (ops[i].op === "show" || ops[i].op === "hide")) return ops[i].op; return null; };
// what the page draws: the chat's slot, and the frame in it (its parts' rects, texts and colours) — null when none is shown
const look = () => page.evaluate(() => {
  const box = (n) => { if (!n || !n.getClientRects().length) return null; const r = n.getBoundingClientRect(); return { left: r.left, top: r.top, width: r.width, height: r.height }; };
  const slot = document.querySelector(".area.chat .dockslot"), f = slot && slot.querySelector(".dockframe");
  const vis = !!f && !f.hidden && f.getClientRects().length > 0;
  if (!vis) return { slot: box(slot), frame: null };
  const pg = f.querySelector(".df-page"), sym = f.querySelector(".df-sym"), host = f.querySelector(".df-host");
  const area = slot.closest(".area");
  return { slot: box(slot), frame: box(f), strip: box(f.querySelector(".df-strip")), bar: box(f.querySelector(".df-bar")), page: box(pg), sym: box(sym),
    symSrc: sym && sym.getAttribute("src"), tabs: [...f.querySelectorAll(".df-tab")].map((t) => ({ title: t.textContent.trim(), on: t.classList.contains("on"),
      icon: !!t.querySelector("img[src]") })), addr: f.querySelector(".df-addr")?.textContent, host: host?.textContent,
    hostWeight: host ? getComputedStyle(host).fontWeight : null, restWeight: getComputedStyle(f.querySelector(".df-rest")).fontWeight,
    pageBg: getComputedStyle(pg).backgroundImage + " | " + getComputedStyle(pg).backgroundColor, areaBg: getComputedStyle(area).backgroundImage,
    pointer: getComputedStyle(f).pointerEvents };
});

try {
  await page.goto(base + "/", { waitUntil: "domcontentloaded" });
  await page.waitForSelector("#taskbar", { timeout: 30000 });
  await page.waitForFunction(() => typeof S !== "undefined" && S && typeof FS !== "undefined" && FS && document.querySelector("#chat-in"), null, { timeout: 30000 });
  await page.waitForTimeout(800);
  await page.evaluate(async () => { await dockTabsLoad(true); openTab(Dock.TAB); });
  out.shown_first = await until(() => last() === "show", 5000);
  await sleep(300);
  out.shown = await look();
  const n0 = ops.length;
  await page.locator("#bar [data-tr='power']").first().click({ timeout: 3000 });
  out.menu_open = await page.evaluate(() => { const m = document.getElementById("powermenu"); return !!m && !m.hidden; });
  out.hid = await until(() => ops.slice(n0).some((o) => o.win === WIN && o.op === "hide") && last() === "hide", 3000);
  await until(async () => !!(await look()).frame, 2000);
  out.covered = await look();
  await page.screenshot({ path: shot });
  await page.keyboard.press("Escape");
  await sleep(200);
  if (await page.evaluate(() => !document.getElementById("powermenu")?.hidden)) await page.mouse.click(900, 700);
  out.menu_closed = await page.evaluate(() => !!document.getElementById("powermenu")?.hidden);
  out.back = await until(() => last() === "show", 3000);
  await sleep(100);
  out.after = await look();
} catch (e) { errors.push(String(e.stack || e).slice(0, 500)); }
console.log(JSON.stringify({ ...out, errors }));
await ctx.close();
process.exit(0);
