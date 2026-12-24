// Scratchpads (CFG-1214, UN-087) in a real headless Chrome (tests/test_pad_chrome.py), on tests/test_qpin_chrome.py's offline test
// server. The user 2026-12-03: "it becomes a scratchpad feature, a chat tab on the same level as session chat, person chat, mixed
// chat should be scratchpad tabs named like the markdown or txt or whatever text file is their persistence layer, but live"; Q-087-NOTEPAD:
// "Sync yes" — a save made outside updates an open scratchpad; both changed: merge / fork / overwrite. A chat widget beside the chat
// shows alpha; a text file alpha opens (what open-file.sh sends to POST /api/opens) lands in THAT widget as a scratchpad tab named
// after the file, editable: his typing reaches the file, a write from outside reaches the tab, both at once is a conflict with the
// three buttons, a reload brings the tab back, × closes it and the file stays; a session open nowhere lands in the chat's own row.
// Prints one JSON line. Usage: node tests/pad.check.mjs <afos-base> <alpha's text file> <the other session's text file>
import { mkdtempSync, existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join, dirname } from "node:path";

const [base, alphaFile, otherFile] = process.argv.slice(2);
const npx = join(homedir(), ".npm/_npx");
const pc = process.env.AOS_PLAYWRIGHT_CORE ||
  readdirSync(npx).map((d) => join(npx, d, "node_modules/playwright-core/index.mjs")).find(existsSync);
const exe = process.env.AOS_FULL_CHROME || join(homedir(), ".cache/ms-playwright/chromium-1200/chrome-linux64/chrome");
const { chromium } = await import(pc);
const ctx = await chromium.launchPersistentContext(mkdtempSync(join(tmpdir(), "afos-pad-")),
  { executablePath: exe, headless: true, chromiumSandbox: true, viewport: { width: 2200, height: 1100 } });
