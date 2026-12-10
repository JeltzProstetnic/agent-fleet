// CFG-1289 (UN-122) in a real headless Chrome against a test server (tests/test_pstate_chrome.py) whose sessions are the
// Coordinator's eight (two at a question, one in the GPU queue) and the Companion's one: the dots and the "?" on the faces (6 + "+N", hover lists
// all), the top-left badge (the dot where the team is visible, the logo with the dots after a double click, its "?" opening
// the question waited on longest and then the next), the logo picker in Settings › Appearance and in onboarding, the taskbar
// place. Prints one JSON line of what it measured; with a second argument it writes screenshots there.
// Usage: node tests/pstate.check.mjs <afos-base> [shots-dir]
import { mkdtempSync, existsSync, readdirSync, mkdirSync, writeFileSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";
import { createRequire } from "node:module";

const [base, shots] = process.argv.slice(2);
const P = createRequire(import.meta.url)("../static/pstate.js");
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-pstate-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 } });
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
if (shots) mkdirSync(shots, { recursive: true });
const shot = async (name, clip) => { if (shots) await page.screenshot({ path: join(shots, name), clip }); };
const rect = async (sel) => page.evaluate((s) => { const r = document.querySelector(s)?.getBoundingClientRect(); return r && { x: r.x, y: r.y, w: r.width, h: r.height }; }, sel);
const clipAround = (r, pad = 24) => r && { x: Math.max(0, r.x - pad), y: Math.max(0, r.y - pad), width: r.w + 2 * pad, height: r.h + 2 * pad };

const fs0 = await (await fetch(base + "/api/fleet-state")).json();
const out = { errors, server: { coordinator: fs0.personas["persona:coordinator"].dots.map((d) => `${d.project}:${d.state}`), all: P.all(fs0.personas).length } };
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
const strip = ".area.chat .team-strip .team";
await page.waitForSelector(`${strip} .persona[data-id='persona:coordinator'] .pdots .sdot`, { timeout: 30000 });   // with the fleet-state poll
await page.waitForTimeout(300);
const face = (pid, root = strip) => page.evaluate(([s, id]) => {
  const p = document.querySelector(`${s} .persona[data-id='${id}']`), row = p?.querySelector(".pdots"), q = p?.querySelector(".pq");
  const vis = (e) => !!e && getComputedStyle(e).display !== "none" && !e.hidden;
  return p && { dots: [...(row?.querySelectorAll(".sdot") || [])].map((d) => d.dataset.state), more: row?.querySelector(".pmore")?.textContent || null,
    title: row?.title || null, q: vis(q) ? { text: q.textContent, title: q.title } : null,
    hollow: [...(row?.querySelectorAll(".sdot[data-state='unloaded']") || [])].map((d) => getComputedStyle(d).backgroundColor) };
}, [root, pid]);
out.coordinator = await face("persona:coordinator");
out.companion = await face("persona:companion");
out.designer = await face("persona:designer");
out.coder = await face("persona:coder");
out.local = await face("persona:coordinator-local");   // a local Coordinator, where the installation has one (else null)
// the colours of the dots as drawn: one per state, from the Coordinator's row and the brain dots
out.colours = await page.evaluate(() => Object.fromEntries([...document.querySelectorAll(".area.chat .team-strip .sdot")].map((d) =>
  [d.dataset.state, { bg: getComputedStyle(d).backgroundColor, border: getComputedStyle(d).borderColor, anim: getComputedStyle(d).animationName }])));
await shot("1289-face-coordinator.png", clipAround(await rect(`${strip} .persona[data-id='persona:coordinator']`), 30));

// the badge: the team is visible on this desk, so it starts as the one accumulated dot (Q-1289-LAYOUTS)
const badge = () => page.evaluate(() => {
  const m = document.querySelector("#brand-mark"), img = m.querySelector("img.logo"), row = m.querySelector(".pdots"), q = m.querySelector(".pq");
  const vis = (e) => !!e && getComputedStyle(e).display !== "none" && !e.hidden && e.getBoundingClientRect().width > 0;
  return { expanded: m.classList.contains("badge"), state: m.dataset.state, dotShown: vis(m.querySelector(":scope > .dot")), logo: vis(img) ? img.getAttribute("src") : null,
    dots: vis(row) ? [...row.querySelectorAll(".sdot")].map((d) => d.dataset.state) : null, more: vis(row) ? row.querySelector(".pmore")?.textContent || null : null,
    q: vis(q) ? q.textContent : null, title: m.title, inTaskbar: !!m.closest("#tb-badge"), rect: m.getBoundingClientRect().toJSON() };
});
out.badgeCollapsed = await badge();
await shot("1289-badge-collapsed.png", { x: 0, y: 0, width: 420, height: 90 });
await page.dblclick("#brand-mark");
await page.waitForSelector("#brand-mark.badge img.logo", { timeout: 5000 });
await page.waitForTimeout(400);
out.badgeExpanded = await badge();
await shot("1289-badge-expanded.png", { x: 0, y: 0, width: 420, height: 90 });
// its "?" opens the question waited on longest across every persona, then the next (Q-1289-BADGEFACE, Q-1289-MULTIQ)
const tabNow = () => page.evaluate(() => ({ tab: activeTab, card: !!document.querySelector("#chat-log .qcard.ask"), inView: (() => {
  const c = document.querySelector("#chat-log .qcard.ask"), l = document.querySelector("#chat-log"); if (!c) return null;
  const cr = c.getBoundingClientRect(), lr = l.getBoundingClientRect(); return cr.top >= lr.top - 1 && cr.top < lr.bottom; })() }));
