// CFG-1494 in a real headless Chrome (tests/test_chatw2_chrome.py), on tests/test_qpin_chrome.py's offline test server (the
// Coordinator cfg-agent-fleet idle; alpha busy; waity and waity2 at a question). The owner 2026-12-13: the second chat had no title
// line and no way to add tabs (further chats or websites), and a chat dragged into it split the widget in two; 2026-12-16: a second
// fully functional chat window. The "second chat tab" was a pane
// (CFG-1373); since CFG-1494 a tab dragged out of the chat is a CHAT WIDGET (CFG-1455) — its title line, its tab row, its "+" —
// and a tab dropped onto a chat widget becomes its tab. One run, measured step by step, on the Columns desk or the mosaic.
// Prints one JSON line. Usage: node tests/chatw2.check.mjs <afos-base> <columns|mosaic> [shot-dir]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, layout = "columns", shotDir = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-chatw2-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors, layout };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const state = async () => (await fetch(base + "/api/state")).json();
const wait = (ms) => page.waitForTimeout(ms);
const ready = async () => { await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 }); await wait(900); };
await post("/api/mosaic", { mode: layout });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await ready();

// ---- what is on the desk ----
const strip = () => page.evaluate(() => [...document.querySelectorAll(".area.chat .tabs > .tab[data-tab]")].map((t) => t.dataset.tab));
const widgets = () => page.evaluate(() => [...document.querySelectorAll("#desk .area.chatw[data-w], #edges .area.chatw[data-w]")].map((a) => {
  const box = a.closest("#mosaic") ? a.closest(".mcol") : a.closest("#edges .egroup") || a.parentElement, log = a.querySelector(".pane-log"), r = a.getBoundingClientRect();
  return { key: a.dataset.w, title: a.querySelector("h2 .ctitle")?.textContent || null, tabs: [...a.querySelectorAll(".chatw-tabs > .tab[data-tab]")].map((t) => t.dataset.tab),
    on: a.querySelector(".chatw-tabs > .tab.on[data-tab]")?.dataset.tab || null, add: !!a.querySelector(".chatw-tabs .tab-add"), x: !!a.querySelector("h2 .chatw-x"),
    log: log ? log.innerText.slice(0, 200) : null, input: !!a.querySelector(".pane-in"), card: !!a.querySelector(".pane-log .qcard"),
    empty: a.querySelector(".chatw-none")?.textContent || null, col: box?.dataset.col || box?.dataset.edge || null,
    colKids: box ? [...box.querySelectorAll(".area[data-w]")].map((x) => x.dataset.w) : [], rect: { x: Math.round(r.x), y: Math.round(r.y), w: Math.round(r.width), h: Math.round(r.height) } };
}));
const panesOnDesk = () => page.evaluate(() => [...document.querySelectorAll("#desk .area.pane[data-tab]")].map((a) => a.dataset.tab));
const snap = async () => ({ strip: await strip(), widgets: await widgets(), panes: await panesOnDesk(), active: await page.evaluate(() => activeTab),
  stored: { chatw: (await state()).chatw, panes: (await state()).panes } });

// ---- synthetic drags: press, move past the 6 px, read the targets, go to the one `pick` names, let go ----
const mid = (r) => ({ x: r.x + r.w / 2, y: r.y + r.h / 2 });
const targets = () => page.evaluate(() => {
  const rr = (n) => { const r = n.getBoundingClientRect(); return { x: r.x, y: r.y, w: r.width, h: r.height }; };
  return { ph: [...document.querySelectorAll("#dndlayer .dph")].map((d) => ({ kind: d.classList.contains("col") ? "col" : "row", before: d.dataset.before || null, col: d.dataset.col || null, ...rr(d) })),
    strip: document.querySelector(".area.chat .tabs") ? rr(document.querySelector(".area.chat .tabs")) : null, dragging: document.body.classList.contains("dnd") };
});
const lit = () => page.evaluate(() => ({ ph: [...document.querySelectorAll("#dndlayer .dph.over")].map((d) => ({ before: d.dataset.before || null, col: d.dataset.col || null,
  kind: d.classList.contains("col") ? "col" : "row" })), strip: !!document.querySelector(".area.chat .tabs.dnd-over"),
  onto: document.querySelector(".dnd-onto")?.dataset.w || document.querySelector(".dnd-onto")?.dataset.col || null }));
async function drag(fromSel, pick, shot = "") {
  const from = await page.evaluate((s) => { const n = document.querySelector(s); if (!n) return null; const r = n.getBoundingClientRect(); return { x: r.x + Math.min(10, r.width / 2), y: r.y + r.height / 2 }; }, fromSel);
  if (!from) return { error: "no " + fromSel };
  await page.mouse.move(from.x, from.y); await page.mouse.down();
  await page.mouse.move(from.x + 14, from.y + 10, { steps: 4 });
  await wait(150);
  const t = await targets(), to = typeof pick === "function" ? pick(t) : pick;
  if (!to) { await page.mouse.up(); return { error: "no target", t }; }
  await page.mouse.move(to.x, to.y, { steps: 14 });
  await wait(200);
  const shown = await lit();
  shown.to = { x: Math.round(to.x), y: Math.round(to.y) };
  if (shot) await page.screenshot({ path: shot });
  await page.mouse.up();
  await wait(1400);
  return { t, shown };
}
const centre = (sel) => page.evaluate((s) => { const n = document.querySelector(s); if (!n) return null; const r = n.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; }, sel);
const dialog = () => page.evaluate(() => { const d = document.querySelector("#askdup"); return d && !d.hidden ? { text: d.querySelector(".dupq")?.textContent || "", yes: !!d.querySelector(".dup-yes"), no: !!d.querySelector(".dup-no") } : null; });
const colOf = (k) => page.evaluate((k) => { const a = document.querySelector(`#desk .area[data-w='${k}']`); const box = a?.closest("#mosaic") ? a.closest(".mcol") : a?.parentElement; return box?.dataset.col || null; }, k);

