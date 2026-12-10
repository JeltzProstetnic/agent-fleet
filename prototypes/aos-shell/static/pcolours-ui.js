"use strict";
// Each persona's chat colours (CFG-1396) — the DOM half, on static/pcolours.js. Every reply of a persona carries her key
// (data-pc: her own chat's replies, a session reply that opens with her bold name — app.js personaMsg / sessionMsg), and one
// stylesheet (#pcolours, rebuilt from /api/state `chat_colours`) gives each key its colours, so a swatch's change reaches every
// reply of hers at once, in the chat, in a pane and in every tab, without redrawing a message. Two places set the one setting
// (the DEV: "Both places"): a row per persona in Settings › Personas and the Colour section of her ▾ in the team; a swatch shows its
// effect while it moves and is saved when let go (POST /api/chat-colours), Reset puts her defaults back. Uses app.js's el,
// api, toast, S, pkey at call time only (app.js loads last).
let PC_LIVE = null;   // a swatch moving: its colours shown at once, kept when let go
function pcApply(view) {   // the stylesheet from the colours (a moving swatch's, else the state's)
  let st = document.getElementById("pcolours");
  if (!st) { st = document.createElement("style"); st.id = "pcolours"; document.head.append(st); }
  const css = PColours.css(view || PC_LIVE || (typeof S !== "undefined" && S ? S.chat_colours : null));
  if (st.textContent !== css) st.textContent = css;
}
function pcFillRow(row) {   // a row's swatches show her colours now; Reset is greyed while she has her defaults
  const v = typeof S !== "undefined" && S ? S.chat_colours : null, key = row.dataset.pcrow, p = v?.personas?.[key];
  for (const n of row.querySelectorAll("input[data-pcf]")) n.value = PColours.swatch(v, key, n.dataset.pcf);
  const rb = row.querySelector(".pc-reset");
  if (rb) rb.disabled = !p?.custom;
  const s = row.querySelector(".pc-sample");
  if (s) s.title = `${p?.name || key}'s replies: ${PColours.contrast(PColours.swatch(v, key, "text"), PColours.swatch(v, key, "bg")).toFixed(1)}:1 contrast`;
  return row;
}
function pcFill() { document.querySelectorAll("[data-pcrow]").forEach(pcFillRow); }   // every row on the page
function pcPreview(key, field, value) {   // while a swatch moves: her replies follow at once
  const h = PColours.hex(value);
  if (!h || !S?.chat_colours) return;
  PC_LIVE = PColours.preview(PC_LIVE || S.chat_colours, key, { [field]: h });
  pcApply();
}
async function pcSave(body) {   // a swatch let go, or Reset: kept by the server, then every reply and every swatch follows
  PC_LIVE = null;
  const r = body ? await api("/api/chat-colours", body) : { ok: false };
  if (r.ok && S) S.chat_colours = r.chat_colours;
  else toast(r.error || "colour not saved");
  pcApply(); pcFill();
}
function pcControls(key) {   // the same controls in Settings › Personas and in her ▾: text, background, reset
  const name = S?.chat_colours?.personas?.[key]?.name || key;
  const sw = (field, label) => el("label", { class: "pc-sw" }, el("span", { text: label }),
    el("input", { type: "color", "data-pcf": field, title: field === "text" ? `the colour of ${name}'s replies and her name in them` : `the bubble behind ${name}'s replies`,
      oninput: (e) => pcPreview(key, field, e.target.value), onchange: (e) => pcSave(PColours.change(key, field, e.target.value)) }));
  return [sw("text", "Text"), sw("bg", "Background"),
    el("button", { class: "soft pc-reset", text: "Reset", title: `${name}'s own colours back`, onclick: (e) => { e.stopPropagation(); pcSave({ persona: key, reset: true }); } })];
}
function colourSection(p) {   // her ▾: Colour — the same setting as her row in Settings › Personas
  const key = pkey(p.id);
  if (!S?.chat_colours?.personas?.[key]) return [];
  return [el("h6", { class: "bhd chd", text: "Colour" }), pcFillRow(el("div", { class: "pc-menu", "data-pcrow": key }, ...pcControls(key)))];
}
function personasPanel() {   // Settings › Personas: a row per persona, her name drawn in her colours
  const v = S?.chat_colours, sec = el("div", { class: "isec personas-set" }, el("h4", { text: "Personas" }),
    el("div", { class: "w", text: "Each persona's chat colours: the text of her replies, with her name in it, and the bubble behind them. Colour in her ▾ in the team is the same setting." }),
    ...PColours.rows(v).map((r) => pcFillRow(el("div", { class: "pc-row", "data-pcrow": r.key },
      el("span", { class: "pc-sample", "data-pc": r.key, text: r.name }), el("small", { class: "pc-role", text: r.role || "" }), ...pcControls(r.key)))));
  return [sec];
}
