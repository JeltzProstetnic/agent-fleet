"use strict";
// CFG-1772 (the owner 2026-12-25: "the people and entertainment widgets still keep resizing down and up vertically in random
// intervals. its quick, looks a bit like a refresh that lags, takes away focus from the inputbox and sets the input box back to the
// far left so i first have to press end"). Two things a full redraw of the desk (app.js render) did on every poll that asked for one:
// - It built People and Entertainment anew, even when nothing in them had changed: every tile, face and button a new node, the
//   widget laid out again. Now the widgets on the page are taken before the columns are emptied (take) and, once the new desk is
//   drawn, grafted back (put): a widget that looks the same (its markup) is the very node it was, untouched; one that changed keeps
//   every part that did not — matched by its key (data-id, data-key, data-w, data-tab), or by place among siblings of the same
//   number — and gets the new parts only. Scroll positions inside a kept part come back with it.
//   A kept node keeps its own listeners: every listener in these widgets reads what it needs when it runs or closes over the same
//   item (a tile reads its item afresh: app.js tile), so a kept part acts as the new one would.
// - The field he types in left the page with its column and came back: focus and caret were put back (CFG-1365, CFG-1592), but
//   not where the box was scrolled — a line longer than the box showed its start again. field / refocus keep the scroll too.
const Keep = (() => {
  const KEYS = ["id", "key", "w", "tab"];
  const keyOf = (n) => {
    if (n.nodeType !== 1 || !n.dataset) return null;
    for (const k of KEYS) if (n.dataset[k] != null) return k + "\u0001" + n.dataset[k];
    return null;
  };
  const markup = (n) => (n.nodeType === 1 ? n.outerHTML : n.nodeType === 3 ? "\u0000" + n.data : "");
  // `fresh` (just built) against `old` (what was on the page): old when it looks the same, else fresh with every old part that
  // looks the same in place of its new copy. Returns the node to show.
  function graft(old, fresh) {
    if (!old || !fresh) return fresh;
    if (markup(old) === markup(fresh)) return old;
    if (old.nodeType !== 1 || old.nodeName !== fresh.nodeName || keyOf(old) !== keyOf(fresh)) return fresh;
    const ok = [...old.childNodes], fk = [...fresh.childNodes], keyed = new Map(), byPlace = ok.length === fk.length;
    for (const c of ok) { const k = keyOf(c); if (k != null && !keyed.has(k)) keyed.set(k, c); }
    fk.forEach((f, i) => {
      const k = keyOf(f), o = k != null ? keyed.get(k) : byPlace && keyOf(ok[i]) == null ? ok[i] : null;
      if (!o) return;
      if (k != null) keyed.delete(k);
      const g = graft(o, f);
      if (g !== f) f.replaceWith(g);
    });
    return fresh;
  }
  const scrolled = (root) => [root, ...root.querySelectorAll("*")].filter((e) => e.scrollTop || e.scrollLeft)
    .map((e) => [e, e.scrollTop, e.scrollLeft]);
  // the widgets `keys` on the page under `scope` now, with where they are scrolled — before a redraw takes them off
  function take(keys, scope) {
    const m = new Map();
    if (!scope) return m;
    for (const k of keys) {
      const a = scope.querySelector(`.area[data-w="${k}"]`);
      if (a) m.set(k, { node: a, scroll: scrolled(a), body: a.querySelector(":scope > .body")?.scrollTop || 0 });
    }
    return m;
  }
  // after the redraw: each widget taken grafted onto its new build; `prep` readies a new build for the comparison (the aliases)
  function put(taken, scope, prep) {
    for (const [k, t] of taken) {
      const fresh = scope.querySelector(`.area[data-w="${k}"]`);
      if (!fresh || fresh === t.node) continue;
      if (prep) prep(fresh);
      const g = graft(t.node, fresh);
      if (g !== fresh) fresh.replaceWith(g);
      for (const [e, top, left] of t.scroll) if (e.isConnected) { if (e.scrollTop !== top) e.scrollTop = top; if (e.scrollLeft !== left) e.scrollLeft = left; }
      const b = g.querySelector(":scope > .body");   // a new body (the old one changed) still opens where he was reading
      if (b && t.body && !b.scrollTop) b.scrollTop = t.body;
    }
  }
  // the text field that has the focus (within `inside`, when given): its caret, selection and scroll; null for none
  function field(inside) {
    const a = document.activeElement;
    if (!a || !/^(INPUT|TEXTAREA)$/.test(a.tagName) || (inside && !inside.contains(a))) return null;
    let sel = null;
    try { sel = a.selectionStart == null ? null : [a.selectionStart, a.selectionEnd, a.selectionDirection || "none"]; } catch { sel = null; }
    return { el: a, sel, left: a.scrollLeft, top: a.scrollTop };
  }
  // that field as it was, once it is on the page again: focus, caret and selection, then its scroll (focusing scrolls to the caret)
  function refocus(f) {
    if (!f || !f.el.isConnected || f.el.disabled) return;
    if (document.activeElement !== f.el) {
      f.el.focus({ preventScroll: true });
      if (f.sel) f.el.setSelectionRange(f.sel[0], f.sel[1], f.sel[2]);
    }
    if (f.el.scrollLeft !== f.left) f.el.scrollLeft = f.left;
    if (f.el.scrollTop !== f.top) f.el.scrollTop = f.top;
  }
  return { graft, take, put, field, refocus, markup };
})();
if (typeof module !== "undefined") module.exports = Keep;
