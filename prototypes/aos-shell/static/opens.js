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
  // the address the docked window gets: a file AFOS serves itself (/open/<id>/<name>) on this page's own origin; an http(s)
  // address as it is; anything else nothing — never javascript:, file: or a protocol-relative one
  function href(h, origin) {
    if (typeof h !== "string" || !h) return null;
    if (/^https?:\/\/[^/]/i.test(h)) return h;
    if (h.startsWith("/open/") && typeof origin === "string" && /^https?:\/\//.test(origin)) return origin + h;
    return null;
  }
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
  return { CHAT, placeOn, href, fresh };
})();
if (typeof module !== "undefined") module.exports = Opens;
