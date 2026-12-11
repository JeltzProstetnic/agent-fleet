// CFG-1373 (UN-138) in a real headless Chrome (tests/test_layoutdnd_chrome.py): layout by drag and drop, one phase per run.
//   containers  every column is a parent container with a stable id kept by the server — the Columns desk's sections, the
//               mosaic's .mcol boxes; the mosaic adopts its clusters as columns without moving a pixel, and keeps them across
//               a reload
//   panes       a session's tab dragged out of the chat's tab row onto a column placeholder is a pane in a new column: its log,
//               its own input; two chats side by side; a second tab into the pane's column; a line sent from the pane goes to
//               its session; a reload keeps them; the pane's header dropped onto the tab row makes it a tab again; the docked
//               browser's website button dragged out is a pane whose slot the Chrome window follows (the dock is mocked)
// Prints one JSON line. Usage: node tests/layoutdnd.check.mjs <afos-base> <phase> <columns|mosaic> [shot-dir]
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, phase, layout = "columns", shotDir = ""] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-dnd-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 1800, height: 1000 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const state = async () => (await fetch(base + "/api/state")).json();
await post("/api/mosaic", { mode: layout });
const ready = async () => { await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 }); await page.waitForTimeout(900); };
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await ready();
const wait = (ms) => page.waitForTimeout(ms);
const out = { errors, layout, phase };

// every widget on the desk, its parent container and that container's id
const containers = () => page.evaluate(() => {
  const mos = !document.querySelector("#mosaic").hidden;
  const areas = [...document.querySelectorAll(mos ? "#mosaic .mcell > .area[data-w], #mosaic .mcell > .mstack > .area[data-w]" : "#desk > .col > .area[data-w]")];
  const box = (a) => (mos ? a.closest(".mcol") : a.parentElement);
  return {
    stored: mos ? (S.layout.mosaic.cols || []).map((c) => c.id) : S.layout.cols,
    widgets: areas.map((a) => ({ w: a.dataset.w, box: box(a)?.className || null, id: box(a)?.dataset.col || null })),
    boxes: [...document.querySelectorAll(mos ? "#mosaic > .mcol" : "#desk > .col:not([hidden])")].map((c) => ({ id: c.dataset.col || null,
      kids: [...c.querySelectorAll(mos ? ":scope > .mcell" : ":scope > .area[data-w]")].map((k) => k.dataset.w) })),
  };
});
const cellRects = () => page.evaluate(() => Object.fromEntries([...document.querySelectorAll("#mosaic .mcell[data-w]")].map((c) => {
  const r = c.getBoundingClientRect(); return [c.dataset.w, [Math.round(r.x), Math.round(r.y), Math.round(r.width), Math.round(r.height)].join(",")]; })));

if (phase === "containers") {
  out.first = await containers();
  if (layout === "mosaic") {
    // the pixels the mosaic had before it had columns: the pack without them, at today's size and caps, against what is drawn
    await page.waitForFunction(() => (S.layout.mosaic.cols || []).length > 0, null, { timeout: 10000 }).catch(() => {});
    out.storedAfterAdopt = (await state()).layout.mosaic.cols || [];
    out.sameAsWithout = await page.evaluate(() => {
      const box = document.querySelector("#mosaic"), W = box.clientWidth, H = box.clientHeight, r0 = box.getBoundingClientRect();
      const free = Mosaic.pack(mosaicItems(), W, H, mosaicCaps());
      const drawn = Object.fromEntries([...box.querySelectorAll(".mcell[data-w]")].map((c) => { const r = c.getBoundingClientRect();
        return [c.dataset.w, [Math.round(r.x - r0.x), Math.round(r.y - r0.y), Math.round(r.width), Math.round(r.height)].join(",")]; }));
      const want = Object.fromEntries(free.cells.map((c) => [c.key, [c.x, c.y, c.w, c.h].join(",")]));
      return { equal: JSON.stringify(Object.keys(want).sort().map((k) => want[k])) === JSON.stringify(Object.keys(want).sort().map((k) => drawn[k])), want, drawn };
    });
    out.rectsBefore = await cellRects();
  }
  await page.reload({ waitUntil: "domcontentloaded" });
  await ready();
  out.afterReload = await containers();
  if (layout === "mosaic") out.rectsAfter = await cellRects();
  if (shotDir) await page.screenshot({ path: join(shotDir, `cfg1373-containers-${layout}.png`) });
}

