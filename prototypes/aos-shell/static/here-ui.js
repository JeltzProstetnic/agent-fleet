"use strict";
// The fallback switch, the DOM half (CFG-1302 S2; the words and rules are here.js). Every fleet-state poll (night-ui.js
// loadFS, 5 s) hands `here` over: when another machine answers at this address than the one this page saw first — the Z8
// fell silent and the watcher moved the PC to its local AFOS, or the way back after his click — the page reloads itself
// (the local state is the nightly snapshot, the open tabs are read again from whoever answers now). While this AFOS is the
// fallback, the header carries the note next to the version (where the update notice lives): "AFOS runs on this PC — the Z8
// has not answered since HH:MM", then "The Z8 is back. — Return to the Z8", one click (POST /api/here {"to": "z8"}; the
// watcher switches within a tick), then "Returning to the Z8…" until the Z8's page loads. It never takes the focus.
// Uses app.js's el, api and toast — there by the time the first poll runs.
let HERE_SEEN = null;   // the machine that answered first (or last, after a reload)
function hereCheck(h) {
  if (!h || typeof h !== "object") return;
  if (Here.switched(HERE_SEEN, h.machine)) { location.reload(); return; }
  HERE_SEEN = h.machine || HERE_SEEN;
  const t = document.querySelector("#herenote");
  if (!t) return;
  const n = Here.note(h);
  // only what changed (CFG-1392: a poll that changes nothing touches no attribute — the quiet-poll test watches #bar)
  if (!n) { Quiet.attr(t, "hidden", true); if (t.dataset.sig) delete t.dataset.sig; return; }
  const sig = JSON.stringify(n);
  if (t.dataset.sig === sig && !t.hidden) return;   // the button keeps its listener, his hover its tooltip
  t.dataset.sig = sig;
  t.replaceChildren(el("span", { text: n.button ? `${n.text} — ` : n.text }),
    n.button ? el("button", { class: "soft", text: n.button, title: "AFOS from the Z8 again, through the forward", onclick: hereReturn }) : null);
  Quiet.attr(t, "hidden", false);
}
async function hereReturn() {
  const r = await api("/api/here", { to: "z8" }).catch(() => null);
  if (!r || !r.ok) toast((r && r.error) || "Could not ask for the Z8");
}
