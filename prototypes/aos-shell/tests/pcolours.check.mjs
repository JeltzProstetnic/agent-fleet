// CFG-1396 in a real headless Chrome against the question-card test server (tests/test_pcolours_chrome.py): each persona's chat
// colours. The Coordinator's tab (cfg-agent-fleet) in the chat view holds one reply per persona named on the command line, each
// opening with her bold name, and one that names nobody; the own chat of the persona with a light bubble holds two of her
// replies. Measured: each reply's text and bubble colour as Chrome computes them; Settings › Personas (a row per persona, her name
// in her colours, two swatches showing them); a swatch moved there recolours every reply of the Companion's at once and is kept
// by the server; Reset brings her defaults back; the Colour section of her ▾ in the team strip is the same setting. The session
// and persona endpoints are answered here: nothing reaches a real session. Screenshots to $CFG1396_SHOTS (default
// /tmp/claude-1000). Prints one JSON line.
// Usage: node tests/pcolours.check.mjs <afos-base> '<{"key": "Name", …}: whose replies, by the names they open with>' <light-key>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, whoJson, light] = process.argv.slice(2);
const who = JSON.parse(whoJson || "{}");
const shots = process.env.CFG1396_SHOTS || "/tmp/claude-1000";
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-pcolours-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const T = Date.parse("2026-12-09T09:00:00Z");
const at = (i) => new Date(T + i * 5000).toISOString().replace(".000Z", "Z");
const chat = [
  { role: "user", text: "Status round, everyone.", id: "u1", ts: at(0) },
  ...Object.entries(who).map(([key, name], i) => ({ role: "assistant", id: `a-${key}`, ts: at(i + 1),
    text: `**${name}** — the round from my side; \`pytest -q\` is green.` })),
  { role: "assistant", text: "A reply that names nobody keeps today's look.", id: "a-none", ts: at(Object.keys(who).length + 1) },
];
const lightChat = [
  { role: "user", text: "are you there?", ts: 1765267200.5 },
  { role: "assistant", text: "Here. Black on white, as ordered.", ts: 1765267203.25 },
  { role: "assistant", text: "And the second line, to show the bubble holds `code` too.", ts: 1765267204.25 },
];
await page.route(/\/api\/session\/cfg-agent-fleet(\?.*)?$/, async (r) => {
  if (r.request().method() !== "GET") return r.fallback();
  const j = await (await r.fetch()).json();
  j.live = { ...j.live, status: "idle" };
  if (j.view !== "console") j.messages = chat;
  await r.fulfill({ json: j });
});
await page.route(new RegExp(`/api/persona-chat/${light}$`), (r) => r.fulfill({ json: { name: "light", light: false, pending: false, messages: lightChat, status: { state: "ready" } } }));
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#chat-log [data-key='assistant:a-none']", { timeout: 30000 });
await page.waitForTimeout(400);
const out = { errors };

const colours = (root) => page.evaluate((root) => Object.fromEntries([...document.querySelectorAll(`${root} .msg.ai`)].map((n) => [
  n.dataset.key, { pc: n.dataset.pc || null, text: getComputedStyle(n.querySelector(".tx")).color, bg: getComputedStyle(n).backgroundColor,
    code: n.querySelector(".tx code") ? getComputedStyle(n.querySelector(".tx code")).backgroundColor : null }])), root);
out.view = await page.evaluate(() => S.chat_colours);
out.chat = await colours("#chat-log");
await page.locator(".area.chat").screenshot({ path: join(shots, "cfg1396-chat.png") });

// ---- Settings › Personas ----
await page.evaluate(() => openPanel("settings"));
await page.waitForSelector("#infra .personas-set .pc-row", { timeout: 15000 });
await page.waitForTimeout(300);
const rows = () => page.evaluate(() => [...document.querySelectorAll("#infra .personas-set .pc-row")].map((r) => {
  const s = r.querySelector(".pc-sample");
  return { key: r.dataset.pcrow, name: s.textContent, text: r.querySelector("input[data-pcf='text']").value, bg: r.querySelector("input[data-pcf='bg']").value,
    reset: !r.querySelector(".pc-reset").disabled, sampleText: getComputedStyle(s).color, sampleBg: getComputedStyle(s).backgroundColor, title: s.title };
}));
out.rows = await rows();
await page.locator("#infra .personas-set").screenshot({ path: join(shots, "cfg1396-settings.png") });
await page.evaluate(() => document.querySelector("#infra .personas-set").scrollIntoView({ block: "start" }));
await page.screenshot({ path: join(shots, "cfg1396-chat-settings.png") });   // the replies and the swatches together

