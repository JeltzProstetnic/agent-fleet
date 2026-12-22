// CFG-1689 + CFG-1678 in a real headless Chrome (tests/test_central_chrome.py). The user 2026-12-22: "make sure you atempt to open
// pdfs and all review content in the central website/bhrowser widget. thats the presentation surface of the mixed desktop, which is
// why youtube usually runs there"; Q-1689-TAB "New tab, shown"; Q-1678-WHERE "Into the browser widget". A browser widget on the
// desk with a YouTube website of its own (the server's dock mirror is faked in the page: no extension, no Chrome window runs), the
// Z8 browser paired with two tabs. Checked: no Z8 control in any chat tab row and all of them in the widget's header; a PDF a session
// opens (POST /api/opens, as open-file.sh does) becomes a NEW website in that widget, lit there, YouTube's button still there, the
// chat's tab he is in unchanged; with the switch on "new: Z8" the next PDF goes to the Z8 browser by AFOS's own loopback address
// (the page is on http://localhost:<port>, so its origin is not that address) and the widget shows the Z8 browser's video; a click on
// the widget's own website takes the video away again.
// Usage: node central.check.mjs <base on localhost> <pdf> <pdf2> <shot dir>; prints one JSON line; exit 0.
import { existsSync, readdirSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const [base, pdf, pdf2, shots] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE || readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const { chromium } = await import(pc);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const errors = [], out = {}, posts = [];
const step = async (name, f) => { process.stderr.write(`step: ${name}\n`); try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 500)}`); } };
const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--window-size=2200,1000"] });
const page = await browser.newPage({ viewport: { width: 2200, height: 1000 } });
page.on("pageerror", (e) => errors.push("page: " + String(e.message || e).slice(0, 300)));
const Z8 = { tabs: [{ id: 21, url: "https://www.youtube.com/watch?v=z8", title: "YouTube on the Z8", active: true, window: 1 },
  { id: 22, url: "https://mail.google.com/mail/u/0/", title: "Gmail", active: false, window: 1 }], active: 21, paired: true,
  stopped: [], mode: "viewer", stream: true };
const mirror = { desk: null, pane: null, wins: [] };   // the PC's docked windows as the extension would report them
const win = (id, url, title) => ({ id, max: false, tabs: [{ id: id * 10 + 1, url, title, active: true, window: id }], home: { desk: mirror.desk, place: mirror.pane }, front: true });
await page.route(/\/api\/dock$/, async (r) => {
  if (r.request().method() === "POST") {
    const b = JSON.parse(r.request().postData() || "{}");
    posts.push(b);
    if (b.browser === "z8") return r.fulfill({ json: b.op === "open" ? { ok: true, created: true, tab: 30 } : { ok: true } });
    if (b.op === "open" && b.text) {   // a new docked window in the place it was asked for
      const id = 10 + mirror.wins.length;
      mirror.wins.push({ ...win(id, b.text, "UX-RATIONALE.pdf"), home: { desk: mirror.desk, place: b.place } });
      return r.fulfill({ json: { ok: true, window: id, tab: id * 10 + 1, created: true } });
    }
    return r.fulfill({ json: { ok: true } });
  }
  const v = await (await r.fetch()).json();
  const wins = mirror.wins;
  return r.fulfill({ json: { ...v, windows: wins, tabs: wins.flatMap((w) => w.tabs), current: wins.at(-1)?.id ?? null, window: !!wins.length, paired: true, z8: Z8 } });
});
await page.addInitScript(() => {   // the Z8 stream's socket: a fake (no neko runs here)
  const Real = window.WebSocket;
  window.WebSocket = class extends EventTarget {
    constructor(url, ...a) {
      if (!String(url).endsWith("/browser/ws")) return new Real(url, ...a);
      super(); this.url = url; this.readyState = 1;
    }
    send() {}
    close() { this.readyState = 3; }
  };
});
const settle = (ms = 500) => page.waitForTimeout(ms);
const api = (path, body) => page.evaluate(async ([p, b]) => (await fetch(p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(b) })).json(), [path, body]);
const z8In = (sel) => page.$$eval(`${sel} .z8-tab, ${sel} .z8-add, ${sel} .z8-switch`, (bs) => bs.map((b) => b.className.split(" ").find((c) => c.startsWith("z8-")) + ":" + (b.dataset.ztab || b.textContent)));
const paneSites = () => page.$$eval(`#desk .area.pane[data-w='${mirror.pane}'] .psites > .site-tab:not(.z8-tab)`, (bs) => bs.map((b) => [b.dataset.dtab || "z8:" + b.dataset.ztab, b.classList.contains("on")]));