await page.click("#brand-mark .pq");
await page.waitForSelector("#chat-log .qcard.ask", { timeout: 15000 });
await page.waitForTimeout(300);
out.badgeQ1 = await tabNow();
await page.click("#brand-mark .pq");
await page.waitForTimeout(600);
out.badgeQ2 = await tabNow();
await page.click("#brand-mark .pq");
await page.waitForTimeout(600);
out.badgeQ3 = await tabNow();
out.menuAfterQ = await page.evaluate(() => !document.querySelector("#personamenu").hidden);
// a click elsewhere on the badge: the team as an overlay, whose faces carry the same dots (Q-1289-WHERE)
await page.click("#brand-mark img.logo");
await page.waitForTimeout(500);
out.menuOpen = await page.evaluate(() => !document.querySelector("#personamenu").hidden);
out.overlayCoord = await face("persona:coordinator", "#personamenu");
await page.keyboard.press("Escape");
// the face's own "?": the Coordinator's questions, the longest-waited first, then the next (Q-1289-MULTIQ)
await page.evaluate(() => openTab(S.coordinator));
await page.waitForTimeout(300);
await page.click(`${strip} .persona[data-id='persona:coordinator'] .pq`);
await page.waitForTimeout(600);
out.faceQ1 = await tabNow();
await page.click(`${strip} .persona[data-id='persona:coordinator'] .pq`);
await page.waitForTimeout(600);
out.faceQ2 = await tabNow();
// a double click again: back to the dot, remembered
await page.dblclick("#brand-mark");
await page.waitForTimeout(400);
out.badgeAgain = await badge();
out.remembered = await page.evaluate(() => localStorage.getItem("aos.badge2.team"));
await page.dblclick("#brand-mark");
await page.waitForTimeout(400);

// Settings › Appearance: the logo grid, "Upload your own", the place (Q-1289-LOGO)
await page.evaluate(() => openPanel("settings"));
await page.waitForSelector("#infra .isec.appearance .logo-grid .logo-opt", { timeout: 10000 });
out.picker = await page.evaluate(() => {
  const a = document.querySelector("#infra .isec.appearance");
  return { head: a.querySelector("h4").textContent, logos: [...a.querySelectorAll(".logo-opt[data-logo]")].map((b) => b.dataset.logo), on: a.querySelector(".logo-opt.on")?.dataset.logo,
    imgs: [...a.querySelectorAll(".logo-opt img")].map((i) => i.getAttribute("src")), upload: a.querySelector(".logo-upload")?.textContent.replace(/^\+\s*/, ""),
    places: [...a.querySelectorAll("input[name='logo-place']")].map((i) => i.value + (i.checked ? "*" : "")),
    round: [...a.querySelectorAll(".logo-opt img")].every((i) => getComputedStyle(i).borderRadius.startsWith("50%") || parseFloat(getComputedStyle(i).borderRadius) >= parseFloat(getComputedStyle(i).width) / 2) };
});
await shot("1289-logo-picker.png", clipAround(await rect("#infra .isec.appearance"), 16));
await page.click("#infra .isec.appearance .logo-opt[data-logo='hex']");
await page.waitForFunction(() => document.querySelector("#brand-mark img.logo")?.getAttribute("src")?.endsWith("/api/logo/hex.svg"), null, { timeout: 8000 });
out.pickedHex = await badge();
// upload your own (a 1×1 PNG): shown cropped round, the active logo
const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==", "base64");
const tmpPng = join(mkdtempSync(join(tmpdir(), "afos-logo-")), "mine.png");
writeFileSync(tmpPng, png);
await page.setInputFiles("#infra .isec.appearance input[type='file']", tmpPng);
await page.waitForFunction(() => document.querySelector("#brand-mark img.logo")?.getAttribute("src")?.includes("/api/logo/upload"), null, { timeout: 8000 });
out.uploaded = await page.evaluate(() => { const i = document.querySelector("#brand-mark img.logo"), cs = getComputedStyle(i);
  return { src: i.getAttribute("src"), round: cs.borderRadius, fit: cs.objectFit, on: document.querySelector("#infra .isec.appearance .logo-opt.on")?.dataset.logo }; });
