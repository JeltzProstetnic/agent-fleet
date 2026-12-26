// CFG-1772 follow-up (the owner: People and Entertainment "jump in height very fast … both widgets are simultaneously affected the
// same way or by one common cause"): while the extension's notice (#extnote) shows, the columns it lies over keep a 90-px band free
// (build-ui.js noteBand, class noteband), so a notice that flips on and off pulses every widget in those columns at once. Measured
// here in a real headless Chrome: the fleet-state poll's hands_ext is fed through handsCheck as the polls bring it — a notice, a
// paired one without a notice and without its versions, null (no browser paired), a missing field, one odd poll — and per poll we
// record whether the notice shows, the People widget's height and every class change on the columns. Prints one JSON line.
// Usage: node tests/extnote_steady.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-extnote-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1600, height: 1000 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });

const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
// the owner's desk: columns, People and Entertainment together in the left one
out.mode = await post("/api/mosaic", { mode: "columns" });
out.sides = await post("/api/layout", { sides: { people: "left", entertainment: "left" } });
// heights dragged: the column is full by design, as on his desk (a tile widget with few tiles stops at them — UN-054)
out.heights = await post("/api/layout", { heights: { people: 1, entertainment: 1 } });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#desk > .col .area.people", { timeout: 30000 });
await page.waitForFunction(() => typeof FS !== "undefined" && FS, null, { timeout: 30000 });
// the real polls stay out of it: only the polls fed below reach handsCheck
await page.route("**/api/fleet-state", async (route) => {
  const r = await route.fetch(), j = await r.json();
  delete j.hands_ext;
  await route.fulfill({ response: r, json: j });
});
await page.waitForTimeout(800);
// the People widget's column under the notice: the notice spans it (a long notice, as one with the copy step is)
out.setup = await page.evaluate(() => {
  const p = document.querySelector("#desk .area.people"), col = p.closest(".col");
  return { col: col?.id ?? null, left: Math.round(col.getBoundingClientRect().left), right: Math.round(col.getBoundingClientRect().right) };
});

const OLD = "afos-hands 0.12 is loaded, 0.13 ships — its copy in C:\\AFOS\\afos-hands is 0.12: copy the new one there, then " +
  "chrome://extensions → afos-hands → Reload";
const P = {
  notice: { loaded: "0.12", shipped: "0.13", copy: "0.12", notice: OLD },
  bare: { notice: null },   // paired, no notice — and not saying it is the shipped one (the shipped manifest unread, a hello without a version)
  unread: { loaded: "0.12", shipped: null, copy: null, notice: null },   // the shipped manifest unreadable for a moment
  noNotice: { loaded: "0.12", shipped: "0.13" },   // the notice field missing
  shipped: { loaded: "0.13", shipped: "0.13", copy: "0.13", notice: null },   // he reloaded it: the paired one is the one that ships
  unpaired: null,
  noField: undefined,
};
// feed a sequence of polls; per poll: shown, the People height, the column classes changed since the last poll
const feed = (seq) => page.evaluate(async ({ seq, P }) => {
  const col = document.querySelector("#desk .area.people").closest(".col"), cols = [...document.querySelectorAll("#desk > .col")];
  const flips = [];
  const mo = new MutationObserver((ms) => { for (const m of ms) if (m.attributeName === "class") flips.push(m.target.id); });
  cols.forEach((c) => mo.observe(c, { attributes: true, attributeFilter: ["class"] }));
  const frame = () => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  const res = [];
  for (const k of seq) {
    handsCheck(P[k]);
    await frame();
    mo.takeRecords().forEach((m) => flips.push(m.target.id));
    const n = document.querySelector("#extnote");
    res.push({ poll: k, shown: !n.hidden, band: col.classList.contains("noteband"),
      people: Math.round(document.querySelector("#desk .area.people").getBoundingClientRect().height),
      ent: Math.round(document.querySelector("#desk .area.entertainment")?.getBoundingClientRect().height ?? -1),
      flips: flips.splice(0) });
  }
  mo.disconnect();
  return res;
}, { seq, P });

// 1. the toggle: a notice, then polls that do not say the paired one ships, in turn with the notice again
out.toggle = await feed(["notice", "notice", "bare", "notice", "unread", "notice", "noNotice", "notice", "unpaired", "noField", "notice", "bare", "bare"]);
// 2. one odd poll that says it ships never flashes it away; two in a row hide it
out.oddHide = await feed(["notice", "notice", "shipped", "notice", "notice", "shipped", "unpaired", "shipped"]);
// 3. hidden now: one odd notice never flashes it in; two in a row show it
out.oddShow = await feed(["shipped", "notice", "shipped", "shipped", "notice", "notice"]);
// 4. the same notice poll after poll: no class on any column touched
out.same = await feed(["notice", "notice", "notice", "notice", "notice"]);
console.log(JSON.stringify(out));
await ctx.close();