await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs .tab[data-tab]", { timeout: 30000 });

await step("a browser widget on the desk, YouTube in it", async () => {
  const r = await api("/api/panes", { op: "add", tab: "web:dock", layout: { cols: ["left", "center", "c1", "right"], sides: { "pane:new": "c1" }, order: ["pane:new"] } });
  mirror.pane = r.id;
  await page.evaluate(() => load());
  mirror.desk = await page.evaluate(() => S.desktops.active);
  mirror.wins.push(win(10, "https://www.youtube.com/watch?v=abc", "YouTube"));
  await page.evaluate(() => dockTabsLoad(true));
  await page.waitForSelector(`#desk .area.pane[data-w='${mirror.pane}'] .psites .site-tab[data-dtab='10']`, { timeout: 8000 });
  out.pane = mirror.pane;
});
await step("the Z8 controls: in the widget's header, in no chat tab row", async () => {
  await page.waitForSelector(`#desk .area.pane[data-w='${mirror.pane}'] .z8-tab`, { timeout: 8000 });
  out.z8_in_chat = await z8In(".area.chat .tabs");
  out.z8_in_chatw = await z8In(".area.chatw .chatw-tabs");
  out.z8_in_pane = await z8In(`#desk .area.pane[data-w='${mirror.pane}'] .pane-hd`);
  out.active_before = await page.evaluate(() => activeTab);
});
await step("a session's PDF: a new website in the browser widget, shown; YouTube keeps its own; his chat tab stays", async () => {
  const r = await api("/api/opens", { op: "request", path: pdf, project: "waity" });
  out.answer = { ok: r.ok, place: r.place, kind: r.kind };
  await page.evaluate(() => typeof loadFS === "function" && loadFS());   // the fleet-state poll carries the open (else within 5 s)
  for (let i = 0; i < 40 && !posts.some((p) => p.op === "open" && p.text); i++) await settle(250);
  out.pc_open = posts.filter((p) => p.op === "open" && p.text && !p.browser).map((p) => [p.place, p.text]);
  await page.evaluate(() => dockTabsLoad(true));
  await settle(800);
  out.sites = await paneSites();
  out.active_after = await page.evaluate(() => activeTab);
  const href = out.pc_open[0]?.[1];
  out.served = href ? await page.evaluate(async (h) => { const x = await fetch(h); return [x.status, x.headers.get("content-type")]; }, href) : null;
  await page.screenshot({ path: join(shots, "cfg1689-central-pdf.png") });
});
await step("the switch on Z8: the next PDF goes to the Z8 browser by AFOS's loopback address, shown in the widget", async () => {
  await page.click(`#desk .area.pane[data-w='${mirror.pane}'] .z8-switch`);
  await settle();
  out.switch = await page.$eval(`#desk .area.pane[data-w='${mirror.pane}'] .z8-switch`, (b) => b.textContent);
  const r = await api("/api/opens", { op: "request", path: pdf2, project: "waity" });
  out.answer2 = { ok: r.ok, place: r.place };
  await page.evaluate(() => typeof loadFS === "function" && loadFS());
  for (let i = 0; i < 40 && !posts.some((p) => p.browser === "z8" && p.op === "open"); i++) await settle(250);
  out.z8_open = posts.filter((p) => p.browser === "z8" && p.op === "open").map((p) => p.text);
  await settle(600);
  out.z8_video = await page.$eval(`#desk .area.pane[data-w='${mirror.pane}'] .z8-view video`, (v) => Math.round(v.getBoundingClientRect().width)).catch(() => null);
  out.active_z8 = await page.evaluate(() => activeTab);
  out.z8_in_chat2 = await z8In(".area.chat .tabs");
  await page.screenshot({ path: join(shots, "cfg1689-central-z8.png") });
});
await step("the widget's own website clicked: the video goes, its website shows there", async () => {
  await page.click(`#desk .area.pane[data-w='${mirror.pane}'] .psites .site-tab[data-dtab='10'] .tname`);
  await settle();
  out.back = await page.evaluate((k) => ({ on: VIEW.on, video: !!document.querySelector(`#desk .area.pane[data-w='${k}'] .z8-view`),
    slot: !!document.querySelector(`#desk .area.pane[data-w='${k}'] .dockslot`) }), mirror.pane);
});
console.log(JSON.stringify({ ...out, errors }));
await browser.close();
