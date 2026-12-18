// The docked browser (CFG-1328, the DEV Q-1328-9; fix round 2026-12-07; CFG-1401 part 2; CFG-1409) in a real Chromium, offline: a
// throwaway AFOS server (the pytest side; its owner helper a fake that records what it was asked) pairs with the unpacked
// afos-hands extension. The AFOS page opens websites; each is a normal Chrome window of its own (tab strip, address bar — the DEV:
// "the browser should keep its adress bar and the favorites bar, as well as the open tabs bar if any"; Q-1401-WINDOWS "One
// window per AFOS tab", his words: "the plus website in the top row of the coordinator menu should open a new tab, not merge
// websites into the same chrome pseudo tab. the favorites also. chrome has its own control for sub-tabs"), placed exactly
// where the slot is — computed here from what Chrome itself reports (the AFOS window's bounds, the AFOS tab's zoom, the page's
// slot) and compared with the window's real bounds, also at 80 %. The docked windows are the chat's website buttons, one per
// website AFOS opened, never merged by site; a page a site opens itself, or a tab he opens in Chrome himself, is a tab of its
// window; a click shows that website's window and the one shown steps aside; another chat tab, AFOS's "+" menu over the slot
// or a hidden page minimize it (no Windows helper here); a tab he closes takes its button with its window when it was the last;
// closing the window shown takes its button and the chat goes back to Home. Measured for the record: off-screen bounds.
// CFG-1399: a move or minimize that is not AFOS's own is put back at once; hidden, it is left alone. CFG-1409: his maximize
// fills AFOS between its top and bottom bar, the next one puts it back into the chat. CFG-1388: an extension reload
// (chrome://extensions → Reload, developer mode on as in his Chrome) in the middle of a docked session keeps every window
// linked — its buttons, its stop, its watch — and a new website is still a window of its own.
// Env: AOS_DOCK_BASE, AOS_DOCK_PAIRING, AOS_DOCK_A, AOS_DOCK_B (one fixture site as 127.0.0.1 and as localhost);
// AOS_DOCK_EXT: another copy of the extension (to see this check fail against an older worker); AOS_DOCK_SHOTS: a folder for
// screenshots of the AFOS page in the docked states (the docked windows themselves are not in a page screenshot).
// Prints one JSON line; exit 0.
import http from "node:http";
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const ext = process.env.AOS_DOCK_EXT || join(here, "..", "extension", "afos-hands");
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const { AOS_DOCK_BASE: base, AOS_DOCK_PAIRING: pairing, AOS_DOCK_A: A, AOS_DOCK_B: B, AOS_DOCK_SHOTS: shots } = process.env;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const errors = [], out = {};
const step = async (name, f) => { try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 400)}`); } };

const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-dock-")), {
  executablePath: exe, headless: true, chromiumSandbox: true, viewport: null,
  // a headless screen as big as the window (its default 800×600 makes Chromium refuse the bounds: "Bounds must be at least
  // 50% within visible screen space")
  args: [`--disable-extensions-except=${ext}`, `--load-extension=${ext}`, "--screen-info={0,0 1920x1200}",
    "--window-size=1600,1000", "--window-position=0,0"] });
let sw = ctx.serviceWorkers()[0];
if (!sw) sw = await ctx.waitForEvent("serviceworker", { timeout: 15000 });
const port = new URL(base).port;
await sw.evaluate((cfg) => chrome.storage.local.set(cfg), { server: `ws://127.0.0.1:${port}/api/hands`, token: pairing });
const until = async (f, ms = 10000) => { const t0 = Date.now(); for (;;) { const v = await f(); if (v) return v; if (Date.now() - t0 > ms) return v; await sleep(100); } };
out.paired = await until(async () => ((await sw.evaluate(() => chrome.storage.local.get("state"))).state || {}).state === "connected");
const info = (id) => sw.evaluate(async (id) => { const w = await chrome.windows.get(id, { populate: true });
  return { id: w.id, type: w.type, state: w.state, left: w.left, top: w.top, width: w.width, height: w.height,
    tabs: w.tabs.map((t) => ({ id: t.id, url: t.url || t.pendingUrl, active: t.active })) }; }, id).catch(() => null);
