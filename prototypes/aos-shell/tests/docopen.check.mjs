// CFG-1715 (Q-1715-DOCOPEN "Becomes a tab beside it") with the embedded office (CFG-1507 C3) in a real headless Chrome
// (tests/test_docopen_chrome.py), on tests/test_qpin_chrome.py's offline test server, Collabora Online a fake (tests/fake_editor.py). A
// browser widget (pane-1, the desktop's only one: the presentation widget by default) in column c1 holds a website (a background
// tab a session parked there, its button in the widget's header). A session opens a document, asked for (open-file.sh --ordered):
//   before   — the browser widget and its website's button
//   after    — the widget is a chat widget in the same place; the website's button is still its tab; the document is the embedded
//              office's tab there, the one shown, its frame over the widget's slot
//   quiet    — a second document the session opens on its own (no words): its button in the widget, the first one stays shown (CFG-1753)
//   newdoc   — the widget's "+" › Office document › Writer: the dialog asks the name (the folder prefilled with the project's docs/);
//              Escape leaves everything as it is; a name and Enter make the document, the new tab shown in that widget (Q-1507-NAME)
//   retry    — a second browser widget's "+" › Writer with a taken name (409): the dialog says so, a second name makes it in the
//              widget, converted to a chat widget once (C3 review finding 1)
// Prints one JSON line. Usage: node tests/docopen.check.mjs <afos-base> <a .docx> <a second .docx>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, doc, doc2] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-docopen-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors }, posts = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
page.on("request", (q) => { const p = new URL(q.url()).pathname; if (q.method() === "POST" && ["/api/office", "/api/office-doc", "/api/panes"].includes(p)) posts.push([p, q.postDataJSON()]); });
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const get = async (p) => (await fetch(base + p)).json();
const wait = (ms) => page.waitForTimeout(ms);
const until = async (f, ms = 10000) => { const t0 = Date.now(); for (;;) { const v = await f(); if (v) return v; if (Date.now() - t0 > ms) return v; await wait(150); } };
const step = async (name, f) => { try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 400)}`); } };
const look = (w) => page.evaluate((w) => {
  const a = document.querySelector(`#desk .area[data-w='${w}']`);
  if (!a) return null;
  const r = (n) => { const b = n && n.getBoundingClientRect(); return b ? { left: Math.round(b.left), top: Math.round(b.top), width: Math.round(b.width), height: Math.round(b.height) } : null; };
  const f = document.querySelector("#odocs iframe.odoc-frame:not([hidden])");
  return { left: Math.round(a.getBoundingClientRect().left), width: Math.round(a.getBoundingClientRect().width), sites: [...a.querySelectorAll(".site-tab")].map((b) => b.dataset.site),
    docs: [...a.querySelectorAll(".odoc-tab")].map((b) => b.dataset.doc + (b.classList.contains("on") ? "*" : "")),
    active: /^chatw-/.test(w) ? chatwRec(w).active : null, slot: r(a.querySelector(".odoc-slot")), frame: f ? { name: f.name, rect: r(f) } : null,
    frames: document.querySelectorAll("#odocs iframe.odoc-frame").length };
}, w);

await post("/api/mosaic", { mode: "columns" });
await post("/api/layout", { cols: ["left", "center", "c1", "right"] });
out.addBrowser = await post("/api/panes", { op: "add", tab: "web:dock", layout: { cols: ["left", "center", "c1", "right"], sides: { "pane:new": "c1" }, order: ["pane:new"] } });
out.park = await post("/api/dock", { op: "park", text: "https://a.example/", place: "pane-1", title: "A" });
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await page.waitForSelector("#desk .area.pane.site[data-w='pane-1']", { timeout: 15000 });
await wait(900);