try {
  out.before = await snap();
  // 1. alpha's tab onto the gap before the last column: a CHAT WIDGET of its own holding alpha — its title line, its tab row, its "+"
  const rightmost = (t) => { const cs = t.ph.filter((p) => p.kind === "col"); return mid(cs[cs.length - 2]); };
  const d1 = await drag(".area.chat .tabs > .tab[data-tab='alpha']", rightmost);
  out.drag1 = { lit: d1.shown, error: d1.error || null };
  await page.waitForSelector("#desk .area.chatw .pane-log .msg, #desk .area.chatw .chatw-none", { timeout: 10000 }).catch(() => {});
  out.out1 = await snap();
  const W = out.out1.widgets[0] ? `.area.chatw[data-w='${out.out1.widgets[0].key}']` : ".area.chatw";
  // 2. waity's tab dropped onto the MIDDLE of that widget: a tab of it — no second widget, nothing split
  const d2 = await drag(".area.chat .tabs > .tab[data-tab='waity']", await centre(`${W} .pane-log`));
  out.drag2 = { lit: d2.shown, error: d2.error || null };
  await page.waitForSelector(`${W} .pane-log .qcard`, { timeout: 10000 }).catch(() => {});
  out.onto2 = await snap();
  if (shotDir) await page.screenshot({ path: join(shotDir, `cfg1494-second-chat-${layout}.png`) });
  // 3. its "+": the same menu as the chat's — Website, Office document, Project session…
  await page.click(`${W} .tab-add`);
  await wait(300);
  out.menu3 = await page.evaluate(() => { const m = document.querySelector("#tabmenu"); return m && !m.hidden ? [...m.querySelectorAll("[data-kind]")].map((n) => n.dataset.kind) : null; });
  await page.keyboard.press("Escape");
  await wait(200);
  // 4. a reload keeps both tabs in it
  await page.reload({ waitUntil: "domcontentloaded" });
  await ready();
  out.reload4 = await snap();
  // 5. waity's tab dragged out of the widget onto the chat: a tab of the chat again, in front
  const d5 = await drag(`${W} .chatw-tabs > .tab[data-tab='waity']`, await centre("#chat-log"));
  out.drag5 = { lit: d5.shown, error: d5.error || null };
  out.back5 = await snap();
  // 6. alpha's tab dragged out of the widget onto the bottom of Projects' column: a second chat widget there, the first one empty
  const projCol = await colOf("projects");
  const d6 = await drag(`${W} .chatw-tabs > .tab[data-tab='alpha']`, (t) => { const p = t.ph.find((x) => x.kind === "row" && x.col === projCol && !x.before); return p ? mid(p) : null; });
  out.drag6 = { lit: d6.shown, error: d6.error || null, projCol };
  await wait(600);
  out.second6 = await snap();
  // 7. the ✕ of each closes like a tab's × (Q-1494-X "Ask + end, like a tab"): the empty one closes at once (nothing to ask), an empty
  // widget keeps its place; the one holding alpha asks the tab's own question — No keeps it; Yes ends alpha (the end mocked: never a
  // live session here) and closes the widget, alpha does not go back into the chat's row
  const first = out.second6.widgets.find((x) => !x.tabs.length), second = out.second6.widgets.find((x) => x.tabs.includes("alpha"));   // the emptied one, the new one
  const ended = [];
  await page.route("**/api/session/*/end", (route) => { ended.push(decodeURIComponent(route.request().url().replace(base, ""))); route.fulfill({ json: { ok: true, op: "end" } }); });
  if (first) { await page.click(`.area.chatw[data-w='${first.key}'] h2 .chatw-x`); await wait(1200); }
  out.closed7a = { ...(await snap()), dialog: await dialog() };
  if (second) { await page.click(`.area.chatw[data-w='${second.key}'] h2 .chatw-x`); await wait(500); }
  out.ask7b = { dialog: await dialog(), ended: [...ended] };
  await page.click("#askdup .dup-no");
  await wait(700);
  out.no7b = { ...(await snap()), dialog: await dialog(), ended: [...ended] };
  if (second) { await page.click(`.area.chatw[data-w='${second.key}'] h2 .chatw-x`); await wait(500); }
  await page.click("#askdup .dup-yes");
  await wait(1500);
  out.closed7b = { ...(await snap()), dialog: await dialog(), ended: [...ended] };
  out.empties7 = (await state()).layout.empty;
  // 8. CFG-1673 (the user 2026-12-22: "make the home tab draggable so ican move ot over to chat 2 widget"): the Coordinator's Home tab
  // drags like any other — out of the chat onto the gap before the last column, a chat widget holding it
  const coord = await page.evaluate(() => S.coordinator);
  const d8 = await drag(`.area.chat .tabs > .tab[data-tab='${coord}']`, rightmost);
  out.home8 = { coord, lit: d8.shown || null, error: d8.error || null, ...(await snap()) };
} catch (e) {
  out.fatal = String(e.message || e).slice(0, 400);
  out.toast = await page.evaluate(() => document.querySelector("#toast")?.textContent || "").catch(() => "");
}
await ctx.close();
console.log(JSON.stringify(out));
