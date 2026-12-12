// CFG-1456 in a real headless Chrome (tests/test_replyface_chrome.py). The user 2026-12-11: "the chat mesages should show not the
// project icon but the persona icon"; 2026-12-12: "the coordinator / <its project's> chat shows <the coordinator persona's> icon in chat view, but the other projects
// show the project icon. thats wrong. it should be the persona in all session chats". The Coordinator's chat, a project session's
// chat whose replies are the Coordinator's and then the companion's, and the same session in a chat widget: every reply's face is
// the persona that wrote it, never the project's. Prints one JSON line. Usage: node tests/replyface.check.mjs <afos-base>
import { mkdtempSync, existsSync, readdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-replyface-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
// each reply: its first words and the id its face is drawn for (/api/art/<id>.svg)
const faces = (sel) => page.evaluate((sel) => [...document.querySelectorAll(`${sel} .msg.ai`)].map((m) => {
  const src = decodeURIComponent(m.querySelector("img")?.getAttribute("src") || "");
  return [(m.querySelector(".tx")?.textContent || "").slice(0, 14), (/\/api\/art\/(.+?)\.svg/.exec(src) || [null, src])[1]];
}), sel);
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector("#chat-log .msg.ai", { timeout: 30000 });
await page.waitForTimeout(500);
out.coordinator = await faces("#chat-log");
await page.click(".tile[data-id='project:alpha']");
await page.waitForFunction(() => activeTab === "alpha" && document.querySelectorAll("#chat-log .msg.ai").length >= 3, null, { timeout: 15000 });
await page.waitForTimeout(300);
out.alpha = await faces("#chat-log");
out.alphaProjectArt = await page.evaluate(() => S.items.projects.find((p) => p.name === "alpha")?.id || null);
// the same session in a chat widget
await page.evaluate(async () => { const r = await api("/api/empty", { op: "add" }); await load();
  const f = await api("/api/widget", { op: "fill", id: r.id, key: "chat", ...placed(r.id) }); await load();
  chatwSet(f.key, { tabs: ["beta"], active: "beta" }); });
await page.waitForFunction(() => document.querySelectorAll(".area.chatw .pane-log .msg.ai").length >= 1, null, { timeout: 15000 }).catch(() => {});
await page.waitForTimeout(300);
out.widget = await faces(".area.chatw .pane-log");
console.log(JSON.stringify(out));
await ctx.close();
