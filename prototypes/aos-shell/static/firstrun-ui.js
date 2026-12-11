"use strict";
// The first run of AFOS (CFG-1327 S2, UN-091) — the DOM half of firstrun.js. While the server says the first run is on
// (S.firstrun.active, aos/firstrun.py), render() draws renderFirstRun instead of the desk: the chat widget alone in the centre
// column with the first run's card above it — the DON'T PANIC art (afleet.sh's, in every case), one dot per step, the step's
// words and buttons — and <html> carries the class `firstrun` (style.css: no taskbar, the column centred). The steps:
//   coordinator  "Start the Coordinator": POST /api/firstrun {op: "start"} — the chat's own start (fleet-session.sh start
//                <config project>), after the minimal registry a fresh template lacks; or go on without it
//   technical    the fleet's own setup runs in the chat below; it moves on by itself, or "Skip for now"
//   read         the sources on this machine, Allow / Not now each (POST /api/permission); Next → {op: "read"}
//   desk         the proposal's widgets, ticked (FR.ticked outlives the redraws a priority's answer causes), the priorities as
//                What's next cards (nextCard), the advice; Start → {op: "desk", hide: the unticked} → the full desk
// While it waits for the session or the setup (FirstRun.waits) it asks GET /api/firstrun every 4 s and loads the whole state
// when the step moved. Uses app.js's $, el, api, load, toast, area, colEl, COLKEYS, coordName, nextCard and S at call time
// only (app.js loads last).
const FR = { timer: null, ticked: null, last: null, busy: false };
function renderFirstRun() {   // the chat widget alone in the centre column, the card above it; the side columns and the mosaic empty
  const v = S.firstrun;
  document.documentElement.classList.add("firstrun");
  $("#mosaic").hidden = true; $("#mosaic").replaceChildren(); $("#hovers").replaceChildren();
  $("#desk").classList.remove("wsized");
  const c = colEl("center");
  c.style.order = ""; c.style.flex = "";
  c.append(firstRunCard(v), area("chat"));
  COLKEYS.forEach((k) => { colEl(k).hidden = k !== "center"; });
  FR.last = v;
  firstRunTicks(FirstRun.waits(v));
}
function firstRunOff() {   // the first run is over (or was never on): the desk's own layout, no poll, the proposal forgotten
  firstRunTicks(false);
  FR.ticked = null;
  document.documentElement.classList.remove("firstrun");
}
function firstRunTicks(on) {
  if (on && !FR.timer) FR.timer = Quiet.every(FirstRun.POLL_MS, firstRunPoll);
  else if (!on && FR.timer) { FR.timer.stop(); FR.timer = null; }
}
async function firstRunPoll() {
  if (FR.busy) return;
  FR.busy = true;
  try {
    const v = await (await fetch("/api/firstrun")).json();
    if (FirstRun.moved(FR.last, v)) await load();
  } catch { /* the next poll asks again */ } finally { FR.busy = false; }
}
async function frOp(body) {
  const r = await api("/api/firstrun", body);
  if (r.ok === false) { toast(r.error || "That did not work", 5000); return; }
  await load();
}
async function frStart() {   // the chat's own start (fleet-session.sh start <the config project>), after the minimal registry
  const r = await api("/api/firstrun", { op: "start" });   // a fresh template lacks (server.py first_registry)
  if (r.ok === false) { toast(r.error || `${coordName()} could not be started — go on without it, or start it in a terminal`, 6000); return; }
  toast(`Starting ${coordName()} — its chat opens here`);
  if (r.step !== "coordinator") await load(); else firstRunTicks(true);   // it may take a moment to show up as running
}
async function frPermit(source, state) { await api("/api/permission", { source, state }); await load(); }
function firstRunCard(v) {
  const c = FirstRun.card(v, coordName());
  const act = { start: frStart, skip: () => frOp({ op: "skip", step: v.step }), read: () => frOp({ op: "read" }),
    desk: () => frOp({ op: "desk", hide: FirstRun.hideList(v.desk, FR.ticked || new Set((v.desk || []).map((w) => w.key))) }) };
  return el("section", { id: "firstrun", class: "firstrun", "data-step": v.step },
    el("pre", { class: "dontpanic", "aria-label": "Don't panic", text: v.art || "" }),
    el("div", { class: "fr-body" },
      el("div", { class: "fr-dots" }, (v.steps || []).map((s) => el("i", { "data-state": s.state, title: `${s.title} — ${s.state}` }))),
      el("h1", { text: c.title }), el("p", { class: "lead", text: c.lead }),
      v.step === "read" ? frSources(v) : null,
      v.step === "desk" ? frDesk(v, c) : null,
      el("div", { class: "fr-actions" }, c.actions.map((a) => el("button", { class: a.kind, "data-act": a.id, text: a.label, onclick: act[a.id] })))));
}
function frSources(v) {   // what may I read: only what the server found on this machine (aos/firstrun.py read_sources)
  if (!v.sources?.length) return null;
  return el("div", { class: "fr-src" },
    el("div", { class: "trust" }, el("div", {}, el("b", { text: "Persisted" }), "Only in files on this machine and your private backup. Never in someone's cloud."),
      el("div", {}, el("b", { text: "Processed" }), "Read by the fleet's model only when you ask. Today that is Claude; the fleet can swap it for another provider or a local model.")),
    v.sources.map((s) => el("div", { class: "src-row", "data-src": s.id, "data-state": s.state },
      el("div", { class: "grow" }, el("b", { text: s.label }), el("span", { class: "state " + s.state, text: " " + s.state + " " }),
        el("div", { class: "w", text: s.id === "probes" ? s.why : `${s.why} — ${s.path}` }),
        s.summary ? el("div", { class: "hd2", text: "What I'd take from it: " + s.summary.headings.slice(0, 8).join(" · ") + (s.summary.headings.length > 8 ? " …" : "") }) : null),
      el("div", { class: "row" }, el("button", { class: "soft", text: "Allow", onclick: () => frPermit(s.id, "granted") }),
        el("button", { class: "ghost", text: "Not now", onclick: () => frPermit(s.id, "declined") })))));
}
function frDesk(v, c) {   // the desk proposal, the priorities, the advice (UN-091: "carved by use, not by dreams")
  if (!FR.ticked) FR.ticked = new Set((v.desk || []).filter((w) => w.on).map((w) => w.key));
  const prio = (S.next || []).slice(0, 5);
  return [el("div", { class: "fr-desk" }, el("h3", { text: "The desk" }),
    (v.desk || []).map((w) => el("label", { class: "fr-w" },
      el("input", { type: "checkbox", value: w.key, checked: FR.ticked.has(w.key),
        onchange: (e) => { if (e.target.checked) FR.ticked.add(w.key); else FR.ticked.delete(w.key); } }),
      el("b", { text: w.label }), el("span", { class: "w", text: w.note }))),
    el("p", { class: "w", text: c.desktops })),
  el("div", { class: "fr-prio" }, el("h3", { text: "What comes first" }),
    prio.length ? el("div", { class: "nextlist" }, prio.map(nextCard))
      : el("p", { class: "w", text: "Nothing open yet. What your projects leave open shows up here, and you say what is really next." })),
  el("p", { class: "fr-advice", text: c.advice }),
  // CFG-1444: the browser extensions, optional — nothing to tick, the desk step goes on without them
  c.extensions ? el("div", { class: "fr-ext" }, el("h3", { text: c.extensions.title }),
    el("ol", { class: "w" }, c.extensions.steps.map((s) => el("li", { text: s })))) : null];
}
