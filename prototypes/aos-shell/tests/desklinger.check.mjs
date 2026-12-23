// CFG-1478 in a real headless Chrome against the autotabs desk (tests/test_desklinger_chrome.py: the Coordinator; life, pilot and
// secret live; lab a running job; quiet nothing going). The user 2026-12-12, verbatim: "a <project> tab was opened for no apparent
// reason (test leak? agent abusing live system?)"; "all i did was switching between desktops. maybe other desktops somehow leaked
// state into this deskop". Two desktops: Mixed (no hand tab) and Second (the hand tab quiet — that project on his work desktop).
//   linger: ONE page, nothing but switching — Mixed → Second (one fleet-state poll there) → Mixed (one poll): Mixed's tab row.
//   two:    TWO pages on Second — page A switches the server to Mixed, page B (still drawing Second) clicks its quiet tab: which
//           desktop got the open and the tab list, and what the source log says about each page.
// Prints one JSON line. Usage: node tests/desklinger.check.mjs <afos-base> <linger|two> <second-desktop-id>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, mode, second] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-desklinger-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2000, height: 1100 } });
const errors = [], out = { errors };
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });
const POLL = 6000;   // one fleet-state poll (every 5 s) and its sweep
const open = async () => {
  const p = await ctx.newPage();
  p.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
  await p.goto(base + "/", { waitUntil: "domcontentloaded" });
  await p.waitForSelector(".area.chat .tabs .tab[data-tab='life']", { timeout: 30000 });   // the tabs come with the fleet-state poll
  return p;
};
const onDesk = (p, id) => p.waitForFunction((d) => deskSeen === d, id, { timeout: 15000 });
// CFG-1714: the taskbar auto-hides — the pointer at the bottom edge brings it in, and then its chips can be clicked
const chip = async (p, id) => {
  await p.mouse.move(1000, 1099);
  await p.waitForFunction(() => document.documentElement.classList.contains("tb-shown"), null, { timeout: 5000 });
  await p.waitForTimeout(300);   // its slide
  await p.click(`#tb-desktops .chip[data-desk='${id}']`);
};
const row = (p) => p.evaluate(() => ({ desk: deskSeen, hand: [...tabs], linger: [...tabLinger],
  drawn: [...document.querySelectorAll(".area.chat .tabs > .tab[data-tab]")].map((t) => t.dataset.tab),
  auto: [...document.querySelectorAll(".area.chat .tabs > .tab[data-auto]")].map((t) => t.dataset.tab) }));

if (mode === "linger") {
  const a = await open();
  out.mixed0 = await row(a);
  await chip(a, second);
  await onDesk(a, second);
  await a.waitForTimeout(POLL);
  out.second = await row(a);
  await chip(a, "default");
  await onDesk(a, "default");
  await a.waitForTimeout(POLL);
  out.mixed1 = await row(a);
} else {
  const b = await open(), a = await open();
  await onDesk(b, second); await onDesk(a, second);
  out.pages = [await a.evaluate(() => PAGE_ID), await b.evaluate(() => PAGE_ID)];
  await chip(a, "default");   // page A: the server's desktop is Mixed now
  await onDesk(a, "default");
  out.bBelieves = await b.evaluate(() => deskSeen);   // page B reloads the desk once a minute: it still draws Second
  await b.click(".area.chat .tabs > .tab[data-tab='quiet'] .tname");
  await b.waitForTimeout(800);
  out.b = await row(b);
}
await ctx.close();
console.log(JSON.stringify(out));
