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
// CFG-1772 follow-up (the owner: People and Entertainment "jump in height very fast … both widgets … the same way"): every flip
// moves the band (noteBand) and so every widget in the columns under it. It hid on any poll without a notice — also one that does
// not say the paired copy ships (the shipped manifest unread for a moment, a field missing). Now only a poll saying loaded ==
// shipped hides it, and a show, a hide or new words need HANDS_AGREE polls in a row saying the same: one odd poll flashes nothing.
const HANDS_AGREE = 2;
let HANDS_NEXT = null;   // {word, n}: what the polls since the last change agree on, and how many in a row
function handsWord(h) {   // the notice's words, "" (hide: the paired afos-hands is the one that ships) or null (nothing new)
  if (!h || typeof h !== "object") return null;
  if (typeof h.notice === "string" && h.notice) return h.notice;
  const ships = h.notice === null && typeof h.loaded === "string" && h.loaded !== "" && h.loaded === h.shipped;
  return ships ? "" : null;
}
function handsCheck(h) {
  const t = document.querySelector("#extnote"), word = handsWord(h);
  if (!t || word === null) return;   // nothing new: neither a step towards a change nor away from one
  if (word === (t.hidden ? "" : t.dataset.text || "")) { HANDS_NEXT = null; return; }
  HANDS_NEXT = HANDS_NEXT && HANDS_NEXT.word === word ? { word, n: HANDS_NEXT.n + 1 } : { word, n: 1 };
  if (HANDS_NEXT.n < HANDS_AGREE) return;
  HANDS_NEXT = null;
  if (word) {
    t.dataset.text = word;
    t.replaceChildren(el("span", { text: word }));   // its ⟳ is drawn by the stylesheet: the words are the notice alone
  } else delete t.dataset.text;
  t.hidden = !word;
  // a notice that stays covers nothing: the desk keeps its band free while it shows (style.css html.extnote-on) — never the
  // chat's input box and Send underneath it for as long as the old extension runs
  setClass(document.documentElement, "extnote-on", !!word);
  noticeStack();
  noteBand();
}
function setClass(n, c, on) { if (n.classList.contains(c) !== on) n.classList.toggle(c, on); }   // touched only when it changes
// the notice's band is kept free only in the columns it lies over (style.css .col.noteband): the others reach the desk's bottom.
// Its horizontal span decides, which the band's own padding never changes — so the observer below cannot loop. Again on every
// resize of the desk or a column (a window resize, a column's width dragged, a column drawn) — app.js renderColumns calls it too.
let NOTE_RO = null;
const NOTE_SEEN = new WeakSet();   // what the observer already watches
function noteBand() {
  const n = document.querySelector("#extnote"), on = !!n && !n.hidden, r = on ? n.getBoundingClientRect() : null;
  const cols = [...document.querySelectorAll("#desk > .col")];
  for (const c of cols) {
    const b = c.getBoundingClientRect();
    setClass(c, "noteband", on && b.left < r.right && b.right > r.left);
  }
  if (typeof ResizeObserver === "undefined") return;
  if (!NOTE_RO) { NOTE_RO = new ResizeObserver(() => { if (document.documentElement.classList.contains("extnote-on")) noteBand(); }); }
  for (const x of [document.querySelector("#desk"), ...cols]) if (x && !NOTE_SEEN.has(x)) { NOTE_SEEN.add(x); NOTE_RO.observe(x); }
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