// ---- synthetic drags: press, move past the 6 px, read the targets, go to the one `pick` names, let go ----
const mid = (r) => ({ x: r.x + r.w / 2, y: r.y + r.h / 2 });
const targets = () => page.evaluate(() => {
  const rr = (n) => { const r = n.getBoundingClientRect(); return { x: r.x, y: r.y, w: r.width, h: r.height }; };
  return { ph: [...document.querySelectorAll("#dndlayer .dph")].map((d) => ({ kind: d.classList.contains("col") ? "col" : "row", before: d.dataset.before || null, col: d.dataset.col || null, ...rr(d) })),
    edges: [...document.querySelectorAll("#edges .edrop")].map((d) => ({ edge: d.dataset.edge, taken: d.classList.contains("taken"), text: d.textContent, ...rr(d) })),
    strip: document.querySelector(".area.chat .tabs") ? rr(document.querySelector(".area.chat .tabs")) : null, dragging: document.body.classList.contains("dnd") };
});
const lit = () => page.evaluate(() => ({ ph: [...document.querySelectorAll("#dndlayer .dph.over")].map((d) => ({ before: d.dataset.before || null, col: d.dataset.col || null,
  kind: d.classList.contains("col") ? "col" : "row" })), edge: document.querySelector("#edges .edrop.over")?.dataset.edge || null,
  strip: !!document.querySelector(".area.chat .tabs.dnd-over"), onto: document.querySelector(".dnd-onto")?.dataset.col || null }));
async function drag(fromSel, pick, shot = "") {
  // pressed near its left end: on a header that is its title, never the tabs or tools further right
  const from = await page.evaluate((s) => { const n = document.querySelector(s); if (!n) return null; const r = n.getBoundingClientRect(); return { x: r.x + Math.min(10, r.width / 2), y: r.y + r.height / 2 }; }, fromSel);
  if (!from) return { error: "no " + fromSel };
  await page.mouse.move(from.x, from.y); await page.mouse.down();
  await page.mouse.move(from.x + 14, from.y + 10, { steps: 4 });   // past the 6 px: the drag begins
  await wait(150);
  const t = await targets(), to = pick(t);
  if (!to) { await page.mouse.up(); return { error: "no target", t }; }
  await page.evaluate(() => { window.__mv = []; addEventListener("mousemove", (e) => { const h = dndHit(e.clientX, e.clientY); window.__mv.push([e.clientX, e.clientY, h ? h.kind : null]); }); });
  await page.mouse.move(to.x, to.y, { steps: 14 });
  await wait(200);
  const shown = await lit();
  shown.to = { x: Math.round(to.x), y: Math.round(to.y) };
  shown.hit = await page.evaluate(({ x, y }) => { const h = dndHit(x, y); return h ? { kind: h.kind, before: h.before ?? null, col: h.col ?? null } : null; }, to);
  shown.state = await page.evaluate(() => ({ lit: DND.lit, over: DND.over?.kind || null, on: DND.on, layer: !!DND.layer?.isConnected, mv: window.__mv.slice(-4) }));
  if (shot) await page.screenshot({ path: shot });
  await page.mouse.up();
  await wait(1200);
  return { t, shown };
}
const strip = () => page.evaluate(() => [...document.querySelectorAll(".area.chat .tabs > .tab[data-tab]")].map((t) => t.dataset.tab));
const paneInfo = (tab) => page.evaluate((tab) => {
  const a = [...document.querySelectorAll("#desk .area.pane")].find((x) => x.dataset.tab === tab);
  if (!a) return null;
  const box = a.closest("#mosaic") ? a.closest(".mcol") : a.parentElement, r = a.getBoundingClientRect();
  return { key: a.dataset.w, col: box?.dataset.col || null, colKids: box ? [...box.querySelectorAll(".area[data-w]")].map((x) => x.dataset.w) : [],
    title: a.querySelector(".pname")?.textContent, log: a.querySelector(".pane-log")?.innerText.slice(0, 300) || "", input: !!a.querySelector(".pane-in"),
    card: !!a.querySelector(".pane-log .qcard"), slot: a.querySelector(".dockslot") ? (() => { const s = a.querySelector(".dockslot").getBoundingClientRect();
      return { left: s.left, top: s.top, width: s.width, height: s.height }; })() : null, rect: { x: r.x, y: r.y, w: r.width, h: r.height } };
}, tab);