const dock = async () => { const id = await sw.evaluate(() => dockWin); return id === null ? null : info(id); };   // the website AFOS shows
const docked = async () => Promise.all((await sw.evaluate(() => [...docks.keys()])).map(info));   // every docked window
const winOf = async (suffix) => (await docked()).find((w) => w && w.tabs.some((t) => (t.url || "").endsWith(suffix))) || null;
const box = (w) => w && { left: w.left, top: w.top, width: w.width, height: w.height };
const normals = () => sw.evaluate(async () => (await chrome.windows.getAll()).filter((w) => w.type === "normal").length);
const state = async (want) => until(async () => { const w = await dock(); return w && w.state === want ? want : null; }, 5000) || (await dock())?.state;
const stateOf = async (id, want) => until(async () => { const w = await info(id); return w && w.state === want ? want : null; }, 5000) || (await info(id))?.state;
// a screenshot of the AFOS page with the docked window shown drawn where it really is (its bounds back in the page's CSS px:
// a separate window is in no page screenshot)
const shot = async (name) => {
  if (!shots) return;
  try {
    const w = await dock();
    const a = await sw.evaluate(async (origin) => { const t = (await chrome.tabs.query({ active: true })).find((x) => x.url.startsWith(origin) && !docks.has(x.windowId));
      return { win: await chrome.windows.get(t.windowId), zoom: await chrome.tabs.getZoom(t.id) }; }, base);
    await page.evaluate(({ w, a }) => {
      const z = a.zoom, side = (a.win.width - innerWidth * z) / 2, chromeH = a.win.height - innerHeight * z - side;
      const d = document.createElement("div");
      d.id = "shot-outline";
      Object.assign(d.style, { position: "fixed", zIndex: 99999, pointerEvents: "none", outline: "3px dashed #ff3df0", background: "rgba(255,61,240,0.12)",
        left: `${(w.left - a.win.left - side) / z}px`, top: `${(w.top - a.win.top - chromeH) / z}px`, width: `${w.width / z}px`, height: `${w.height / z}px`,
        color: "#ff3df0", font: "bold 16px sans-serif", padding: "6px" });
      d.textContent = `docked window (${w.tabs.map((t) => new URL(t.url).pathname).join(", ")}) — ${w.state}`;
      document.body.append(d);
    }, { w, a });
    await page.screenshot({ path: join(shots, `cfg1401p2-${name}.png`) });
    await page.evaluate(() => document.getElementById("shot-outline")?.remove());
  } catch (e) { errors.push("shot: " + e.message); }
};

const page = (await ctx.pages())[0] || await ctx.newPage();
page.on("pageerror", (e) => errors.push("page: " + String(e.message || e).slice(0, 200)));
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat .tabs", { timeout: 30000 });
// where a CSS rect of the page is on the screen, from what Chrome itself reports: the AFOS window's bounds and the AFOS tab's zoom
const onScreen = async (which) => {
  const m = await page.evaluate((w) => ({ r: w === "area" ? dockAreaRect() : dockSlot(), inner: { width: innerWidth, height: innerHeight } }), which);
  const a = await sw.evaluate(async (origin) => { const t = (await chrome.tabs.query({ active: true })).find((x) => x.url.startsWith(origin) && !docks.has(x.windowId));
    return { win: await chrome.windows.get(t.windowId), zoom: await chrome.tabs.getZoom(t.id), tab: t.id }; }, base);
  const z = a.zoom, side = (a.win.width - m.inner.width * z) / 2, chromeH = a.win.height - m.inner.height * z - side;
  return { zoom: z, tab: a.tab, box: { left: Math.round(a.win.left + side + m.r.left * z), top: Math.round(a.win.top + chromeH + m.r.top * z),
    width: Math.round(m.r.width * z), height: Math.round(m.r.height * z) } };
};
const expected = () => onScreen("slot");
const buttons = () => page.$$eval(".area.chat .tabs .site-tab", (bs) => bs.map((b) => [b.dataset.site, !!b.querySelector(".more"), b.classList.contains("on")]));
const btn = async (suffix) => `.area.chat .tabs .site-tab[data-dtab='${(await winOf(suffix))?.id}']`;

