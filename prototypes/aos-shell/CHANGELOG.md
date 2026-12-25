# AFOS changelog

## alpha 0.1 — unreleased (tagged `afos-alpha-0.1` after slices S1–S3, Q-1327-7)

### S1 — the core, end to end (CFG-1327)
- AFOS ships in the public agent-fleet template as one bundle (`prototypes/aos-shell/`), with its own leak words and a
  binary allowlist in `template-push`, so the template never gets half of it.
- The team is five renamable roles — Coordinator, Companion, Designer, Coder, Legal advisor (Q-1327-1, Q-1327-2); their
  keys are the roles (`persona:coordinator`, `persona:companion`, …).
- An installation may carry an owner overlay (`owner/`, never in the template): its own team members, default names,
  desk presets, voices and paths; the public core runs on neutral defaults without it (Q-1327-13, Q-1327-17).
- The installer asks whether to install AFOS — default no, no autostart (Q-1327-9) — and the `afos` command starts, stops,
  opens and reports it.
- The header and the page title say "AFOS alpha 0.1".
- Infrastructure probes your `~/.ssh/config` machines only after you allowed it (Q-1327-16).
- Home Assistant's website preset shows once its address is set; the default search is google.com (Q-1327-17).
- The mic's always-listening mode is "Listen mode": speech that starts with a team member's name is typed and sent.

### S2 — the first run (UN-091, Q-1327-6)
- Without `state/onboarded` AFOS shows the chat only, with a card above it and the DON'T PANIC art (`afleet.sh`'s own) in
  every case; no taskbar, no other widget. The five onboarding cards over the desk no longer open by themselves.
- Step 1: the Coordinator is not running → "Start the Coordinator" (`fleet-session.sh start <config project>`), or go on
  without it. Once seen running, the step stays done. A fresh install has no `registry.md` until `af` runs, so the start
  first writes the same minimal registry `af` would (the config project only); an existing registry is never touched.
- The `afos` command runs as typed: `setup/scripts/afos.sh` is executable (the install's symlink pointed at a file without
  the exec bit — found by the AFOS E2E).
- Step 2: the fleet's technical onboarding runs in that chat while `<fleet>/.setup-pending` is there (the Coordinator's
  first-run refinement deletes it); it moves on by itself, or "Skip for now". Without the marker it is skipped.
- Step 3: "What may I read" offers only the sources that exist on this machine, plus your `~/.ssh/config` machines for the
  Infrastructure probes (Q-1327-16) — Allow or Not now each.
