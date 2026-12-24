"use strict";
// Every open question reaches the user wherever he is (CFG-1329, UN-130) — the DOM half of qpin.js. Another session's open
// question appears in whatever tab the user is in, pinned above the input box at the bottom right (Q-1329-PLACE), in a block
// titled '<project> asks' in the project's colour; one at a time, the oldest first, with '1 of N' and the other waiting
// projects' names to switch between (Q-1329-MANY); it stays until answered — here or in its own tab. The card inside is the
// very element the asking session's own tab draws (app.js questionCard / askCard, one draft per project), so a half-given
// answer follows the user between tabs and answering here answers the session through the same path (POST
// /api/session/<p>/answer); in the asking session's own tab the card stays in its log and is not pinned a second time. Every
// kind the own-tab card handles is handled here (a round from the transcript, a Claude Code dialog, console-only, and a
// confidential session's "waits for you at its console" — never its content). Fed by the fleet-state poll (night-ui.js
// renderNight → renderPinned) and rebuilt with the chat (app.js BUILD.chat); the server's `questions` list is also what the
// "?" badges come from, so a "?" always has this card behind it. Uses app.js's el, $, activeTab, questionCard, openTab.
let PIN_SEL = null;    // the project the user picked in the switch row, shown while it still waits
let PIN_DONE = null;   // { project, id, at }: the question just answered from a card, hidden until the server stops listing it
// a session that is a pane on the desk (CFG-1373) shows its card in its pane, as its own tab would — never pinned a second time
// … and one a chat widget shows (CFG-1455) has its card in that widget's log
function pinQueue() { return QPin.queue(FS?.questions, activeTab).filter((q) => !QPin.hidden(q, PIN_DONE) && !paneOfTab(q.project) && !chatwShowing(q.project).length); }
function pinAnswered(p, id) {   // the own-tab card's answer path says so too: the block moves on at once, the poll follows
  PIN_DONE = { project: p, id: id || null, at: Date.now() };
  renderPinned();
  if (typeof fsPollSoon === "function") fsPollSoon();
}
function renderPinned(box = $("#qpin")) {
  if (!box) return;
  // CFG-1365 / CFG-1746: a round shown here or in a pane (not the active tab, whose own log does this) that is no longer asked —
  // the server's question list answered and lacks the project — while its card holds unsent text (a failed answer, or words he
  // typed and never sent): his words go to that session's input box (app.js qRescue). A fleet state that did not answer (no list)
  // says nothing about the question and rescues nothing.
  if (Array.isArray(FS?.questions)) for (const [proj, st] of Object.entries(qDraft)) if (!st.done && !st.rescued && QDraft.unsent(st) && proj !== activeTab && !FS.questions.some((x) => x.project === proj)) qRescue(proj, st);
  const q = pinQueue(), p = QPin.pick(q, PIN_SEL), sig = QPin.sig(q, p) + "|" + activeTab;
  if (box.dataset.sig === sig) return;   // nothing changed: the card, its picks and the cursor in its text field stay as they are
  box.dataset.sig = sig;
  if (!p) { box.hidden = true; box.replaceChildren(); return; }
  const e = p.entry, col = QPin.colour(e.hue);
  const hd = el("div", { class: "qpin-hd" },
    el("b", { class: "qpin-title", style: col ? { color: col } : null, text: QPin.title(e), title: `open ${e.project}'s tab`, onclick: () => openTab(e.project) }),
    p.n > 1 ? el("span", { class: "qpin-n", text: QPin.count(p) }) : null,
    p.n > 1 ? el("span", { class: "qpin-others" }, el("span", { class: "w", text: "also waiting:" }),
      QPin.others(q, p).map((n) => el("button", { class: "qpin-sw", "data-project": n, text: n, title: `show ${n}'s question`,
        onclick: (ev) => { ev.stopPropagation(); PIN_SEL = n; renderPinned(); } }))) : null);
  const card = questionCard(e.project, e.dialog), body = box.querySelector(":scope > .qpin-body");
  // the same round, only the row above it changed (another project started or stopped waiting): the card stays where it is,
  // never taken off the page, so the field he types in keeps its focus (CFG-1365)
  if (body && body.firstChild === card) { box.querySelector(":scope > .qpin-hd")?.replaceWith(hd); box.hidden = false; return; }
  const ae = document.activeElement, keep = ae && box.contains(ae) ? ae : null;
  const sel = keep && keep.tagName === "TEXTAREA" ? [keep.selectionStart, keep.selectionEnd] : null;
  box.replaceChildren(hd, el("div", { class: "qpin-body" }, card));
  box.hidden = false;
  if (keep && box.contains(keep)) { keep.focus({ preventScroll: true }); if (sel) keep.setSelectionRange(sel[0], sel[1]); }
}
