// CFG-1310 (UN-126) in a real headless Chrome against the offline test server of tests/test_qpin_chrome.py (two sessions
// waiting at a question, so the pinned card is there too). Scenarios:
//   phone     412×915 (a Pixel 8a, portrait), touch: only the chat widget, the relevant top bar (badge, panel icons, team
//             button, account chip, moon — not minimize / re-pack / power, not the task pills), no taskbar; the tabs in one
//             scrolling row; thumb-sized input, send, mic, attach; the pinned question card and the console at phone width;
//             the team behind its button (Q-1310-TEAM) opening, closing on a pick / Escape / an outside tap; a panel full
//             screen with its close button; and the desk coming back when the window grows.
//   desk      2560×1200, columns or mosaic (argv[3]): nothing of the phone layout — the desk as it was.
//   force-on  2560×1200 with ?mobile=1 → the phone layout.   force-off  412×915 with ?mobile=0 → the desk's columns.
// Prints one JSON line. Usage: node tests/phone.check.mjs <afos-base> <phone|desk|force-on|force-off> [columns|mosaic] [shot-dir]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, scenario = "phone", layout = "columns", shots = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const small = scenario === "phone" || scenario === "force-off";
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-phone-")), {
  executablePath: exe, headless: true, chromiumSandbox: true,
  viewport: small ? { width: 412, height: 915 } : { width: 2560, height: 1200 },
  ...(small ? { isMobile: true, hasTouch: true, deviceScaleFactor: 2 } : {}) });
const page = await ctx.newPage();
const errors = [];
let voiceCalls = 0;
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 400)));
// a persona tapped in the strip is heard: the voice endpoint is counted and answered here, no worker is reached
await page.route("**/api/voice/**", async (r) => {
  if (r.request().url().includes("/api/voice/status")) return r.continue();   // Settings › Voices reads the real (offline) status
  voiceCalls++; await r.fulfill({ status: 503, json: { fallback: "none", note: "test" } }); });
