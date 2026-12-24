"use strict";
// CFG-1455 (UN-045; the user 2026-12-11, verbatim: "strictly i dont need a mirror of the coordinator, i need a mirror of the chat
// widget, so i can have two consoles ore chats of different projects side by side"; "it is nice that it supports mirroring the
// coordinator chat, but this should be an exception with a warning: are you sure you want to open \"project xy\" in a second
// window? it is already open in \"position\", tab nr. x."; "coordinator mirroring is buggy. questions go to the secondary mirror
// even when the primary is focused. lets keep that experimental, non dupliocated sessions are more important."): the pure half of
// the chat widgets beside the chat — their names (the main chat is the first, so they are Chat 2, Chat 3 …), their tab lists,
// where a tab is already open (the place, its tab number as drawn), the question asked before it opens a second time, and which
// copy of a tab shown twice carries its question card (the one he worked in last). No DOM; loaded as a classic script (global
// `ChatW`) and required by node for tests/chatw.test.mjs; the DOM half is chatw-ui.js, the server's aos/chatwidgets.py.
const ChatW = (() => {
  const RX = /^chatw-(\d{1,4})$/;
  const isId = (k) => typeof k === "string" && RX.test(k);
  const num = (k) => Number(RX.exec(k)[1]);
  const ids = (W) => Object.keys(W || {}).filter(isId).sort((a, b) => num(a) - num(b));
  const name = (W, k) => `Chat ${ids(W).indexOf(k) + 2}`;
  // a tab opened in a widget: added once, and shown
  const open = (r, t) => ({ tabs: (r.tabs || []).includes(t) ? [...r.tabs] : [...(r.tabs || []), t], active: t });
  // a tab closed: the shown one goes to its right-hand neighbour, else its left one; a website that shows keeps showing
  // CFG-1720 (Q-HOME-DRAG "Home moves freely"): home — the Coordinator's tab; a widget holding it falls back to it
  function close(r, t, home = null) {
    const tabs = (r.tabs || []).filter((x) => x !== t);
    if (r.active !== t) return { tabs, active: r.active ?? null };
    if (home && tabs.includes(home)) return { tabs, active: home };
    const i = (r.tabs || []).indexOf(t);
    return { tabs, active: tabs[i] ?? tabs[i - 1] ?? null };
  }
  // places: [{place, name, tabs (as drawn)}] → the first that holds the tab, with its number from 1, or null
  function findOpen(t, places) {
    for (const p of places || []) {
      const i = (p.tabs || []).indexOf(t);
      if (i >= 0) return { place: p.place, name: p.name, nr: i + 1 };
    }
    return null;
  }
  const position = (pos) => (!pos ? "" : pos.edge ? `the ${pos.edge} edge panel`
    : `column ${pos.col} of ${pos.cols}` + (pos.rows > 1 ? `, row ${pos.row} of ${pos.rows}` : ""));
  const question = (t, hit, pos) => `Are you sure you want to open "${t}" in a second window? It is already open in ${hit.name}`
    + (pos ? ` (${pos})` : "") + `, tab nr. ${hit.nr}.`;
  // shown: the places showing the tab now (the main chat first); touched: the widgets he worked in, the newest first
  function qHost(shown, touched) {
    if (!shown || !shown.length) return null;
    return (touched || []).find((k) => shown.includes(k)) || (shown.includes("chat") ? "chat" : shown[0]);
  }
  return { isId, ids, name, open, close, findOpen, position, question, qHost };
})();
if (typeof module !== "undefined") module.exports = ChatW;
