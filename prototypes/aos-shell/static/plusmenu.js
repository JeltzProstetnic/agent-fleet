"use strict";
// CFG-1715 (UN-140; the user 2026-12-23, verbatim: "the plus in the browser widget must offer the same items as the plus in the chat
// widgets, meaning probably a full merge/unification of the chat and web widgets"; UN-122: every content window can be a tab of the
// main widget or of any other widget): the pure half of the one "+" menu — the chat's, a chat widget's and a browser widget's.
// Every "+" offers the same items in the same order. In a browser widget a website opens there as before; anything else (a
// session's chat or console, a document, a scratchpad) first makes the browser widget the chat widget it then is — in its very
// place, its websites with it (aos/layout.py browser_to_chat) — and opens there. No DOM; loaded as a classic script (global
// `PlusMenu`) and required by node for tests/plusmenu.test.mjs; static/chathead-ui.js newTabMenu draws it.
const PlusMenu = (() => {
  const BROWSER = "web:dock";   // the docked browser's tab (static/dock.js Dock.TAB): a pane of it is a browser widget
  // website: his new-tab page docked here; office: a new LibreOffice document (Writer, Calc, Impress, Draw); session: a project's
  // session by its name; nyi: the items not built yet (static/nyi.js Nyi.GROUPS.newTab); scratchpad: a new, empty text file
  const ITEMS = ["website", "office", "session", "nyi", "scratchpad"];
  const STAY = ["website", "nyi"];   // what a browser widget opens as itself
  function kindOf(place, panes) {
    if (place === "chat") return "chat";
    if (typeof place !== "string") return null;
    if (/^chatw-\d{1,4}$/.test(place)) return "chatw";
    if (/^pane-\d+$/.test(place) && panes && panes[place] && panes[place].tab === BROWSER) return "browser";
    return null;
  }
  const items = (kind) => (kind ? [...ITEMS] : []);
  function route(item, kind) {   // "here" | "convert" (the browser widget becomes a chat widget first) | null
    if (!kind || !ITEMS.includes(item)) return null;
    return kind === "browser" && !STAY.includes(item) ? "convert" : "here";
  }
  const asChat = () => ({ tabs: [], active: BROWSER });   // the chat widget a browser widget becomes: its websites shown, no hand tab yet
  return { kindOf, items, route, asChat };
})();
if (typeof module !== "undefined") module.exports = PlusMenu;
