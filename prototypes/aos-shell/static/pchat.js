"use strict";
// A persona's own chats (UN-117, CFG-1267; the DEV ~02:4x: "i just see tht persona <the companion> and <the designer> are "on
// the agent fleet". that should not prevent an additional <companion> only chat."): Chat directly always opens her own tab, whatever brain she is on — on
// the fleet the fleet's Claude with her character and her own history, no tools (Q-PERSONA-OWNCHAT "Lightweight persona
// chat"); a persona holds one chat or several. One tab per chat: persona:<key> (her first), persona:<key>~<n> (the others).
// When work is ordered she suggests starting that project's session: a button under her answer (UN-108). Pure, no DOM;
// loaded as a classic script (global `PChat`) and required by node for tests/pchat.test.mjs.
const PChat = (() => {
  const PREFIX = "persona:";
  const LIGHT = "Claude (chat only)";   // aos/brains.py LIGHT_LABEL
  const isTab = (t) => typeof t === "string" && t.startsWith(PREFIX);
  const chatOf = (t) => (isTab(t) ? t.slice(PREFIX.length) : null);           // "companion~2": the server's chat id
  const personaOf = (t) => (isTab(t) ? PREFIX + chatOf(t).replace(/~\d+$/, "") : null);   // her tile's id
  const numberOf = (t) => { const m = /~(\d+)$/.exec(chatOf(t) || ""); return m ? +m[1] : 1; };
  const tabOf = (chat) => PREFIX + chat;
  const tabName = (name, t) => (numberOf(t) > 1 ? `${name} (${numberOf(t)})` : name);
  // what her tab runs on: her own brain's label, or on the fleet the lightweight Claude
  const brainText = (ownBrain, label) => (ownBrain ? label : LIGHT);
  const directTitle = (name, ownBrain, label) => (ownBrain ? `${name}'s own chat, on ${label}`
    : `${name}'s own chat: Claude with ${name}'s character, no tools`);
  // the first words of an empty lightweight chat: what it is, and what happens when there is work
  const intro = (name) => `Just you and ${name}: Claude with ${name}'s character and ${name}'s own chat history, no tools. ` +
    `When you order work, ${name} suggests starting that project's session.`;
  // her other chats that hold words, for her ▾ (the first is "Chat directly"; an empty one is what "New chat" opens)
  const menuChats = (list) => (list || []).filter((c) => c.n > 1 && c.lines > 0).sort((a, b) => a.n - b.n)
    .map((c) => ({ tab: tabOf(c.id), label: `Chat ${c.n}`, title: c.title ? `“${c.title}”` : "" }));
  const suggestLabel = (project, live) => (live ? `Open the ${project} session` : `Start the ${project} session`);
  return { PREFIX, LIGHT, isTab, chatOf, personaOf, numberOf, tabOf, tabName, brainText, directTitle, intro, menuChats, suggestLabel };
})();
if (typeof module !== "undefined") module.exports = PChat;
