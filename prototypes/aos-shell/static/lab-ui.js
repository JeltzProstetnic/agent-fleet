"use strict";
// A lab's display server on the desk (UN-128, CFG-1313) — the DOM half; static/lab.js is the logic, aos/labwall.py the
// server's. The brain frames the display server's wall, the wiring frames the exported viewer of the tab picked (one tab per
// export, newest first; the pick is remembered per desktop and widget in this browser). Both come through AFOS's proxy
// (S.lab.base) and run sandboxed — an opaque origin, no AFOS API, no page around them. With the display server off, one line.
//
// A redraw of the desk (every load()) must not reload them — the wall's WebGL brain would start over each time (its makers
// measured a dead canvas after 425 reloads): before the desk is torn down every live frame is moved into a parking place that
// stays attached, and afterwards into its widget again, with Element.moveBefore (as web-ui.js does for the website widgets).
// Loads before app.js and touches its globals (S, el, api, load, render, toast, placed) only when called.
const LAB_FRAMES = new Map();   // "<desktop>:<widget>" → { frame, src }
const isLabW = (k) => Lab.isLab(k);
const labTitle = (k) => Lab.title(k, S?.lab?.titles);
const labKey = (k) => `${S?.desktops?.active || "default"}:${k}`;
const labTab = (k) => localStorage.getItem("aos.lab.tab." + labKey(k));
const labWhen = (t) => (t ? new Date(t * 1000).toLocaleString() : "");

const labHead = (k) => el("span", { class: "labhead", "data-lab": k, text: labTitle(k) });
function labBody(k) {   // the wiring's tab row (one tab per export, newest first) and the place the frame or the line goes
  const L = S.lab || {}, out = [];
  if (Lab.kind(k) === "wiring" && L.up) {
    const tabs = Lab.tabs(L.viewers), on = Lab.pick(tabs, labTab(k));
    if (tabs.length) out.push(el("div", { class: "labtabs" }, tabs.map((v) => el("button", { class: v.name === on ? "on" : "", "data-name": v.name,
      text: v.title, title: `${v.title} — exported ${labWhen(v.mtime)}, a recording`, onclick: () => labPick(k, v.name) }))));
  }
  out.push(el("div", { class: "labview", "data-lab": k }));
  return out;
}
function labPick(k, name) { localStorage.setItem("aos.lab.tab." + labKey(k), name); render(); }
function labTools(k) {   // ↗: what the widget shows, in a browser tab of its own (sandboxed there too)
  return [el("button", { class: "mini", title: "open in a browser tab", text: "↗", onclick: () => {
    const d = Lab.show(S.lab, k, labTab(k));
    if (d.src) window.open(d.src, "_blank", "noopener,noreferrer");
  } })];
}

const labMove = (parent, node) => (node.isConnected && parent.moveBefore ? parent.moveBefore(node, null) : parent.append(node));
function labPark(root = document) {   // before a redraw tears the desk down: the live frames wait off-screen, still attached
  let park = document.getElementById("labpark");
  if (!park) { park = document.createElement("div"); park.id = "labpark"; document.body.append(park); }
  for (const live of LAB_FRAMES.values())
    if (live.frame.isConnected && live.frame.parentElement !== park && root.contains(live.frame)) labMove(park, live.frame);
}
// every lab widget drawn: its line, or its frame — the same frame as before while it shows the same address; frames no widget
// shows any more (closed, another desktop, the display server off) are dropped
function labAdopt() {
  if (!S?.lab) return;
  const seen = new Set();
  for (const view of document.querySelectorAll(".labview[data-lab]")) {
    const k = view.dataset.lab, fk = labKey(k), d = Lab.show(S.lab, k, labTab(k));
    view.dataset.show = d.show;
    const note = view.querySelector(":scope > .labnote");
    if (d.note && note) note.textContent = d.note;
    else if (d.note) view.prepend(el("div", { class: "labnote", text: d.note, title: d.note }));
    else note?.remove();
    if (d.show !== "frame") continue;
    seen.add(fk);
    let live = LAB_FRAMES.get(fk);
    if (!live || live.src !== d.src) {
      live?.frame.remove();
      live = { src: d.src, frame: el("iframe", { class: "labframe", "data-lab": k, src: d.src, title: labTitle(k),
        sandbox: "allow-scripts", referrerpolicy: "no-referrer", allow: "fullscreen" }) };
      LAB_FRAMES.set(fk, live);
    }
    if (live.frame.parentElement !== view) labMove(view, live.frame);
  }
  for (const [fk, live] of LAB_FRAMES) if (!seen.has(fk)) { live.frame.remove(); LAB_FRAMES.delete(fk); }
}

async function fillLab(eid, key) {   // the picker: a new brain or wiring widget in this empty widget's place
  const r = await api("/api/widget", { op: "fill", id: eid, key, ...placed(eid) });
  await load();
  toast(r.ok ? `${labTitle(r.key)} is here now` : r.error || "No widget could be put here");
}
