"use strict";
// Every control the needs specify that the shell does not do yet, drawn now as a placeholder (CFG-1251, the DEV 2026-12-03
// ~23:3x: "make the ui elements even if the functions are not yet implemented and show not yet implemented on clicks",
// "same for the plus icons in certain widget / tab headers", "all not yet done ui plaeholders"). One register: what each will
// do, its need in docs/agentic-os-user-needs.md, its backlog item where it has one; a click answers message(key) in the
// shell's toast. {name} and {state} are filled in by the caller. Pure, no DOM; loaded as a classic script (global `Nyi`) and
// required by node for tests/nyi.test.mjs.
const Nyi = (() => {
  const P = (need, task, what, label) => ({ need, task, what, label });
  const ALL = {
    // the top right, left to right (UN-086, the DEV ~21:0x and ~23:3x): moon | minimize | re-pack | × — the moon is real since
    // CFG-1259 (UN-111, Q-AFOS-NIGHT: good night in one click), so only the other three are placeholders
    minimize: { ...P("UN-086", "CFG-1212", "Minimize AFOS to an icon on the host taskbar, the desktop behind it and every agent-fleet console as a tab — native shell only"), greyed: true },
    repack: P("UN-084", "CFG-1207", "Re-pack the mosaic by your use: a preview first, applied when you confirm; Ctrl-drag still adjusts it"),
    power: { ...P("UN-086", "CFG-1213", "Shut down, restart, sleep or hibernate the PC, every agent-fleet session shut down first"), menu: true },
    "power-shutdown": P("UN-086", "CFG-1213", "Shut down the PC — every agent-fleet session shuts down first, its progress shown", "Shut down"),
    "power-restart": P("UN-086", "CFG-1213", "Restart the PC — every agent-fleet session shuts down first, its progress shown", "Restart"),
    "power-sleep": P("UN-086", "CFG-1213", "Put the PC to sleep — every agent-fleet session shuts down first, its progress shown", "Sleep"),
    "power-hibernate": P("UN-086", "CFG-1213", "Hibernate the PC — every agent-fleet session shuts down first, its progress shown", "Hibernate"),
    // the "+" right of the last chat tab (UN-090): Website… and Project session… are real since CFG-1219 (chathead-ui.js)
    "newtab-person": P("UN-076", "CFG-1219", "A chat with a person, to which AIs can be added", "Person chat"),
    "newtab-mixed": P("UN-076", "CFG-1219", "A mixed chat: people and personas together", "Mixed chat"),
    "newtab-scratchpad": P("UN-087", "CFG-1214", "A scratchpad: a text file as a live tab, edited together with the session", "Scratchpad"),
    // widget headers: Projects' bins (UN-095), People's social media (UN-096), Documents' combined tab (UN-080); People's
    // messages and by time are real since CFG-1347 (msgs-ui.js)
    "projects-work": P("UN-095", "CFG-1231", "The {name} bin: {name} on top, its sub-projects as buttons", "work"),
    "projects-bin": P("UN-095", "CFG-1231", "A new bin: a top project or a set of your own, its projects as buttons", "+"),
    "people-social": P("UN-096", "CFG-1232", "Social media integration — what it shows is yours to define", "social media"),
    // a message's side pane (CFG-1347 design §3: open in channel, add to chat, reply, prompt); "Open as a tab" is real
    "msg-channel": P("UN-077", "CFG-1347", "Open {name}'s message in its own channel — Gmail, WhatsApp, Telegram, Signal or Teams", "Open in its channel"),
    "msg-add-chat": P("UN-135", "CFG-1347", "Add {name} to a chat — people and personas join chats, not messages; the AI acts on their words only when you say so", "Add to chat"),
    "msg-reply": P("UN-135", "CFG-1352", "Reply to {name}: the AI drafts only when you ask, and Send stays your press", "Reply"),
    "msg-prompt": P("UN-074", "CFG-1347", "Tell the fleet what to do about {name}'s message", "Prompt…"),
    "docs-combined": P("UN-080", "CFG-1204", "Recent documents in a top row, labels below — the first tab, and the default", "combined"),
    // What's next › Board: the second filter, by who holds a task (UN-071)
    "board-who": P("UN-071", null, "Filter the board by who holds a task: only mine, a chosen person, or only AI", "who: everyone"),
    // Entertainment: one tab per service (UN-097); the eight-ball service, X4 and RSI are icons only
    "ent-stremio": P("UN-097", "CFG-1233", "Stremio as its own tab, with its controls", "strem"),
    "ent-8ball": P("UN-097", "CFG-1233", "The eight-ball service as its own tab", ""),
    "ent-x4": P("UN-097", "CFG-1233", "The X4 launcher as its own tab", ""),
    "ent-rsi": P("UN-097", "CFG-1233", "The RSI launcher as its own tab", ""),
    // the Ctrl map: the layout templates still to come (UN-073) and, in the mosaic, its modes (UN-084)
    "tpl-two": P("UN-073", "CFG-1205", "Two columns: the left as wide as today's, the right takes the rest", "Two columns"),
    "tpl-mural": P("UN-073", "CFG-1205", "Mural: one widget fills the desk, the others as tabs or other desktops", "Mural"),
    "tpl-focus": P("UN-073", "CFG-1205", "Focus: one big widget, a narrow strip of small ones beside it", "Focus"),
    "tpl-grid": P("UN-073", "CFG-1205", "A 2×2 grid", "2×2"),
    "tpl-wide": P("UN-073", "CFG-1205", "Wide centre: narrow | wide | narrow", "Wide centre"),
    "tpl-rows": P("UN-073", "CFG-1205", "Rows: full-width widgets stacked", "Rows"),
    "mosaic-content": P("UN-084", "CFG-1211", "Content-based mosaic: a widget's shape follows what it holds", "content"),
    "mosaic-use": P("UN-084", "CFG-1207", "Use-based mosaic: what you use grows and moves to the centre, the least used become hover panels", "use"),
    "mosaic-adaptive": P("UN-084", "CFG-1208", "Adaptive mosaic: use-based, plus slow random morphing on ultrawide screens so you move your head", "adaptive"),
    // an empty widget's picker: the widgets still to come (UN-073 unified tabs and sublayouts); Website and Home Assistant
    // are real since CFG-1230 (UN-094)
    "pick-day": P("UN-073", "CFG-1224", "Day as a widget of its own", "Day"),
    "pick-week": P("UN-073", "CFG-1224", "Week as a widget of its own", "Week"),
    "pick-tasks": P("UN-073", "CFG-1224", "Tasks as a widget of its own", "Tasks"),
    "pick-month": P("UN-073", "CFG-1204", "Month as a widget of its own", "Month"),
    "pick-board": P("UN-073", "CFG-1204", "Board as a widget of its own", "Board"),
    "pick-recent": P("UN-073", "CFG-1204", "Recent documents as a widget of its own", "Recent"),
    "pick-topics": P("UN-073", "CFG-1204", "Topics as a widget of its own", "Topics"),
    "pick-labels": P("UN-073", "CFG-1204", "Labels as a widget of its own", "Labels"),
    "pick-folders": P("UN-073", "CFG-1204", "Folders as a widget of its own", "Folders"),
    // the chat: "Working…" opens the current work step (UN-088); the mic menu (UN-042)
    "work-excerpt": P("UN-088", "CFG-1216", "The current work step as a 4:3 console excerpt, with the live console line", "⤢"),
    "voice-stream": P("UN-042", "CFG-1200", "Full voice streaming: no typing box and no Send, you just talk", "Full voice streaming"),
    "voice-spoken": P("UN-042", "CFG-1200", "Spoken replies: the persona says its answer aloud; the chat stays the written log", "Spoken"),
    // the persona team: the ▾ menu (UN-103, UN-107), the brains still to come (UN-104), a mic per persona (UN-092),
    // a persona of your own (UN-016), the character and the portrait in its pane (UN-017, UN-043)
    "persona-add": P("UN-103", "CFG-1245", "{name} joins your current active session as a subagent, until you send them away", "Add to chat"),
    "persona-clone": P("UN-107", "CFG-1252", "A new persona cloned from {name} (e.g. a second, private legal advisor)", "Clone"),
    "brain-cheap-coder": P("UN-104", "CFG-1246", "{name} as the cheap coder: the fleet's cheap-coder agent, Claude Opus 4.6", "cheap coder"),
    "brain-writer": P("UN-104", "CFG-1246", "{name} as the writer: the fleet's writer agent, Claude Opus 4.6", "writer"),
    "persona-mic": P("UN-092", "CFG-1226", "{name}'s own microphone: speak to {name} alone", ""),
    "persona-mic-devices": P("UN-092", "CFG-1226", "{name}'s own microphone and speaker", "▴"),
    "persona-new": P("UN-016", null, "A persona of your own", "+"),
    "persona-character": P("UN-017", null, "Edit {name}'s character", "Edit character…"),
    "persona-portrait": P("UN-043", "CFG-1200", "Choose {name}'s portrait from the proposals, with male, female and non-binary options", "Choose a portrait…"),
    // the side panes carry every action of their item (UN-074, CFG-1227) and the active-icon choice (UN-106, CFG-1249)
    "proj-share": P("UN-074", "CFG-1227", "Share {name} — by default GitHub write access; people you add read and write in its chat", "Share"),
    "proj-private": P("UN-074", "CFG-1227", "Make {name} private: its GitHub repo and the fleet's confidential flag", "Make private"),
    "proj-public": P("UN-074", "CFG-1227", "Make {name} public, after a leak scan of its whole history and your confirmation", "Make public"),
    "proj-fork": P("UN-074", "CFG-1227", "Fork {name} into a new fleet project with its own repo, private by default", "Fork"),
    "proj-prompt": P("UN-074", "CFG-1227", "Tell the fleet what to do with {name}", "Prompt…"),
    "person-email": P("UN-074", "CFG-1227", "Email {name}: the shell's compose step proposes attachments and topics; the mail program stays hidden", "Email"),
    "person-wa-chat": P("UN-074", "CFG-1227", "Open the WhatsApp chat with {name}", "WhatsApp chat"),
    "person-wa-call": P("UN-074", "CFG-1227", "Call {name} on WhatsApp", "WhatsApp call"),
    "person-add-project": P("UN-074", "CFG-1227", "Add {name} to a project", "Add to project"),
    "person-add-session": P("UN-076", "CFG-1227", "Add {name} to a session chat — they read and write; the AI acts on their words only when you say so", "Add to session"),
    "person-add-meeting": P("UN-074", "CFG-1227", "Add {name} to a meeting", "Add to meeting"),
    "person-prompt": P("UN-074", "CFG-1227", "Tell the fleet what to do about {name}", "Prompt…"),
    "doc-prompt": P("UN-074", "CFG-1227", "Tell the fleet what to do with {name}", "Prompt…"),
    "cal-postpone": P("UN-074", "CFG-1227", "Postpone {name}", "Postpone"),
    "cal-people": P("UN-074", "CFG-1227", "Add people to {name}", "Add people"),
    "cal-briefing": P("UN-074", "CFG-1227", "A one-page briefing for {name}: who attends, open items, projects, suggested goals", "Create briefing"),
    "cal-presentation": P("UN-074", "CFG-1227", "A presentation for {name}, made from your prompt", "Add presentation"),
    "cal-prompt": P("UN-074", "CFG-1227", "Tell the fleet what to do about {name}", "Prompt…"),
    "task-status": P("UN-074", "CFG-1227", "Move {name} to {state}", ""),
    "task-delegate": P("UN-074", "CFG-1227", "Delegate {name} to a person, a persona or a project session; it comes back when they report done", "Delegate"),
    "task-prompt": P("UN-074", "CFG-1227", "Tell the fleet what to do about {name}", "Prompt…"),
    "icon-project": P("UN-106", "CFG-1249", "Choose the animated icon {name} shows while its session runs", "Choose…"),
    "icon-person": P("UN-106", "CFG-1249", "Choose the animated icon {name} shows while in a call or chat with you", "Choose…"),
    "icon-doc": P("UN-106", "CFG-1249", "Choose the animated icon {name} shows while it is open", "Choose…"),
    // every widget's opacity (UN-081): opaque by default, empty widgets see-through
    "widget-opacity": P("UN-081", null, "{name}'s opacity — opaque by default, empty widgets see-through", "◐"),
    // the account panel (UN-115, CFG-1263: the click on the account chip): its parts still to come; "What I know about you"
    // and "Run onboarding again" moved there from Settings (CFG-1259) and are real
    "account-projects": P("UN-115", "CFG-1263", "Your preferences per project: what each project's sessions should know about how you want it done", "Per-project preferences"),
    "account-platforms": P("UN-115", "CFG-1263", "Your profiles on the platforms (LinkedIn, GitHub, …): what they say, kept in step", "Platform profiles"),
    "account-documents": P("UN-115", "CFG-1263", "Your profile documents (tests, CV, certificates, …) in one place, for the fleet to use when you say so", "Profile documents"),
    "account-vault": P("UN-115", "CFG-1263", "Your side of the vault: what is stored, unlocking it, never a value on screen", "Your vault"),
    "account-tokens": P("UN-115", "CFG-1263", "Accounts and their tokens: which are linked, when they expire, refreshing them", "Accounts and tokens"),
    // Settings › Audit log (UN-118): today the old "Now:" line; the log itself, per desktop, is CFG-1272
    "audit-full": P("UN-118", "CFG-1272", "The full audit log: what changed where and when, per desktop", "Full audit log"),
  };
  const TOP_RIGHT = ["moon", "minimize", "repack", "power"];
  const GROUPS = {
    power: ["power-shutdown", "power-restart", "power-sleep", "power-hibernate"],
    newTab: ["newtab-person", "newtab-mixed", "newtab-scratchpad"],
    templates: ["tpl-two", "tpl-mural", "tpl-focus", "tpl-grid", "tpl-wide", "tpl-rows"],
    mosaicModes: ["mosaic-content", "mosaic-use", "mosaic-adaptive"],
    picker: ["pick-day", "pick-week", "pick-tasks", "pick-month", "pick-board", "pick-recent", "pick-topics", "pick-labels", "pick-folders"],
    entertainment: ["ent-stremio", "ent-8ball", "ent-x4", "ent-rsi"],
    people: ["people-social"],
    message: ["msg-channel", "msg-add-chat", "msg-reply", "msg-prompt"],
    project: ["proj-share", "proj-private", "proj-public", "proj-fork", "proj-prompt"],
    person: ["person-email", "person-wa-chat", "person-wa-call", "person-add-project", "person-add-session", "person-add-meeting", "person-prompt"],
    doc: ["doc-prompt"],
    cal: ["cal-postpone", "cal-people", "cal-briefing", "cal-presentation", "cal-prompt"],
    task: ["task-delegate", "task-prompt"],
    account: ["account-projects", "account-platforms", "account-documents", "account-vault", "account-tokens"],
  };
  const fill = (s, vars) => s.replace(/\{(\w+)\}/g, (m, k) => (vars && vars[k] != null ? String(vars[k]) : k === "name" ? "this" : m));
  const what = (key, vars) => (ALL[key] ? fill(ALL[key].what, vars) : "This");
  const label = (key) => (ALL[key] ? ALL[key].label ?? "" : "");
  function message(key, vars) {
    const p = ALL[key];
    if (!p) return "This is not yet implemented";
    return `${what(key, vars)} — not yet implemented (${p.need}${p.task ? " · " + p.task : ""})`;
  }
  return { ALL, TOP_RIGHT, GROUPS, message, what, label };
})();
if (typeof module !== "undefined") module.exports = Nyi;
