// CFG-1407 and CFG-1405 in a real headless Chrome against tests/test_homequeue_chrome.py's offline server.
// CFG-1407 (the DEV 2026-12-09: the Coordinator's tab "should be titled HOME in that case", "not in capitals though"; Q-HOME-TOPBAR
// "'House'"): the Coordinator's tab reads "Home" and has no ×; the top bar's smart-home item reads "House", its tooltip and its
// placeholder dots' tooltip say House, its panel's heading too — "Home" is the Coordinator's tab alone.
// CFG-1405 (the DEV 2026-12-09: "the queued messages should appear in same color (incl background) as user text in console when in
// console mode." + "and should be same color and size in chat mode as the input box itself"): a line waiting in a session's
// send queue, measured against the input box in chat mode and against his own line in the console in console mode — also
// after he changes his line's colour in the console's settings. Prints one JSON line of what it measured.
// Usage: node tests/homequeue.check.mjs <afos-base> <shots-dir>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, shots] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-homequeue-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs .tab[data-tab]", { timeout: 30000 });
await page.waitForTimeout(400);

// ---- CFG-1407: the Coordinator's tab, and the top bar's House ----
out.coord = await page.evaluate(() => {
  const t = document.querySelector(`.area.chat .tabs .tab[data-tab='${S.coordinator}']`);
  return { key: S.coordinator, name: t?.querySelector(".tname")?.textContent ?? null, close: !!t?.querySelector(".x"), title: t?.title || "" };
});
out.others = await page.evaluate(() => [...document.querySelectorAll(".area.chat .tabs .tab[data-tab]")].filter((t) => t.dataset.tab !== S.coordinator)
  .map((t) => ({ key: t.dataset.tab, name: t.querySelector(".tname")?.textContent ?? null, close: !!t.querySelector(".x") })));
await page.waitForSelector("#topnav button[data-p='home'] .glance .gd", { timeout: 15000 });
out.house = await page.evaluate(() => {
  const b = document.querySelector("#topnav button[data-p='home']"), g = b.querySelector(".glance");
  return { label: b.querySelector(".nl").textContent, title: b.dataset.baseTitle ?? b.title, dotsTitle: g?.title || "",
    dotTitles: [...g.querySelectorAll(".gd")].map((d) => d.title) };
});
out.navLabels = await page.$$eval("#topnav button .nl", (ls) => ls.map((l) => l.textContent));
await page.click("#topnav button[data-p='home']");
await page.waitForFunction(() => document.querySelectorAll("#infra .isec h4").length >= 2, null, { timeout: 10000 });
out.housePanel = await page.$$eval("#infra .isec h4", (hs) => hs.map((h) => h.textContent));
await page.click("#topnav button[data-p='home']");
if (shots) {
  await page.locator(".area.chat .tabs").screenshot({ path: join(shots, "cfg1407-tabs.png") });
  await page.locator("#bar").screenshot({ path: join(shots, "cfg1407-topbar.png") });
}

// ---- CFG-1405: a line waiting in the waity session's send queue ----
const queue = () => page.evaluate(() => {   // one line taken by the server, one refused (the refused one keeps its red reason)
  const q = (SENDQ.waity = []);
  SendQ.took(q, SendQ.add(q, "a queued line he sent", []).id, "a queued line he sent");
  SendQ.refuse(q, SendQ.add(q, "a refused line", []).id, "waits for your answer");
  renderSendQ();
});
// the colour a node's own background paints, its layers (a gradient over its colour) over its ancestors' to the first opaque one
const measure = () => page.evaluate(() => {
  const rgba = (s) => { const m = /rgba?\(([^)]+)\)/.exec(s || ""); if (!m) return null; const v = m[1].split(/[\s,/]+/).filter(Boolean).map(Number); return [v[0], v[1], v[2], v.length > 3 ? v[3] : 1]; };
  const over = (t, b) => { const a = t[3] + b[3] * (1 - t[3]); return [0, 1, 2].map((i) => (a ? (t[i] * t[3] + b[i] * b[3] * (1 - t[3])) / a : 0)).concat(a); };
  function paint(n) {
    const layers = [];
    for (let x = n; x && x.nodeType === 1; x = x.parentElement) {
      const cs = getComputedStyle(x), g = /linear-gradient\((rgba?\([^)]+\))/.exec(cs.backgroundImage || "");
      if (g) layers.push(rgba(g[1]));
      layers.push(rgba(cs.backgroundColor));
      if (layers.at(-1)[3] >= 1) break;
    }
    return layers.reduceRight((acc, l) => over(l, acc)).slice(0, 3).map((v) => Math.round(v));
  }
  const alpha = (n) => { let a = 1; for (let x = n; x && x.nodeType === 1; x = x.parentElement) a *= parseFloat(getComputedStyle(x).opacity); return a; };
  const item = document.querySelector("#sendq .sq-item[data-state='sent']"), text = item?.querySelector(".sq-text"), st = item?.querySelector(".sq-state");
  const bad = document.querySelector("#sendq .sq-item[data-state='refused'] .sq-state");
  const input = document.querySelector("#chat-in"), user = document.querySelector("#chat-log .console .cl.user");
  const cs = (n) => (n ? getComputedStyle(n) : null);
  return { shown: !!item && item.getClientRects().length > 0, con: document.querySelector("#sendq")?.classList.contains("con") || false,
    text: { color: cs(text)?.color, size: cs(text)?.fontSize, alpha: text ? alpha(text) : null, paint: item ? paint(item) : null },
    state: { color: cs(st)?.color, size: cs(st)?.fontSize }, refused: cs(bad)?.color || null,
    input: { color: cs(input)?.color, size: cs(input)?.fontSize, alpha: input ? alpha(input) : null },
    user: user ? { color: cs(user).color, paint: paint(user), alpha: alpha(user) } : null };
});

// chat mode: the waity session's chat
await page.evaluate(() => openTab("waity"));
await page.waitForSelector("#chat-in", { timeout: 10000 });
await page.waitForFunction(() => activeTab === "waity" && document.querySelector("#sendq")?.dataset.tab === "waity", null, { timeout: 10000 });
await queue();
await page.waitForSelector("#sendq .sq-item[data-state='sent']", { timeout: 5000 });
out.chat = await measure();
if (shots) await page.locator(".area.chat").screenshot({ path: join(shots, "cfg1405-chat.png") });

// console mode, with his own colours for his lines and the console's background (CFG-1324 settings on this device)
await page.evaluate(() => localStorage.setItem("aos.console", JSON.stringify({ user: "#ffaa33", bg: "#203040" })));
await page.click(".area.chat .tabs .seg.expert button:has-text('console')");
await page.waitForSelector("#chat-log .console .cl.user", { timeout: 15000 });
await queue();
await page.waitForSelector("#sendq .sq-item[data-state='sent']", { timeout: 5000 });
out.console = await measure();
if (shots) await page.locator(".area.chat").screenshot({ path: join(shots, "cfg1405-console.png") });

// he changes his line's colour in the console's gear: the queue follows at once, as the console does
await page.click(".area.chat .tabs .congear");
await page.waitForSelector("#conpop .conset", { timeout: 5000 });
await page.$eval("#conpop .conset [data-con='user']", (n) => { n.value = "#66ddff"; n.dispatchEvent(new Event("input", { bubbles: true })); n.dispatchEvent(new Event("change", { bubbles: true })); });
await page.waitForTimeout(250);
out.changed = await measure();
console.log(JSON.stringify(out));
await ctx.close();