// a swatch moved in Settings: while it moves the replies follow; let go, the server keeps it; every Companion reply at once
const swatch = (sel, value, ev) => page.evaluate(([sel, value, ev]) => {
  const n = document.querySelector(sel); n.value = value; for (const e of ev) n.dispatchEvent(new Event(e, { bubbles: true }));
}, [sel, value, ev]);
await swatch("#infra .pc-row[data-pcrow='companion'] input[data-pcf='text']", "#00ffaa", ["input"]);
out.moving = (await colours("#chat-log"))["assistant:a-companion"];
out.movingStored = (await (await page.request.get(base + "/api/chat-colours")).json()).personas.companion.text;
await swatch("#infra .pc-row[data-pcrow='companion'] input[data-pcf='text']", "#00ffaa", ["change"]);
await page.waitForTimeout(500);
out.afterSave = { chat: (await colours("#chat-log"))["assistant:a-companion"], stored: (await (await page.request.get(base + "/api/chat-colours")).json()).personas.companion,
  row: (await rows()).find((r) => r.key === "companion") };
await page.evaluate(() => document.querySelector("#infra .pc-row[data-pcrow='companion'] .pc-reset").click());
await page.waitForTimeout(500);
out.afterReset = { chat: (await colours("#chat-log"))["assistant:a-companion"], stored: (await (await page.request.get(base + "/api/chat-colours")).json()).personas.companion,
  row: (await rows()).find((r) => r.key === "companion") };
await page.evaluate(() => closePanel());

// ---- her ▾ in the team strip: Colour, the same setting ----
await page.evaluate(() => document.querySelector(".team-strip .bsel[data-persona='persona:companion']").click());
await page.waitForSelector("#brainmenu .pc-menu[data-pcrow='companion']", { timeout: 10000 });
out.menu = await page.evaluate(() => {
  const m = document.querySelector("#brainmenu"), r = m.querySelector(".pc-menu");
  return { heads: [...m.querySelectorAll("h6")].map((h) => h.textContent), text: r.querySelector("input[data-pcf='text']").value,
    bg: r.querySelector("input[data-pcf='bg']").value, reset: !r.querySelector(".pc-reset").disabled };
});
await page.locator("#brainmenu").screenshot({ path: join(shots, "cfg1396-menu.png") });
await swatch("#brainmenu .pc-menu input[data-pcf='bg']", "#2a0a24", ["input", "change"]);
await page.waitForTimeout(500);
out.menuSaved = { chat: (await colours("#chat-log"))["assistant:a-companion"], stored: (await (await page.request.get(base + "/api/chat-colours")).json()).personas.companion,
  open: await page.evaluate(() => !document.querySelector("#brainmenu").hidden), reset: await page.evaluate(() => !document.querySelector("#brainmenu .pc-reset").disabled) };
await page.evaluate(() => document.querySelector("#brainmenu .pc-reset").click());
await page.waitForTimeout(500);
out.menuReset = (await colours("#chat-log"))["assistant:a-companion"];
await page.evaluate(() => { document.querySelector("#brainmenu").hidden = true; });

// ---- the own chat of the persona with a light bubble: black on white ----
await page.evaluate((key) => openTab("persona:" + key), light);
await page.waitForSelector(`#chat-log .msg.ai[data-pc='${light}']`, { timeout: 15000 });
await page.waitForTimeout(400);
out.light = Object.values(await colours("#chat-log"));
await page.locator(".area.chat").screenshot({ path: join(shots, "cfg1396-light.png") });
out.shots = ["cfg1396-chat.png", "cfg1396-settings.png", "cfg1396-chat-settings.png", "cfg1396-menu.png", "cfg1396-light.png"].map((f) => join(shots, f));
console.log(JSON.stringify(out));
await ctx.close();
