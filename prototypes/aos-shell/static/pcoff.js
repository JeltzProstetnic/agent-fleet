"use strict";
// AFOS on the Z8, the Windows PC off (CFG-1302 S1): the page's words for the parts that live on the PC — the recent
// documents, the taskbar and tray, the media keys, Chrome, the docked windows. /api/state and /api/apps carry `pc`
// ({id, label, up, since, why}: up false = the PC did not answer the key's ssh); a PC action's answer carries it while the PC
// is off. Pure, no DOM; loaded as a classic script (global `PcOff`) and required by node for tests/pcoff.test.mjs.
const PcOff = (() => {
  const off = (pc) => !!pc && pc.up === false;
  const name = (pc) => (pc && pc.label) || "the PC";
  const clock = (epoch) => { const d = new Date(epoch * 1000); return `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`; };
  // the line where a PC-only part would draw its content; null while the PC answers (or no PC is part of this AFOS)
  const note = (pc) => (off(pc) ? `PC off — ${name(pc)} has not answered${pc.since ? ` since ${clock(pc.since)}` : ""}` : null);
  const short = (pc) => (off(pc) ? "PC off" : null);
  // an action's toast: the answer's pc when it says off, else the usual words
  const toast = (r, fallback) => (r && off(r.pc) ? `PC off — ${name(r.pc)} is not reachable` : fallback);
  return { off, note, short, toast };
})();
if (typeof module !== "undefined") module.exports = PcOff;
