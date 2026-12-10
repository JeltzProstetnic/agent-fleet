// CFG-1346 (UN-133) in a real headless Chrome (tests/test_edges_chrome.py): the auto-collapse panels, the easier variant — a
// thin strip along the whole length of a desk edge holds one widget. Projects (the test desk's widget with tiles in it) goes
// onto the left edge through its header's ⇥ menu; hovering the strip opens the panel after 300 ms over the content (nothing
// moves), leaving closes it 600 ms later; the pin in its header keeps it open, Esc leaves a pinned one and closes an
// unpinned one; a click on the strip pins it open at once; a reload keeps Projects on its edge; Documents' menu says the
// left edge is taken and Documents goes right; the server refuses a second panel on a taken edge; "Back onto the desk"
// returns Projects. Prints one JSON line; an optional screenshot of the desk with the pinned-open panel.
// Usage: node tests/edges.check.mjs <afos-base> [columns|mosaic] [screenshot.png]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns", shotPath = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-edges-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1600, height: 1000 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
await post("/api/mosaic", { mode: layout });
const ready = async () => { await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 }); await page.waitForTimeout(800); };
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await ready();
const wait = (ms) => page.waitForTimeout(ms);

const rect = (sel) => page.evaluate((s) => { const e = document.querySelector(s); if (!e) return null;
  const r = e.getBoundingClientRect(); return { x: r.x, y: r.y, w: r.width, h: r.height }; }, sel);
const centre = (r) => [r.x + r.w / 2, r.y + r.h / 2];
const look = (edge) => page.evaluate((edge) => {
  const g = document.querySelector(`#edges .egroup[data-edge='${edge}']`), p = g?.querySelector(".epanel"), r = p?.getBoundingClientRect();
  return { group: !!g, w: g?.dataset.w || null, open: !!p?.classList.contains("open"), pinned: !!g?.classList.contains("pinned"),
    panel: r ? { x: Math.round(r.x), y: Math.round(r.y), w: Math.round(r.width), h: Math.round(r.height) } : null,
    inView: !!r && r.left >= 0 && r.top >= 0 && r.right <= innerWidth && r.bottom <= innerHeight,
    holds: p ? [...p.querySelectorAll(":scope .area[data-w]")].map((a) => a.dataset.w) : [],
    drawerLook: !!p?.classList.contains("drawer") };
}, edge);
const onDesk = (k) => page.evaluate((k) => !!document.querySelector(`#desk > .col .area[data-w='${k}'], #mosaic .area[data-w='${k}']`), k);
const deskBoxes = () => page.evaluate(() => [...document.querySelectorAll("#desk > .col:not([hidden]) > .area[data-w], #mosaic .mcell")]
  .map((e) => { const r = e.getBoundingClientRect(); return [e.dataset.w, Math.round(r.x), Math.round(r.y), Math.round(r.width), Math.round(r.height)].join(","); }));
const menuRows = () => page.evaluate(() => [...document.querySelectorAll("#edgemenu .dm")].map((b) => ({ edge: b.dataset.edge || null,
  back: b.classList.contains("back"), text: b.textContent.trim(), disabled: b.disabled })));
const openMenu = async (sel) => { await page.hover(sel.replace(/ \.tools .*$/, "")).catch(() => {}); await page.click(sel); await wait(150); };
const out = { errors, layout };
const away = async () => { const d = await rect("#desk"); await page.mouse.move(d.x + d.w * 0.6, d.y + d.h * 0.5); };

// 1. Projects onto the left edge, through the ⇥ in its header
const W = "projects";
await openMenu(`.area[data-w='${W}'] > h2 .tools button.eto`);
out.menu1 = await menuRows();
await page.click("#edgemenu .dm[data-edge='left']");
await page.waitForSelector(`#edges .egroup[data-edge='left'][data-w='${W}']`, { state: "attached", timeout: 10000 });   // the group has no box of its own
await wait(700);
await away(); await wait(700);
out.afterPut = { onDesk: await onDesk(W), ...(await look("left")), strip: await rect("#edges .estrip.left"), desk: await rect("#desk"),
  stripStyle: await page.evaluate(() => { const s = getComputedStyle(document.querySelector("#edges .estrip.left"));
    return { bg: s.backgroundColor, opacity: s.opacity, text: document.querySelector("#edges .estrip.left").textContent }; }) };
