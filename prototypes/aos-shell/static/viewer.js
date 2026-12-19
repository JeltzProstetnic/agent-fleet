"use strict";
// The Z8 browser's viewer on the page (CFG-1302 S3, design §2.2–2.4) — the pure half; static/viewer-ui.js draws it, static/neko.js
// carries the stream, aos/viewer.py relays the verbs to the afos-hands extension running in the Z8 browser (viewer mode). The
// screenless browser on the Z8 is one chat tab (VIEWER): its content area shows the browser's one screen as video, and its tabs are
// website buttons in the chat's tab row, each with a "Z8" chip (design §2.4: "Website buttons get a machine chip"). A button brings
// its tab to the front (op show), "+" opens his new-tab page there (op open ""), × closes it; another chat tab pauses the video.
// Where a NEW website opens (the DEV, Q-1302-3: "Make it a switch so I don't get asked every time I open a site"): this machine's Chrome
// ("pc" — at the PC, the docked Windows Chrome as before) or the Z8 browser ("z8"); a page that is not at the PC (the phone, a Deck,
// any origin other than loopback) has no docked Chrome: always the Z8 browser.
// Loaded as a classic script (global `Viewer`) and required by node for tests/viewer.test.mjs.
const Viewer = (() => {
  const TAB = "web:z8";
  const MIN = 80;
  const isViewer = (k) => k === TAB;
  const atPc = (origin) => /^https?:\/\/(127\.0\.0\.1|localhost|\[::1\])(:\d+)?$/.test(String(origin || ""));
  // where a new website opens: the stored switch at the PC (default his docked Chrome, Q-1302-3 a), the Z8 browser elsewhere;
  // the Z8 browser only while it is paired, his Chrome only at the PC
  function opensIn(setting, origin, z8Paired) {
    if (!atPc(origin)) return "z8";
    if (setting === "z8" && z8Paired) return "z8";
    return "pc";
  }
  const site = (url) => { try { const u = new URL(url); return /^https?:$/.test(u.protocol) ? u.hostname.replace(/^www\./, "") : ""; } catch { return ""; } };
  // the website buttons: one per tab of the Z8 browser (its own tab strip is the real one; these are its mirror) — label: the site
  // ("New tab" for his new-tab page), on: the tab in front while the viewer is the chat's tab; stopped: the hands' red mark
  function buttons(view, shown) {
    const v = view && Array.isArray(view.tabs) ? view : { tabs: [] };
    const stops = new Set(Array.isArray(v.stopped) ? v.stopped : []);
    return v.tabs.filter((t) => t && Number.isInteger(t.id)).map((t) => ({ tab: t.id, url: t.url || "", label: site(t.url) || (t.title || "New tab"),
      title: t.title || "", on: !!shown && t.id === v.active, stopped: stops.has(t.id) }));
  }
  // what the viewer does now: play while it is the chat's tab, the page is visible, its slot has room and nothing covers it, and the
  // stream is there; pause otherwise (another chat tab — "dock.hide does nothing", the page pauses its video). note: why not, in
  // his words, or "" while it plays
  function plan({ active, visible, slot, covered, stream, paired }) {
    if (!isViewer(active)) return { play: false, note: "" };
    if (!stream) return { play: false, note: "The Z8 browser is not set up on this AFOS (no stream configured)." };
    if (!paired) return { play: false, note: "The Z8 browser is starting — its AFOS hands are not connected yet." };
    const room = !!slot && slot.width >= MIN && slot.height >= MIN;
    return { play: !!visible && room && !covered, note: "" };
  }
  // the screen size the Z8 browser is asked for (design §2.2: "xrandr follows the controlling device's slot"): the slot in device
  // pixels, even numbers (the encoder's need), within neko's bounds; null for a slot too small
  function size(slot, dpr = 1) {
    if (!slot || !(slot.width >= MIN) || !(slot.height >= MIN)) return null;
    const even = (n, lo, hi) => Math.max(lo, Math.min(hi, Math.round(n / 2) * 2));
    return { width: even(slot.width * dpr, 640, 3840), height: even(slot.height * dpr, 360, 2160) };
  }
  // a pointer on the video → the Z8 screen's pixel: the video is letterboxed into its box (object-fit: contain)
  function point(px, py, box, screen) {
    if (!box || !screen || !(screen.width > 0) || !(screen.height > 0) || !(box.width > 0) || !(box.height > 0)) return null;
    const scale = Math.min(box.width / screen.width, box.height / screen.height);
    const w = screen.width * scale, h = screen.height * scale, ox = (box.width - w) / 2, oy = (box.height - h) / 2;
    const x = Math.round((px - box.left - ox) / scale), y = Math.round((py - box.top - oy) / scale);
    if (x < 0 || y < 0 || x >= screen.width || y >= screen.height) return null;
    return { x, y };
  }
  // a key → its X11 keysym (neko's control/keydown carries keysyms): the named keys, then printable characters — Latin-1 is its
  // own code point, anything else Unicode + 0x01000000
  const NAMED = { Backspace: 0xff08, Tab: 0xff09, Enter: 0xff0d, Escape: 0xff1b, Delete: 0xffff, Home: 0xff50, End: 0xff57,
    PageUp: 0xff55, PageDown: 0xff56, ArrowLeft: 0xff51, ArrowUp: 0xff52, ArrowRight: 0xff53, ArrowDown: 0xff54, Insert: 0xff63,
    Shift: 0xffe1, Control: 0xffe3, Alt: 0xffe9, Meta: 0xffeb, CapsLock: 0xffe5, AltGraph: 0xfe03, ContextMenu: 0xff67,
    F1: 0xffbe, F2: 0xffbf, F3: 0xffc0, F4: 0xffc1, F5: 0xffc2, F6: 0xffc3, F7: 0xffc4, F8: 0xffc5, F9: 0xffc6, F10: 0xffc7,
    F11: 0xffc8, F12: 0xffc9 };
  function keysym(key) {
    if (typeof key !== "string" || !key) return null;
    if (key in NAMED) return NAMED[key];
    const cps = [...key];
    if (cps.length !== 1) return null;
    const cp = cps[0].codePointAt(0);
    if (cp < 0x20 || cp === 0x7f) return null;
    return cp <= 0xff ? cp : 0x01000000 + cp;
  }
  const button = (b) => ({ 0: 1, 1: 2, 2: 3, 3: 8, 4: 9 })[b] ?? null;   // DOM MouseEvent.button → X11 button
  return { TAB, isViewer, atPc, opensIn, buttons, plan, size, point, keysym, button };
})();
if (typeof module !== "undefined") module.exports = Viewer;