await step("open: one normal window, on the marker page first, placed over the slot", async () => {
  const seen = [];
  await page.evaluate((u) => openSite(u), A + "a1");
  out.loaded = await until(async () => { const w = await dock(); if (w) seen.push(w.tabs[0]?.url); return w && (w.tabs[0]?.url || "").startsWith(A) ? w : null; }, 10000);
  out.marker_seen = seen.some((u) => /\/dock\.html#AFOS%20dock%20[0-9a-f]{12}$/.test(u || ""));
  await sleep(500);
  out.type = (await dock())?.type;
  out.expected = (await expected()).box;
  out.window = box(await dock());
  out.hands_listed = await sw.evaluate((t) => opened.has(t), out.loaded?.tabs[0]?.id);
});
await step("CFG-1401 part 2: every website a window of its own, one button each — never merged by site; the one shown before steps aside", async () => {
  await page.evaluate((u) => openSite(u), A + "a2");
  await until(async () => (await docked()).length === 2 && (await dock())?.tabs[0]?.url?.endsWith("/a2"), 8000);
  await page.evaluate((u) => openSite(u), B + "b");
  await until(async () => (await docked()).length === 3 && (await dock())?.tabs[0]?.url?.startsWith(B), 8000);
  out.normal_windows = await normals();   // AFOS's own and three docked ones
  out.docked_tabs = (await docked()).map((w) => w.tabs.map((t) => t.url.replace(/^https?:\/\/[^/]+\//, "")));
  out.states = (await docked()).map((w) => w.state);   // no Windows helper here: the ones not shown are minimized
  out.b_box = box(await dock());
  out.buttons = await until(async () => { const b = await buttons(); return b.length === 3 ? b : null; }, 6000) || await buttons();
  await shot("three-websites");
});
await step("a button shows its website's window over the slot; the one shown steps aside", async () => {
  const a1 = await winOf("/a1");
  await page.click(await btn("/a1"));
  out.front = await until(async () => { const w = await dock(); return w && w.id === a1.id && w.state === "normal" ? w.tabs[0].url : null; }, 5000);
  out.front_box = box(await info(a1.id));
  out.b_after = await stateOf((await winOf("/b")).id, "minimized");
  out.lit = await until(async () => { const b = await buttons(); return b.findIndex((x) => x[2]) === 0 ? b : null; }, 4000) || await buttons();
  await shot("switched-to-first");
});
// CFG-1401 (the DEV: "chrome has its own control for sub-tabs"): a page a site opens itself — Chrome puts it into its opener's
// window — is no chat tab of its own; its window's button stays the lit one
await step("CFG-1401: a page the site opens itself is a tab of its window", async () => {
  const w = await winOf("/a1");
  await sw.evaluate(async ([win, id, u]) => { await chrome.tabs.create({ windowId: win, openerTabId: id, url: u }); }, [w.id, w.tabs[0].id, A + "a1-popup"]);
  await until(async () => ((await winOf("/a1"))?.tabs.length === 2), 8000);
  await sleep(2600);   // the page's 2-s look at the docked windows
  out.sub_buttons = await buttons();
  out.sub_tabs = (await winOf("/a1")).tabs.map((t) => t.url.replace(/^https?:\/\/[^/]+\//, ""));
  await sw.evaluate(async (id) => chrome.tabs.update(id, { active: true }), w.tabs[0].id);   // the page AFOS opened in front again
});
// Q-1328-11 / Q-1328-11-WHERE: a docked tab the fleet's hands were stopped in — his Esc, here the worker's own stop with the
// user's reason (tests/hands_ext.check.mjs presses the real Esc) — shows a red "stopped" mark with Resume on its website
// button, and the banner "Fleet stopped here — Resume" in the page; his click on that Resume (the AFOS page → the server →
// the extension) lifts it: the mark and the banner go.
const bannerIn = (tab) => sw.evaluate(async (id) => (await chrome.scripting.executeScript({ target: { tabId: id },
  func: () => document.getElementById("afos-hands-stopped")?.getAttribute("data-afos-hands-text") || null }))[0].result, tab).catch((e) => "error: " + e.message);
const marks = () => page.$$eval(".area.chat .tabs .site-tab.stopped", (bs) => bs.map((b) => [b.dataset.site, b.querySelector(".stopmark")?.textContent || "",
  b.querySelector(".resume")?.textContent || "", b.querySelector(".resume")?.getAttribute("data-afos-resume") || "", getComputedStyle(b.querySelector(".stopmark") || b).color]));
await step("Q-1328-11: a stopped docked tab — the red mark with Resume on its button, the banner in its page; his Resume lifts both", async () => {
  const t = (await winOf("/a1")).tabs.find((x) => x.url.endsWith("/a1")).id;
  out.stopped_tab = t;
  await sw.evaluate((id) => markStopped(id, USER_STOP), t);
  out.mark = await until(async () => { const m = await marks(); return m.length ? m : null; }, 8000) || await marks();
  out.banner_on = await until(() => bannerIn(t), 5000);
  // review F1 (2026-12-08): a local process (a caller with the token) can fake the AFOS page's Origin header — the server
  // lets it through, the extension does not: no press of his on that Resume in the AFOS tab
  out.forged = await new Promise((res) => {
    const u = new URL(base + "/api/hands/resume"), data = JSON.stringify({ tab: t });
    const q = http.request({ host: u.hostname, port: u.port, path: u.pathname, method: "POST",
      headers: { "Content-Type": "application/json", Origin: base, "Sec-Fetch-Site": "same-origin", "Content-Length": Buffer.byteLength(data) } },
    (r) => { let b = ""; r.on("data", (c) => { b += c; }); r.on("end", () => res({ status: r.statusCode, body: JSON.parse(b || "{}") })); });
    q.on("error", (e) => res({ error: String(e) })); q.end(data);
  });
  await sleep(300);
  out.mark_after_forged = (await marks()).length;
  await page.click(".area.chat .tabs .site-tab.stopped .resume");
  out.mark_after = await until(async () => ((await marks()).length ? null : "none"), 8000) || JSON.stringify(await marks());
  out.banner_after = await bannerIn(t);
  out.worker_stopped = await sw.evaluate(() => [...stopped.keys()]);
});
await step("another chat tab or AFOS's menu over the slot minimize it; a button brings its website back in place", async () => {
  await page.evaluate(() => openTab(S.coordinator));
  out.after_coordinator = await state("minimized");
  await page.click(".area.chat .tabs .site-tab[data-site='localhost']");
  out.back = await state("normal");
  out.back_box = box(await dock());
  out.back_front = (await dock())?.tabs.find((t) => t.active)?.url;
  await page.click(".area.chat .tab-add");
  out.menu_state = await state("minimized");
  await page.keyboard.press("Escape");
  await page.mouse.click(5, 5);
  out.menu_closed_state = await state("normal");
});
await step("Chrome's own zoom: at 80 % the window still lands on the slot", async () => {
  const e = await expected();
  await sw.evaluate((t) => chrome.tabs.setZoom(t, 0.8), e.tab);
  out.zoomed = await until(async () => { const x = await expected(); const w = box(await dock());
    return x.zoom === 0.8 && JSON.stringify(w) === JSON.stringify(x.box) ? { want: x.box, got: w } : null; }, 8000) || { want: (await expected()).box, got: box(await dock()) };
  await sw.evaluate((t) => chrome.tabs.setZoom(t, 1), e.tab);
  await sleep(800);
});
// the page hidden while its tab is still the one in front of a window not minimized — on Windows: a window over it (his
// maximize of the docked window itself, CFG-1409 reopened) — is a covered page, not a page gone: the window stays
const cover = (on) => page.evaluate((on) => {
  if (on) Object.defineProperty(document, "visibilityState", { configurable: true, get: () => "hidden" }); else delete document.visibilityState;
  document.dispatchEvent(new Event("visibilitychange")); }, on);
await step("a covered AFOS page keeps it; another tab in AFOS's window minimizes it", async () => {
  await cover(true);
  await sleep(800);
  out.covered_state = (await dock())?.state;
  await cover(false);
  await sleep(300);
  // another tab really in front of AFOS's window; its page's hidden state is faked (Playwright reports every page visible)
  const t = await sw.evaluate(async (origin) => { const a = (await chrome.tabs.query({ active: true })).find((x) => x.url.startsWith(origin) && !docks.has(x.windowId));
    return (await chrome.tabs.create({ windowId: a.windowId, url: "about:blank", active: true })).id; }, base);
  out.hidden_away = await sw.evaluate(() => afosAway());
  await cover(true);
  out.hidden_state = await state("minimized");
  await sw.evaluate((id) => chrome.tabs.remove(id), t);
  await page.bringToFront();
  await cover(false);
  out.visible_again = await state("normal");
});
// CFG-1399 (the DEV: "tabbed chrome windows should not be moveable by the user, nor maximizable or minimizable. but if we cannot
// prevent that, they should be reset to their correct positino in afos"): a change from here is not AFOS's own placement
const sameBox = (w, want) => !!w && w.state === "normal" && JSON.stringify(box(w)) === JSON.stringify(want);
const backTo = async (want) => (await until(async () => (sameBox(await dock(), want) ? "back" : null), 5000)) || await dock();
await step("CFG-1399: his move and minimize are put back at once; hidden by AFOS it is left alone", async () => {
  await sleep(500);
  const want = box(await dock());
  out.snap_want = want;
  await sw.evaluate(() => chrome.windows.update(dockWin, { left: 40, top: 30 }));
  out.snap_move = await backTo(want);
  await sw.evaluate(() => chrome.windows.update(dockWin, { state: "minimized" }));
  out.snap_min = await backTo(want);
});
// CFG-1409 (the DEV: "also maximizing (p3) should pseudo maximize the chrome tab (or later also other applications) within afos, so
// that only top and bottom bar remain visible. restoring the window sends it back within the chat widget.")
await step("CFG-1409: his maximize fills AFOS between its bars; maximizing again puts it back into the chat widget", async () => {
  const want = box(await dock());
  out.max_area = (await onScreen("area")).box;
  await sw.evaluate(() => chrome.windows.update(dockWin, { state: "maximized" }));
  out.max_got = await until(async () => (sameBox(await dock(), out.max_area) ? "area" : null), 5000) || await dock();
  out.max_mirror = await until(async () => (await page.evaluate(() => Dock.maxed(dockWins(), dockCurrent())) ? true : null), 5000);
  await shot("pseudo-maximized");
  // a minimize stays blocked: back into the area. A minimize moves no bounds, only the focus (Chromium 143). MEASURED here: after
  // a window was maximized and restored, headless Chromium fires no window event at all for its minimize — no focus change,
  // not even when another window is focused by hand — where Windows moves the focus to the next window (the AFOS window that
  // owns it). So the extension's own look (what that focus change sets off) is asked for here, and whether any event came is
  // recorded; the event path itself is the one the plain minimize above went through
  await sw.evaluate(() => { self.__ev = 0; chrome.windows.onFocusChanged.addListener(() => { __ev++; }); chrome.windows.onBoundsChanged.addListener(() => { __ev++; }); });
  await sw.evaluate(() => chrome.windows.update(dockWin, { state: "minimized" }));
  await sleep(600);
  out.max_min_events = await sw.evaluate(() => __ev);
  if (!out.max_min_events) await sw.evaluate(() => dockOp({ cmd: "dock.snap" }));
  out.max_min = await until(async () => (sameBox(await dock(), out.max_area) ? "area" : null), 5000) || await dock();
  await sw.evaluate(() => chrome.windows.update(dockWin, { state: "maximized" }));
  out.max_restored = await backTo(want);
  out.max_mirror_after = await until(async () => (await page.evaluate(() => Dock.maxed(dockWins(), dockCurrent())) ? null : "off"), 5000);
});
// CFG-1409 reopened (the DEV 2026-12-18: "maximizing still doesnt work"): on Windows Chrome's own maximize covers the AFOS window,
// so Chrome reports AFOS's page hidden for a moment — before the extension's look at the window. That moment must neither hide
// the window nor lose his maximize: it still ends between the bars, and the next one (which covers AFOS again) puts it back
await step("CFG-1409 reopened: his maximize while it covers AFOS's page — between the bars; maximizing again, back in the chat widget", async () => {
  // his click on its button: AFOS places it again, so its watch starts afresh (the steps above put it back five times within
  // SNAP_WINDOW_MS — one more and the watch would give up, SNAP_MAX)
  await page.click(".area.chat .tabs .site-tab[data-site='localhost']");
  await sleep(500);
  const want = box(await dock());
  const maxCovering = async () => {
    await sw.evaluate(() => chrome.windows.update(dockWin, { state: "maximized" }));
    await sleep(10);
    await cover(true);
    await sleep(100);
    await cover(false);
  };
  await maxCovering();
  out.cov_got = await until(async () => (sameBox(await dock(), out.max_area) ? "area" : null), 5000) || await dock();
  await sleep(800);   // and it stays there
  out.cov_stays = sameBox(await dock(), out.max_area) ? "area" : await dock();
  out.cov_max = await sw.evaluate(() => docks.get(dockWin).max === true);
  out.cov_mirror = await until(async () => (await page.evaluate(() => Dock.maxed(dockWins(), dockCurrent())) ? true : null), 5000);
  await maxCovering();
  out.cov_restored = await backTo(want);
  await sleep(800);
  out.cov_restored_stays = sameBox(await dock(), want) ? "back" : await dock();
  out.cov_mirror_after = await until(async () => (await page.evaluate(() => Dock.maxed(dockWins(), dockCurrent())) ? null : "off"), 5000);
});
await step("CFG-1389: Windows' helper hid it (minimize: false) — nothing minimized; hidden, a move of it is left alone", async () => {
  const want = box(await dock());
  out.hide_nomin = await sw.evaluate(() => handle({ cmd: "dock.hide", minimize: false }));
  out.hide_nomin_state = (await dock())?.state;
  await sw.evaluate(() => chrome.windows.update(dockWin, { left: 60, top: 40 }));
  await sleep(900);
  out.hidden_left = box(await dock());
  await page.click(".area.chat .tabs .site-tab[data-site='localhost']");   // AFOS shows it: in its place again
  out.reshown = await backTo(want);
});
await step("measure: off-screen bounds", async () => {
  const w = await dock();
  out.offscreen = await sw.evaluate((id) => chrome.windows.update(id, { left: -32000, top: -32000 })
    .then((x) => ({ accepted: true, left: x.left, top: x.top }), (err) => ({ accepted: false, error: String(err.message || err) })), w.id);
  await page.click(".area.chat .tabs .site-tab[data-site='localhost']");
  await sleep(600);
});
await step("a tab he opens himself in a docked window is its own (CFG-1401), still AFOS's; closing a website's last tab takes its button", async () => {
  const bw = await winOf("/b");
  const mine = await sw.evaluate(async ([w, u]) => (await chrome.tabs.create({ windowId: w, url: u })).id, [bw.id, B + "mine"]);
  await until(async () => ((await info(bw.id))?.tabs.some((t) => t.id === mine && (t.url || "").startsWith(B))), 6000);
  await sleep(2600);   // the page's 2-s look at the docked windows
  out.after_his_tab = await buttons();
  out.his_tab_afos = await sw.evaluate((t) => opened.has(t), mine);
  const a2 = await winOf("/a2");
  await sw.evaluate((t) => chrome.tabs.remove(t), a2.tabs[0].id);   // a website he does not show: its window goes with its last tab
  out.after_tab_closed = await until(async () => { const b = await buttons(); return b.length === 2 ? b : null; }, 6000) || await buttons();
  out.active_after_close = await page.evaluate(() => activeTab);
});
// CFG-1388 (the DEV reloaded the extension: "the refresh uncoupled the chrome windows somehow. they are still here but seem not to be
// linked to afos anymore"): his Reload on chrome://extensions, developer mode on as in his Chrome, in the middle of a session
await step("CFG-1388: an extension reload in the middle of a docked session keeps every window linked", async () => {
  await page.click(await btn("/a1"));
  await state("normal");
  await sleep(400);
  const before = await dock(), want = box(before);
  out.reload_before = { id: before.id, docked: (await docked()).map((w) => w.id).sort() };
  const n = (await buttons()).length;
  const his = (await winOf("/b")).tabs.find((t) => (t.url || "").endsWith("/b")).id;   // his Esc in a docked tab: the stop must survive too
  await sw.evaluate((id) => markStopped(id, USER_STOP), his);
  await until(async () => (await marks()).length === 1, 5000);
  const extId = new URL(sw.url()).host, old = sw;
  const extWin = await sw.evaluate(async () => (await chrome.windows.create({ url: "chrome://extensions/", focused: false })).id);
  const ep = await until(async () => ctx.pages().find((p) => p.url().startsWith("chrome://extensions")), 8000);
  await sleep(800);
  out.dev_mode = await ep.evaluate(async () => { await chrome.developerPrivate.updateProfileConfiguration({ inDeveloperMode: true });
    return (await chrome.developerPrivate.getProfileConfiguration()).inDeveloperMode; });
  await ep.evaluate((id) => chrome.developerPrivate.reload(id, { failQuietly: true }), extId);
  sw = await until(async () => ctx.serviceWorkers().find((w) => w !== old && w.url().startsWith(`chrome-extension://${extId}/`)), 15000) || old;
  out.reloaded = sw !== old;
  out.reload_session = await sw.evaluate(() => chrome.storage.session.get(null)).catch((e) => String(e));
  out.repaired = await until(async () => ((await sw.evaluate(() => chrome.storage.local.get("state"))).state || {}).state === "connected", 20000);
  out.reload_after = await until(async () => { const w = await dock(); return w ? { id: w.id, docked: (await docked()).map((x) => x.id).sort() } : null; }, 8000);
  await sleep(1500);   // AFOS's page has had its look at the mirror
  out.reload_buttons = (await buttons()).length === n ? "same" : JSON.stringify(await buttons());
  out.reload_active = await page.evaluate(() => activeTab);
  out.reload_stop = await sw.evaluate((id) => [stopped.has(id), mine.has(id)], his);
  out.reload_mark = (await marks()).map((m) => m[0]);
  const now = box(await dock());   // where AFOS has it now (the stop's red mark changed the tab row by a pixel meanwhile)
  await sw.evaluate(() => chrome.windows.update(dockWin, { left: 50, top: 20 }));   // the watch came back with it
  out.reload_snap = await backTo(now);
  await page.evaluate((u) => openSite(u), A + "after");   // a new website: a window of its own, as before the reload
  out.reload_new_window = await until(async () => { const w = await winOf("/after"); return w ? { id: w.id, docked: (await docked()).length } : null; }, 8000);
  await sw.evaluate((id) => chrome.windows.remove(id), extWin);
  await sw.evaluate((id) => { forget(id); return save(); }, his);   // the stop's job here is done; the next step clicks around
});
await step("closing the window shown takes its button; the chat goes back to Home; the other websites stay", async () => {
  await page.click(await btn("/a1"));
  await state("normal");
  const left = (await buttons()).length;
  await sw.evaluate(() => chrome.windows.remove(dockWin));
  out.after_window_closed = await until(async () => { const b = await buttons(); return b.length === left - 1 ? b.length : null; }, 6000) || JSON.stringify(await buttons());
  out.active_after = await until(async () => { const a = await page.evaluate(() => activeTab); return a !== "web:dock" ? a : null; }, 5000);
  out.coordinator = await page.evaluate(() => S.coordinator);
  for (const w of await docked()) await sw.evaluate((id) => chrome.windows.remove(id), w.id);
  out.state_after = await until(async () => { const n = await page.evaluate(async () => (await (await fetch("/api/dock")).json()).tabs.length); return n === 0 ? "none" : null; }, 6000);
});
console.log(JSON.stringify({ ...out, errors }));
await ctx.close();
