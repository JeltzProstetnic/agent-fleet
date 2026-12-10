// CFG-1383 in a real headless Chrome against a test server whose HOME is a temp dir (tests/test_nightsym_chrome.py): the
// night control's symbol in every state — the DEV: "c a r e o f f should show sun instead of moon, d.n.d. -> symbol is red,
// a.f.k. -> symbol is yellow, both together: red" + "partial care: come up with something between sun and moon". Each state
// is written into the temp HOME as the fleet writes it (~/.afd-dnd, ~/.afd-afk, ~/.afd-care), the page reads it back through
// GET /api/fleet-state (loadFS), and the button is measured: the shape drawn, its colour, whether the disc is filled, the
// title. Then the button of every state side by side, labelled, in one screenshot.
// Usage: node tests/nightsym.check.mjs <afos-base> <temp-home> [screenshot.png]   → prints one JSON line
import { mkdtempSync, existsSync, readdirSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, home, shot = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-nightsym-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 }, deviceScaleFactor: 2 });
const page = await ctx.newPage();
const errors = [], out = { errors, states: [] };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
process.on("unhandledRejection", (e) => { console.error("measured so far:", JSON.stringify(out)); console.error(e); process.exit(1); });

const flag = (name, on) => { const p = join(home, name); if (on) writeFileSync(p, "2026-12-09T01:00:00.000Z\n"); else rmSync(p, { force: true }); };
const careFile = (line) => { const p = join(home, ".afd-care"); if (line) writeFileSync(p, line + "\n"); else rmSync(p, { force: true }); };
// cfg-agent-fleet is the Coordinator and the caretaker; alpha and lab are the other live sessions
const STATES = [
  ["off", false, false, null],
  ["afk", false, true, null],
  ["dnd", true, false, null],
  ["afk+dnd", true, true, null],
  ["care", false, false, "active 1796342621 11 cfg-agent-fleet s-coord 80"],
  ["care+afk+dnd", true, true, "active 1796342621 11 cfg-agent-fleet s-coord 80"],
  ["care scoped to all", false, false, "active 1796342621 11 cfg-agent-fleet s-coord 80 alpha lab"],
  ["partial", false, false, "active 1796342621 11 cfg-agent-fleet s-coord 80 alpha"],
  ["partial+afk", false, true, "active 1796342621 11 cfg-agent-fleet s-coord 80 alpha"],
  ["partial+dnd", true, false, "active 1796342621 11 cfg-agent-fleet s-coord 80 alpha"],
  ["armed", false, false, "armed 1796342621 - cfg-agent-fleet s-coord 80"]];

await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#acct .acct-name:not(:empty)", { timeout: 30000 });
await page.mouse.move(5, 1090);   // nowhere near the button: its hover colour would hide the one measured
const clones = [];
for (const [name, dnd, afk, care] of STATES) {
  flag(".afd-dnd", dnd); flag(".afd-afk", afk); careFile(care);
  await page.evaluate(() => loadFS());
  const m = await page.evaluate(() => {
    const b = document.querySelector("#bar [data-tr='moon']"), svg = b.querySelector("svg"), disc = svg?.querySelector(".disc");
    return { icon: b.dataset.icon || null, tone: b.dataset.tone || null, shape: svg?.dataset.shape || null, color: getComputedStyle(b).color,
      discFill: disc ? getComputedStyle(disc).fill : null, discStroke: disc ? getComputedStyle(disc).stroke : null, title: b.title,
      night: b.classList.contains("night-on"), w: Math.round(svg?.getBoundingClientRect().width || 0) };
  });
  out.states.push({ name, ...m });
  clones.push([name, await page.$eval("#bar .moonsplit", (s) => s.outerHTML)]);
}
if (shot) {   // every state's button side by side with its name, in the bar's own look
  await page.evaluate((cs) => {
    const strip = document.createElement("div");
    strip.id = "symstrip";
    strip.style.cssText = "position:fixed;left:20px;top:120px;z-index:99999;display:flex;gap:14px;padding:14px 18px;background:var(--bg0);border:1px solid var(--line);border-radius:12px";
    for (const [name, html] of cs) {
      const cell = document.createElement("div");
      cell.className = "bar-right";
      cell.style.cssText = "flex-direction:column;align-items:center;gap:4px;margin:0;font-size:11px;color:var(--ink2)";
      cell.innerHTML = html;
      const label = document.createElement("div");
      label.textContent = name;
      cell.append(label);
      strip.append(cell);
    }
    document.body.append(strip);
  }, clones);
  await page.locator("#symstrip").screenshot({ path: shot });
}
console.log(JSON.stringify(out));
await ctx.close();