async function panes() {
  const sent = [];
  page.on("request", (r) => { if (r.method() === "POST" && /\/api\/session\/[^/]+\/send$/.test(r.url())) sent.push({ url: r.url().replace(base, ""), body: r.postDataJSON() }); });
  out.stripBefore = await strip();
  const rightmost = (t) => { const cs = t.ph.filter((p) => p.kind === "col"); return cs[cs.length - 2]; };   // the gap before the last column
  // 1. alpha's tab onto the gap before the last column: a pane in a column of its own
  const d1 = await drag(".area.chat .tabs > .tab[data-tab='alpha']", (t) => mid(rightmost(t)), shotDir ? join(shotDir, `cfg1373-placeholder-${layout}.png`) : "");
  out.drag1 = { placeholders: d1.t?.ph.length, cols: d1.t?.ph.filter((p) => p.kind === "col").map((p) => p.before), lit: d1.shown, edges: d1.t?.edges.map((e) => e.edge), dragging: d1.t?.dragging };
  await page.waitForSelector("#desk .area.pane[data-tab='alpha'] .pane-log .msg", { timeout: 10000 }).catch(() => {});
  out.pane1 = await paneInfo("alpha");
  out.stripAfter1 = await strip();
  out.stored1 = (await state()).panes;
  // two chats side by side
  out.side = await page.evaluate(() => { const c = document.querySelector("#desk .area.chat")?.getBoundingClientRect(), p = document.querySelector("#desk .area.pane[data-tab='alpha']")?.getBoundingClientRect();
    if (!c || !p) return { missing: !c ? "chat" : "pane", toast: document.querySelector("#toast")?.textContent };
    return { chat: { x: c.x, w: c.width, h: c.height }, pane: { x: p.x, w: p.width, h: p.height }, overlapX: Math.max(0, Math.min(c.right, p.right) - Math.max(c.left, p.left)),
      inputs: document.querySelectorAll("#desk .area.chat #chat-in, #desk .area.pane .pane-in").length }; });
  if (shotDir) await page.screenshot({ path: join(shotDir, `cfg1373-two-chats-${layout}.png`) });
  // 2. waity's tab into the pane's column, at its bottom: two panes stacked; waity's question card is in its pane, not pinned
  const col1 = out.pane1?.col;
  const d2 = await drag(".area.chat .tabs > .tab[data-tab='waity']", (t) => { const p = t.ph.find((x) => x.kind === "row" && x.col === col1 && !x.before); return p ? mid(p) : null; });
  out.drag2 = { lit: d2.shown, error: d2.error || null };
  await page.waitForSelector("#desk .area.pane[data-tab='waity'] .pane-log .qcard", { timeout: 10000 }).catch(() => {});
  out.pane2 = await paneInfo("waity");
  out.pinnedWaity = await page.evaluate(() => (document.querySelector("#qpin .qpin-title")?.textContent || "").includes("waity "));
  // 3. a line typed into alpha's pane goes to the alpha session
  await page.click("#desk .area.pane[data-tab='alpha'] .pane-in");
  await page.keyboard.type("hello from the pane");
  await page.keyboard.press("Enter");
  await wait(1500);
  out.sent = sent;
  // 4. a reload keeps both
  await page.reload({ waitUntil: "domcontentloaded" });
  await ready();
  out.reload = { alpha: await paneInfo("alpha"), waity: await paneInfo("waity"), strip: await strip() };
  // 5. alpha's pane header onto the chat's tab row: a tab again, in front
  const d3 = await drag("#desk .area.pane[data-tab='alpha'] > h2 .pname", (t) => (t.strip ? mid(t.strip) : null));
  out.drag3 = { lit: d3.shown, error: d3.error || null };
  out.back = { pane: await paneInfo("alpha"), strip: await strip(), active: await page.evaluate(() => activeTab), stored: (await state()).panes };
  // 6. the docked browser (mocked: no Chrome here): its website button dragged out is a pane; the window follows its slot
  // CFG-1449: the mirror as the server keeps it now — the window's id and its home (this desktop's chat); his drag moves it (op home)
  const desk = await page.evaluate(() => S.desktops?.active || null), tab7 = { id: 7, url: "https://example.com/", title: "Example", active: true };
  const shows = [], mirror = { tabs: [tab7], windows: [{ id: 70, tabs: [tab7], max: false, home: { desk, place: "chat" }, front: true }],
    current: 70, window: true, shown: [], asleep: [], docs: [], stopped: [] };
  await page.route("**/api/dock", async (route) => {
    const rq = route.request();
    if (rq.method() === "POST") {
      const b = rq.postDataJSON();
      if (b.op === "show" || b.op === "open") shows.push(b);
      if (b.op === "home" && b.win === 70) mirror.windows[0].home = { desk, place: b.place };
      return route.fulfill({ json: { ok: true } });
    }
    return route.fulfill({ json: mirror });
  });
  // the desk's state carries the same mirror, as the server's does (CFG-1440: the page shows a docked window it knows of — the
  // pane's load() after the drop reads it from here)
  await page.route("**/api/state*", async (route) => {
    if (route.request().method() !== "GET") return route.continue();
    const r = await route.fetch(), s = await r.json();
    return route.fulfill({ response: r, body: JSON.stringify({ ...s, dock: mirror }) });
  });
  await page.setViewportSize({ width: 2600, height: 1000 });   // room in the tab row: the website button is not under "+N ▾"
  // the page looks at the docked window's tabs at once after it opened one (dockOpen); with none docked before, its own look
  // comes only every 30 s (CFG-1392) — the mocked window here appeared without this page opening it
  await page.evaluate(() => dockTabsLoad());
  await page.waitForSelector(".area.chat .tabs > .site-tab:not([hidden])", { timeout: 10000 }).catch(() => {});
  out.siteButton = await page.evaluate(() => !!document.querySelector(".area.chat .tabs > .site-tab:not([hidden])"));
  const d4 = await drag(".area.chat .tabs > .site-tab > img", (t) => { const cs = t.ph.filter((p) => p.kind === "col"); return cs.length ? mid(cs[0]) : null; });
  out.drag4 = { lit: d4.shown, error: d4.error || null, targets: d4.error ? d4.t : undefined };
  await wait(1200);
  out.dock = { pane: await paneInfo("web:dock"), lastShow: shows.at(-1) || null, siteInStrip: await page.evaluate(() => !!document.querySelector(".area.chat .tabs > .site-tab")) };
  await page.setViewportSize({ width: 1500, height: 950 });
  await wait(1200);
  out.dockResized = { pane: await paneInfo("web:dock"), lastShow: shows.at(-1) || null };
}
// ---- widgets under Ctrl (UN-073's drag by the header): the placeholders spawn a column or a row ----
const where = (k) => page.evaluate((k) => {
  const a = document.querySelector(`#desk .area[data-w='${k}']`);
  if (!a) return null;
  const box = a.closest("#mosaic") ? a.closest(".mcol") : a.parentElement;
  return { col: box?.dataset.col || null, kids: box ? [...box.querySelectorAll(".area[data-w]")].map((x) => x.dataset.w) : [] };
}, k);
async function ctrlDrag(key, pick, from = `#desk .area[data-w='${key}'] > h2`) {
  await page.keyboard.down("Control");
  await wait(450);   // held alone for 300 ms: the map and the separators are up
  const d = await drag(from, pick);
  await page.keyboard.up("Control");
  await wait(900);
  return d;
}
async function widgets() {
  const mos = layout === "mosaic", st0 = await state();
  out.before = { people: await where("people"), topics: await where("topics"), projects: await where("projects"),
    cols: mos ? st0.layout.mosaic.cols.map((c) => c.id) : st0.layout.cols,
    rows: mos ? Object.fromEntries(st0.layout.mosaic.cols.filter((c) => !c.rows.flat().includes("chat")).map((c) => [c.id, c.rows])) : {} };
  // 1. People into the gap before the last column: a column of its own
  const lastGap = (t) => { const cs = t.ph.filter((p) => p.kind === "col"); return cs.length > 1 ? mid(cs[cs.length - 2]) : null; };
  const d1 = await ctrlDrag("people", lastGap);
  out.w1 = { lit: d1.shown, error: d1.error || null, kinds: d1.t ? [...new Set(d1.t.ph.map((p) => p.kind))] : [], n: d1.t?.ph.length || 0,
    rowsPerCol: d1.t ? Object.fromEntries([...new Set(d1.t.ph.filter((p) => p.kind === "row").map((p) => p.col))].map((c) => [c, d1.t.ph.filter((p) => p.kind === "row" && p.col === c).length])) : {} };
  out.people1 = await where("people");
  out.cols1 = mos ? (await state()).layout.mosaic.cols.map((c) => c.id) : (await state()).layout.cols;
  // 2. Documents into the column Projects is in, above Projects: a new row there
  const projCol = (await where("projects"))?.col;
  const d2 = await ctrlDrag("topics", (t) => { const p = t.ph.find((x) => x.kind === "row" && x.col === projCol && x.before === "projects"); return p ? mid(p) : null; });
  out.w2 = { lit: d2.shown, error: d2.error || null };
  out.topics2 = await where("topics");
  // 3. People back to the bottom of Projects' column: its own column, empty now, is gone
  // (by its place in the map: its own header may sit under the map now, at the top centre)
  const d3 = await ctrlDrag("people", (t) => { const p = t.ph.find((x) => x.kind === "row" && x.col === projCol && !x.before); return p ? mid(p) : null; },
    "#snap .zone[data-before='people']");
  out.w3 = { lit: d3.shown, error: d3.error || null, ...(d3.error ? { t: d3.t ? { dragging: d3.t.dragging, rows: d3.t.ph.filter((p) => p.kind === "row").map((p) => `${p.col}:${p.before}`) } : null, projCol } : {}) };
  out.people3 = await where("people");
  out.cols3 = mos ? (await state()).layout.mosaic.cols.map((c) => c.id) : (await state()).layout.cols;
  out.emptied3 = mos ? null : await colInfo(out.people1?.col);   // the user 2026-12-10: the column it left holds an empty widget
  if (out.emptied3?.picker) {   // its ✕ takes the column away: the desk as the steps below expect it
    await page.evaluate((c) => document.querySelector(`#desk > .col[data-col='${c}'] .area.empty .wx`)?.click(), out.people1.col);
    await wait(1500);
  }
  // 4. the chat: only the gaps between columns (it takes its whole column along), never a row
  // (by its place in the map: hovering the chat's header shows the bookmarks bar there)
  const d4 = await ctrlDrag("chat", (t) => { const cs = t.ph.filter((p) => p.kind === "col"); return cs.length ? mid(cs[0]) : null; }, "#snap .zone.chat");
  out.w4 = { lit: d4.shown, error: d4.error || null, rows: d4.t ? d4.t.ph.filter((p) => p.kind === "row").length : -1, edges: d4.t?.edges.length ?? -1 };
  out.chat4 = await page.evaluate(() => { const c = document.querySelector("#desk .area.chat").getBoundingClientRect(), o = [...document.querySelectorAll("#desk .area[data-w]")]
    .filter((a) => a.dataset.w !== "chat" && !a.closest(".epanel")).map((a) => a.getBoundingClientRect().left); return { left: c.left, leftmost: Math.min(...o) >= c.left - 1 }; });
  out.cols4 = mos ? (await state()).layout.mosaic.cols.map((c) => c.rows.flat().join("+")) : (await state()).layout.cols;
  // 5. a tab let go anywhere on a column, away from every placeholder (the middle of Projects): onto it, at its bottom
  const onto = await page.evaluate(() => { const r = document.querySelector("#desk .area[data-w='projects']").getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; });
  const d5 = await drag(".area.chat .tabs > .tab[data-tab='waity2']", () => onto);
  out.w5 = { lit: d5.shown, error: d5.error || null };
  out.pane5 = await paneInfo("waity2");
  await page.reload({ waitUntil: "domcontentloaded" });
  await ready();
  out.reload = { people: await where("people"), topics: await where("topics") };
}
// ---- the edge panels (CFG-1346) as drop targets: a widget, a tab; one panel per edge ----
async function edges() {
  const edgeAt = (name) => (t) => { const e = t.edges.find((x) => x.edge === name); return e ? mid(e) : null; };
  // 1. Projects (under Ctrl) onto the left edge
  const d1 = await ctrlDrag("projects", edgeAt("left"), "#snap .zone[data-before='projects']");
  out.e1 = { lit: d1.shown, error: d1.error || null, targets: d1.t?.edges.map((e) => ({ edge: e.edge, taken: e.taken, text: e.text })) };
  out.edges1 = (await state()).edges;
  out.projectsOnDesk = await page.evaluate(() => !!document.querySelector("#desk > .col .area[data-w='projects'], #mosaic .area[data-w='projects']"));
  // 2. alpha's tab onto the right edge: a pane in that edge's panel
  const d2 = await drag(".area.chat .tabs > .tab[data-tab='alpha']", edgeAt("right"));
  out.e2 = { lit: d2.shown, error: d2.error || null, targets: d2.t?.edges.map((e) => ({ edge: e.edge, taken: e.taken, text: e.text })) };
  const st = await state();
  out.edges2 = st.edges; out.panes2 = st.panes;
  out.strip2 = await strip();
  // the pane in its panel: point at the strip, it opens with the pane's log and input box
  const s = await page.evaluate(() => { const r = document.querySelector("#edges .estrip.right")?.getBoundingClientRect(); return r ? { x: r.x + r.width / 2, y: r.y + r.height / 2 } : null; });
  if (s) { await page.mouse.move(s.x, s.y); await wait(800); }
  out.panel2 = await page.evaluate(() => { const p = document.querySelector("#edges .egroup[data-edge='right'] .epanel"), a = p?.querySelector(".area.pane");
    return { open: !!p?.classList.contains("open"), tab: a?.dataset.tab || null, log: a?.querySelector(".pane-log")?.innerText.slice(0, 200) || "", input: !!a?.querySelector(".pane-in") }; });
  await page.mouse.move(700, 500); await wait(900);
  // 3. Documents onto the left edge, which Projects holds: the band is dimmed, says so, and takes nothing
  const d3 = await ctrlDrag("topics", edgeAt("left"), "#snap .zone[data-before='topics']");
  out.e3 = { lit: d3.shown, error: d3.error || null };
  out.edges3 = (await state()).edges;
  out.topicsOnDesk = await page.evaluate(() => !!document.querySelector("#desk > .col .area[data-w='topics'], #mosaic .area[data-w='topics']"));
}
// ---- the user 2026-12-10, verbatim: "creating a new coordinator just moves it, removing last widget from a column doesnt replace
// it with an empty widget, so the column stays as a ghost and can neither be used nor filled. fix in place now, i want 4
// colums with two coordinator tabs" ----
// ghost  a pane in a column of its own, its ✕: the column stays with an empty widget whose picker fills it; the widget
//        dragged away again: an empty widget again; that empty widget's ✕: the column is gone
// coord  an empty widget (on the Columns desk a fourth column stored with nothing in it: the read gives it one), its picker's
//        "Chat (Coordinator)": a second Coordinator there as a pane, the chat stays with its Home tab; its own input box; a
//        line from it goes to the Coordinator; Home still opens the chat's own view; a reload keeps both
async function ghost() {
  const rightmost = (t) => { const cs = t.ph.filter((p) => p.kind === "col"); return cs.length > 1 ? mid(cs[cs.length - 2]) : null; };
  await drag(".area.chat .tabs > .tab[data-tab='waity2']", rightmost);
  await page.waitForSelector("#desk .area.pane[data-tab='waity2']", { timeout: 10000 }).catch(() => {});
  const p = out.pane1 = await paneInfo("waity2");
  await page.evaluate(() => document.querySelector("#desk .area.pane[data-tab='waity2'] .pback").click());   // its ✕
  await wait(1500);
  out.afterX = { col: await colInfo(p.col), cols: (await state()).layout.cols, strip: await strip() };
  if (shotDir) await page.screenshot({ path: join(shotDir, "cfg1210-ghost-empty.png") });
  await page.click(`#desk > .col[data-col='${p.col}'] .area.empty .wpick-w[data-w='people']`);   // its picker
  await wait(1500);
  out.afterPick = await colInfo(p.col);
  const projCol = (await where("projects"))?.col;   // People under Ctrl to the bottom of Projects' column
  const d = await ctrlDrag("people", (t) => { const ph = t.ph.find((x) => x.kind === "row" && x.col === projCol && !x.before); return ph ? mid(ph) : null; },
    "#snap .zone[data-before='people']");
  out.afterDrag = { col: await colInfo(p.col), people: await where("people"), error: d.error || null };
  await page.evaluate((c) => document.querySelector(`#desk > .col[data-col='${c}'] .area.empty .wx`).click(), p.col);   // the empty widget's ✕
  await wait(1500);
  out.afterRemove = { col: await colInfo(p.col), cols: (await state()).layout.cols };
}
async function coord() {
  const mos = layout === "mosaic", coordTab = await page.evaluate(() => S.coordinator);
  if (mos) await post("/api/empty", { op: "add" });
  else await post("/api/layout", { cols: ["left", "center", "c1", "right"] });   // a column stored with nothing in it
  await page.reload({ waitUntil: "domcontentloaded" });
  await ready();
  const eid = await page.evaluate(() => S.layout.empty[0] || null);
  out.before = { cols: (await state()).layout.cols, eid, chat: await where("chat"), emptyCol: eid ? await where(eid) : null };
  await page.click(`#desk .area.empty[data-w='${eid}'] .wpick-w[data-w='chat']`);   // "Chat (Coordinator)"
  await wait(1800);
  await page.waitForSelector(`#desk .area.pane[data-tab='${coordTab}'] .pane-log .msg`, { timeout: 10000 }).catch(() => {});
  const st = await state();
  out.pane = await paneInfo(coordTab);
  out.after = { cols: st.layout.cols, panes: st.panes, empty: st.layout.empty, chat: await where("chat"), strip: await strip(),
    active: await page.evaluate(() => activeTab), inputs: await page.evaluate(() => document.querySelectorAll("#desk .area.chat #chat-in, #desk .area.pane .pane-in").length),
    shownCols: mos ? null : await page.evaluate(() => [...document.querySelectorAll("#desk > .col:not([hidden])")].map((c) => c.dataset.col)) };
  if (shotDir) await page.screenshot({ path: join(shotDir, `cfg1210-two-coordinators-${layout}.png`) });
  const sent = [];
  page.on("request", (r) => { if (r.method() === "POST" && r.url().endsWith("/api/chat")) sent.push(r.postDataJSON()); });
  const pin = `#desk .area.pane[data-tab='${coordTab}'] .pane-in`;
  await page.click(pin);
  await page.keyboard.type("hello from the second coordinator");
  out.own = await page.evaluate(() => { render(); return { chat: document.querySelector("#chat-in")?.value ?? null, pane: document.querySelector("#desk .area.pane .pane-in")?.value ?? null }; });
  await page.focus(pin);
  await page.keyboard.press("Enter");
  await wait(1500);
  out.sent = sent;
  await page.click(".area.chat .tabs > .tab[data-tab='waity2']");   // another tab, then Home: the chat's own view of the Coordinator
  await wait(600);
  await page.click(`.area.chat .tabs > .tab[data-tab='${coordTab}']`);
  await wait(800);
  out.home = await page.evaluate(() => ({ active: activeTab, log: document.querySelector("#chat-log")?.dataset.tab || null }));
  await page.reload({ waitUntil: "domcontentloaded" });
  await ready();
  out.reload = { pane: await paneInfo(coordTab), chat: await where("chat"), strip: await strip() };
}
// back   the user ~18:1x/~18:2x: "dragging the session tab back INTO the original coordinator chat widget didnt work and left behind
//        a ghost area again", "it went into an additional new row in the layout" — a pane's header let go on the chat's log (the
//        chat widget, not only its thin tab row) makes it a tab again and its place holds an empty widget; People (under Ctrl)
//        onto that empty widget takes its place, no new row; a tab onto an empty widget is a pane in its place; a pane under
//        Ctrl onto the chat is a tab again
async function back() {
  const rightmost = (t) => { const cs = t.ph.filter((p) => p.kind === "col"); return cs.length > 1 ? mid(cs[cs.length - 2]) : null; };
  const logMid = () => page.evaluate(() => { const r = document.querySelector("#chat-log").getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; });
  const emptyAt = (c) => page.evaluate((c) => { const a = document.querySelector(`#desk > .col[data-col='${c}'] > .area.empty`); if (!a) return null;
    const r = a.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height * 0.7 }; }, c);
  await drag(".area.chat .tabs > .tab[data-tab='waity2']", rightmost);
  await page.waitForSelector("#desk .area.pane[data-tab='waity2']", { timeout: 10000 }).catch(() => {});
  const p = out.pane1 = await paneInfo("waity2");
  const at1 = await logMid();
  const d1 = await drag("#desk .area.pane[data-tab='waity2'] > h2 .pname", () => at1);
  out.back1 = { hit: d1.shown?.hit || null, pane: await paneInfo("waity2"), strip: await strip(), col: await colInfo(p.col), stored: (await state()).panes };
  const e2 = await emptyAt(p.col);
  const d2 = await ctrlDrag("people", () => e2, "#snap .zone[data-before='people']");
  out.fill2 = { error: d2.error || null, hit: d2.shown?.hit || null, col: await colInfo(p.col), empty: (await state()).layout.empty };
  const projCol = (await where("projects"))?.col;
  await ctrlDrag("people", (t) => { const ph = t.ph.find((x) => x.kind === "row" && x.col === projCol && !x.before); return ph ? mid(ph) : null; },
    "#snap .zone[data-before='people']");
  const e3 = await emptyAt(p.col);
  const d3 = await drag(".area.chat .tabs > .tab[data-tab='alpha']", () => e3);
  await page.waitForSelector("#desk .area.pane[data-tab='alpha']", { timeout: 10000 }).catch(() => {});
  out.fill3 = { error: d3.error || null, at: e3, pane: await paneInfo("alpha"), col: await colInfo(p.col), empty: (await state()).layout.empty, strip: await strip() };
  const pk = out.fill3.pane?.key, at4 = await logMid();
  const d4 = await ctrlDrag(pk, () => at4, `#snap .zone[data-before='${pk}']`);
  out.back4 = { error: d4.error || null, pane: await paneInfo("alpha"), strip: await strip(), col: await colInfo(p.col) };
  if (shotDir) await page.screenshot({ path: join(shotDir, "cfg1210-back.png") });
}
// widths  the user ~17:5x: "i still have tons of unclaimable space right of my rightmost usable column" — stored widths that sum
//         below 1 (0.667 after a column went) still fill the desk: the rightmost column ends at the desk's right edge
async function widths() {
  const measure = () => page.evaluate(() => {
    const d = document.querySelector("#desk"), r = d.getBoundingClientRect(), pr = parseFloat(getComputedStyle(d).paddingRight) || 0;
    const cs = [...document.querySelectorAll("#desk > .col:not([hidden])")].map((c) => { const b = c.getBoundingClientRect(); return { id: c.dataset.col, x: b.x, w: b.width, right: b.right }; });
    return { deskRight: Math.round(r.right - pr), colsRight: Math.round(Math.max(...cs.map((c) => c.right))), cols: cs.map((c) => ({ id: c.id, w: Math.round(c.w) })) };
  });
  out.before = await measure();
  out.posted = await post("/api/layout", { widths: { left: 0.1337, center: 0.1746, right: 0.1674 } });   // 0.4757 of the desk
  await page.reload({ waitUntil: "domcontentloaded" });
  await ready();
  out.after = await measure();
  if (shotDir) await page.screenshot({ path: join(shotDir, "cfg1210-widths.png") });
}
// a column on the Columns desk as drawn: shown or not, its widgets, an empty widget with its picker in it
const colInfo = (id) => page.evaluate((id) => {
  const c = id && document.querySelector(`#desk > .col[data-col='${id}']`);
  if (!c) return null;
  return { hidden: c.hidden, w: Math.round(c.getBoundingClientRect().width), kids: [...c.querySelectorAll(":scope > .area[data-w]")].map((a) => a.dataset.w),
    picker: !!c.querySelector(":scope > .area.empty .wpick") };
}, id);
// a step that throws still prints what was measured up to it
const PHASES = { panes, widgets, edges, ghost, coord, widths, back };
if (PHASES[phase]) {
  try { await PHASES[phase](); } catch (e) {
    out.fatal = String(e.message || e).slice(0, 400);
    out.toast = await page.evaluate(() => document.querySelector("#toast")?.textContent || "").catch(() => "");
  }
}

await ctx.close();
console.log(JSON.stringify(out));
