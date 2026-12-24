// CFG-1716 in a real headless Chrome (tests/test_sides_chrome.py): the owner 2026-12-23, "the left yellow area for collapsing
// panels i want to use for side buttons, not a single collapsible edge. the current leftmost columns widgets become separate side
// buttons that each collapse/uncollapse their respective side panel. when more than one is pinned, they share vertical space by
// 50:50 by default or the last persisted value for the pairing." On the Columns desk the left column (Projects, People and
// Entertainment, moved there) is folded onto the left edge: one side button per widget; a click pins its panel open (only that
// one), a second click collapses it; two pinned share the height 50:50; the divider dragged between them changes the ratio, which
// a reload brings back for that pair; another pair starts at 50:50. Toggling redraws no widget; pointing at an unpinned button
// peeks its panel; a button dragged into the desk puts the column back. Prints one JSON line.
// Usage: node tests/sides.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-sides-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1600, height: 1000 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const state = async () => (await fetch(base + "/api/state")).json();
const wait = (ms) => page.waitForTimeout(ms);
const ready = async () => { await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 }); await wait(800); };
const out = { errors, setup: {} };

out.setup.mode = await post("/api/mosaic", { mode: "columns" });
out.setup.side = await post("/api/layout", { sides: { entertainment: "left" } });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await ready();
out.kids = await page.evaluate(() => [...document.querySelectorAll("#col-left > .area[data-w]")].map((a) => a.dataset.w));
out.chat0 = await page.evaluate(() => Math.round(document.querySelector(".area.chat").getBoundingClientRect().left));
out.setup.fold = await post("/api/edges", { op: "fold", col: "left", edge: "left" });
await page.reload({ waitUntil: "domcontentloaded" }); await ready();

const look = () => page.evaluate(() => {
  const g = document.querySelector("#edges .egroup[data-edge='left']");
  const btns = g ? [...g.querySelectorAll(".sbtn")] : [];
  const panels = g ? [...g.querySelectorAll(".spanel")] : [];
  const r = (n) => { const b = n.getBoundingClientRect(); return { x: Math.round(b.x), y: Math.round(b.y), w: Math.round(b.width), h: Math.round(b.height) }; };
  return {
    group: !!g, strip: !!g?.querySelector(".estrip"),
    buttons: btns.map((b) => ({ w: b.dataset.w, pressed: b.getAttribute("aria-pressed"), label: b.textContent.trim(), rect: r(b) })),
    panels: Object.fromEntries(panels.map((p) => [p.dataset.w, { open: p.classList.contains("open"), pinned: p.classList.contains("pinned"),
      holds: [...p.querySelectorAll(":scope > .area[data-w]")].map((a) => a.dataset.w), rect: r(p) }])),
    dividers: g ? g.querySelectorAll(".sdiv").length : 0,
    chat: Math.round(document.querySelector(".area.chat").getBoundingClientRect().left),
  };
});
const btn = async (w) => { const b = (await look()).buttons.find((x) => x.w === w); return b && [b.rect.x + b.rect.w / 2, b.rect.y + b.rect.h / 2]; };
const away = async () => { await page.mouse.move(1200, 500); };
const click = async (w) => { const c = await btn(w); if (!c) return false; await page.mouse.click(...c); await away(); await wait(900); return true; };
const pinnedOf = (l) => Object.entries(l.panels).filter(([, p]) => p.pinned && p.open).map(([k]) => k);
const ratio = (l, a, b) => +(l.panels[a].rect.h / (l.panels[a].rect.h + l.panels[b].rect.h)).toFixed(3);

// 1. folded: a rail of buttons, one per widget the column held, every panel closed
out.folded = await look();
if (!out.folded.buttons.length) { await ctx.close(); console.log(JSON.stringify(out)); process.exit(0); }
// 2. a click pins Projects only; the widgets on the desk are the same nodes after it (no redraw)
await page.evaluate(() => { for (const a of document.querySelectorAll("#desk .area[data-w], #edges .area[data-w]")) a.__mark = 1; });
const [p0, p1] = out.kids;
await click(p0);
out.one = await look();
out.one.pinned = pinnedOf(out.one);
out.sameNodes = await page.evaluate(() => [...document.querySelectorAll("#desk .area[data-w], #edges .area[data-w]")].every((a) => a.__mark === 1));
// 3. a second one pinned: 50:50, one divider
await click(p1);
out.two = await look();
out.two.pinned = pinnedOf(out.two);
out.two.ratio = ratio(out.two, p0, p1);
if (process.env.AOS_SHOTS_DIR) await page.screenshot({ path: join(process.env.AOS_SHOTS_DIR, "1716-side-buttons.png") });
// 4. the divider dragged 120 px down: the ratio changes and is stored for that pair
const dv = await page.evaluate(() => { const d = document.querySelector("#edges .sdiv"); if (!d) return null;
  const r = d.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; });
if (dv) {
  await page.mouse.move(...dv); await page.mouse.down();
  await page.mouse.move(dv[0], dv[1] + 120, { steps: 12 }); await page.mouse.up(); await away(); await wait(900);
}
out.dragged = await look();
out.dragged.ratio = ratio(out.dragged, p0, p1);
out.dragged.stored = (await state()).sides;
// 5. a reload: the same two pinned at the dragged ratio
await page.reload({ waitUntil: "domcontentloaded" }); await ready();
out.reloaded = await look();
out.reloaded.pinned = pinnedOf(out.reloaded);
out.reloaded.ratio = ratio(out.reloaded, p0, p1);
// 6. another pair: the second collapses, Entertainment pinned → 50:50
const p2 = out.kids[2];
await click(p1);
out.collapsed = await look();
out.collapsed.pinned = pinnedOf(out.collapsed);
await click(p2);
out.other = await look();
out.other.pinned = pinnedOf(out.other);
out.other.ratio = ratio(out.other, p0, p2);
// 7. pointing at an unpinned button peeks its panel (not pinned); leaving folds it away
const c1 = await btn(p1);
await page.mouse.move(...c1); await wait(700);
out.peek = (await look()).panels[p1];
await away(); await wait(1100);
out.peekGone = (await look()).panels[p1];
// 8. all collapsed: the chat is back where the rail alone leaves it
await click(p0); await click(p2);
out.none = await look();
out.none.pinned = pinnedOf(out.none);
out.stored = (await state()).sides;
// 9. reduced motion: no slide
out.motion = await page.evaluate(() => getComputedStyle(document.querySelector("#edges .spanel")).transitionDuration);
await page.emulateMedia({ reducedMotion: "reduce" });
out.reduced = await page.evaluate(() => getComputedStyle(document.querySelector("#edges .spanel")).transitionDuration);
await page.emulateMedia({ reducedMotion: "no-preference" });
// 10. a button dragged into the desk puts the column back
const cb = await btn(p0);
await page.mouse.move(...cb); await page.mouse.down();
await page.mouse.move(cb[0] + 140, cb[1], { steps: 12 }); await page.mouse.up(); await wait(1500);
out.restored = { edgecols: (await state()).edgecols,
  kids: await page.evaluate(() => [...document.querySelectorAll("#col-left > .area[data-w]")].map((a) => a.dataset.w)) };
await ctx.close();
console.log(JSON.stringify(out));
