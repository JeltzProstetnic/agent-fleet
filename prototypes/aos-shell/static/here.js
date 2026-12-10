"use strict";
// The fallback switch, the page's pure half (CFG-1302 S2, design §1; Q-1302-7, the DEV: "auto after 60 s, back by click, no
// copy-back"). The PC's http://127.0.0.1:8431 is the Z8's AFOS through an ssh forward; when the Z8 falls silent the watcher
// (tools/afos-here.sh, aos/here.py) moves the address to a local AFOS within about 60 s. /api/fleet-state carries `here`
// ({machine, switch, mode, since, reason, lost_since, z8_up, want, error}): another `machine` than the page saw before means
// another AFOS answers at this address — the page reloads itself (here-ui.js). While AFOS runs on the PC as the fallback the
// header says so, and once the Z8 answers again it offers the ONE click back (POST /api/here {"to": "z8"}); nothing switches
// back by itself. No DOM; loaded as a classic script (global `Here`) and required by node for tests/here.test.mjs.
const Here = (() => {
  const BUTTON = "Return to the Z8";
  const clock = (epoch) => { const d = new Date(epoch * 1000); return `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`; };
  // another machine answers at the same address: both known and different (the first answer is adopted, never a switch)
  const switched = (seen, now) => !!(seen && now && seen !== now);
  // the header's line while this AFOS is the fallback; null on the Z8's AFOS and while the forward is in use
  const note = (h) => {
    if (!h || h.mode !== "local") return null;
    if (h.want === "z8") return { text: "Returning to the Z8…", button: null };
    if (h.error) return { text: `Could not return to the Z8 — ${h.error}`, button: h.z8_up ? BUTTON : null };
    if (h.z8_up) return { text: "The Z8 is back.", button: BUTTON };
    const t = h.lost_since || h.since;
    return { text: `AFOS runs on this PC — the Z8 has not answered${t ? ` since ${clock(t)}` : ""}`, button: null };
  };
  return { BUTTON, switched, note };
})();
if (typeof module !== "undefined") module.exports = Here;
