"use strict";
// CFG-1715 S2/S3, CFG-1741 (the owner 2026-12-24, verbatim: "documents and programs should open in the centrt widget … we need a
// flag for multi chat windows, no a label. the label for my center widget on my mixed desktop is now \"presentation\", the left
// and right ones are agents, right one is curerntly stil special but should no longer be … new agent windows open in the less
// crowded chat tab of any agents tabs"; Q-1715-ROLE "Widget ▾ menu"): the pure half of the widget roles. Each widget that holds
// tabs — the chat, a chat widget, a browser widget — is 'presentation' (documents and programs open there) or 'agents' (new
// agent chats open there); exactly one presentation widget per desktop (aos/roles.py keeps the flag). No DOM; loaded as a
// classic script (global `Roles`) and required by node for tests/roles.test.mjs; static/roles-ui.js draws the ▾ and routes.
const Roles = (() => {
  const ROLES = ["presentation", "agents"];
  // the presentation widget: the one he flagged while it is on the desk, else the page's guess (the largest browser widget,
  // Dock.central), else null — today's places
  function presentation(chosen, onDesk, guess) {
    const on = Array.isArray(onDesk) ? onDesk : [];
    if (typeof chosen === "string" && on.includes(chosen)) return chosen;
    return typeof guess === "string" && on.includes(guess) ? guess : null;
  }
  // where a NEW agent chat opens: the agents widget with the fewest tabs, a tie the leftmost on the screen (left: its x, null when
  // not measured — after every measured one, then in the given order); never the presentation widget. cands: [{id, n, left}].
  // null: no agents widget — the caller keeps today's place
  function agentsTarget(cands, present) {
    const pos = (c) => (Number.isFinite(c.left) ? c.left : Infinity);
    const ok = (Array.isArray(cands) ? cands : []).filter((c) => c && typeof c.id === "string" && c.id !== present);
    let best = null;
    for (const c of ok) {
      const n = Number(c.n) || 0;
      if (!best || n < best.n || (n === best.n && pos(c) < pos(best.c))) best = { c, n };
    }
    return best ? best.c.id : null;
  }
  // the ▾'s role rows for a widget: its role checked; Agents on the presentation widget is greyed out — the flag only moves, by
  // making another widget the presentation widget
  function menu(wid, present) {
    const mine = wid === present ? "presentation" : "agents";
    return ROLES.map((role) => ({ role, on: role === mine, disabled: role === "agents" && mine === "presentation" }));
  }
  // Q-1715-MARK "Small mark in its header" (the owner's AFK default): the presentation widget — flagged or guessed — shows a small
  // screen mark in its header, always visible, so he sees which widget gets documents now; every other widget none
  const MARK = { text: "🖥", title: "Presentation widget — documents and programs open here" };
  const mark = (wid, present) => (typeof wid === "string" && wid === present ? { ...MARK } : null);
  return { ROLES, presentation, agentsTarget, menu, mark };
})();
if (typeof module !== "undefined") module.exports = Roles;
