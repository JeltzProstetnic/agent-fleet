"use strict";
// What a session opens for the user lands in AFOS (CFG-1474) — the pure half; static/opens-ui.js acts, aos/opens.py is the
// server's. The user, 2026-12-12: "these should always be opened within AFOS tabs whenever possible, not as separate browser
// windows on top"; Q-1474-TAB: in the opening session's tab — the chat widget showing that session, else the primary chat
// widget. The server picks the place when open-file.sh asks; the page checks it is still on the desk when it takes the open.
// Loaded as a classic script (global `Opens`) and required by node for tests/opens.test.mjs.
const Opens = (() => {
  const CHAT = "chat";
  // the server's place while it is one of the chat widgets on the desk now (the main chat, or a chat widget), else the primary
  // chat widget — never a browser widget: the rule names chat widgets
  function placeOn(place, places) {
    const ok = Array.isArray(places) && typeof place === "string" && places.includes(place) && (place === CHAT || /^chatw-\d{1,4}$/.test(place));
    return ok ? place : CHAT;
  }
  // CFG-1563 (the owner, 2026-12-17: "your renders open in the left tab on top of the console, they should go to the middle
  // widget"): a website the server already loaded in a browser pane's window (win) — that pane, while it is on the desk; else
  // null, and the open docks as before
  function paneOf(o, panes) {
    const ok = o && o.kind === "web" && Number.isInteger(o.win) && typeof o.place === "string" && /^pane-\d{1,4}$/.test(o.place);
    return ok && Array.isArray(panes) && panes.includes(o.place) ? o.place : null;
  }
  // the address the docked window gets: a file AFOS serves itself (/open/<id>/<name>) on this page's own origin; an http(s)
  // address as it is; anything else nothing — never javascript:, file: or a protocol-relative one
  function href(h, origin) {
    if (typeof h !== "string" || !h) return null;
    if (/^https?:\/\/[^/]/i.test(h)) return h;
    if (h.startsWith("/open/") && typeof origin === "string" && /^https?:\/\//.test(origin)) return origin + h;
    return null;
  }
  // CFG-1689 (the user 2026-12-22: "make sure you atempt to open pdfs and all review content in the central website/bhrowser
  // widget"; supersedes Q-1474-TAB for web content): where an open lands on this page — a web page, PDF, image or HTML file in the
  // desktop's central browser widget (on: {chatws, panes, central: Dock.central's pick}); an office document, and web content on a
  // desk with no browser widget, as before (placeOn)
  // CFG-1715 S2 (CFG-1741): `central` is the presentation widget (static/roles.js) — a browser widget, a chat widget or the chat
  function target(o, on) {
    const { chatws = [], panes = [], central = null } = on || {};
    const here = typeof central === "string" && (panes.includes(central) || chatws.includes(central) || central === CHAT);
    if (o && o.kind === "web" && here) return central;
    return placeOn(o && o.place, [CHAT, ...chatws]);
  }
  // CFG-1689 B: the address for the browser that shows it — "pc" (his docked Chrome): this page's origin, as href; "z8" (Chromium
  // running ON the Z8): the page's origin is the PC's forward there (127.0.0.1:8433), which does not exist on the Z8, so a file AFOS
  // serves goes by AFOS's own loopback address (zhref) — only when it is a loopback http address of this very file
  function hrefFor(o, origin, browser) {
    if (!o) return null;
    if (browser !== "z8" || typeof o.href !== "string" || !o.href.startsWith("/open/")) return href(o.href, origin);
    const z = o.zhref;
    const ok = typeof z === "string" && /^http:\/\/(127\.0\.0\.1|localhost|\[::1\]):\d{1,5}\/open\//.test(z) && new URL(z).pathname === o.href;
    return ok ? z : null;
  }
  // CFG-1753 (the user 2026-12-24: "always do it in the background except if told explicitly sth like open xy for me"; Q-1753-BG
  // replaced Q-1689-TAB "New tab, shown" for the rest): an open he asked for — open-file.sh --ordered "<his words>" — is shown in
  // front; one a session makes on its own is a background tab: never shown, never focused, what plays there plays on
  const ordered = (o) => !!o && typeof o.words === "string" && o.words.trim() !== "";
  // the pending opens this page has not taken yet, in the server's order, each id once
  function fresh(list, taken) {
    const out = [], seen = new Set();
    for (const o of Array.isArray(list) ? list : []) {
      if (!o || typeof o.id !== "string" || seen.has(o.id) || (taken && taken.has(o.id))) continue;
      seen.add(o.id);
      out.push(o);
    }
    return out;
  }
  return { CHAT, placeOn, paneOf, href, target, hrefFor, ordered, fresh };
})();
if (typeof module !== "undefined") module.exports = Opens;
