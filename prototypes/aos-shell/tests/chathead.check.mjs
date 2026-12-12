// The chat widget's header, its "+" and the docked browser's buttons, in a real Chromium, offline (UN-093 CFG-1228, UN-090
// CFG-1219, CFG-1328; fix rounds 2026-12-07): the session tabs carry 3-letter short names (the Coordinator's without
// "<name> · "); hovering the header hides "Coordinator" and shows the user's bookmarks bar as icons only, in its order with
// its folders (the DEV: "use my bar order for now and include the folders"), the rest under a ▾; the chat input stays below
// the browser and its line names the page the user views; a
// bookmark, "+" › Website (a blank Chrome tab: "the plus website should just open a blank chrome page") and the
// Entertainment widget's YouTube button each add a website to the docked browser (POST /api/dock op open); the docked
// windows (seeded into the server's mirror by the pytest side) are one button per website AFOS opened — each a window of its
// own, never merged by site, a page a site opened itself a tab of its window (CFG-1401 and its part 2, the DEV: "chrome has its
// own control for sub-tabs", Q-1401-WINDOWS "One window per AFOS tab") — the ones that do not fit under "+N ▾" (the DEV: "open
// tabs show up to a certain number"). No extension here: the browser cannot open, which the slot says.
// Env: AOS_CH_BASE (the AFOS server), AOS_CH_SITE (a local fixture site, also a bookmark). Prints one JSON line; exit 0.
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const { AOS_CH_BASE: base, AOS_CH_SITE: site } = process.env;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const errors = [], out = {}, docks = [];
const step = async (name, f) => { try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 400)}`); } };

const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-chathead-")),
  // 2300 px: since CFG-1357 the chat view's row carries its settings gear (28 px) as the console view's always did — at 2200 px
  // that left room for one website button only, and the fit below is measured with at least two shown
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2300, height: 1100 } });
const page = await ctx.newPage();
page.on("pageerror", (e) => errors.push("page: " + String(e.message || e).slice(0, 200)));
const chats = [];
page.on("request", (q) => {
  if (q.url().endsWith("/api/dock") && q.method() === "POST") docks.push(JSON.parse(q.postData() || "{}"));
  if (q.url().endsWith("/api/chat") && q.method() === "POST") chats.push(JSON.parse(q.postData() || "{}"));
});
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs", { timeout: 30000 });
await page.waitForFunction(() => APPS.favourites.length > 0, null, { timeout: 15000 });
const opens = () => docks.filter((d) => d.op === "open");
const labels = () => page.$$eval(".area.chat .tabs .tab[data-tab]", (ts) => ts.map((t) => [t.dataset.tab, t.querySelector(".tname")?.textContent ?? null, t.title]));
const geoOk = (d) => !!d && !!d.slot && d.slot.width > 0 && !!d.inner && d.inner.width > 0 && !!d.at && "x" in d.at && !("bounds" in d);

await step("short names", async () => {
  await page.evaluate(() => { for (const p of ["eMotion", "eMotion.implementation", "agent-fleet", "agent-fleet-pro", "agent-fleet-mobile", "alpha"]) openTab(p); openTab(S.coordinator); });
  await sleep(300);
  out.tabs = await labels();
  out.coord_text = await page.$eval(`.area.chat .tabs .tab[data-tab='${await page.evaluate(() => S.coordinator)}']`, (t) => t.textContent);
  out.coord_name = await page.evaluate(() => coordName());   // the Coordinator's name, which its tab does not carry
});
await step("hover: his bar — icons only, his order, folders with their items, the rest under ▾", async () => {
  const head = ".area.chat > h2";
  out.before = await page.$eval(head, (h) => ({ title: getComputedStyle(h.querySelector(".ctitle")).display !== "none" ? h.querySelector(".ctitle").textContent : null,
    bar: getComputedStyle(h.querySelector(".bmbar")).display }));
  await page.hover(head, { position: { x: 30, y: 6 } });   // the header where the word is (hovering the word itself hides it)
  await sleep(300);
  out.hover = await page.$eval(head, (h) => {
    const items = [...h.querySelectorAll(".bmbar > .bmitem")], bar = h.querySelector(".bmbar");
    return { title: getComputedStyle(h.querySelector(".ctitle")).display, bar: getComputedStyle(bar).display,
      order: items.map((b) => b.dataset.url || "folder:" + b.dataset.folder),
      shown: items.filter((b) => !b.hidden).length, text: items.map((b) => b.textContent).join(""),
      tips: items.slice(0, 4).map((b) => b.title.split(" — ")[0]), icons: items.slice(0, 4).map((b) => !!b.querySelector("img, svg")),
      more: !!h.querySelector(".bmbar > .bmmore:not([hidden])"), fits: bar.scrollWidth <= bar.clientWidth + 1 };
  });
  await page.click(head + " .bmbar > .bmitem[data-folder='News']");
  await page.waitForSelector("#bmmenu:not([hidden])", { timeout: 3000 });
  out.news = await page.$$eval("#bmmenu > .bmrow", (rs) => rs.map((r) => r.textContent.trim()));
  out.bar_while_menu = await page.$eval(head + " .bmbar", (b) => getComputedStyle(b).display);   // the menu keeps the bar up
  await page.click("#bmmenu .bmrow[data-folder='Tech']");
  out.tech = await page.$$eval("#bmmenu .bmsub:not([hidden]) > .bmrow", (rs) => rs.map((r) => r.textContent.trim()));
  await page.mouse.click(5, 1090);
  out.menu_closed = await page.$eval("#bmmenu", (m) => m.hidden);
  await page.hover(head, { position: { x: 30, y: 6 } });
  await sleep(200);
  await page.click(head + " .bmbar > .bmmore");
  await page.waitForSelector("#bmmenu:not([hidden])", { timeout: 3000 });
  out.overflow = await page.$$eval("#bmmenu > .bmrow", (rs) => rs.map((r) => r.textContent.trim()));
  await page.mouse.click(5, 1090);
});
await step("a bookmark adds a tab to the docked browser", async () => {
  await page.hover(".area.chat > h2", { position: { x: 30, y: 6 } });
  await page.click(".area.chat > h2 .bmbar .bmlink[data-url='" + site + "']");
  await page.waitForFunction(() => Dock.isDock(activeTab), null, { timeout: 5000 });
  await page.waitForFunction(() => /AFOS hands/.test(document.querySelector(".dockslot .docknote")?.textContent || ""), null, { timeout: 8000 });
  out.bookmark_open = opens().at(-1);
  out.slot_note = await page.$eval(".dockslot .docknote", (n) => n.textContent);
});
await step("+ › Website: a blank Chrome tab at once; Project session…; a placeholder", async () => {
  await page.evaluate(() => openTab(S.coordinator));
  await page.click(".area.chat .tab-add");
  await page.waitForSelector("#tabmenu:not([hidden])", { timeout: 3000 });
  out.menu = await page.$$eval("#tabmenu > *", (xs) => xs.map((x) => x.dataset.kind || x.textContent.trim()));
  out.menu_nyi = await page.$$eval("#tabmenu [data-nyi]", (xs) => xs.map((x) => x.dataset.nyi));
  const before = opens().length;
  await page.click("#tabmenu [data-kind='website']");
  for (let i = 0; i < 40 && opens().length === before; i++) await sleep(100);
  out.website_open = opens().at(-1);
  out.menu_after = await page.$eval("#tabmenu", (m) => m.hidden);
  await page.evaluate(() => openTab(S.coordinator));
  await page.click(".area.chat .tab-add");
  await page.fill("#tabmenu input[data-kind='session']", "alpha");
  await page.press("#tabmenu input[data-kind='session']", "Enter");
  await sleep(300);
  out.session_tab = await page.evaluate(() => activeTab);
  await page.click(".area.chat .tab-add");
  await page.click("#tabmenu [data-nyi='newtab-person']");
  out.person_toast = await page.$eval("#toast", (t) => t.textContent);
});
await step("the Entertainment widget's YouTube button: a new tab each time", async () => {
  const before = opens().length;
  await page.evaluate(() => openTab(S.coordinator));
  await page.click(".area.entertainment .srcs .es:has-text('YouTube')");
  for (let i = 0; i < 40 && opens().length === before; i++) await sleep(100);
  await page.evaluate(() => openTab(S.coordinator));
  await page.click(".area.entertainment .srcs .es:has-text('YouTube')");
  for (let i = 0; i < 40 && opens().length < before + 2; i++) await sleep(100);
  out.youtube_opens = opens().slice(before).map((d) => d.text);
  out.youtube_active = await page.evaluate(() => activeTab);
});
await step("the docked windows as buttons: one per website AFOS opened, never merged by site, '+N ▾' for the rest", async () => {
  await page.evaluate(() => openTab(S.coordinator));
  await page.waitForFunction(() => dockTabs().length > 0 && document.querySelector(".area.chat .tabs .site-tab"), null, { timeout: 8000 });
  await sleep(300);
  out.buttons = await page.$eval(".area.chat .tabs", (row) => ({
    sites: [...row.querySelectorAll(".site-tab")].map((b) => b.dataset.site),
    keys: [...row.querySelectorAll(".site-tab")].map((b) => Number(b.dataset.dtab)),
    shown: [...row.querySelectorAll(".site-tab:not([hidden])")].map((b) => Number(b.dataset.dtab)),
    labels: [...row.querySelectorAll(".site-tab")].map((b) => b.querySelector(".tname").textContent),
    on: [...row.querySelectorAll(".site-tab.on")].map((b) => Number(b.dataset.dtab)),
    titles: [...row.querySelectorAll(".site-tab")].slice(0, 2).map((b) => b.title),
    more: row.querySelector(".site-more")?.textContent || null, fits: row.scrollWidth <= row.clientWidth,
    site_menus: row.querySelectorAll(".site-tab .more").length }));
  await page.click(".area.chat .tabs .site-tab[data-dtab='10']");   // the browser in the chat: the lit one is the website shown
  await page.waitForFunction(() => Dock.isDock(activeTab), null, { timeout: 5000 });
  out.on_browser = await page.$$eval(".area.chat .tabs .site-tab.on", (bs) => bs.map((b) => Number(b.dataset.dtab)));
  if (process.env.AOS_CH_SHOT) await page.locator(".area.chat .tabs").screenshot({ path: process.env.AOS_CH_SHOT });   // CFG-1401's row
  await page.evaluate(() => openTab(S.coordinator));
  await page.click(".area.chat .tabs .site-more");
  await page.waitForSelector("#webmenu:not([hidden])", { timeout: 3000 });
  out.more_menu = await page.$$eval("#webmenu .dm", (ds) => ds.map((d) => Number(d.dataset.tab)));
  const before = docks.length;
  await page.click("#webmenu .dm");
  // lit at once (no extension here: the show fails, and the next look at the server's mirror lights the one it shows again)
  out.on_after = await page.evaluate(() => dockGroups().filter((g) => g.active).map((g) => g.key));
  for (let i = 0; i < 40 && docks.length === before; i++) await sleep(100);
  out.activate = docks.slice(before).find((d) => d.op === "show") || null;
  out.active_after = await page.evaluate(() => activeTab);
  await page.click(".area.chat .tabs .site-tab[data-dtab='10']");   // back to the first website for the chat line below
});
await step("the chat input stays below the browser and tells the Coordinator which page he is viewing", async () => {
  // the DEV: "there is no chat control below, so how would i tell you in afos that you should fill out a form on the page i am
  // viewing right now?"
  out.layout = await page.evaluate(() => { const s = document.querySelector(".area.chat .dockslot")?.getBoundingClientRect();
    const b = document.querySelector(".area.chat .chat.site .chatbar")?.getBoundingClientRect();
    return s && b ? { slot_bottom: s.bottom, bar_top: b.top, bar_height: b.height } : null; });
  await page.fill(".area.chat .chat.site #chat-in", "fill the rest of this form");
  await page.press(".area.chat .chat.site #chat-in", "Enter");
  for (let i = 0; i < 40 && !chats.length; i++) await sleep(100);
  out.chat = chats.at(-1) || null;
  out.chat_toast = await page.$eval("#toast", (t) => t.textContent);
});
out.geo_ok = opens().every(geoOk);
out.opens_and_shows = docks.filter((d) => d.op === "open" || d.op === "show");   // CFG-1409: each carries AFOS's area between its bars
// CFG-1454 (the user 2026-12-11: "the normal website widget still missing the favorites in the title bar (should be equivalent to
// coordinator title bar)"): a Website widget's header and a chat widget's — the same bar on hover in place of the site or the
// name, the header's height unchanged (CFG-1372); a bookmark opens in that widget: the Website widget goes there, the chat widget
// opens it as a website of its own
await step("a Website widget's and a chat widget's header: his bar on hover, a bookmark opens there", async () => {
  const webs = [];
  page.on("request", (q) => { if (q.url().endsWith("/api/web") && q.method() === "POST") webs.push(JSON.parse(q.postData() || "{}")); });
  const ids = await page.evaluate(async () => {
    const add = async (key) => { const r = await api("/api/empty", { op: "add" }); await load(); return (await api("/api/widget", { op: "fill", id: r.id, key, ...placed(r.id) })).key; };
    const web = await add("web"), cw = await add("chat");
    await load();
    return { web, cw };
  });
  await sleep(600);
  const look = (sel, title) => page.$eval(sel, (h, title) => {
    const t = h.querySelector(title), bar = h.querySelector(".bmbar");
    return { title: t ? getComputedStyle(t).display : null, bar: bar ? getComputedStyle(bar).display : null, height: Math.round(h.getBoundingClientRect().height * 10) / 10,
      order: bar ? [...bar.querySelectorAll(":scope > .bmitem")].map((b) => b.dataset.url || "folder:" + b.dataset.folder) : [] };
  }, title);
  const W = `#desk .area[data-w='${ids.web}'] > h2`, C = `#desk .area[data-w='${ids.cw}'] > h2`;
  await page.mouse.move(5, 5);
  out.fav = { ids, webBefore: await look(W, ".webhead"), chatwBefore: await look(C, ".ctitle") };
  await page.hover(W, { position: { x: 6, y: 6 } });
  await sleep(300);
  out.fav.webHover = await look(W, ".webhead");
  await page.click(`${W} .bmbar .bmlink[data-url='https://github.com/']`);
  for (let i = 0; i < 30 && !webs.length; i++) await sleep(100);
  out.fav.webGo = webs.at(-1) || null;
  await page.mouse.move(5, 5);
  await sleep(200);
  await page.hover(C, { position: { x: 6, y: 6 } });
  await sleep(300);
  out.fav.chatwHover = await look(C, ".ctitle");
  const before = docks.length;
  await page.click(`${C} .bmbar .bmlink[data-url='https://github.com/']`);
  for (let i = 0; i < 30 && docks.length === before; i++) await sleep(100);
  out.fav.chatwOpen = docks.slice(before).find((d) => d.op === "open") || null;
});
console.log(JSON.stringify({ ...out, errors }));
await ctx.close();