await page.click("#infra .isec.appearance .logo-opt[data-logo='afos']");
await page.waitForFunction(() => document.querySelector("#brand-mark img.logo")?.getAttribute("src")?.endsWith("/api/logo/afos.svg"), null, { timeout: 8000 });
// the place: either taskbar choice puts the badge at the left end of AFOS's bottom bar, beside the desktop chip (Q-1289-WEBTASK)
await page.click("#infra .isec.appearance input[name='logo-place'][value='taskbar']");
await page.waitForFunction(() => document.querySelector("#tb-badge #brand-mark"), null, { timeout: 8000 });
await page.waitForTimeout(300);
out.taskbar = await page.evaluate(() => { const b = document.querySelector("#brand-mark").getBoundingClientRect(), d = document.querySelector("#tb-desktops").getBoundingClientRect(),
  t = document.querySelector("#taskbar").getBoundingClientRect(), brand = document.querySelector("#bar .brand").getBoundingClientRect();
  return { inTaskbar: !!document.querySelector("#tb-badge #brand-mark"), leftOfChips: b.right <= d.left + 1, inBar: b.top >= t.top - 1 && b.bottom <= t.bottom + 1,
    atLeftEnd: b.left < 40, topLeftEmpty: !document.querySelector("#bar .brand #brand-mark"), expanded: document.querySelector("#brand-mark").classList.contains("badge"),
    brandText: document.querySelector("#bar .brand").textContent.trim().slice(0, 20) }; });
await shot("1289-badge-taskbar.png", { x: 0, y: 1300 - 110, width: 520, height: 110 });
await page.click("#infra .isec.appearance input[name='logo-place'][value='taskbar-beside']");
await page.waitForTimeout(500);
out.taskbarBeside = await page.evaluate(() => !!document.querySelector("#tb-badge #brand-mark"));
await page.click("#infra .isec.appearance input[name='logo-place'][value='topleft']");
await page.waitForFunction(() => document.querySelector("#bar .brand #brand-mark"), null, { timeout: 8000 });
out.backTopLeft = await page.evaluate(() => !!document.querySelector("#bar .brand #brand-mark") && !document.querySelector("#taskbar").classList.contains("has-badge"));
// a reload keeps the pick and the place (state/logo.json)
await page.click("#infra .isec.appearance input[name='logo-place'][value='taskbar']");
await page.waitForFunction(() => document.querySelector("#tb-badge #brand-mark"), null, { timeout: 8000 });
await page.reload({ waitUntil: "domcontentloaded" });
await page.waitForSelector(`${strip} .persona[data-id='persona:coordinator'] .pdots .sdot`, { timeout: 30000 });
out.afterReload = await page.evaluate(() => ({ inTaskbar: !!document.querySelector("#tb-badge #brand-mark"), logo: S.logo }));
await page.evaluate(() => api("/api/logo", { place: "topleft" }));
await page.waitForTimeout(300);

// onboarding: the logo and its place are a step of their own (Q-1289-LOGO)
await page.evaluate(() => onboarding(3));
await page.waitForSelector("#overlay .card .logo-pick .logo-opt", { timeout: 8000 });
out.onboarding = await page.evaluate(() => { const c = document.querySelector("#overlay .card");
  return { steps: c.querySelectorAll(".steps i").length, on: c.querySelectorAll(".steps i.on").length, title: c.querySelector("h1").textContent,
    logos: c.querySelectorAll(".logo-pick .logo-opt").length, upload: !!c.querySelector(".logo-pick .logo-upload"), places: c.querySelectorAll(".logo-pick input[name='logo-place']").length,
    next: c.querySelector(".foot .solid").textContent }; });
await shot("1289-onboarding-logo.png");
await page.evaluate(() => onboarding(4));
await page.waitForTimeout(200);
out.lastStep = await page.evaluate(() => ({ title: document.querySelector("#overlay .card h1").textContent, start: document.querySelector("#overlay .card .foot .solid").textContent }));
await page.evaluate(() => { document.querySelector("#overlay").hidden = true; });

// every portrait keeps its aspect ratio in its round frame (the DEV 2026-12-05: "<three portraits> dont have the right
// aspect ratio (all three horizontally squished" — non-square photos 600×500, 960×1280, 1078×505 stretched to a square)
out.portraitFit = await page.evaluate(() => {
  const imgs = [...document.querySelectorAll("img[src^='/api/art/person']")];   // person: and persona: (project tiles keep theirs)
  return { n: imgs.length, notCover: imgs.filter((i) => getComputedStyle(i).objectFit !== "cover").map((i) => i.getAttribute("src").slice(0, 60)).slice(0, 5) };
});

// no question anywhere (the DEV 2026-12-05, live: "acumulates "null" as string"): the badge must not grow text — the "?"
// builder returns null then, and a raw append() turns that into the text "null", one more on every poll
out.noQuestionText = await page.evaluate(() => {
  FS = { ...FS, personas: { "persona:coordinator": { dots: [{ project: "cfg-agent-fleet", state: "working" }] } } };
  renderBadge(); renderBadge(); renderBadge();
  const w = document.querySelector("#brand-mark .bwrap");
  return { text: [...w.childNodes].filter((n) => n.nodeType === 3).map((n) => n.textContent).join(""), q: !!w.querySelector(".pq"), dots: w.querySelectorAll(".pdots .sdot").length };
});

console.log(JSON.stringify(out));
await ctx.close();
