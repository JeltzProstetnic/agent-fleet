"use strict";
// CFG-1342 (Q-1342-RELOAD, the DEV: "Show a Reload button") — the DOM half of the update notice; the words and rules are build.js.
// The page remembers the build it was loaded with (index.html's afos-build meta, stamped by the server); when the fleet-state
// poll (night-ui.js loadFS) reports another one, the notice "AFOS was updated — Reload" appears once in the header next to
// "AFOS version 0.2" (Q-1342-POS, the DEV: "In the header") — in the header's own row, so it covers nothing — and stays until its
// button is clicked, which reloads the page. It never takes the focus: the user may be typing.
// Uses app.js's el — there by the time the first poll runs (app.js's boot starts it).
let BUILD_MINE = document.querySelector('meta[name="afos-build"]')?.content || "";
function buildCheck(reported) {
  BUILD_MINE = Build.adopt(BUILD_MINE, reported);
  const t = document.querySelector("#buildnote");
  if (!t || !t.hidden || !Build.updated(BUILD_MINE, reported)) return;   // shown once: it stays until clicked
  t.replaceChildren(el("span", { text: `${Build.TEXT} — ` }),
    el("button", { class: "soft", text: Build.BUTTON, title: "load the new AFOS into this page", onclick: () => location.reload() }));
  t.hidden = false;
}
// CFG-1443 (the user: "... indicate also if the browser extension was included in the update and which browser extension"):
// while the paired browser runs an older afos-hands than ships, the poll carries the server's notice (aos/extcheck.py notice,
// e.g. "afos-hands 0.12 is loaded, 0.13 ships — reload it: chrome://extensions → afos-hands → Reload"). Reopened 2026-12-11
// (the user: "and this time there was no visual indication that the extension needed updating" — it was a 12-s toast he did not
// see): the notice has its own pill in the notice spot above the taskbar (#extnote) and STAYS until a poll says the paired
// afos-hands is the one that ships (hands_ext without a notice). A poll while no browser is paired (null: it reconnects after a
// restart) or from a server without the field knows nothing new: the last word stands. Drawn only when its words change; it
// never takes the focus. An ordinary notice sits above it meanwhile (noticeStack).
function handsCheck(h) {
  if (!h || typeof h !== "object") return;
  const t = document.querySelector("#extnote"), text = typeof h.notice === "string" && h.notice ? h.notice : null;
  if (!t) return;
  if (text && t.dataset.text !== text) {
    t.dataset.text = text;
    t.replaceChildren(el("span", { text }));   // its ⟳ is drawn by the stylesheet: the words are the notice alone
  }
  t.hidden = !text;
  if (!text) delete t.dataset.text;
  // a notice that stays covers nothing: the desk keeps its band free while it shows (style.css html.extnote-on) — never the
  // chat's input box and Send underneath it for as long as the old extension runs
  document.documentElement.classList.toggle("extnote-on", !!text);
  noticeStack();
}
// the notice spot from the bottom up: the automatic cls's countdown (autocls-ui.js), the extension's notice, an ordinary toast —
// each shown one sits above the ones below it, none on another
function noticeStack() {
  const cls = document.querySelector("#clstoast"), ext = document.querySelector("#extnote"), main = document.querySelector("#toast");
  const c = !!cls && !cls.hidden, x = !!ext && !ext.hidden;
  ext?.classList.toggle("lift", c);
  main?.classList.toggle("lift", c !== x);
  main?.classList.toggle("lift2", c && x);
}
