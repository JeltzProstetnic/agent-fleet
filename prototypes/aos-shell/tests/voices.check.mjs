// CFG-1238 in a real headless Chrome against a test server (tests/test_voices_chrome.py) whose voices come from the fake worker:
// a click on a face fetches her line as WAV and plays it (the face glows meanwhile), a second click stops it, a persona without
// a voice is a note and nothing else, Settings › Voices lists the engine, the fallback switch and a row per persona, and with
// the browser fallback chosen the computer voice speaks instead; the drawer's "▶ Hear" and voice line; a persona's ▾ Voice
// section. Prints one JSON line of what it measured; with a second argument it writes screenshots there. The third, a JSON
// object, names the cast by persona key: speaker (has a voice), mute (has none), chooser (has two voices) and alt (the
// chooser's second voice id) — the defaults are the public team's.
// Usage: node tests/voices.check.mjs <afos-base> [shots-dir] [cast-json]
import { mkdtempSync, existsSync, readdirSync, mkdirSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";

const [base, shots, castArg] = process.argv.slice(2);
const cast = { speaker: "coordinator", mute: "legal", chooser: "designer", alt: "soprano", ...JSON.parse(castArg || "{}") };
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-voices-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2560, height: 1300 }, args: ["--autoplay-policy=no-user-gesture-required"] });
const page = await ctx.newPage();
const errors = [], responses = [];
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
page.on("response", (r) => { if (r.url().includes("/api/voice/")) responses.push({ path: new URL(r.url()).pathname, status: r.status(), type: r.headers()["content-type"] }); });
await page.addInitScript(() => {   // what the page played and what it asked the browser voice to say
  window.__media = [];
  window.__log = [];   // one timeline: every hush asked of the voice assistant (CFG-1318) and every play / browser-voice line, in order
  const play = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function () {
    const rec = { ended: false, paused: false, src: this.src.slice(0, 5) };
    window.__media.push(rec);
    window.__log.push({ ev: "play", dur: Math.round(this.duration * 10) / 10 });
    this.addEventListener("ended", () => (rec.ended = true));
    this.addEventListener("pause", () => (rec.paused = true));
    return play.call(this);
  };
  const fetch0 = window.fetch;
  window.fetch = function (url, opts) {
    if (String(url).includes("/api/assistant/hush")) window.__log.push({ ev: "hush", seconds: JSON.parse(opts.body).seconds });
    return fetch0.apply(this, arguments);
  };
  window.__spoke = [];
  if (window.speechSynthesis) window.speechSynthesis.speak = (u) => { window.__log.push({ ev: "speak" }); window.__spoke.push(u.text); };
});
if (shots) mkdirSync(shots, { recursive: true });
const shot = async (name) => { if (shots) await page.screenshot({ path: join(shots, name) }); };
const strip = ".area.chat .team-strip .team";
const face = (k) => `${strip} .persona[data-id='persona:${k}']`;
const cls = (k) => page.evaluate((s) => { const p = document.querySelector(s); return p ? [...p.classList] : null; }, face(k));
const toastText = () => page.evaluate(() => { const t = document.querySelector("#toast"); return t && !t.hidden ? t.textContent : null; });
const media = () => page.evaluate(() => window.__media);
const out = { errors };

