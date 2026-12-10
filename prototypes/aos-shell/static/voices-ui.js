"use strict";
// The personas' cloned voices (CFG-1238, UN-100) — the DOM half: Settings › Voices (the engine line, the fallback switch,
// a row per persona with her voice's state) and the drawer's voice line. The words are voices.js, the states and the audio
// the server's (GET /api/voice/status, GET /api/voice/<persona>, POST /api/voice/settings). The speaking itself — a click on
// a face, the drawer's "▶ Hear" — is app.js's speak(). Uses app.js's el, api, toast, getJSON, pkey, all there by the time
// anything here runs (a panel opened, a drawer drawn).
let VS = null;   // the last /api/voice/status
async function loadVS() { VS = await getJSON("/api/voice/status", null); return VS; }

// ---------- Settings › Voices ----------
function voicesPanel() {   // the section comes back at once; its rows follow when the status arrived, refreshed while it is open
  const sec = el("div", { class: "isec settings voices" }, el("h4", { text: "Voices" }), el("div", { class: "w", text: "Reading the voices …" }));
  sec._gen = 0;
  fillVoices(sec);
  return [sec];
}
async function fillVoices(sec) {
  const g = ++sec._gen, st = await loadVS();
  if (sec._gen !== g || (g > 1 && !sec.isConnected)) return;   // a newer fill took over, or the panel closed meanwhile
  if (!st) { sec.replaceChildren(el("h4", { text: "Voices" }), el("div", { class: "w", text: "The voices could not be read." })); return; }
  const browser = st.fallback === "browser", t = Voices.fallbackText(st.fallback);
  const sw = el("button", { class: "nm-sw vo-sw" + (browser ? " on" : ""), "data-sw": "voice-fallback",
    title: browser ? "switch back to silence and a note" : "switch to the browser voice when a cloned voice is unavailable",
    onclick: async () => {
      const r = await api("/api/voice/settings", { fallback: browser ? "silent" : "browser" });
      toast(r.ok ? Voices.fallbackText(r.fallback).label : r.error || "unchanged", 4000);
      fillVoices(sec);
    } }, el("span", { class: "tg" }), el("b", { text: t.label }), el("small", { text: t.hint }));
  const rows = Object.entries(st.personas).map(([k, p]) => el("div", { class: "vo-row", "data-key": k, "data-state": p.state, title: p.why || `${p.name}: ${Voices.personaText(p)}` },
    el("b", { text: p.name }), el("span", { text: Voices.personaText(p) })));
  sec.replaceChildren(el("h4", { text: "Voices" }), el("div", { class: "w vo-engine", text: Voices.workerText(st.worker) }), sw, ...rows);
  setTimeout(() => { if (sec._gen === g && sec.isConnected) fillVoices(sec); }, 10000);
}

// ---------- the drawer: "Voice: …" under "▶ Hear" ----------
function voiceLine(it) {
  const p = el("p", { class: "vline", text: "Voice: reading …" });
  loadVS().then((st) => {
    const v = st?.personas?.[pkey(it.id)];
    p.textContent = !v ? "Voice: the voices could not be read"
      : v.state === "none" ? "Voice: no voice yet — a note says so on a click (Settings › Voices: the browser voice instead, if you want it)"
      : `Voice: cloned, rendered on the Z8 — ${Voices.personaText(v)}`;
  });
  return p;
}
