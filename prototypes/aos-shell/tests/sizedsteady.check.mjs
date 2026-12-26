// CFG-1772 reopened (the owner 2026-12-26: "i still see the strange people widget resizing bug"), measured on his own Mixed
// desktop's layout (a Columns desk whose left column holds Projects, People and Entertainment with heights he dragged): every
// full redraw built Projects anew, the page styled it once with its use weight (flex-grow 4 × weight, 5.27) before sizeRows gave
// it his dragged share (0.493), and `.area { transition: flex-grow .5s }` then animated between the two — Projects jumped to
// 1034 px and shrank back over half a second while People (483 → 131 → 483) and Entertainment (127 → 20 → 127) were squeezed and
// grew back: "resizing down and up … looks a bit like a refresh that lags". Measured here on test_msgs_chrome's offline desk with
// dragged heights in both side columns: per redraw path (a full render, the quiet look, Projects alone, a chat widget's tab
// row), every widget's height on every frame for 900 ms, and any flex-grow transition running on a widget right after it.
// Prints one JSON line. Usage: node tests/sizedsteady.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-sized-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.stack || e.message || e).slice(0, 400)));
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });
const post = (p, b) => fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(b) }).then((r) => r.json());
// his shares: Projects, People and Entertainment in one column (Entertainment moved there), What's next and Documents in the other
await post("/api/mosaic", { mode: "columns" });
out.moved = await post("/api/layout", { order: ["projects", "people", "entertainment", "next", "topics"], sides: { entertainment: "left" } }).catch(() => null);
out.sized = await post("/api/layout", { heights: { projects: 0.493, people: 0.4104, entertainment: 0.0966 } });
await post("/api/layout", { heights: { next: 0.567, topics: 0.433 } });
// …and his browser widget in a column of its own right of them: drawing it reads its slot's box (dock-ui.js slotRect) while the
// desk is half built — the layout read that styled the new Projects before its dragged height was set
out.pane = await post("/api/panes", { op: "add", tab: "web:dock", layout: { cols: ["left", "c1", "center", "right"], sides: { "pane:new": "c1" } } });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.people .tile img", { timeout: 30000 });
await page.waitForFunction(() => typeof MSGV !== "undefined" && MSGV.loaded, null, { timeout: 30000 });
await page.waitForTimeout(1500);
out.layout = await page.evaluate(() => [...document.querySelectorAll("#desk > .col")].filter((c) => !c.hidden)
  .map((c) => [c.dataset.col, [...c.querySelectorAll(":scope > .area[data-w]")].map((a) => a.dataset.w + (a.classList.contains("sized") ? "*" : ""))]));
const step = (code) => page.evaluate(async (code) => {
  const H = () => [...document.querySelectorAll("#desk .area[data-w]")].map((a) => a.dataset.w + "=" + Math.round(a.getBoundingClientRect().height)).join(" ");
  const was = H(), seen = new Set([was]);
  let run = true;
  const tick = () => { if (!run) return; seen.add(H()); requestAnimationFrame(tick); };
  requestAnimationFrame(tick);
  await (0, eval)(code);
  const anims = [...document.querySelectorAll("#desk .area[data-w]")].flatMap((a) => a.getAnimations()
    .filter((x) => x.transitionProperty === "flex-grow").map((x) => a.dataset.w + ":" + x.effect.getKeyframes().map((k) => k.flexGrow).join("→")));
  seen.add(H());
  await new Promise((r) => setTimeout(r, 900));
  run = false;
  return { was, now: H(), frames: [...seen], anims };
}, code);
out.steps = {};
for (const [name, code] of [["render", "render()"], ["quietLook", "S.poll_n = 1; lastSig = ''; lastRest = ''; load(true)"],
  ["projects", "renderArea('projects')"], ["render2", "render()"]]) out.steps[name] = await step(code);
console.log(JSON.stringify(out));
await ctx.close();
