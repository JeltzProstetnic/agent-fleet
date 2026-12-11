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
// e.g. "afos-hands 0.11 is loaded, 0.12 ships — reload the extension"). It goes to the notice spot above the taskbar (app.js's
// toast) once per notice — the next polls do not say it again, a reload of the page does — and never takes the focus.
let HANDS_SEEN = null;
function handsCheck(h) {
  const t = (h && h.notice) || null;
  if (t === HANDS_SEEN) return;
  HANDS_SEEN = t;
  if (t) toast(t, 12000);
}
