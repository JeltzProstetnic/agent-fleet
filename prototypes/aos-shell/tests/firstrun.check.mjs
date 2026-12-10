// CFG-1327 S2 (UN-091) in a real headless Chrome against the offline fresh-install server of tests/test_firstrun_chrome.py.
// Scenarios:
//   walk   2560×1200: the chat alone with the first run's card (the DON'T PANIC art, the steps' dots, the step's words and
//          buttons) — no other widget, no taskbar, none of the old cards; "Start the Coordinator" → the technical part in
//          the Coordinator's chat; this script deletes <fleet>/.setup-pending as the Coordinator's refinement would → what
//          may I read (Allow on a source); the desk proposal (one widget unticked, a priority answered) → the full desk;
//          a reload. Screenshots of each step when a shot dir is given.
//   phone  412×915 with ?mobile=1: the card above the chat, inside the screen.
// Prints one JSON line. Usage: node tests/firstrun.check.mjs <afos-base> <fleet-root> <walk|phone> [shot-dir]
import { mkdtempSync, existsSync, readdirSync, rmSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, fleet, scenario = "walk", shots = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const phone = scenario === "phone";
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-firstrun-")), {
  executablePath: exe, headless: true, chromiumSandbox: true,
  viewport: phone ? { width: 412, height: 915 } : { width: 2560, height: 1200 },
  ...(phone ? { isMobile: true, hasTouch: true, deviceScaleFactor: 2 } : {}) });
const page = await ctx.newPage();
const errors = [], firstrunPosts = [];
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 400)));
page.on("request", (r) => {
  if (r.method() === "POST" && new URL(r.url()).pathname === "/api/firstrun") firstrunPosts.push(JSON.parse(r.postData() || "{}"));
});
await page.route("**/api/voice/**", (r) => r.fulfill({ status: 503, json: { fallback: "none", note: "test" } }));   // nobody speaks
await page.goto(base + "/" + (phone ? "?mobile=1" : ""), { waitUntil: "domcontentloaded" });
await page.waitForSelector("#firstrun", { timeout: 30000 });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await page.waitForTimeout(400);

const box = (sel) => page.evaluate((s) => {
  const e = document.querySelector(s);
  if (!e) return null;
  const r = e.getBoundingClientRect();
  return { l: Math.round(r.left), t: Math.round(r.top), r: Math.round(r.right), b: Math.round(r.bottom), w: Math.round(r.width), h: Math.round(r.height) };
}, sel);
const look = async () => ({
  phone: await page.evaluate(() => document.documentElement.classList.contains("phone")),
  htmlClass: await page.evaluate(() => document.documentElement.classList.contains("firstrun")),
  areas: await page.evaluate(() => [...document.querySelectorAll("#desk .area[data-w]")].filter((a) => a.getClientRects().length).map((a) => a.dataset.w)),
  cols: await page.evaluate(() => Object.fromEntries(["left", "center", "right"].map((c) => [c, !document.querySelector("#col-" + c).hidden]))),
  mosaicShown: await page.evaluate(() => !document.querySelector("#mosaic").hidden),
  taskbar: await page.evaluate(() => getComputedStyle(document.querySelector("#taskbar")).display),
  overlay: await page.evaluate(() => !document.querySelector("#overlay").hidden),
  card: await page.evaluate(() => !!document.querySelector("#firstrun")) ? await box("#firstrun") : false,
  chat: await box(".area.chat"),
  step: await page.evaluate(() => document.querySelector("#firstrun")?.dataset.step || null),
  art: await page.evaluate(() => document.querySelector("#firstrun pre.dontpanic")?.textContent ?? null),
  artShown: await page.evaluate(() => { const p = document.querySelector("#firstrun pre.dontpanic"); return !!p && p.getClientRects().length > 0 && p.getBoundingClientRect().height >= 20 && p.getBoundingClientRect().right <= innerWidth; }),
  lead: await page.evaluate(() => document.querySelector("#firstrun .lead")?.textContent || ""),
  buttons: await page.evaluate(() => [...document.querySelectorAll("#firstrun .fr-actions button")].map((b) => b.textContent)),
  dots: await page.evaluate(() => [...document.querySelectorAll("#firstrun .fr-dots i")].map((i) => i.dataset.state)),
  chatInput: await page.evaluate(() => !!document.querySelector(".area.chat #chat-in")),
  log: await page.evaluate(() => document.querySelector("#chat-log")?.textContent || ""),
  docOverflowX: await page.evaluate(() => document.documentElement.scrollWidth - innerWidth),
});
const shot = async (n) => { if (shots) await page.screenshot({ path: join(shots, `cfg1327-s2-firstrun-${n}.png`) }); };
const waitStep = (s, ms = 20000) => page.waitForFunction((x) => document.querySelector("#firstrun")?.dataset.step === x, s, { timeout: ms });
const out = { errors, scenario, first: await look() };