- Step 4: a desk proposal (every widget ticked, Q-1327-17), what comes first (the What's next items), the advice to carve the
  desk by use, one desktop to start with (Q-1327-12); Start hides what was unticked and opens the full desk.
- `GET /api/firstrun`, `POST /api/firstrun` (`start`, `skip`, `read`, `desk`, `restart`); "Run onboarding again" restarts it.

### CFG-1503 — the question card is bound to the session's hook slot (2026-12-13, after the AFOS question lockout)
- The answerable card is the question the session's hook HOLDS for AFOS (`kind: ask`, `held: true`); its answers, Decline and
  "Chat about this" go into the hook's slot as data, and nowhere else. A question no live hook holds — Claude Code's own picker
  in the session's console, from the transcript or read off the screen — shows read-only as `kind: ask-console` ("<project>
  asks in its console") and every answer for it is refused (`why: console`); the keystroke driver is never run for a question
  (it stays for permission dialogs). In the lockout the card had fallen back to typing into a console that drew no picker and
  refused every answer and the Decline.
- A chat line whose text is exactly an option answers a HELD one-question round only; otherwise it is held like any line.
- CFG-1504: a chat line starting with "!" (Claude Code's bash mode) arrives as text — every leading "!" is stripped (the owner, Q-1503-B6); a line of nothing but "!" is not sent.

### CFG-1511 — the ask slot over the machines hop (2026-12-16; the owner, Q-1503-B5)
- A question asked by a session on ANOTHER machine is held by its own hook and answered from here as data, never by typing.
  The AFOS page's polls beat that machine's heartbeat through the forced-command hop (`ask.beat`, at most every 30 s per
  machine; the pagehide beacon forwards as `ask.gone`), so `afd-ask.sh` there holds the question exactly as it does here.
- The snapshot carries the held question as the card (`kind: ask`, `held: true`, `sid`); the card's answers, Decline and "Chat
  about this" go as `ask.answer {sid, id, answers | decline | chat}` into that slot (`tools/askslot_cli.py` there: the same
  `AskSlots.answer` checks as the local card's). A question no hook holds there — the transcript's open round, or a picker read
  off its screen — is read-only here (`ask-console`, "<project> asks in its console (<machine>)") and every answer is refused
  (`why: console`); the keystroke driver is never run for a question on another machine either. Permission dialogs there keep
  the driver's `answer-dialog`.
- New verbs of `afos-remote.sh`: `ask.beat`, `ask.gone`, `ask.answer` — ids are plain tokens (a traversing or hidden sid is
  refused), one outcome per call, picks and texts shape-checked, the log names the sid and the id, never the answers.
- Review fixes: a held question of a session that runs OUTSIDE tmux there is answerable too (the slot needs no pane; a typed
  line and a screen dialog's pick stay `readonly`); the beat and gone hops to one machine are serialised, and a gone that a beat
  was issued after (a reloaded page) is dropped instead of undoing that beat.

### CFG-1542 S6 — typing an answer is a labelled last resort (2026-12-16; the owner, Q-1542-9)
- Where AFOS still has to answer a dialog by keys (a permission prompt with no slot), it passes its reason as
  `--last-resort`; every such use is logged (`KEYSTROKE_ANSWER`) and, while AFK is on, reported on Telegram. A dialog card
  whose screen cannot be read no longer guesses: the screen readers now understand Claude Code 2.1.348's layout too.
- "Chat about this" is gone from Claude Code since 2.1.339: a held question's chat still goes into its slot; the keystroke
  `chat-about` is retired.
- `afos-remote.sh answer` accepts `--last-resort <reason>` (non-empty) besides `--ordered`, so the fallback also works for
  sessions on another machine.

### CFG-1302 S4 — public access: the TLS listener with a passkey (2026-12-18; built, not deployed)
- A second loopback listener, `127.0.0.1:8441`, where TLS ends (Q-1302-1) and every connection starts with the relay's
  PROXY v1 line; garbage instead of it closes the connection. **Off unless `--tls-cert`, `--tls-key` and `--public-origin`
  (AOS_TLS_CERT / AOS_TLS_KEY / AOS_PUBLIC_ORIGIN) are all given** — any one alone refuses to start. `:8431` is unchanged.
- On it every route but the login assets answers 401 without a passkey session; the hands doors, the caller API and the
  Windows host actions answer 404 there (they exist only on `:8431`); a POST needs the public Origin.
- Passkeys (WebAuthn) without CBOR: the page sends `getPublicKey()` and `getAuthenticatorData()`; ES256, EdDSA, RS256;
  the signature check on `cryptography` where it imports, else `openssl pkeyutl -verify`; the counter counts only when
  non-zero. Session: `__Host-afos`, Secure, HttpOnly, SameSite=Strict, 30 days; a desktop is re-checked after 12 h idle,
  a phone locks when AFOS goes behind another app and asks the fingerprint on return (Q-1302-8).
- Enrolment: `tools/afos-enrol.py link` prints a one-time link (10 min); a signed-in page adds a further device
  (`/auth/enrol-link`) and revokes (`/auth/revoke`); `afos-enrol.py list|revoke|sessions|logout`. Credentials and sessions
  live in `state/auth/`, mode 0600. The login page `/login` and `/enrol` works in the phone layout.
- Not in this slice (infrastructure's): the VPS stream split, the tunnel, TURN, the certificate and the CAA record.

### CFG-1547 — no logout from AFOS (2026-12-16; the owner: "Logout prevention is top priority")
- A chat line `/logout` (or a slash prefix of it) is refused before anything is typed (`why: logout`, shown in the tab or
  the coordinator chat); only the user's own console logs a session out.

### CFG-1580 — a side column folds into a hover panel (2026-12-18; the owner: "when a side adjacent row is resized below its minimum size it should become a mouse-over hover panel")
- Under Ctrl, the leftmost or rightmost column's separator dragged on more than 24 px past the column's minimum (220 px)
  marks the column (dimmed, dashed outline); letting go folds it onto that window edge: its widgets, top to bottom, are
  the edge's hover panel and the other columns take the desk. Inner columns, the chat's column and an edge that already
  holds a panel keep the stop at the minimum.
- The strip behaves like every edge strip (hover opens, a click pins, the pin unpins); dragged 24 px or more into the desk
  (Q-1580-RESTORE: "Drag the strip inward") it brings the column back at 220 px, the other columns giving that width in
  proportion. Kept per desktop in `learned.json` `__edgecols__`; "Reset layout" forgets it.

### CFG-1214 slice 1 — scratchpads: a text file a session opens is a live tab (2026-12-23; the user, UN-087: "a chat tab on the same level as session chat, person chat, mixed chat … named like the markdown or txt or whatever text file is their persistence layer, but live")
- A text file `open-file.sh` hands to AFOS (the Notepad row: .md, .txt, .log, source and config files) is no longer refused: it
  is a **scratchpad** — a button named after the file in the tab row of the chat widget showing the session that opened it (else
  the chat), its tab an editor on the file's text. Edits are written to the file 600 ms after the last keystroke (and on blur,
  on the way out of the page); the file stays the persistence layer. Too large (2 MiB) or not UTF-8: refused, Notepad as before.
- A save made outside (Notepad, the session) reaches the tab within the fleet-state poll (Q-087-NOTEPAD "Sync yes"): with
  nothing unsaved here the tab takes the disk text ("updated from disk"); with unsaved edits here too it is a **conflict** —
  nothing overwritten, his text stays above, the disk version below, and **Merge** (slice 2: the opening session's LLM — says
  so for now) / **Fork** (his text beside the file as `<name>.fork-<n><ext>`, a scratchpad of its own, shown) / **Overwrite**.
- The records live in `state/scratchpads.json` (which session opened the file, its words, the tab's place) and come back
  after a restart; files are read and written by the pad's id only (`/api/scratchpad/<id>`), never by a path from the page;
  nothing is sent to a session yet (slice 2's co-editing and chunking).
- Versions (Q-1214-SAVE, the user: "autosaves as minor versions, user saves create major versions … minor since previous major, as
  well as major versions"): every autosave is a minor version, **Ctrl+S** in the editor or the **Save** control in its status
  line a major one (the status then says "saved — version n"); majors are kept, minors only since the last major, the text as
  opened is the baseline. The store is `state/scratchpads/<id>/`, never beside the file; read-only at
  `GET /api/scratchpad/<id>/versions`. A pad is temporary (the default — its history goes with its tab) or lasting (the opener
  sends `keep: true` to `/api/opens` — a system prompt edited together: its record and history stay when the tab closes and
  the same file opens as the same pad again).
- The session's edits are never a conflict (Q-1214-CONFLICT, the user: "you should type into it not edit it in background. if you
  type above the user, it must scroll up accordingly"): the conflict bar is for another program's save only, and the page has
  the primitive slice 2 types through — `padTypeIn(id, pos, text)`: text typed above his caret leaves his caret on the same
  text and scrolls the editor by exactly what grew, so his caret stays where it is on screen and he types on.

### CFG-1705 S1–S4 — a chat line is mail, not keystrokes (2026-12-23; the owner, Q-1705-REDESIGN: "wtf is so hard about sending a fucking string from a website to a model via lan?!?!?")
- Exactly once: the page mints each line's send id (`sendq.js mintId`) and every POST carries it; the server dedupes against
  `state/sends.json` on disk — a repeat of an id is the same line (`dup`), "send again" re-sends the SAME id, never a new copy.
- A line for a session on this machine is a file in that session's outbox (`$AFD_MSG_DIR/.lines/<sid>/<seq>.<id>.json`, 0700/0600,
  the ask slot's shape); the session's own hooks (`global/hooks/afos-lines.sh`, UserPromptSubmit + PostToolUse) drain it in order
  and hand the lines to the model under `=== AFOS from <who> (send <id>) ===` (global/CLAUDE.md: the user's own words); the rename
  to `.delivered` is the acknowledgement. Nothing is typed, nothing is guessed from the transcript, an AFOS restart loses nothing.
- Busy session: the line goes in at its next tool step. At a question (the owner, Q-1705-QUESTION "Hold it"): the hook leaves it in
  the outbox until the answer and delivers it at the step right after; it can never close or answer the question. Idle session:
  `fleet-session.sh nudge` types ONE fixed word (`afos`) + Enter through the gate — two writes, no clear, no wait — only when the
  record says idle, the box is empty and no dialog or held question is up; otherwise the line waits and the tab says why at once.
- Hardening (risk review 2026-12-24): the writer makes `.lines` itself 0700 too (os.makedirs' mode reached the leaf only; a
  wider root or session dir is healed at every put), because the hook now reads only a genuine outbox — real 0700 directories
  and real 0600 files of its own uid, no symlinks — names him from its own side (`AFD_USER_LABEL`, never the file's `from`),
  never drains for a subagent's tool call, fails loud instead of silently, and explains the wake word `afos` as no order.
- One record for the queue, the chat and the console: the delivered line is his user row in both views (from the `.delivered`
  files), so a line shown on screen is never still listed as queued. The tab's text comes from the server: "queued — busy, 2
  ahead", "waiting — at a question since 12:04 (Telegram)", "queued — idle, could not wake it: its input box is not empty".
- `chat-sends.jsonl`: queued → nudged / nudge-refused → delivered with `ack_ms`; `unknown` rows are gone with the typing path.
- Gone: `aos/sends.py` (the typing queue of CFG-1379/1457/1471 and its hold machinery). Kept: the page's transcript confirm /
  stale (S6), the hop for sessions on another machine (S5), and TYPING for commands — a line that starts with `/` (a Claude Code
  slash command) or is a quick command the session's hooks read off the prompt (`cls`, `end`, `afk`, `care`, `loop`, `dnd`)
  goes through the driver as before (gate, dialog guard, `/logout` refusal), in the same ledger with its send id; as mail it
  would be text the model reads and a hook would never see. A leading `!` is stripped in both paths (Q-1503-B6).

### CFG-1746 — a line AFOS delivers never closes a held question (2026-12-24; the user: "question boxes disappear mid answering")
- 19:41: a line reached a session's prompt hook as a console line while its hook held the question for AFOS, and the console rule of
  CFG-1406 closed it as "Chat about this". The driver's dialog gate (`remote-session-submit-lib.sh rs_dialog_up`) let the user's
  own line (CALLER 0: AFOS, his shell) pass a held question, because the console slot is live for an AFOS hold too (CFG-1363/1595).
- Now a question or permission a LIVE hook holds (`.ask/<sid>.json` / `.perm.json`, `rs_hook_holds`) is a dialog for every caller:
  nothing is typed into that session — not a chat line over the hop (`remote_verb`, refused before the hop), not a typed command
  (`cls`, `/clear` …: refused here with `dialog`, "answer it first, then send the command again"), not a caretaker's brief. The
  mailed line waits in the session's outbox as before (CFG-1705) and goes in at the step after the answer.
- The prompt hook (`lib-afd-console.sh`) never takes AFOS's wake word (`afos`, AFOS_WAKE_WORD) as a console answer or chat.
- The page (the user: "never close a question box with unsent text in it; keep a draft of typed text across a box closing"): when
  a question card goes for ANY reason — answered elsewhere, closed, timed out, the session moved on — while it holds typed but
  unsent text (a question's text field, the "Chat about this" line), that text is appended to the session's input-box draft (the
  tab's box, a pane's or widget's box showing it) with one toast and one chat note; nothing is ever sent for him. CFG-1365 did
  this after a failed send alone. `static/qdraft.js` (pure: `unsent`, `merge`, `note`), app.js `qRescue`, the pinned card's sweep.

### CFG-1591 — a delivered line no longer sticks in the queue as "not confirmed" (2026-12-18; the user: "alrady sent messages get stuck in the queue showing as not confirmed even after a turn between happened")
- A line typed while the session works gets its transcript row only when the turn takes it in, minutes later. If the
  queue marked it "not confirmed" meanwhile, it now leaves once the transcript shows it, as a sent line does. A line the
  session really refused (nothing typed) still waits for "send again" or ×.

### CFG-1752 — a session waiting only for a Workflow is idle (2026-12-24; the user: "session appears idle but messages queue up", "chat mode neither indicates it as expected")
- Claude Code 2.1.348 writes the record's status `busy` for the whole time a Workflow runs, though the turn is over, the screen
  shows the empty `❯` under "✻ Waiting for 1 dynamic workflow to finish" and a typed line is taken as when idle. AFOS held every
  line for such a session as mail for the hook's next tool step — hours away. Now the record reads as `shell` (CFG-1736: woken
  with the wake word, idle labels, no working dots) when TWO signals agree: the transcript's turn is over but for the Workflow
  call (the fleet's `setup/scripts/lib-rs-turn.py`, loaded in process by `aos/turn.py`) AND the typing driver's read-only probe
  (`remote-session-nudge.sh <pid> --probe`) sees that wait at an idle input box with no spinner hint (`lib-rs-screen.py
  workflow`). Every reader that types into or labels a session — the mail path, the night lines' idle wait, the fleet state's
  dots and tiles, the persona badge, the chat and console views, the remote snapshot — goes through one `status_now`. Two
  readers keep the record's raw status on purpose: the automatic cls (`aos/autocls.py`) and the fleet's care-watch — a session
  waiting for a workflow is busy to them, so it is never restarted or ended as idle.
- The hard rule: a session mid-turn (the model answering, any tool but the Workflow running, a queued line about to go in, a
  reply whose turn end is not recorded, a meta row that is not a slash command's bookkeeping) stays busy, its screen is not
  read, nothing is typed — and the driver re-checks both signals itself before it types the wake word, the screen once more in
  the final capture right before the keys (a spinner's running timer or "esc to interrupt" anywhere, or the wait line further
  than 6 rows above the box, refuses). Without the lib or the probe, busy stays busy.
- The driver's gap from CFG-1736 is closed too: `remote-session-nudge.sh` took the wake word only for `idle`, so a `shell`
  session AFOS woke was refused ("is shell — only an idle session takes the wake word"); it takes `idle`, `shell` and the
  workflow wait now.

### CFG-1756 — a session waiting on a Workflow no longer looks idle (2026-12-25; the user: "in the real console this is recognizable, in afos console mode it looks too similar to idling")
- A session that only waits on a Workflow (CFG-1752) showed AFOS's idle cursor and idle dot, so its silence read as "my lines
  no longer arrive". Now its console shows, in place of the idle cursor and right above the status line, Claude Code's ◯ and
  `waiting on workflow <name> · <phase>/<n> · <runtime>` in Claude Code's orange, followed by the dim hint `— it reads your line
  now; the workflow keeps running`; its chat ends in the same line, right above the input; its tab's and tile's dot is a green
  ring with a turning gap instead of the idle blink, and its persona dot the same ring, the hover saying the label.
- The detail is read where the wait is read: `lib-rs-screen.py workflow` prints, after the wait line, one JSON line from the
  wait line and the progress row (`◯ <name>  ▰▰▱▱ 1/2 · 55m50s · ↓ 340.3k tokens`) — count, name, phase, phases, runtime,
  tokens, null where the screen shows nothing; `remote-session-nudge.sh --probe` hands it on as a `wait <json>` line before
  the status (the status stays the last line). AFOS carries it beside the status, never in it: `status_now` still answers
  `shell`, and `wait: {kind: "workflow", name, phase, phases, runtime, tokens, count, label}` rides in the fleet state's session,
  the persona dot, the session view's `live` (chat and console) and the remote snapshot. A confidential session's workflow name
  stays in its console (the label says "waiting on a workflow · 1/2 · 55m50s").

### CFG-1753 — what a session opens on its own arrives as a background tab (2026-12-24; the user: "always do it in the background except if told explicitly sth like open xy for me")
- A web page, PDF or other result a session opens without your order is a tab in the browser widget (or its place) that is not
  shown: YouTube playing there keeps playing, nothing takes the focus, no tab switches; a short notice says it arrived, and a
  click on its tab opens it. Office documents and scratchpads opened that way get their tab button only.
- Only an open you asked for ("open xy for me" — `open-file.sh --ordered`) is shown in front, as before (Q-1753-BG replaced
  Q-1689-TAB "New tab, shown" for the rest); a browser widget already on that site is reloaded only for such an open.

### CFG-1750 — an opened HTML page shows its images (2026-12-24; measured: every `<img>` of an opened report showed a placeholder)
- An HTML file a session opens for you now loads the images, stylesheets and scripts beside it and in its subfolders: AFOS
  serves them under the page's own `/open/<id>/` address, read-only, with their content types. Before, every such address
  answered with the page itself.
- Only that folder and below: `..`, absolute paths, encoded traversal, backslashes, NUL and links pointing out of it are
  refused (403), as are dotfiles, dot-folders (`.git`, `.env`, `.ssh`) and credential-looking names (`*.key`, `*.pem`, `id_*`,
  `*credential*`, `*secret*`, `vault*`); folders are never listed; a missing file is a 404; one over 50 MiB a 413.
- A PDF or an image you open is still the one file, as before. A page copied over from another machine (`open-file.sh` to a
  remote AFOS) arrives alone and is served alone: under its address nothing else of the remote inbox's folder is served
  (those files belong to other opens), so its images still 404 there.

### CFG-1751 — lines typed on web tabs go to the caretaker while care is on (2026-12-24; the user, Q-1751-ROUTE: "Caretaker when care is on")
- A line typed below a docked browser, a document, a message or the Z8 viewer goes into the caretaker's queue (the session
  care runs in, e.g. fleet-care) while a care shift is active and that session is live; otherwise to the Coordinator, as
  before (CFG-1442 amended). Another machine's copy of the caretaker is used only when it is the one live session of it.
- The line still leaves the box at once and its queue is still not drawn on the web tab; it waits on the caretaker's tab.
- The toast names where the line went ("Sent to the caretaker fleet-care — about the page you are viewing"), and a refusal
  says in whose tab it waits; the caretaker gets the page the line is about, as the Coordinator does.
- The web-tab input boxes say whom they talk to ("Tell fleet-care what to do on this page …" while care is on), and change
  by themselves within a poll when care switches on or off.
- The moon's care switch, its toast and the ☾ hover no longer say the Coordinator is the caretaker; they name care's session.
