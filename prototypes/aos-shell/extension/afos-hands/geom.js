"use strict";
// Where a docked website's window goes (CFG-1328, the DEV Q-1328-9) — pure, run in the afos-hands worker (importScripts) and
// required by node for tests/dock_geom.test.mjs. The DEV on the first live try: "the window sits left of the chat window and
// covers the top rows with title and tab switching buttons, and the bottom as well" — so nothing here is estimated: the
// page zoom is Chrome's own (chrome.tabs.getZoom of the AFOS tab) and the AFOS window's bounds are Chrome's own
// (chrome.windows.get, screen DIPs, the invisible resize frame included: a maximized window on Windows starts at −8/−7).
// The page sends only CSS pixels: the slot's getBoundingClientRect and its innerWidth/innerHeight. The OS scale never
// enters — DIPs on both sides, and devicePixelRatio is not used.
const DockGeom = (() => {
  const RECT = ["left", "top", "width", "height"];
  const rect = (o) => !!o && RECT.every((k) => Number.isFinite(o[k]));
  // win: the AFOS window (DIPs); zoom: the AFOS tab's zoom; inner: {width, height} CSS px; slot: CSS px, viewport-relative;
  // insets: the docked window's own invisible frame [l, t, r, b] in DIPs (the Windows helper measures it), added around;
  // content: where the page itself starts inside the AFOS window, {dx, dy} DIPs MEASURED by tools/afos-content.ps1 (the DEV's
  // live test 2: a side panel made the outer − inner difference uneven, so inferring the frame put the window ~100 px left
  // and ~90 px high). Without a measurement (no Windows helper: Linux, the tests) the frame is inferred: even sides, the
  // bottom like a side, the rest on top.
  function target({ win, zoom, inner, slot, insets, content }) {
    const z = zoom > 0 ? zoom : 1;
    const side = Math.max(0, (win.width - inner.width * z) / 2);       // the left, right and bottom frame
    const chrome = Math.max(0, win.height - inner.height * z - side);  // the top frame, tab strip, address bar, bookmarks bar
    const ins = Array.isArray(insets) && insets.length === 4 && insets.every(Number.isFinite) ? insets : [0, 0, 0, 0];
    const m = !!content && Number.isFinite(content.dx) && Number.isFinite(content.dy);
    const x = win.left + (m ? content.dx : side) + slot.left * z, y = win.top + (m ? content.dy : chrome) + slot.top * z;
    return { left: Math.round(x - ins[0]), top: Math.round(y - ins[1]),
      width: Math.round(slot.width * z + ins[0] + ins[2]), height: Math.round(slot.height * z + ins[1] + ins[3]) };
  }
  // the AFOS tab the page spoke from: of the AFOS tabs active in their windows, the one whose window starts where the page
  // says it does (window.screenX/Y are the window's left/top in DIPs); cands: [{ tab, win }]
  function pick(cands, at) {
    const d = (c) => (at && Number.isFinite(at.x) && Number.isFinite(at.y) ? Math.abs(c.win.left - at.x) + Math.abs(c.win.top - at.y) : 0);
    return (cands || []).reduce((best, c) => (best === null || d(c) < d(best) ? c : best), null);
  }
  const box = (w) => (w ? { left: w.left, top: w.top, width: w.width, height: w.height } : null);
  // CFG-1409 (the DEV 2026-12-09: "also maximizing (p3) should pseudo maximize the chrome tab (or later also other applications)
  // within afos, so that only top and bottom bar remain visible. restoring the window sends it back within the chat widget"):
  // a change of a shown docked window that is not AFOS's own, and where it goes. state: the window's state as its owner has it
  // now; max: it is pseudo-maximized; area: AFOS told where its area between the bars is. His maximize toggles — into the area,
  // and the next one back into the slot (a pseudo-maximized window is in its normal state, so its maximize is his "restore");
  // a minimize or a move only puts it back where AFOS has it (CFG-1399); without an area (an older page) a maximize is put
  // back too. Pure: any docked app can use it (only Chrome does today). → { max, to: "area" | "slot", toggled }
  function after({ state, max, area }) {
    const toggled = state === "maximized" && !!area, on = toggled ? !max : !!max && !!area;
    return { max: on, to: on ? "area" : "slot", toggled };
  }
  return { RECT, rect, target, pick, box, after };
})();
if (typeof module !== "undefined") module.exports = DockGeom;
