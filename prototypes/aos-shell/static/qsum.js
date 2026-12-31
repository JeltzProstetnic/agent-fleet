"use strict";
// CFG-1322 (the DEV 2026-12-06: "answers should be shown in summary in the chat after answering"): the pure half of the answer
// summary. An answered AskUserQuestion round shows in the asking session's chat where it happened — built by the server from
// the transcript (aos/transcript.py conversation(): the tool_use and its tool_result, so it survives reloads and shows answers
// given at the console too) as a message {role: "answers", outcome: answered | declined | chat | denied, items: [{q, a,
// skipped}], text}. When the user answered from the pinned card in ANOTHER tab (CFG-1329), that tab's chat shows the same
// summary once, titled with the project, built here from the card's own state (fromCard). A confidential session's says only
// "answered". Also the card's Send label once a blank question may go as no answer (Q-1322-SKIP, the DEV: "Send what's answered").
// No DOM; loaded as a classic script (global `QSum`) and required by node for tests/qsum.test.mjs.
const QSum = (() => {
  const QNAME_MAX = 60;   // as aos/transcript.py names a question without a header
  const WORD = { answered: "answered", declined: "declined", chat: "chat about this instead", denied: "declined" };
  function title(entry, project) {
    const o = entry.outcome || "answered";
    if (project) return `${project} — ${o === "chat" ? "chat about this instead" : WORD[o] || o}`;
    if (o === "denied") return `Declined: ${entry.text || "a tool use"}`;
    const w = o === "chat" ? "Chat about this instead" : WORD[o] || o;
    return w.charAt(0).toUpperCase() + w.slice(1);
  }
  function lines(entry) {
    if (entry.confidential) return [];   // a confidential session's answers never leave its console
    const o = entry.outcome || "answered";
    return (entry.items || []).map((i) => o === "declined" ? { q: i.q, a: "declined", muted: true }
      : o === "chat" ? { q: i.q, a: "chatted instead", muted: true }
      : i.skipped || !i.a ? { q: i.q, a: "no answer", muted: true } : { q: i.q, a: i.a, muted: false });
  }
  const qname = (q) => {
    const h = String(q.header || "").trim();
    if (h) return h;
    const t = String(q.question || "").split(/\s+/).join(" ");
    return t.length <= QNAME_MAX ? t : t.slice(0, QNAME_MAX - 1).trimEnd() + "…";
  };
  // what the card is about to send, as the transcript will show it (aos/dialog.py round_args: text wins over a pick on a
  // single-select, joins the boxes on a multiSelect; a blank question is skipped)
  function fromCard(questions, answers, outcome, line) {
    const items = (questions || []).map((q, i) => {
      const a = (answers || [])[i] || {}, text = String(a.text || "").trim();
      let picks = [...(a.picks || [])].map(Number).sort((x, y) => x - y);
      if (text && !q.multiSelect) picks = [];
      const labels = picks.map((p) => (q.options[p - 1] || {}).label).filter(Boolean).join(", ");
      const ans = labels + (text ? (labels ? "; " : "") + text : "");
      return outcome === "answered" ? { q: qname(q), a: ans || null, skipped: !ans } : { q: qname(q), a: null, skipped: true };
    });
    return { role: "answers", outcome, items, ...(line ? { line } : {}) };
  }
  function sendLabel(n, answered) {
    if (n === 1) return { text: "Send answer", disabled: answered < 1 };
    if (answered >= n || answered === 0) return { text: "Send answers", disabled: answered === 0 };
    return { text: `Send what's answered (${answered} of ${n})`, disabled: false };
  }
  const hint = (n) => (n > 1 ? "answer what you can — a blank one goes as no answer" : "");
  // CFG-1814: the server's `waiting` — the live hook has not taken the answer within AFOS's wait; it is sent and stays in the
  // slot for the session's next check (the card stays, sent, until the slot goes). Null for every other reply.
  const waiting = (r) => (r && r.why === "waiting"
    ? { label: "Sent — waiting for the session", note: "Sent — the session takes it at its next check." } : null);
  return { title, lines, fromCard, sendLabel, hint, qname, waiting };
})();
if (typeof module !== "undefined") module.exports = QSum;