await fetch(base + "/api/mosaic", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ mode: layout }) });
const q = scenario === "force-on" ? "?mobile=1" : scenario === "force-off" ? "?mobile=0" : "";
await page.goto(base + "/" + q, { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await page.waitForTimeout(400);

const vis = (sel) => page.evaluate((s) => {
  const e = document.querySelector(s);
  if (!e) return null;
  const cs = getComputedStyle(e), r = e.getBoundingClientRect();
  const hidden = e.closest("[hidden]") || [e, ...(function* up(n) { while ((n = n.parentElement)) yield n; })(e)].some((n) => getComputedStyle(n).display === "none");
  return { shown: !hidden && cs.visibility !== "hidden" && r.width > 0 && r.height > 0, disp: hidden ? "none" : cs.display,
    l: Math.round(r.left), t: Math.round(r.top), r: Math.round(r.right), b: Math.round(r.bottom), w: Math.round(r.width), h: Math.round(r.height) };
}, sel);
const layoutState = async () => ({
  phone: await page.evaluate(() => document.documentElement.classList.contains("phone")),
  vw: await page.evaluate(() => innerWidth), vh: await page.evaluate(() => innerHeight),
  areas: await page.evaluate(() => [...document.querySelectorAll("#desk .area[data-w]")].filter((a) => a.getClientRects().length).map((a) => a.dataset.w)),
  cols: await page.evaluate(() => Object.fromEntries(["left", "center", "right"].map((c) => [c, !document.querySelector("#col-" + c).hidden]))),
  mosaicShown: await page.evaluate(() => !document.querySelector("#mosaic").hidden),
  taskbar: await page.evaluate(() => getComputedStyle(document.querySelector("#taskbar")).display),
  teamStrip: await page.evaluate(() => document.querySelectorAll(".area.chat .team-strip").length),
  docOverflowX: await page.evaluate(() => document.documentElement.scrollWidth - innerWidth),
  pastRight: await page.evaluate(() => [...document.querySelectorAll("body *")].filter((e) => e.getClientRects().length && e.getBoundingClientRect().right > innerWidth + 0.5)
    .map((e) => `${e.tagName.toLowerCase()}${e.id ? "#" + e.id : ""}.${[...e.classList].join(".")} r=${Math.round(e.getBoundingClientRect().right)}`).slice(0, 8)),
  bar: Object.fromEntries(await Promise.all([["badge", "#brand-mark"], ["brandText", ".brand > span:not(.brand-mark)"], ["focus", "#focus"],
    ["settings", "#topnav [data-p='settings']"], ["home", "#topnav [data-p='home']"], ["performance", "#topnav [data-p='performance']"],
    ["infrastructure", "#topnav [data-p='infrastructure']"], ["label", "#topnav [data-p='settings'] .nl"], ["team", "#teambtn"], ["acct", "#acct"], ["acctName", "#acct .acct-name"],
    ["moon", "[data-tr='moon']"], ["moonMore", "[data-tr='moon-more']"], ["minimize", "[data-tr='minimize']"], ["repack", "[data-tr='repack']"], ["power", "[data-tr='power']"]]
    .map(async ([k, s]) => [k, await vis(s)]))),
  barFits: await page.evaluate(() => { const b = document.querySelector("#bar"); return b.scrollWidth <= innerWidth && [...b.querySelectorAll("*")].every((e) => !e.getClientRects().length || e.getBoundingClientRect().right <= innerWidth + 0.5); }),
  chatbar: Object.fromEntries(await Promise.all([["input", "#chat-in"], ["attach", "#attach"], ["attachMore", "#attach-more"], ["mic", ".micsplit .mic"], ["micMore", ".micsplit .mic-more"], ["send", ".chatbar button.solid"]]
    .map(async ([k, s]) => [k, await vis(s)]))),
  sendText: await page.evaluate(() => document.querySelector(".chatbar button.solid")?.textContent),
  badgeExpanded: await page.evaluate(() => document.querySelector("#brand-mark").classList.contains("badge")),   // the logo with the dots, or the one dot
  badgeInBar: await page.evaluate(() => !!document.querySelector("#bar .brand #brand-mark")),
  chatHead: await page.evaluate(() => { const h = document.querySelector(".area.chat > h2"); return h ? getComputedStyle(h).display : null; }),
});
const out = { errors, scenario, layout, first: await layoutState() };

if (out.first.phone) {
  // the tabs: three more opened, the row stays one line and scrolls sideways
  await page.evaluate(() => { openTab("waity"); openTab("waity2"); openTab("alpha"); openTab(S.coordinator); });
  await page.waitForTimeout(500);
  out.tabs = await page.evaluate(() => {
    const row = document.querySelector(".area.chat .tabs"), kids = [...row.children].filter((k) => k.getClientRects().length);
    const tops = kids.map((k) => Math.round(k.getBoundingClientRect().top));
    return { n: kids.length, tabs: document.querySelectorAll(".area.chat .tabs .tab[data-tab]").length, oneRow: Math.max(...tops) - Math.min(...tops) <= 2, overflowX: getComputedStyle(row).overflowX,
      scrolls: row.scrollWidth > row.clientWidth, heights: [...row.querySelectorAll(".tab[data-tab]")].map((t) => Math.round(t.getBoundingClientRect().height)), active: activeTab };
  });
  // the pinned question card (CFG-1329) at phone width: the whole chat's width, inside the viewport, its options stacked
  await page.waitForSelector("#qpin .qcard", { timeout: 20000 });
  await page.waitForTimeout(300);
  out.qpin = await page.evaluate(() => {
    const b = document.querySelector("#qpin"), chat = b.closest(".chat"), card = b.querySelector(".qcard"), body = card.querySelector(".qbody"), send = card.querySelector(".qsend");
    const r = (e) => { const x = e.getBoundingClientRect(); return { l: Math.round(x.left), r: Math.round(x.right), w: Math.round(x.width), h: Math.round(x.height) }; };
    return { shown: !b.hidden, block: r(b), chat: r(chat), card: r(card), title: b.querySelector(".qpin-title")?.textContent,
      bodyDir: body ? getComputedStyle(body).flexDirection : null, sendH: send ? Math.round(send.getBoundingClientRect().height) : null,
      optH: Math.min(...[...card.querySelectorAll(".qq .qopt")].map((o) => Math.round(o.getBoundingClientRect().height))), vw: innerWidth };
  });
  if (shots) await page.screenshot({ path: join(shots, "cfg1310-phone-chat.png") });
  // the team behind its button (Q-1310-TEAM): opens as an overlay; a tap on a face does what the strip does (she is heard) and closes it
  await page.click("#teambtn");
  await page.waitForTimeout(250);
  const overlay = () => page.evaluate(() => { const m = document.querySelector("#personamenu"), r = m.getBoundingClientRect();
    return { open: !m.hidden, mode: m.dataset.mode || null, faces: m.querySelectorAll(".persona").length, l: Math.round(r.left), r: Math.round(r.right), t: Math.round(r.top), b: Math.round(r.bottom), vw: innerWidth, vh: innerHeight,
      faceW: Math.max(0, ...[...m.querySelectorAll(".persona img")].map((i) => Math.round(i.getBoundingClientRect().width))), menuFits: [...m.querySelectorAll(".persona")].every((p) => p.getBoundingClientRect().right <= innerWidth + 0.5),
      sel: m.querySelector(".persona.active")?.dataset.id || null, wrap: getComputedStyle(m.querySelector(".team")).flexWrap }; });
  out.teamOpen = await overlay();
  if (shots) await page.screenshot({ path: join(shots, "cfg1310-phone-team.png") });
  const face = await page.evaluate(() => [...document.querySelectorAll("#personamenu .persona")].find((p) => p.dataset.id !== "persona:coordinator")?.dataset.id || null);
  await page.click(`#personamenu .persona[data-id='${face}'] img`);
  await page.waitForTimeout(300);
  out.teamAfterTap = { ...(await overlay()), tapped: face, voiceCalls };
  await page.click("#teambtn");
  await page.waitForTimeout(150);
  out.teamReopen = await overlay();
  await page.keyboard.press("Escape");
  await page.waitForTimeout(150);
  out.teamAfterEscape = await overlay();
  await page.click("#teambtn");
  await page.waitForTimeout(150);
  await page.mouse.click(206, 880);   // on the chat, below the overlay
  await page.waitForTimeout(150);
  out.teamAfterOutside = await overlay();
  // a second tap on the button closes it too; the badge's own overlay (a pick) still works and is told apart
  await page.click("#teambtn"); await page.waitForTimeout(120); await page.click("#teambtn"); await page.waitForTimeout(120);
  out.teamToggle = await overlay();
  // a panel from the top bar: full screen under the bar, its close button closes it
  await page.click("#topnav [data-p='settings']");
  await page.waitForSelector("#infra .isec", { timeout: 15000 });
  await page.waitForTimeout(200);
  const panel = () => page.evaluate(() => { const p = document.querySelector("#infra"), x = document.querySelector("#panel-x"), r = p.getBoundingClientRect(), xr = x?.getBoundingClientRect();
    return { open: !p.hidden, l: Math.round(r.left), r: Math.round(r.right), t: Math.round(r.top), b: Math.round(r.bottom), vw: innerWidth, vh: innerHeight, on: document.querySelector("#topnav button.on")?.dataset.p || null,
      x: x ? { shown: getComputedStyle(x).display !== "none" && xr.width > 0, l: Math.round(xr.left), r: Math.round(xr.right), t: Math.round(xr.top), b: Math.round(xr.bottom), w: Math.round(xr.width), h: Math.round(xr.height), z: getComputedStyle(x).zIndex, pz: getComputedStyle(p).zIndex } : null,
      inside: [...p.querySelectorAll("*")].every((e) => !e.getClientRects().length || e.getBoundingClientRect().right <= innerWidth + 0.5) }; });
  out.panel = await panel();
  if (shots) await page.screenshot({ path: join(shots, "cfg1310-phone-panel.png") });
  await page.click("#panel-x");
  await page.waitForTimeout(200);
  out.panelClosed = await panel();
  await page.click("#acct");
  await page.waitForSelector("#infra .isec", { timeout: 15000 });
  out.acctPanel = await panel();
  await page.click("#panel-x");
  await page.waitForTimeout(150);
  // the console view at phone width: nothing wider than the screen
  await page.click(".seg.expert button:nth-child(2)");
  await page.waitForSelector("#chat-log .console", { timeout: 15000 });
  await page.waitForTimeout(300);
  out.console = await page.evaluate(() => { const c = document.querySelector("#chat-log .console"), r = c.getBoundingClientRect();
    return { r: Math.round(r.right), vw: innerWidth, docOverflowX: document.documentElement.scrollWidth - innerWidth, lines: c.querySelectorAll(".cl").length, gearH: Math.round(document.querySelector(".congear")?.getBoundingClientRect().height || 0) }; });
  await page.click(".seg.expert button:nth-child(1)");
  await page.waitForTimeout(200);
  // the window grows (a tablet turned, a desk): the desk comes back
  await page.setViewportSize({ width: 1280, height: 800 });
  await page.waitForTimeout(600);
  out.grown = await layoutState();
  await page.setViewportSize({ width: 412, height: 915 });
  await page.waitForTimeout(600);
  out.shrunk = { phone: await page.evaluate(() => document.documentElement.classList.contains("phone")), areas: (await layoutState()).areas };
} else {
  // the desk: a panel opens as before (centred, 560 px) and the phone's close button is not there. The desk's centred row is
  // wider than 412 px and Settings is its last item since CFG-1402 (the DEV: "… then jobs and then settings"), past the right
  // edge here (a real phone zooms out to the desk's width), so its own click handler is fired on it directly
  const settings = () => page.$eval("#topnav [data-p='settings']", (b) => b.click());
  await settings();
  await page.waitForSelector("#infra .isec", { timeout: 15000 });
  out.panel = await page.evaluate(() => { const p = document.querySelector("#infra"), x = document.querySelector("#panel-x"), r = p.getBoundingClientRect();
    return { w: Math.round(r.width), l: Math.round(r.left), xShown: x ? getComputedStyle(x).display !== "none" : null }; });
  await settings();
  out.teamBtnOpens = await page.evaluate(() => { const b = document.querySelector("#teambtn"); return b ? getComputedStyle(b).display : null; });
}
console.log(JSON.stringify(out));
await ctx.close();
