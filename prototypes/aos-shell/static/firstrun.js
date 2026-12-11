"use strict";
// The first run of AFOS (CFG-1327 S2, UN-091 — the DEV: "when a user first installs the agent fleet desktop, he starts with only
// the chat and the technical parts of the agent fleet onboarding, if this hasnt been done already. including the dont panic text
// art in ANY case"). The pure half: whether the page is in the first run, whether it must ask the server again, what each
// step's card says and offers, which proposed widgets were unticked, and when the step moved. No DOM; loaded as a classic
// script (global `FirstRun`) and required by node for tests/firstrun.test.mjs. The DOM half is firstrun-ui.js; the steps
// themselves are the server's (aos/firstrun.py: coordinator → technical → read → desk).
const FirstRun = (() => {
  const POLL_MS = 4000;   // while it waits for the Coordinator's session or the fleet's setup: as often as a chat tab is read
  const on = (s) => !!(s && s.first_run && s.firstrun && s.firstrun.active);
  const waits = (v) => !!(v && v.active && (v.step === "coordinator" || v.step === "technical"));
  // the page draws the whole state again when the step, the session or the setup moved — the 60-s reload is too slow for
  // "Start the Coordinator"
  const sig = (v) => (v && v.active ? [v.step, !!v.live, v.technical].join("|") : "off");
  const moved = (a, b) => sig(a) !== sig(b);
  const dots = (steps) => (Array.isArray(steps) ? steps.map((s) => s.state) : []);
  const ADVICE = "My advice: change the desk little by little alongside real work, so it is carved by use, not by dreams. " +
    "Keep the free-form wishes for later — background, colours, dark or light — and for what your Companion should do for " +
    "you (eat in time, go to bed in time); it steps in by itself when things get rough.";
  // Q-1327-12: one desktop by default, separate desktops proposed when contexts mix
  const DESKTOPS = "One desktop to start with. When work and private things start to mix, separate desktops keep them apart — " +
    "the chips at the bottom left, or just say so in the chat.";
  // CFG-1444: how to load AFOS's two browser extensions — optional, part of the desk step (websites docked over the chat, the
  // fleet's form filling); in Chrome, or in Edge where a corporate device's policy removed Chrome. RELEASE-NOTES.md says the same
  const EXTENSIONS = {
    title: "Optional: websites inside AFOS — two browser extensions, in Chrome or Edge",
    steps: [
      "Copy the folders afos-hands and afos-frames from prototypes/aos-shell/extension in your fleet repository to a folder " +
        "your browser can read — on WSL a Windows folder, e.g. C:\\AFOS\\afos-hands and C:\\AFOS\\afos-frames.",
      "Open chrome://extensions in Chrome or edge://extensions in Edge and switch on Developer mode.",
      "Load unpacked, and pick each of the two folders.",
      "afos-hands only: open its options, paste the one line of the pairing token file and save — tools/hands.py pair " +
        "says where that file is. afos-frames needs nothing more.",
    ],
  };
  const up = (s) => s.charAt(0).toUpperCase() + s.slice(1);   // "your Coordinator" opening a sentence
  function card(v, name) {
    const who = name && name !== "Coordinator" ? name : "your Coordinator";   // a name the user gave it, else the role
    switch (v && v.step) {
      case "coordinator":
        return { title: "Your Coordinator is not running yet",
          lead: `Everything starts in this chat: ${who} sets up the fleet with you, then helps with the real work. ` +
            "Start the Coordinator and its session opens here.",
          actions: [{ id: "start", label: "Start the Coordinator", kind: "solid" },
            { id: "skip", label: "Continue without it", kind: "ghost" }] };
      case "technical":
        return { title: "Setting up the fleet — in the chat below",
          lead: v.live ? `${up(who)} asks who you are, how you work and what you are working on. Answer in the chat below; ` +
              "this moves on by itself once the setup is done."
            : `The setup runs in ${who}'s chat, and its session is not running. Start it in the chat below.`,
          actions: [{ id: "skip", label: "Skip for now", kind: "ghost" }] };
      case "read":
        return { title: "What may I read to know you better?",
          lead: v.sources && v.sources.length ? "The more I know, the less you have to explain. Each source is your call, and " +
              "you can change it any time in your account, under What I know about you."
            : "Nothing to read on this machine yet. Sources show up here, and in your account under What I know about you, " +
              "as you add them.",
          actions: [{ id: "read", label: "Next: your desk", kind: "solid" }] };
      case "desk":
        return { title: "Your desk — and what comes first",
          lead: "This is what the full desk will hold. Untick what you do not want; anything comes back when you say so in the chat.",
          advice: ADVICE, desktops: DESKTOPS, extensions: EXTENSIONS,
          actions: [{ id: "desk", label: "Start: the full desk", kind: "solid" }] };
      default:
        return { title: "", lead: "", actions: [] };
    }
  }
  // the proposal's widgets left unticked; only its own keys, so nothing else (the chat) is ever hidden from here
  const hideList = (desk, ticked) => (desk || []).map((w) => w.key).filter((k) => !ticked.has(k));
  return { POLL_MS, on, waits, moved, dots, card, hideList, ADVICE, DESKTOPS };
})();
if (typeof module !== "undefined") module.exports = FirstRun;
