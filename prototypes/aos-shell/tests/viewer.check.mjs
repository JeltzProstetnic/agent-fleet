// The Z8 browser's viewer in a real headless Chrome (CFG-1302 S3, design §2.3–2.4; tests/test_viewer_chrome.py) on the websend desk.
// The server's /api/dock answer is given a Z8 mirror (paired, a stream configured, two tabs, one stopped by the hands); the page's
// POSTs to /api/dock with browser "z8" are recorded and answered; /browser/ws is a fake socket in the page that records what the
// client sends. Checked: the Z8 tabs are website buttons with a "Z8" chip and the hands' stop mark; a click shows that tab there
// (op show) and the viewer's video in the chat; the stream asks for its offer once init comes; another chat tab ends the stream;
// "Z8 +" opens his new-tab page there; the switch sends a new website from the chat to the Z8 browser instead of this PC's Chrome.
// Usage: node viewer.check.mjs <base> <coordinator>; prints one JSON line; exit 0.
import { existsSync, readdirSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const [base, coord] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE || readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const { chromium } = await import(pc);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const errors = [], out = {}, posts = [];
const step = async (name, f) => { process.stderr.write(`step: ${name}\n`); try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 500)}`); } };
const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--window-size=2560,1000"] });
const page = await browser.newPage({ viewport: { width: 2560, height: 1000 } });   // wide: every button in the row (the ▾ is its own step)
page.on("pageerror", (e) => errors.push("page: " + String(e.message || e).slice(0, 300)));
const Z8 = { tabs: [{ id: 21, url: "https://web.whatsapp.com/", title: "WhatsApp", active: true, window: 1 },
  { id: 22, url: "https://mail.google.com/mail/u/0/", title: "Gmail", active: false, window: 1 }], active: 21, paired: true,
  stopped: [22], mode: "viewer", stream: true };
await page.route(/\/api\/dock$/, async (r) => {
  if (r.request().method() === "POST") {
    const b = JSON.parse(r.request().postData() || "{}");
    posts.push(b);
    if (b.browser === "z8") return r.fulfill({ json: b.op === "open" ? { ok: true, created: true, tab: 30 } : { ok: true } });
    return r.fulfill({ json: { ok: false, error: "no PC browser in this check" } });
  }
  const res = await r.fetch();
  const v = await res.json();
  return r.fulfill({ json: { ...v, z8: Z8 } });
});
// the stream's socket: a fake in the page (no neko runs here), recording what the client sends
await page.addInitScript(() => {
  const Real = window.WebSocket;
  window.__z8 = { made: 0, sent: [], closed: 0 };
  window.WebSocket = class extends EventTarget {
    constructor(url, ...a) {
      if (!String(url).endsWith("/browser/ws")) return new Real(url, ...a);
      super(); this.url = url; this.readyState = 1; window.__z8.made++; window.__z8.sock = this;
      setTimeout(() => this.onmessage && this.onmessage({ data: JSON.stringify({ event: "system/init", payload: { session_id: "me",
        control_host: { has_host: false }, screen_size: { width: 1920, height: 1080, rate: 30 } } }) }), 30);
    }
    send(s) { window.__z8.sent.push(JSON.parse(s)); }
    close() { this.readyState = 3; window.__z8.closed++; this.onclose && this.onclose({ reason: "" }); }
  };
});
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs .tab[data-tab]", { timeout: 30000 });
await page.evaluate(() => dockTabsLoad(true));
const settle = () => page.waitForTimeout(450);

await step("the Z8 tabs are website buttons with a Z8 chip; the stopped one carries the red mark and Resume", async () => {
  await page.waitForSelector(".area.chat .tabs .z8-tab", { timeout: 8000 });
  out.buttons = await page.$$eval(".area.chat .tabs .z8-tab", (bs) => bs.map((b) => [b.dataset.ztab, b.querySelector(".mchip")?.textContent,
    b.title.split(" — ")[0], !!b.querySelector(".stopmark"), b.querySelector(".resume")?.dataset.afosResume || null, !b.hidden]));
  out.add = await page.$eval(".area.chat .tabs .z8-add", (b) => b.textContent).catch(() => null);
  out.switch = await page.$eval(".area.chat .tabs .z8-switch", (b) => [b.dataset.opens, b.textContent]).catch(() => null);
});
await step("a Z8 button clicked: that tab to the front there, the viewer in the chat, the stream asks for its offer", async () => {
  await page.click(".area.chat .tabs .z8-tab[data-ztab='22'] .tname");
  await settle();
  out.show = posts.filter((p) => p.browser === "z8" && p.op === "show");
  out.active = await page.evaluate(() => activeTab);
  out.video = await page.$eval(".area.chat .z8-view video", (v) => ({ w: Math.round(v.getBoundingClientRect().width), h: Math.round(v.getBoundingClientRect().height) })).catch(() => null);
  await page.waitForFunction(() => window.__z8.sent.some((m) => m.event === "signal/request"), null, { timeout: 5000 });
  out.stream = await page.evaluate(() => ({ made: window.__z8.made, url: window.__z8.sock && window.__z8.sock.url, first: window.__z8.sent[0] }));
  out.input = await page.$eval("#chat-in", (i) => [i.dataset.draft, i.placeholder]);
});
await step("another chat tab: the stream ends (no picture costs nothing)", async () => {
  await page.click(`.area.chat .tabs > .tab[data-tab='${coord}']`);
  await settle();
  out.after_other_tab = await page.evaluate(() => ({ closed: window.__z8.closed, client: !!VIEW.client, active: activeTab }));
});
await step("Z8 +: his new-tab page there, and the viewer shows", async () => {
  await page.click(".area.chat .tabs .z8-add");
  await settle();
  out.blank = posts.filter((p) => p.browser === "z8" && p.op === "open").at(-1) || null;
  out.blank_active = await page.evaluate(() => activeTab);
});
await step("the switch: a new website from the chat goes to the Z8 browser, and back to this PC's Chrome", async () => {
  const before = posts.length;
  await page.click(".area.chat .tabs .z8-switch");
  await settle();
  out.switched = await page.evaluate(() => [localStorage.getItem("afos.websitesOpenIn"), viewerOpensIn()]);
  await page.evaluate(() => openSite("https://example.org/"));
  await settle();
  out.site_z8 = posts.slice(before).filter((p) => p.op === "open").map((p) => [p.browser || "pc", p.text || null]);
  await page.click(".area.chat .tabs .z8-switch");
  await settle();
  const mid = posts.length;
  await page.evaluate(() => openSite("https://example.net/"));
  await settle();
  out.site_pc = posts.slice(mid).filter((p) => p.op === "open").map((p) => [p.browser || "pc", p.text || null]);
});
await step("a narrow window: the Z8 buttons that do not fit are entries of the ▾, and an entry shows that tab there", async () => {
  await page.setViewportSize({ width: 900, height: 1000 });
  await page.evaluate(() => { activeTab = S.coordinator; render(); });
  await settle();
  const more = await page.$(".area.chat .tabs .site-more");
  out.more = more ? await more.textContent() : null;
  if (!more) return;
  await more.click();
  await settle();
  out.menu = await page.$$eval("#webmenu .dm", (bs) => bs.map((b) => b.querySelector("span").textContent));
  const before = posts.length;
  const z = await page.$("#webmenu .dm[data-tab='z8:21']");
  if (z) { await z.click(); await settle(); }
  out.menu_show = posts.slice(before).filter((p) => p.op === "show");
});
console.log(JSON.stringify({ ...out, errors }));
await browser.close();