const strip = out.afterPut.strip;

// 2. hover: closed at 150 ms, open by 700 ms; it slides over the content and nothing on the desk moves
const before = await deskBoxes();
await page.mouse.move(...centre(strip));
await wait(150);
out.at150 = (await look("left")).open;
out.hoverOpacity = await page.evaluate(() => getComputedStyle(document.querySelector("#edges .estrip.left")).opacity);
await wait(550);
out.at700 = await look("left");
out.deskUnmoved = JSON.stringify(before) === JSON.stringify(await deskBoxes());

// 3. leave: still open after 250 ms, closed by 1100 ms
await away();
await wait(250);
out.leave250 = (await look("left")).open;
await wait(850);
out.leave1100 = (await look("left")).open;

// 4. the pin in its header keeps it open; Esc leaves a pinned one open
await page.mouse.move(...centre(strip)); await wait(600);
const pin = await rect("#edges .epanel.left .epin");
out.pinInHeader = await page.evaluate(() => !!document.querySelector("#edges .epanel.left .area > h2 .epin"));
await page.mouse.click(...centre(pin));
await away(); await wait(1200);
out.pinnedStays = await look("left");
await page.keyboard.press("Escape"); await wait(300);
out.pinnedAfterEsc = (await look("left")).open;

// 5. unpinned again: it closes 600 ms after the pointer leaves
await page.mouse.click(...centre(pin));
await away(); await wait(250);
out.unpinned250 = await look("left");
await wait(850);
out.unpinned1100 = (await look("left")).open;

// 6. Esc closes an unpinned open panel at once, with the pointer still on it
await page.mouse.move(...centre(strip)); await wait(600);
const p6 = (await look("left")).panel;
await page.mouse.move(p6.x + p6.w / 2, p6.y + p6.h / 2);
out.escOpenBefore = (await look("left")).open;
await page.keyboard.press("Escape"); await wait(60);
out.escClosed = !(await look("left")).open;

// 7. a click on the strip pins it open at once (well before the 300 ms)
await away(); await wait(800);
await page.mouse.click(...centre(strip)); await wait(60);
out.clickPinned = await look("left");
await away(); await wait(900);
out.clickPinnedLater = await look("left");
if (shotPath) await page.screenshot({ path: shotPath });

// 8. a reload: Projects is still on its edge (the pin is the page's, so it starts closed)
await page.reload({ waitUntil: "domcontentloaded" });
await ready();
out.afterReload = { onDesk: await onDesk(W), ...(await look("left")) };

// 9. one panel per edge: Documents' menu says the left edge is taken; Documents goes right; the server refuses a second one left
await openMenu(".area[data-w='topics'] > h2 .tools button.eto");
out.menu2 = await menuRows();
await page.click("#edgemenu .dm[data-edge='right']");
await page.waitForSelector("#edges .egroup[data-edge='right'][data-w='topics']", { state: "attached", timeout: 10000 });
await wait(700);
out.refused = await post("/api/edges", { op: "put", key: "next", edge: "left" });
out.edgesNow = (await (await fetch(base + "/api/state")).json()).edges;

// 10. back onto the desk, from the ⇥ in the panel's header
await away(); await wait(300);
await page.mouse.click(...centre(strip)); await wait(400);
await page.click("#edges .epanel.left .area > h2 .eto"); await wait(150);
out.menu3 = await menuRows();
await page.click("#edgemenu .dm.back");
await page.waitForFunction(() => !document.querySelector("#edges .egroup[data-edge='left']"), null, { timeout: 10000 });
await wait(700);
out.backOnDesk = await onDesk(W);
out.leftGone = !(await look("left")).group;
await ctx.close();
console.log(JSON.stringify(out));