if (scenario === "walk") {
  await shot("coordinator");
  // Start the Coordinator: the stub lists it as live; the page asks again within its poll and the step moves on
  await page.click("#firstrun .fr-actions button:has-text('Start the Coordinator')");
  await waitStep("technical");
  await page.waitForFunction(() => /What's your name\?/.test(document.querySelector("#chat-log")?.textContent || ""), null, { timeout: 20000 });
  out.technical = await look();
  // the Coordinator's first-run refinement ends by deleting the fleet's marker (global/foundation/first-run-refinement.md)
  rmSync(join(fleet, ".setup-pending"));
  await waitStep("read");
  const sources = () => page.evaluate(() => Object.fromEntries([...document.querySelectorAll("#firstrun .src-row")].map((r) => [r.dataset.src, r.dataset.state])));
  out.read = { ...(await look()), sources: Object.keys(await sources()) };
  await page.click("#firstrun .src-row[data-src='profile'] button:has-text('Allow')");
  await page.waitForFunction(() => document.querySelector("#firstrun .src-row[data-src='profile']")?.dataset.state === "granted", null, { timeout: 10000 });
  out.read.afterAllow = await sources();
  await shot("read");
  await page.click("#firstrun .fr-actions button:has-text('Next: your desk')");
  await waitStep("desk");
  const ticked = () => page.evaluate(() => [...document.querySelectorAll("#firstrun .fr-desk input[type=checkbox]")].filter((c) => c.checked).map((c) => c.value));
  out.desk = { ...(await look()),
    widgets: await page.evaluate(() => [...document.querySelectorAll("#firstrun .fr-desk input[type=checkbox]")].map((c) => c.value)),
    ticked: await ticked(),
    priorities: await page.evaluate(() => [...document.querySelectorAll("#firstrun .fr-prio .nx")].map((n) => n.textContent)),
    advice: await page.evaluate(() => document.querySelector("#firstrun .fr-advice")?.textContent || "") };
  await page.click("#firstrun .fr-desk input[value='entertainment']");
  // a priority answered reloads the state: the proposal keeps what was unticked
  await page.click("#firstrun .fr-prio .nx button.y");
  await page.waitForTimeout(1200);
  out.tickedAfterAnswer = await ticked();
  await shot("desk");
  await page.click("#firstrun .fr-actions button:has-text('Start: the full desk')");
  await page.waitForFunction(() => !document.querySelector("#firstrun") && document.querySelector(".area.projects"), null, { timeout: 20000 });
  await page.waitForTimeout(500);
  out.after = await look();
  out.firstrunPosts = firstrunPosts;
  await shot("after");
  await page.reload({ waitUntil: "domcontentloaded" });
  await page.waitForSelector(".area.projects", { timeout: 30000 });
  await page.waitForTimeout(400);
  out.reloaded = await look();
}
await ctx.close();
console.log(JSON.stringify(out));
