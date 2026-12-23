"use strict";
// CFG-1717 (the user 2026-12-23: "the afos console is missing a "thinking or Whatchamaliting" blinker / progress indicator and
// the chat a "working or thinking" blinking dots" … "do the working / thinking indicator."): the pure half. Whether a tab's
// session runs a turn now — its chat's last line shows animated dots, its console a blinking "working…" (busy-ui.js) — and
// the word they carry. A question waiting for him is never work; a live fleet-state entry (every 5 s, aos/pstate.py's state)
// wins over the view's own record (its state, else its status busy / shell); nothing is shown for a session that is not live
// or is confidential (its status line already says it). A persona's own chat works while her answer is pending, unless her
// engine's own word is shown instead (waiting for the GPU, loading). No DOM; a classic script (global `Busy`), required by
// node for tests/busy.test.mjs.
const Busy = (() => {
  function on({ fs = null, view = null, persona = false } = {}) {
    if (!view) return false;
    if (persona) return !!view.pending && !(view.status && view.status.state !== "ready" && view.status.detail);
    if (!view.live || view.confidential || view.dialog) return false;
    if (fs && fs.live) return fs.state === "working";
    const lv = view.live;
    return lv.state ? lv.state === "working" : ["busy", "shell"].includes(lv.status);
  }
  const word = (persona) => (persona ? "thinking" : "working");
  // The console's line (the user 2026-12-23 17:5x: "on console side i had hoped for something more mirroring what the console
  // does … a specific invented claude word like Whatchamalliting … one indented line and some ascii animation"; "it must reflect
  // the original consoles state accurately and recognizably"; "we need an idle inicator … an empty line in the console with a
  // idling animation glyph"): "working" while the session runs a turn, "idle" while it waits for him, nothing at a question (the
  // question is what he sees), an error, the GPU queue, a restart, or a session not live / confidential.
  function line({ fs = null, view = null } = {}) {
    if (!view || !view.live || view.confidential || view.dialog) return null;
    if (on({ fs, view })) return "working";
    const st = fs && fs.live ? fs.state : view.live.state || (["busy", "shell"].includes(view.live.status) ? "working" : "idle");
    return st === "idle" ? "idle" : null;
  }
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
  // the turn: his last line in the view (a console entry `kind: user`, a chat entry `role: user`) — its id, its start (ms)
  function turn(messages) {
    const m = [...(messages || [])].reverse().find((x) => x && (x.kind === "user" || x.role === "user"));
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
  return { on, word, line, FRAMES, FRAME_MS, VERBS, verb, turn, since, fmt };
})();
if (typeof module !== "undefined") module.exports = Busy;
