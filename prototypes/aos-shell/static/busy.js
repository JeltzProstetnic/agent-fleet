"use strict";
// CFG-1717 (the user 2026-12-23: "the afos console is missing a "thinking or Whatchamaliting" blinker / progress indicator and
// the chat a "working or thinking" blinking dots" … "do the working / thinking indicator."): the pure half. Whether a tab's
// session runs a turn now — its chat's last line shows animated dots, its console a blinking "working…" (busy-ui.js) — and
// the word they carry. A question waiting for him is never work; a live fleet-state entry (every 5 s, aos/pstate.py's state)
// wins over the view's own record (its state, else its status busy); nothing is shown for a session that is not live
// or is confidential (its status line already says it). A persona's own chat works while her answer is pending, unless her
// engine's own word is shown instead (waiting for the GPU, loading). No DOM; a classic script (global `Busy`), required by
// node for tests/busy.test.mjs.
// CFG-1736: the record's status "shell" means the turn is over and only a background shell, Monitor or agent still runs —
// Claude Code shows its idle prompt then ("· 1 shell still running") and takes his next line, so it is idle here too.
const Busy = (() => {
  const WORKS = (status) => status === "busy";   // also the send queue's "session busy" (app.js)
  function on({ fs = null, view = null, persona = false } = {}) {
    if (!view) return false;
    if (persona) return !!view.pending && !(view.status && view.status.state !== "ready" && view.status.detail);
    if (!view.live || view.confidential || view.dialog) return false;
    if (fs && fs.live) return fs.state === "working";
    const lv = view.live;
    return lv.state ? lv.state === "working" : WORKS(lv.status);
  }
  const word = (persona) => (persona ? "thinking" : "working");
  // The console's line (the user 2026-12-23 17:5x: "on console side i had hoped for something more mirroring what the console
  // does … a specific invented claude word like Whatchamalliting … one indented line and some ascii animation"; "it must reflect
  // the original consoles state accurately and recognizably"; "we need an idle inicator … an empty line in the console with a
  // idling animation glyph"): "working" while the session runs a turn, "idle" while it waits for him, nothing at a question (the
  // question is what he sees), an error, the GPU queue, a restart, or a session not live / confidential.
  function line({ fs = null, view = null } = {}) {
    if (!view || !view.live || view.confidential || view.dialog) return null;
    const w = wait({ fs, view });
    if (on({ fs, view })) return w && w.kind === "agents" ? "agents" : "working";   // CFG-1775: a turn held for background agents — its own line
    const st = fs && fs.live ? fs.state : view.live.state || (WORKS(view.live.status) ? "working" : "idle");
    if (st !== "idle") return null;
    return w && w.kind === "workflow" ? "workflow" : "idle";   // CFG-1756: a workflow wait is not idling
  }
  // CFG-1756 (the user 2026-12-24 19:1x: "in the real console this is recognizable, in afos console mode it looks too similar to
  // idling"): a session that only waits on a Workflow (status "shell", state idle — CFG-1752) carries the server's `wait`
  // ({kind: "workflow", name, phase, phases, runtime, label}, from its screen's progress row). The fleet state (every 5 s) wins
  // over the view's own read. A line he sends now is typed in and Claude Code takes it as when idle — the hint says so.
  // CFG-1775: a session whose turn Claude Code holds for its background agents ("✻ Waiting for N background agents to finish";
  // status "busy", state working) carries {kind: "agents", count, since, launched, oldest, label}: the same line in place of the
  // working verb; a line he sends waits in the session's outbox until they end — its hint says that.
  const WAITS = {
    workflow: { label: "waiting on a workflow", hint: "it reads your line now; the workflow keeps running",
                title: "a line you send is typed in and Claude Code takes it as when idle" },
    agents: { label: "waiting for background agents", hint: "your line waits in its outbox until they finish",
              title: "Claude Code holds the turn until its background agents end; a line you send waits in the session's outbox and its hooks deliver it when it goes on (CFG-1775)" },
  };
  const isWait = (w) => !!w && typeof w === "object" && Object.prototype.hasOwnProperty.call(WAITS, w.kind);
  function wait({ fs = null, view = null } = {}) {
    const w = fs && fs.live ? fs.wait : view && view.live ? view.live.wait : null;
    return isWait(w) ? w : null;
  }
  const waitLabel = (w) => (isWait(w) ? String(w.label || WAITS[w.kind].label) : "");
  const waitHint = (w) => (isWait(w) ? WAITS[w.kind].hint : "");
  const waitTitle = (w) => (isWait(w) ? WAITS[w.kind].title : "");
  const WAIT_HINT = WAITS.workflow.hint;   // the workflow's, as before
  const dot = (d, w) => (d === "idle" && isWait(w) && w.kind === "workflow" ? "workflow" : d);   // a tab's dot: the workflow's own ring, never the idle blink; an agents wait keeps the busy pulse
  // CFG-1768 (the user 2026-12-25: "afos commands must be on same level as direct console commands"): Claude Code's auto-mode
  // classifier refused a call during the turn — the console shows `bash blocked by auto mode · /permissions · Auto mode: [<reason>]`
  // right above its input box while the spinner runs. The server reads it off the busy session's screen (`deny`, a real 2.1.348
  // capture: setup/tests/fixtures/cfg1768/autodeny-turn.txt); the page shows the same row under the working indicator. Only while
  // the session works (a refusal read off a finished turn is stale; a question is what he sees), the fleet state first.
  const isDeny = (d) => !!d && typeof d === "object" && d.kind === "autodeny";
  function deny({ fs = null, view = null } = {}) {
    if (!on({ fs, view })) return null;
    const d = fs && fs.live ? fs.deny : view && view.live ? view.live.deny : null;
    return isDeny(d) ? d : null;
  }
  const denyLabel = (d) => (isDeny(d) ? String(d.label || d.line || `${d.tool || "a tool"} blocked by auto mode · /permissions · Auto mode: [${d.reason || "no reason shown"}]`) : "");
  // Read from Claude Code 2.1.280 itself (@anthropic-ai/claude-code-linux-x64@2.1.280, its `claude` binary's bundled source,
  // 2026-12-23): the spinner frames `ut=["·","✢","*","✶","✻","✽"]` played forward and back (`Cr=[...ut,...ut.toReversed()]`, the
  // set for every TERM but xterm-ghostty), one frame per 120 ms (`Di(120)` … `h[Math.floor(o/120)%h.length]`); the verbs its
  // spinner picks from (`var v=["Accomplishing", …, "Zigzagging"]`, 187); its elapsed format (`${o}m ${s}s`, `${s}s`, `${n}h …`).
  const FRAMES = ["·", "✢", "*", "✶", "✻", "✽", "✽", "✻", "✶", "*", "✢", "·"], FRAME_MS = 120;
  const VERBS = ["Accomplishing","Actioning","Actualizing","Architecting","Baking","Beaming","Beboppin'","Befuddling","Billowing","Blanching","Bloviating","Boogieing","Boondoggling","Booping","Bootstrapping","Brewing","Bunning","Burrowing","Calculating","Canoodling","Caramelizing","Cascading","Catapulting","Cerebrating","Channeling","Choreographing","Churning","Clauding","Coalescing","Cogitating","Combobulating","Composing","Computing","Concocting","Considering","Contemplating","Cooking","Crafting","Creating","Crunching","Crystallizing","Cultivating","Deciphering","Deliberating","Determining","Dilly-dallying","Discombobulating","Doing","Doodling","Drizzling","Ebbing","Effecting","Elucidating","Embellishing","Enchanting","Envisioning","Fermenting","Fiddle-faddling","Finagling","Flambéing","Flibbertigibbeting","Flowing","Flummoxing","Fluttering","Forging","Forming","Frolicking","Frosting","Gallivanting","Galloping","Garnishing","Generating","Gesticulating","Germinating","Gitifying","Grooving","Gusting","Harmonizing","Hashing","Hatching","Herding","Honking","Hullaballooing","Hyperspacing","Ideating","Imagining","Improvising","Incubating","Inferring","Infusing","Ionizing","Jitterbugging","Julienning","Kerfuffling","Kneading","Leavening","Levitating","Lollygagging","Manifesting","Marinating","Meandering","Metamorphosing","Misting","Moonwalking","Moseying","Mulling","Mustering","Musing","Nebulizing","Nesting","Newspapering","Noodling","Nucleating","Orbiting","Orchestrating","Osmosing","Perambulating","Percolating","Perusing","Philosophizing","Photosynthesizing","Pollinating","Pondering","Pontificating","Pouncing","Precipitating","Prestidigitating","Processing","Proofing","Propagating","Puttering","Puzzling","Quantumizing","Razzle-dazzling","Razzmatazzing","Recombobulating","Reticulating","Roosting","Ruminating","Sautéing","Scampering","Schlepping","Scurrying","Seasoning","Shenaniganing","Shimmying","Simmering","Skedaddling","Sketching","Slithering","Smooshing","Sock-hopping","Spelunking","Spinning","Sprouting","Stewing","Sublimating","Swirling","Swooping","Symbioting","Synthesizing","Tempering","Thinking","Thundering","Tinkering","Tomfoolering","Topsy-turvying","Transfiguring","Transmogrifying","Transmuting","Twisting","Undulating","Unfurling","Unraveling","Vibing","Waddling","Wandering","Warping","Whatchamacalliting","Whirlpooling","Whirring","Whisking","Wibbling","Working","Wrangling","Zesting","Zigzagging"];
  // one verb per turn — Claude Code draws a random one per turn; here the turn's id picks it, so every poll and page agrees
  function verb(seed) {
    let h = 2166136261;
    for (const c of String(seed ?? "")) h = Math.imul(h ^ c.codePointAt(0), 16777619) >>> 0;
    return VERBS[h % VERBS.length];
  }
  // the turn: the last line that began one — his (a console entry `kind: user`, a chat entry `role: user`, a queued prompt
  // included) or, CFG-1736, the harness's turn that wakes an idle session: a background task's notification (console `event`,
  // `notice` "background task"), another session's message, an agent's report. A hook's or the system's note and a command's
  // output do not start a turn. Its id, its start (ms)
  const STARTS = (x) => x && (x.kind === "user" || x.role === "user" || x.kind === "event" ||
    (x.kind === "notice" && (x.label === "background task" || x.label === "agent report" || String(x.label || "").startsWith("message from"))));
  function turn(messages) {
    const m = [...(messages || [])].reverse().find(STARTS);
    if (!m) return null;
    const t = Date.parse(m.ts);
    return { id: m.id ?? m.ts ?? null, start: Number.isFinite(t) ? t : null };
  }
  const since = (start, now) => (start == null ? null : Math.max(0, Math.round((now - start) / 1000)));
  function fmt(sec) {
    const s = Math.max(0, Math.round(sec)), h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), r = s % 60;
    if (h) return `${h}h ${m}m ${r}s`;
    if (m) return r ? `${m}m ${r}s` : `${m}m`;
    return `${r}s`;
  }
  return { on, works: WORKS, word, line, wait, waitLabel, waitHint, waitTitle, WAIT_HINT, dot, deny, denyLabel, FRAMES, FRAME_MS, VERBS, verb, turn, since, fmt };
})();
if (typeof module !== "undefined") module.exports = Busy;
