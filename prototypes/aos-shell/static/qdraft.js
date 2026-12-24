"use strict";
// CFG-1746 (the user, 2026-12-24: "never close a question box with unsent text in it; keep a draft of typed text across a box
// closing" — twice that day a question card went while he was typing into it, and the text was lost): the pure half of the
// card-draft rescue. A round's card (app.js askCard, one per project in qDraft) holds what he typed and never sent — a question's
// text field ("Other" / free text), the "Chat about this" line. When the card goes for ANY reason (answered elsewhere, closed,
// timed out, the session moved on, a send that failed — CFG-1365 rescued that last case alone), app.js qRescue puts that text
// into the session's input box as a draft, appended to a draft already there, and says so once (toast + chat note). Nothing is
// ever sent for him. No DOM; loaded as a classic script (global `QDraft`) and required by node for tests/qdraft.test.mjs.
const QDraft = (() => {
  // unsent(st) — the card's typed, unsent text: every question's text field in order, then the chat line, each trimmed, one space
  // between (the input box is one line); "" once the round went out (st.done) or when nothing was typed (picks alone are no text)
  function unsent(st) {
    if (!st || st.done) return "";
    const parts = (st.answers || []).map((a) => String((a && a.text) || "").trim()).filter(Boolean);
    const chat = String(st.chat || "").trim();
    if (chat) parts.push(chat);
    return parts.join(" ");
  }
  // merge(draft, text) — the input box's draft with the rescued text behind it, one space between; an empty draft is the text; a
  // draft that already carries the text stays as it is (a second rescue of the same card never doubles it)
  function merge(draft, text) {
    const d = String(draft || ""), t = String(text || "").trim();
    if (!t) return d;
    if (!d.trim()) return t;
    if (d.includes(t)) return d;
    return d.replace(/\s+$/, "") + " " + t;
  }
  // note(project, failed, here) — the toast and the chat note: the question closed (before his answer got through, when a send
  // failed; else while his text was still unsent), where the text is (this tab's box, or the project's), and that nothing was sent
  function note(project, failed, here) {
    const why = failed ? "closed before your answer got through" : "closed while your text was still unsent";
    const where = here ? "in the input box below" : `in ${project}'s input box`;
    return `${project}'s question ${why} — your text is ${where}; nothing was sent.`;
  }
  return { unsent, merge, note };
})();
if (typeof module !== "undefined") module.exports = QDraft;
