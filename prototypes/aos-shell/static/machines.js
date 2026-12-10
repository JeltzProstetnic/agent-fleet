"use strict";
// Sessions from several machines (CFG-1321, UN-129 — the DEV: "the afos must be able to show sessions from multiple machines, when
// during the transition sessions run here on the wsl machine and other sessions on the z8 simultaneously"): the pure half.
// GET /api/fleet-state carries `machines` ({multi, this, start_default, list: [{id, label, up, since}]}), every session's
// `machine` and `reachable`, and the live counts across machines; a session on another machine is keyed `project@machine`
// (the same project here and there is two tabs, Q-1321-2). Here: the project behind a key, the machine chip for every
// session tab (Q-1321-1: on EVERY session, one look per machine — a stable hue from the id), the grey case (Q-1321-3: its
// machine has not answered, input off until it does), the read-only reasons, the Start it ▾ targets (Q-1321-6) and the
// 3–5 warning counted over both machines (Q-1321-10). No DOM; loaded as a classic script (global `Machines`) and required
// by node for tests/machines.test.mjs.
const Machines = (() => {
  const project = (key) => { const i = (key || "").lastIndexOf("@"); return i < 0 ? key : key.slice(0, i); };
  const row = (id, fs) => (fs?.machines?.list || []).find((m) => m.id === id) || null;
  const label = (id, fs) => row(id, fs)?.label || (id ? String(id).toUpperCase() : "");
  // which machine a tab's session runs on: the fleet state's word, else the key's suffix, else this machine
  const machineOf = (key, fs) => fs?.sessions?.[key]?.machine || (String(key || "").includes("@") ? key.slice(key.lastIndexOf("@") + 1) : fs?.machines?.this || null);
  const hue = (id) => { let h = 7; for (const c of String(id || "")) h = (h * 31 + c.charCodeAt(0)) % 360; return h; };   // one colour per machine, the same everywhere
  const chip = (key, fs) => { if (!fs?.machines?.multi) return null; const id = machineOf(key, fs); return id ? { id, label: label(id, fs), hue: hue(id) } : null; };
  // the machine of that tab has not answered: its row (label, since), else null
  const down = (key, fs) => { if (!fs?.machines?.multi) return null; const r = row(machineOf(key, fs), fs); return r && r.up === false ? r : null; };
  const clock = (epoch) => { const d = new Date(epoch * 1000); return `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`; };
  const sinceText = (r) => `${r.label} has not answered${r.since ? ` since ${clock(r.since)}` : ""}`;
  // why a session's input is off, for the box and a line in its log; null when he can type
  const readonly = (v, fs) => {
    if (!v || !v.live) return null;
    const who = v.machine_label || label(v.machine, fs);
    if (v.readonly === "unreachable" || v.reachable === false) {   // since when: the view's own word, else the fleet state's row
      const r = row(v.machine, fs);
      return `${sinceText({ label: who, since: v.since || (r && r.up === false ? r.since : null) })} — input off until it does`;
    }
    if (v.readonly === "outside-tmux") return `${project(v.key || v.project)} runs outside tmux on ${who} — read-only here, type in its terminal`;
    return null;
  };
  const where = (key, fs) => fs?.machines?.multi ? ` on ${label(machineOf(key, fs), fs)}` : "";
  // Start it: the default machine (a tab of another machine starts there; else the config's default) and the others for the ▾
  const startTargets = (key, fs) => {
    if (!fs?.machines?.multi) return null;
    const mid = machineOf(key, fs), def = mid && mid !== fs.machines.this ? mid : (fs.machines.start_default || fs.machines.this);
    return { def, label: label(def, fs), others: (fs.machines.list || []).filter((m) => m.id !== def).map((m) => ({ id: m.id, label: m.label, up: m.up })) };
  };
  // CFG-1326 / Q-1321-10: more than `limit` sessions at once, counted over every machine
  const warn = (fs, limit = 5) => {
    const n = fs?.live_total || 0;
    if (n <= limit) return null;
    const parts = Object.entries(fs.live_by_machine || {}).map(([id, c]) => `${c} on ${label(id, fs)}`);
    return `${n} sessions run at once${parts.length > 1 ? ` (${parts.join(", ")})` : ""} — more than ${limit} is a lot of context switching and token burn`;
  };
  return { project, row, label, machineOf, hue, chip, down, sinceText, readonly, where, startTargets, warn };
})();
if (typeof module !== "undefined") module.exports = Machines;