let w = null;
await step("before: the browser widget shows its website's button", async () => {
  out.before = await until(async () => { const l = await look("pane-1"); return l && l.sites.length ? l : null; }) || await look("pane-1");
});
await step("a session opens a document he asked for: a tab beside the website, shown, the editor's frame over the widget", async () => {
  out.answer = await post("/api/opens", { op: "request", path: doc, project: "alpha", words: "open the offer for me" });
  await page.evaluate(() => loadFS());   // the fleet-state poll, now rather than in up to 5 s
  w = out.answer.place;
  out.after = await until(async () => { const l = await look(w); return l && l.docs.length && l.sites.length && l.frame && l.frame.rect.width > 100 ? l : null; }) || await look(w);
  out.browserGone = !(await page.$("#desk .area.pane.site[data-w='pane-1']"));
  const st = await get("/api/state");
  out.stored = { panes: st.panes, rec: st.chatw[w] || null, roles: st.roles, office: st.office.docs.map((d) => [d.id, d.place]) };
});
await step("quiet: a document the session opens on its own arrives as a button in the widget; the shown tab stays (CFG-1753)", async () => {
  out.answer2 = await post("/api/opens", { op: "request", path: doc2, project: "alpha" });
  await page.evaluate(() => loadFS());
  out.quiet = await until(async () => { const l = await look(w); return l && l.docs.length === 2 ? l : null; }) || await look(w);
  out.toast = await page.$eval("#toast", (t) => (t.hidden ? null : t.textContent)).catch(() => null);
});
await step("newdoc: the widget's + › Office document › Writer asks the name and folder; Escape changes nothing; a name makes it, shown there", async () => {
  const W = `.area.chatw[data-w='${w}']`;
  await page.click(`${W} .tab-add`);
  await page.waitForSelector("#tabmenu:not([hidden]) [data-kind='office']", { timeout: 5000 });
  await page.click("#tabmenu [data-kind='office']");
  await page.click("#tabmenu [data-kind='office-writer']");
  out.dialog = await until(async () => page.$eval("#odocask:not([hidden])", (d) => ({ title: d.querySelector(".dupq").textContent, name: d.querySelector("[data-field='name']").value,
    folder: d.querySelector("[data-field='folder']").value, focused: document.activeElement === d.querySelector("[data-field='name']") })).catch(() => null));
  const newsBefore = posts.filter(([p, b]) => p === "/api/office-doc" && b.op === "new").length;
  await page.keyboard.press("Escape");
  await wait(300);
  out.escaped = { dialog: await page.$eval("#odocask", (d) => d.hidden).catch(() => "gone"), news: posts.filter(([p, b]) => p === "/api/office-doc" && b.op === "new").length - newsBefore,
    docs: (await look(w)).docs.length };
  await page.click(`${W} .tab-add`);
  await page.waitForSelector("#tabmenu:not([hidden]) [data-kind='office']", { timeout: 5000 });
  await page.click("#tabmenu [data-kind='office']");
  await page.click("#tabmenu [data-kind='office-writer']");
  await page.waitForSelector("#odocask:not([hidden]) [data-field='name']", { timeout: 5000 });
  await page.fill("#odocask [data-field='name']", "Brief an Müller");
  await page.keyboard.press("Enter");
  out.made = await until(async () => { const l = await look(w); return l && l.docs.length === 3 && l.docs.some((d) => d.endsWith("*") && !out.after.docs.includes(d)) ? l : null; }) || await look(w);
  out.news = posts.filter(([p, b]) => p === "/api/office-doc" && b.op === "new").map(([, b]) => b);
  out.officePosts = posts.filter(([p]) => p === "/api/office").length;
  out.stateAfter = (await get("/api/state")).office.docs.map((d) => [d.name, d.place]);
});
await step("retry: a browser widget's + › Writer with a name already taken (409) — the dialog says so; a second name makes it there", async () => {
  out.addBrowser2 = await post("/api/panes", { op: "add", tab: "web:dock", layout: { cols: ["left", "center", "c1", "right"], sides: { "pane:new": "right" }, order: ["pane:new"] } });
  const b2 = out.addBrowser2.id, BW = `#desk .area.pane.site[data-w='${b2}']`;
  await page.evaluate(() => load());
  await page.waitForSelector(`${BW} .tab-add`, { timeout: 10000 });
  const newsBefore = posts.filter(([p, b]) => p === "/api/office-doc" && b.op === "new").length, tochats = () => posts.filter(([p, b]) => p === "/api/panes" && b.op === "tochat").length;
  const tochatBefore = tochats();
  await page.click(`${BW} .tab-add`);
  await page.waitForSelector("#tabmenu:not([hidden]) [data-kind='office']", { timeout: 5000 });
  await page.click("#tabmenu [data-kind='office']");
  await page.click("#tabmenu [data-kind='office-writer']");
  await page.waitForSelector("#odocask:not([hidden]) [data-field='name']", { timeout: 5000 });
  await page.fill("#odocask [data-field='name']", "Brief an Müller");
  await page.keyboard.press("Enter");
  out.taken = await until(async () => page.$eval("#odocask:not([hidden]) .odoc-err:not([hidden])", (e) => e.textContent).catch(() => null));
  await page.fill("#odocask [data-field='name']", "Brief an Müller 2");
  await page.keyboard.press("Enter");
  const cw = await until(async () => page.evaluate(() => Object.keys(S.chatw || {}).find((k) => k !== "chatw-1" && (chatwRec(k).active || "").startsWith("office:")) || null));
  out.retry = { chatw: cw, view: cw ? await look(cw) : null, tochats: tochats() - tochatBefore, browserGone: !(await page.$(BW)),
    news: posts.filter(([p, b]) => p === "/api/office-doc" && b.op === "new").slice(newsBefore).map(([, b]) => [b.name || null, b.place || null]),
    toast: await page.$eval("#toast", (t) => (t.hidden ? null : t.textContent)).catch(() => null) };
});
console.log(JSON.stringify(out));
await ctx.close();
