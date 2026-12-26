// CFG-1772 in a real headless Chrome (tests/test_widgetsteady_chrome.py), on test_msgs_chrome's offline desk. The owner 2026-12-25:
// "the people and entertainment widgets still keep resizing down and up vertically in random intervals. its quick, looks a bit like a
// refresh that lags, takes away focus from the inputbox and sets the input box back to the far left so i first have to press end".
// While he types in the chat's input box — a long line, the caret and a selection in its middle, the box scrolled to them — the
// page redraws as its polls do: a full render(), the 60-s quiet look with a changed state (a full render), the load after a click
// (the desk morph), the fleet state, the open tab, the messages, the taskbar's apps, the calendar. Measured per redraw:
// - People and Entertainment: still the same section on the page, no node inside touched (a MutationObserver), and their
//   heights read on every frame never differ from before;
// - the input box: the same element, focused, the same caret, selection and direction, and scrolled where it was;
// - changed data (a person's role, what plays): the widget changes in place — the changed text drawn, every other tile and button
//   the same node, no frame at another height than before or after;
// - the messages view of People: its rows the same nodes, its scroll kept, its scroll still loads older mail.
// Prints one JSON line. Usage: node tests/widgetsteady.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-steady-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 400)));
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });
let poll = 0, role = null;
// every state read differs (the quiet look then redraws the whole desk); `role` set: Ann's role is that
await page.route("**/api/state", async (r) => {
  const j = await (await r.fetch()).json();
  j.poll_n = poll++;
  if (role) for (const p of j.items.people) if (p.id === "person:ann-ex") p.role = role;
  await r.fulfill({ json: j });
});
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await page.waitForSelector(".area.people .tile[data-id='person:ann-ex'] img", { timeout: 30000 });
await page.waitForFunction(() => typeof MSGV !== "undefined" && MSGV.loaded, null, { timeout: 30000 });
await page.waitForSelector(".area.entertainment .entbar", { timeout: 30000 });
await page.waitForTimeout(1200);
await page.click("#chat-in");
await page.keyboard.type("the quick brown fox jumps over the lazy dog ".repeat(8).trim());
await page.evaluate(() => { const i = document.querySelector("#chat-in"); i.setSelectionRange(150, 162, "backward"); i.scrollLeft = 900; });

// the page's half: tags, observers, a frame-by-frame height log, the input box's state
await page.evaluate(() => {
  const W = ["people", "entertainment"], q = (w) => document.querySelector(`#desk .area.${w}`);
  const H = () => W.map((w) => Math.round((q(w)?.getBoundingClientRect().height || -1) * 10) / 10);
  const box = () => { const i = document.querySelector("#chat-in");
    return { same: i === window.__in, focused: document.activeElement === i, sel: [i.selectionStart, i.selectionEnd, i.selectionDirection], left: i.scrollLeft }; };
  window.__in = document.querySelector("#chat-in");
  window.__boxWas = box();
  // one redraw: what it touched inside the two widgets, the heights on every frame until it has settled, the box after it
  window.__step = async (f, settle = 900) => {
    const nodes = W.map(q), muts = [];
    const mo = new MutationObserver((rs) => rs.forEach((r) => muts.push(`${r.type} ${r.attributeName || ""} ${r.target.nodeName}.${r.target.className || ""}`.slice(0, 120))));
    nodes.forEach((n) => n && mo.observe(n, { subtree: true, childList: true, attributes: true, characterData: true }));
    const was = H(), seen = new Set([was.join("/")]);
    let run = true;
    const tick = () => { if (!run) return; seen.add(H().join("/")); requestAnimationFrame(tick); };
    requestAnimationFrame(tick);
    await f();
    seen.add(H().join("/"));
    await new Promise((r) => setTimeout(r, settle));
    run = false;
    mo.disconnect();
    const now = H();
    return { same: W.map((w, i) => q(w) === nodes[i]), muts: [...new Set(muts)].slice(0, 12), was, now, heights: [...seen], box: box() };
  };
});
const step = (name, settle) => page.evaluate(([n, s]) => window.__step(window.__steps[n], s), [name, settle]);
await page.evaluate(() => {
  window.__steps = {
    render: () => render(), quietLook: () => load(true), clickLoad: () => load(), fleetState: () => loadFS(), tab: () => refreshTab(),
    messages: () => msgsLoad(), apps: () => loadApps(), calendar: () => loadCal(),
    playing: () => { APPS.running = [...(APPS.running || []), { name: "Chrome", title: "Lofi beats - YouTube - Google Chrome" }]; render(); },
  };
});
out.boxWas = await page.evaluate(() => window.__boxWas);
out.unchanged = {};
for (const n of ["render", "quietLook", "clickLoad", "fleetState", "tab", "messages", "apps", "calendar", "render"]) out.unchanged[n] = await step(n);

// changed data: Ann's role (People), what plays (Entertainment) — tag every tile and button first
const tag = () => page.evaluate(() => { let n = 0;
  for (const e of document.querySelectorAll(".area.people .tile[data-id], .area.entertainment button")) e.__t = ++n; });
const kept = () => page.evaluate(() => {
  const P = [...document.querySelectorAll(".area.people .tile[data-id]")], E = [...document.querySelectorAll(".area.entertainment button")];
  const ann = document.querySelector(".area.people .tile[data-id='person:ann-ex']");
  return { people: P.length, peopleKept: P.filter((t) => t.__t).length, annKept: !!ann?.__t, annRole: ann?.querySelector(".st")?.textContent,
    ent: E.length, entKept: E.filter((b) => b.__t).length, playing: document.querySelector(".area.entertainment .now .ti")?.textContent };
});
await tag();
role = "Friend from school";
out.roleStep = await step("quietLook");
out.roleKept = await kept();
await tag();
out.playStep = await step("playing");
out.playKept = await kept();

// the messages view of People: rows the same nodes, the body's scroll kept, older mail still loads on scroll
await page.evaluate(() => peopleMode("time"));
await page.waitForSelector(".area.people .mlist .mrow", { timeout: 10000 });
await page.waitForTimeout(300);
out.msgs = await page.evaluate(async () => {
  // short enough to scroll in the fixture's few rows (a style sheet: an inline style would make the body differ from its new build)
  document.head.append(Object.assign(document.createElement("style"), { textContent: ".area.people > .body { max-height: 120px !important; }" }));
  const body = document.querySelector(".area.people > .body");
  body.scrollTop = 40;
  body.dispatchEvent(new Event("scroll"));
  const rows = [...document.querySelectorAll(".area.people .mrow")];
  rows.forEach((r) => { r.__t = 1; });
  const top = body.scrollTop;
  render();
  const b2 = document.querySelector(".area.people > .body");
  await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  const now = [...document.querySelectorAll(".area.people .mrow")];
  return { rows: rows.length, kept: now.filter((r) => r.__t).length, top, after: b2.scrollTop, wired: typeof b2.onscroll === "function" };
});
out.boxEnd = await page.evaluate(() => { const i = document.querySelector("#chat-in");
  return { same: i === window.__in, focused: document.activeElement === i, sel: [i.selectionStart, i.selectionEnd, i.selectionDirection], left: i.scrollLeft }; });
console.log(JSON.stringify(out));
await ctx.close();
