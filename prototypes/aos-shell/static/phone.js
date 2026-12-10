"use strict";
// On a phone AFOS shows only the main chat and the relevant top bar (CFG-1310, UN-126 — the DEV 2026-12-05: "on mobile phones i
// want afos to show only the main chat widget and the relevant top bar elements, not the other widgets and not the bottom
// bar"). The pure half: is this viewport a phone? One answer, from the viewport, never from touch alone (a touch laptop or
// the G9 with a touch layer is a desk): the width breakpoint, a phone turned sideways by its short height plus a coarse
// pointer, and the ?mobile=1 / ?mobile=0 override for testing or a wrong guess. No DOM; loaded as a classic script (global
// `Phone`) and required by node for tests/phone.test.mjs. The DOM half is phone-ui.js.
const Phone = (() => {
  const BREAK = 820;        // px: a phone in portrait and a tablet in portrait are phones; a laptop or the G9 never
  const SIDEWAYS_H = 520;   // px: a phone turned sideways is this short — with a coarse (touch) pointer that is a phone too
  const num = (x) => (typeof x === "number" && Number.isFinite(x) ? x : null);
  function detect({ width, height, coarse = false, search = "" } = {}) {
    const m = new URLSearchParams(search || "").get("mobile");
    if (m === "1" || m === "0") return m === "1";
    const w = num(width), h = num(height);
    if (w == null) return false;
    return w <= BREAK || (coarse === true && h != null && h <= SIDEWAYS_H);
  }
  // the on-screen keyboard opens and closes: only the height moved while the phone layout is on — no redraw for that (the
  // desk's height follows by CSS); a turn, or a desk window, redraws as before
  const keyboardOnly = (was, now, phone) => !!(phone && was && now && was.w === now.w && was.h !== now.h);
  return { BREAK, SIDEWAYS_H, detect, keyboardOnly };
})();
if (typeof module !== "undefined") module.exports = Phone;
