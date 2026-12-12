"use strict";
// A lab's display server on the desk (UN-128, CFG-1313) — the pure half: what the brain and the wiring widgets show;
// static/lab-ui.js draws them, aos/labwall.py is the server's. The brain is the display server's wall; the wiring is one tab
// per wiring-* exported viewer (wiring diagrams), newest first, a new wiring-* export a new tab by itself; with the display
// server off, one line. Both come through AFOS (S.lab.base, the proxy's secret path). No DOM; loaded as a classic script
// (global `Lab`) and required by node for tests/lab.test.mjs.
const Lab = (() => {
  const RE = /^lab-(brain|wiring)-\d+$/;
  const isLab = (k) => typeof k === "string" && RE.test(k);
  const kind = (k) => (isLab(k) ? RE.exec(k)[1] : null);
  // the widget's name: the installation's (S.lab.titles, e.g. "<lab> brain"), else the kind's
  const title = (k, titles) => (titles || {})[kind(k)] || { brain: "Brain", wiring: "Wiring" }[kind(k)] || "Lab";
  const NONE = "No exported wiring viewer yet — a new export appears here as a tab by itself.";
  // the wiring's tabs: only wiring-* viewers (wiring diagrams), newest first, whatever order they came in
  const isWiring = (v) => typeof v.name === "string" && v.name.startsWith("wiring-");
  const tabs = (viewers) => [...(viewers || [])].filter(isWiring).sort((a, b) => (b.mtime || 0) - (a.mtime || 0));
  // the tab shown: the one he picked while it is there, else the newest — a new export never takes his tab away
  const pick = (viewers, remembered) => { const t = tabs(viewers); return (t.find((v) => v.name === remembered) || t[0] || {}).name || null; };
  // → { show: "frame" | "note" | "wait", src: what the frame shows, note: the one line }
  function show(lab, k, remembered) {
    if (!lab || lab.up === undefined || lab.up === null) return { show: "wait", src: null, note: "" };
    if (!lab.up) return { show: "note", src: null, note: lab.note || "" };
    if (kind(k) === "brain") return { show: "frame", src: lab.base, note: "" };
    const name = pick(lab.viewers, remembered);
    if (!name) return { show: "note", src: null, note: NONE };
    return { show: "frame", src: tabs(lab.viewers).find((v) => v.name === name).url, note: "" };
  }
  return { isLab, kind, title, tabs, pick, show, NONE };
})();
if (typeof module !== "undefined") module.exports = Lab;
