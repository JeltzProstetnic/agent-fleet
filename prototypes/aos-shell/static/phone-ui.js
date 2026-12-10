"use strict";
// On a phone AFOS shows only the main chat and the relevant top bar (CFG-1310, UN-126) — the DOM half of phone.js. The
// <html> element carries the class `phone` while the viewport is one (phoneSync, before every desk redraw and on resize);
// style.css's html.phone rules hide the taskbar, the task pills, the window buttons and the labels, and size the chat's
// controls for thumbs (Q-MOBILE-TOP: the badge, the four panel icons, the account chip and the moon stay). The desk draws
// the chat widget alone (renderPhone, from app.js render()). The chat's "Your team" column is not drawn on the phone; the
// team button in the top bar opens the same strip as an overlay (Q-1310-TEAM, "Behind a button") — a tap on a face does what
// a tap on the strip does (she is heard; her ▾ is her menu), and the overlay closes on that tap, on Escape or on a tap
// outside, as the badge's overlay does (app.js wires both on #personamenu). The panels opened from the top bar are full
// screen on the phone with #panel-x, a close button CSS shows beside an open #infra. Uses app.js's $, el, teamList, area,
// colEl, COLKEYS, closePanel at call time only (app.js loads last).
let PHONE_SIZE = null;   // { w, h } at the last sync: the keyboard check
function phoneOn() { return document.documentElement.classList.contains("phone"); }
function phoneSync() {   // the html class follows the viewport (and the ?mobile override); true when the phone layout is on
  const on = Phone.detect({ width: window.innerWidth, height: window.innerHeight, search: location.search,
    coarse: !!(window.matchMedia && matchMedia("(pointer: coarse)").matches) });
  document.documentElement.classList.toggle("phone", on);
  PHONE_SIZE = { w: window.innerWidth, h: window.innerHeight };
  return on;
}
function phoneKeyboard() {   // a resize that is only the phone's keyboard: the desk is not redrawn (its height follows by CSS)
  const now = { w: window.innerWidth, h: window.innerHeight }, kb = Phone.keyboardOnly(PHONE_SIZE, now, phoneOn());
  if (!kb) return false;
  PHONE_SIZE = now;
  return true;
}
function renderPhone() {   // the chat widget alone in the centre column; the side columns and the mosaic stay empty and hidden
  $("#mosaic").hidden = true; $("#mosaic").replaceChildren(); $("#hovers").replaceChildren();
  $("#desk").classList.remove("wsized");
  const c = colEl("center");
  c.style.order = ""; c.style.flex = "";
  c.append(area("chat"));
  COLKEYS.forEach((k) => { colEl(k).hidden = k !== "center"; });
}
function teamOverlay(e) {   // the team behind its button (Q-1310-TEAM): the chat's strip, as the badge's overlay shows it
  e?.stopPropagation();   // app.js closes #personamenu on any click outside it — not on the click that opens it
  const m = $("#personamenu");
  if (!m.hidden && m.dataset.mode === "team") { m.hidden = true; return; }
  m.dataset.mode = "team";
  m.replaceChildren(el("div", { class: "team-strip" }, el("div", { class: "lbl", text: "Your team" }), teamList()));
  // a tap on a face: the strip's own click (hear her) runs first, then the overlay goes; her ▾ and the small controls keep it
  m.querySelectorAll(".persona").forEach((n) => n.addEventListener("click", (ev) => { if (!ev.target.closest("button")) m.hidden = true; }));
  m.hidden = false;
}
document.querySelector("#teambtn")?.addEventListener("click", teamOverlay);
document.querySelector("#panel-x")?.addEventListener("click", (e) => { e.stopPropagation(); closePanel(); });
phoneSync();