const page = await ctx.newPage();
const errors = [], out = { errors };
page.on("pageerror", (e) => errors.push(String(e.message || e).slice(0, 200)));
const post = async (p, body) => (await fetch(base + p, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
const fs = async () => (await fetch(base + "/api/fleet-state")).json();
const wait = (ms) => page.waitForTimeout(ms);
const SLOW = 15000;   // a step that waits on the autosave (600 ms) or a poll, with Chrome under a loaded test run
const until = async (f, ms = 10000) => { const t0 = Date.now(); for (;;) { const v = await f(); if (v) return v; if (Date.now() - t0 > ms) return v; await wait(150); } };
const step = async (name, f) => { try { await f(); } catch (e) { errors.push(`${name}: ${String(e.stack || e).slice(0, 400)}`); } };
const W = ".area.chatw[data-w='chatw-1']";
const read = (p) => (existsSync(p) ? readFileSync(p, "utf-8") : null);
const look = () => page.evaluate((W) => {
  const pads = (sel) => [...document.querySelectorAll(sel)].map((b) => `${b.dataset.pad}${b.classList.contains("on") ? "*" : ""}:${b.querySelector(".tname")?.textContent}`);
  const view = (root) => {
    const b = document.querySelector(`${root} .pad-body`);
    return b ? { id: b.dataset.pad, text: b.querySelector("textarea.pad-editor")?.value ?? null, status: b.querySelector(".pad-status")?.textContent || null,
      conflict: !!(b.querySelector(".pad-conflict") && !b.querySelector(".pad-conflict").hidden), theirs: b.querySelector("textarea.pad-theirs")?.value ?? null,
      note: b.querySelector(".pad-note")?.hidden === false ? b.querySelector(".pad-note").textContent : null,
      buttons: [...b.querySelectorAll(".pad-cline button")].map((x) => x.textContent), input: !!document.querySelector(`${root} #chat-in, ${root} .pane-in`) } : null;
  };
  return { widget: { pads: pads(`${W} .chatw-tabs .pad-tab`), active: chatwRec("chatw-1").active, tabs: chatwRec("chatw-1").tabs, title: document.querySelector(`${W} .chatw-tabs .pad-tab`)?.title || null,
    view: view(W) },
    main: { pads: pads(".area.chat .tabs .pad-tab"), active: activeTab, view: view(".area.chat") }, spads: S.pads };
}, W);
const ask = (path, project, words) => post("/api/opens", { op: "request", path, project, words });
const type = async (root, text) => { await page.fill(`${root} textarea.pad-editor`, text); };

await post("/api/mosaic", { mode: "columns" });
await post("/api/layout", { cols: ["left", "center", "c1", "right"] });   // a fourth column: the read gives it an empty widget
await page.goto(base + "/", { waitUntil: "domcontentloaded" });
await page.waitForSelector(".area.chat #chat-in", { timeout: 30000 });
await wait(900);

await step("a chat widget beside the chat, showing alpha", async () => {
  const eid = await page.evaluate(() => S.layout.empty[0] || null);
  await page.click(`#desk .area.empty[data-w='${eid}'] .wpick-list > button:first-child`);   // "Chat"
  await page.waitForSelector(W, { timeout: 10000 });
  await page.click(`${W} .tab-add`);
  await page.waitForSelector("#tabmenu input[data-kind='session']", { timeout: 5000 });
  await page.fill("#tabmenu input[data-kind='session']", "alpha");
  await page.press("#tabmenu input[data-kind='session']", "Enter");
  out.before = await until(async () => { const l = await look(); return l.widget.active === "alpha" ? l : null; }) || await look();
  await wait(500);   // its tabs reach the server (POST /api/chatw), which picks the place from them
});
await step("alpha opens a text file: a scratchpad tab in alpha's chat widget, named after the file, with the file's text", async () => {
  out.answer = await ask(alphaFile, "alpha", "have a look at the plan");
  await page.evaluate(() => loadFS());   // the fleet-state poll, now rather than in up to 5 s
  out.landed = await until(async () => { const l = await look(); return l.widget.view && l.widget.view.text ? l : null; }) || await look();
});
await step("his typing reaches the file; the status says saved", async () => {
  await type(W, "# Plan\n\nfirst\nsecond, typed in AFOS\n");
  out.typed = await until(async () => { const l = await look(); return read(alphaFile) === "# Plan\n\nfirst\nsecond, typed in AFOS\n" && l.widget.view?.status === "saved" ? l : null; }, SLOW) || await look();
  out.fileAfterTyping = read(alphaFile);
});
await step("Ctrl+S and the Save control: his saves are major versions, the autosaves minor ones until the next (Q-1214-SAVE)", async () => {
  const versions = async () => (await (await fetch(`${base}/api/scratchpad/${out.answer.key}/versions`)).json()).versions.map((v) => v.kind);
  out.versions0 = await versions();   // the text as opened, the autosave
  await page.focus(`${W} textarea.pad-editor`);
  await page.keyboard.press("Control+s");
  out.major = await until(async () => { const l = await look(); return /version \d+/.test(l.widget.view?.status || "") ? l : null; }, SLOW) || await look();
  out.versions1 = await versions();
  await page.click(`${W} .pad-save`);
  await until(async () => (await versions()).filter((k) => k === "major").length >= 2, SLOW);
  out.versions2 = await versions();
  out.fileAfterMajor = read(alphaFile);
});
await step("a save from outside reaches the tab (nothing unsaved here)", async () => {
  writeFileSync(alphaFile, "# Plan\n\nfirst\nsecond, typed in AFOS\nthird, from Notepad\n");
  await page.evaluate(() => loadFS());
  out.outside = await until(async () => { const l = await look(); return l.widget.view && l.widget.view.text.includes("from Notepad") ? l : null; }, SLOW) || await look();
});
await step("both changed: a conflict — his text stays, the disk version beside it, merge / fork / overwrite", async () => {
  writeFileSync(alphaFile, "# Plan\n\nfirst\nsecond, typed in AFOS\nthird, from Notepad\nfourth, Notepad again\n");   // outside, unseen yet
  await type(W, "# Plan\n\nfirst\nsecond, typed in AFOS\nthird, from Notepad\nfourth, typed in AFOS\n");         // and here, before any poll
  out.conflict = await until(async () => { const l = await look(); return l.widget.view && l.widget.view.conflict ? l : null; }, SLOW) || await look();
  out.fileInConflict = read(alphaFile);
  await page.click(`${W} .pad-cline .pad-merge`);
  out.merge = await until(async () => { const l = await look(); return l.widget.view && l.widget.view.note ? l : null; }, 5000) || await look();
  out.fileAfterMerge = read(alphaFile);
  await page.click(`${W} .pad-cline .pad-fork`);
  out.fork = await until(async () => { const l = await look(); return l.widget.pads.length === 2 && l.widget.view && !l.widget.view.conflict ? l : null; }, SLOW) || await look();
  out.forkFile = read(join(dirname(alphaFile), "notes.fork-1.md"));
  out.fileAfterFork = read(alphaFile);
});
await step("overwrite: his text wins", async () => {
  const orig = out.answer.key;
  await page.evaluate((id) => padShow(id, "chatw-1"), orig);   // back to the original's tab
  await until(async () => (await look()).widget.view?.id === orig);
  writeFileSync(alphaFile, "disk version\n");
  await type(W, "tab version\n");
  await until(async () => { const l = await look(); return l.widget.view && l.widget.view.conflict; }, SLOW);
  await page.click(`${W} .pad-cline .pad-overwrite`);
  out.overwrite = await until(async () => { const l = await look(); return read(alphaFile) === "tab version\n" && l.widget.view && !l.widget.view.conflict ? l : null; }, SLOW) || await look();
  out.fileAfterOverwrite = read(alphaFile);
});
await step("text typed above his caret (slice 2's way in, Q-1214-CONFLICT): his caret stays on its text and where it is on screen; he types on", async () => {
  await type(W, Array.from({ length: 200 }, (_, i) => `line ${i + 1}`).join("\n") + "\n");
  await until(async () => (await look()).widget.view?.status === "saved", SLOW);
  out.typing = await page.evaluate((W) => {
    const ta = document.querySelector(`${W} textarea.pad-editor`), id = document.querySelector(`${W} .pad-body`).dataset.pad;
    ta.focus();
    const at = ta.value.indexOf("line 150") + "line 150".length;   // his caret at the end of line 150
    ta.setSelectionRange(at, at);
    const lh = parseFloat(getComputedStyle(ta).lineHeight);
    ta.scrollTop = Math.round(149 * lh - ta.clientHeight / 2);   // his line mid-view
    const before = { top: ta.scrollTop, caret: ta.selectionStart, lh, sh: ta.scrollHeight, client: ta.clientHeight };
    const ins = Array.from({ length: 10 }, (_, i) => `typed by the session ${i + 1}`).join("\n") + "\n";
    const r = padTypeIn(id, ta.value.indexOf("line 100"), ins);   // ten lines above him
    const after = { top: ta.scrollTop, caret: ta.selectionStart, sh: ta.scrollHeight, atText: ta.value.slice(ta.selectionStart - 8, ta.selectionStart),
      has: ta.value.includes("typed by the session 10\nline 100") };
    return { before, after, inserted: ins.length, above: r && r.above };
  }, W);
  await page.keyboard.type(" +me");
  out.typedOn = await page.evaluate((W) => { const ta = document.querySelector(`${W} textarea.pad-editor`); return ta.value.slice(ta.selectionStart - 12, ta.selectionStart); }, W);
  await until(async () => (read(alphaFile) || "").includes("line 150 +me"), SLOW);
  out.fileAfterTyping2 = (read(alphaFile) || "").includes("typed by the session 10\nline 100") && (read(alphaFile) || "").includes("line 150 +me");
});
await step("a session open nowhere: the chat's own row, no input box under the editor", async () => {
  // CFG-1753 (Q-1753-BG): opened on its own (no words) — its button arrives in the chat's row, not shown, his tab stays
  out.activeBg = await page.evaluate(() => activeTab);
  out.answerBg = await ask(otherFile, "gamma", "");
  await page.evaluate(() => loadFS());
  out.landedBg = await until(async () => { const l = await look(); return l.main.pads.length ? l : null; }) || await look();
  await page.waitForTimeout(400);
  out.landedBg = await look();
  // he asks for it ("open xy for me"): the same scratchpad, shown now
  out.answer2 = await ask(otherFile, "gamma", "open my todo for me");
  await page.evaluate(() => loadFS());
  out.landed2 =await until(async () => { const l = await look(); return l.main.view && l.main.view.text ? l : null; }) || await look();
});
await step("a reload brings the tabs back where they were", async () => {
  await page.reload({ waitUntil: "domcontentloaded" });
  await page.waitForSelector(".area.chat .tabs", { timeout: 30000 });
  out.reloaded = await until(async () => { const l = await look(); return l.main.view && l.main.view.text && l.widget.view && l.widget.view.text ? l : null; }, 15000) || await look();
});
await step("× closes the scratchpad: its button goes, the file stays", async () => {
  await page.click(`.area.chat .tabs .pad-tab[data-pad='${out.answer2.key}'] .x`);
  out.closed = await until(async () => { const l = await look(); return l.main.pads.length === 0 ? l : null; }, SLOW) || await look();
  out.fileAfterClose = read(otherFile);
  out.padsAfterClose = (await fs()).pads.map((p) => p.id);
});
console.log(JSON.stringify(out));
await ctx.close();