await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(face(cast.speaker) + " .pface img", { timeout: 30000 });
// 1. a click: the face glows while the line is fetched and played, then stops by itself
await page.click(face(cast.speaker) + " .pface img");
await page.waitForFunction((s) => document.querySelector(s)?.classList.contains("speaking"), face(cast.speaker), { timeout: 5000 });
out.glowing = await cls(cast.speaker);
await shot("1238-speaking.png");
const t0 = Date.now();
await page.waitForFunction((s) => !document.querySelector(s)?.classList.contains("speaking"), face(cast.speaker), { timeout: 20000 });
out.playedMs = Date.now() - t0;
out.afterPlay = { cls: await cls(cast.speaker), toast: await toastText(), media: await media() };
// 2. a second click stops it
await page.click(face(cast.speaker) + " .pface img");
await page.waitForFunction(() => window.__media.length >= 2, null, { timeout: 5000 });
await page.click(face(cast.speaker) + " .pface img");
await page.waitForTimeout(200);
out.stopped = { cls: await cls(cast.speaker), media: await media() };
// 3. a persona without a voice: a note, no glow left behind, nothing said by the browser voice
await page.click(face(cast.mute) + " .pface img");
await page.waitForFunction(() => { const t = document.querySelector("#toast"); return t && !t.hidden && t.textContent; }, null, { timeout: 5000 });
out.mute = { toast: await toastText(), cls: await cls(cast.mute), spoke: await page.evaluate(() => window.__spoke) };
// 4. Settings › Voices: the engine line, the switch, a row per persona
const panel = () => page.evaluate(() => {
  const s = document.querySelector(".isec.voices");
  return { head: s.querySelector("h4").textContent, engine: s.querySelector(".vo-engine").textContent,
    sw: { on: s.querySelector(".vo-sw").classList.contains("on"), label: s.querySelector(".vo-sw b").textContent },
    rows: [...s.querySelectorAll(".vo-row")].map((r) => [r.dataset.key, r.dataset.state, r.querySelector("b").textContent, r.querySelector("span").textContent]) };
});
await page.click("#topnav button[data-p='settings']");
await page.waitForSelector(".isec.voices .vo-row", { timeout: 15000 });
out.panel = await panel();
await shot("1238-settings-voices.png");
// 5. the browser fallback chosen: the voiceless persona's line goes to the browser voice; back to silent after
await page.click(".isec.voices .vo-sw");
await page.waitForFunction(() => document.querySelector(".isec.voices .vo-sw")?.classList.contains("on"), null, { timeout: 5000 });
out.panelBrowser = await panel();
await page.click("#topnav button[data-p='settings']");   // closes the panel
await page.waitForTimeout(100);
await page.click(face(cast.mute) + " .pface img");
await page.waitForFunction(() => window.__spoke.length > 0, null, { timeout: 5000 });
out.muteBrowser = { spoke: await page.evaluate(() => window.__spoke), cls: await cls(cast.mute) };
out.hushLog = await page.evaluate(() => window.__log.slice());   // steps 1–4: the hushes asked of the voice assistant around each line (CFG-1318)
await page.click("#topnav button[data-p='settings']");
await page.waitForSelector(".isec.voices .vo-sw.on", { timeout: 15000 });
await page.click(".isec.voices .vo-sw");
await page.waitForFunction(() => !document.querySelector(".isec.voices .vo-sw")?.classList.contains("on"), null, { timeout: 5000 });
out.panelSilent = (await panel()).sw;
await page.click("#topnav button[data-p='settings']");
// 6. the drawer: "▶ Hear <name>" and the voice line
await page.evaluate((k) => drawer(S.items.team.find((p) => p.id === "persona:" + k)), cast.chooser);
await page.waitForSelector("#drawer:not([hidden]) .vline", { timeout: 5000 });
await page.waitForFunction(() => !/…$/.test(document.querySelector("#drawer .vline")?.textContent || ""), null, { timeout: 5000 });
out.drawer = await page.evaluate(() => ({ hear: document.querySelector("#drawer button.soft")?.textContent, vline: document.querySelector("#drawer .vline")?.textContent }));
await shot("1238-drawer.png");
// 7. the chooser's ▾: the Voice section, a pick of her second voice (UN-125, Q-LINDA-SWITCH); the speaker's ▾ has none
await page.keyboard.press("Escape");
await page.evaluate(() => { const d = document.querySelector("#drawer"); if (d) d.hidden = true; });
const vsec = () => page.evaluate(() => {
  const m = document.querySelector("#brainmenu");
  return { head: m.querySelector("h6.vhd")?.textContent, opts: [...m.querySelectorAll(".vopt")].map((b) => [b.dataset.label, b.classList.contains("on")]) };
});
await page.click(face(cast.chooser) + " .bsel");
await page.waitForSelector("#brainmenu:not([hidden]) .vopt", { timeout: 5000 });
out.chooserVoice = { before: await vsec() };
await shot("1309-voice-menu.png");
await page.click(`#brainmenu .vopt[data-voice='${cast.alt}']`);
await page.waitForFunction(() => /speaks as/.test(document.querySelector("#toast")?.textContent || ""), null, { timeout: 5000 });
out.chooserVoice.toast = await toastText();
out.chooserVoice.saved = await page.evaluate(async (k) => (await (await fetch("/api/voice/status")).json()).personas[k].voice, cast.chooser);
await page.click(face(cast.chooser) + " .bsel");
await page.waitForSelector(`#brainmenu:not([hidden]) .vopt.on[data-voice='${cast.alt}']`, { timeout: 5000 });
out.chooserVoice.after = await vsec();
await page.evaluate(() => { document.querySelector("#brainmenu").hidden = true; BRAIN_MENU = null; });   // her menu covers the next ▾
await page.click(face(cast.speaker) + " .bsel");
await page.waitForSelector("#brainmenu:not([hidden]) .bopt", { timeout: 5000 });
out.soloVoice = await page.evaluate(() => [...document.querySelectorAll("#brainmenu .vopt")].map((b) => b.dataset.voice));
out.responses = responses;
await ctx.close();
console.log(JSON.stringify(out));
