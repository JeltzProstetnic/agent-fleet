"use strict";
// The chat widget's header and tab row (UN-093, CFG-1228; UN-090, CFG-1219) — the pure half; static/chathead-ui.js draws it.
// The DEV UN-093: "when hovering on the coordinator, hide the word coordinator and use the space for the chrome bookmarks bar
// clone, leave the active sessions buttons in their own line with the chat / console switch and the future plus button, but
// shorten to 3 letter shortnames (cfg, …)." For two projects that share a prefix, the DEV 2026-12-07: "Initials of the parts" —
// first 3 letters for a one-word name; a clash between projects uses the initials of the name's parts (agent-fleet → af,
// agent-fleet-pro → afp, agent-fleet-mobile → afm, eMotion → emo, eMotion.implementation → emi). Parts are split at - _ . and
// spaces, and for the initials also where a lower-case letter meets an upper-case one (e|Motion). A clash the rule does not
// settle (two one-word names, two equal sets of initials) takes more letters until every name is unique. Loaded as a classic
// script (global `ChatHead`) and required by node for tests/chathead.test.mjs.
const ChatHead = (() => {
  const words = (n) => n.split(/[-_.\s]+/).filter(Boolean);
  const humps = (w) => w.split(/(?<=[a-z0-9])(?=[A-Z])/);
  const multi = (n) => words(n).length > 1;
  function candidates(n) {   // the names it may take, in order: three letters, the initials, then more letters
    const flat = words(n).join("").toLowerCase(), out = [flat.slice(0, 3)];
    if (multi(n)) {
      const parts = words(n).flatMap(humps), head = parts.slice(0, -1).map((p) => p[0]).join(""), last = parts[parts.length - 1];
      out.push(parts.map((p) => p[0]).join("").toLowerCase());
      for (let k = 2; k <= last.length; k++) out.push((head + last.slice(0, k)).toLowerCase());
    }
    for (let k = 4; k <= flat.length; k++) out.push(flat.slice(0, k));
    const c = [...new Set(out.filter(Boolean))];
    return c.length ? c : [n];
  }
  // every name → its short name, unique among them. In a clash the many-part names move on first (the DEV: eMotion keeps "emo",
  // eMotion.implementation takes "emi"); when none can, all of them do.
  function names(list) {
    const uniq = [...new Set((list || []).filter((n) => typeof n === "string" && n))];
    const cand = Object.fromEntries(uniq.map((n) => [n, candidates(n)])), lvl = Object.fromEntries(uniq.map((n) => [n, 0]));
    const cur = (n) => cand[n][Math.min(lvl[n], cand[n].length - 1)];
    for (let round = 0; round < 60; round++) {
      const by = {};
      for (const n of uniq) (by[cur(n)] ||= []).push(n);
      let moved = false;
      for (const g of Object.values(by).filter((x) => x.length > 1)) {
        const can = g.filter((n) => lvl[n] < cand[n].length - 1), many = can.filter(multi);
        for (const n of many.length ? many : can) { lvl[n]++; moved = true; }
      }
      if (!moved) break;
    }
    return Object.fromEntries(uniq.map((n) => [n, cur(n)]));
  }
  const short = (name, all) => names([...(all || []), name])[name];
  // The header's bookmarks row is his bar (the DEV 2026-12-07: "use my bar order for now and include the folders"): aos/apps.py
  // bookmarks() walks it depth-first and labels each link with its folder path ("News / Tech"); the tree comes back from that,
  // links and folders in his order, sub-folders nested → [{kind: "link", fav} | {kind: "folder", name, items}]
  function tree(favs) {
    const root = { items: [], sub: {} };
    for (const f of favs || []) {
      let node = root;
      for (const name of String(f.folder || "").split(" / ").filter(Boolean)) {
        if (!node.sub[name]) { node.sub[name] = { kind: "folder", name, items: [], sub: {} }; node.items.push(node.sub[name]); }
        node = node.sub[name];
      }
      node.items.push({ kind: "link", fav: f });
    }
    const strip = (items) => items.map((x) => (x.kind === "folder" ? { kind: "folder", name: x.name, items: strip(x.items) } : x));
    return strip(root.items);
  }
  return { names, short, tree, candidates };
})();
if (typeof module !== "undefined") module.exports = ChatHead;
