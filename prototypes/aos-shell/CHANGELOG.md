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

### CFG-1766 — a slow or failed session probe no longer shows every session as gone (2026-12-25; the user: "for a few minutes before and a few seconds after the afos reload all sessions showed "no session" gave me a big scare")
- When `fleet-session.sh list` fails or times out, AFOS keeps the last sessions it saw instead of drawing them as gone. Their
  tab says "status unknown" (the full label on hover), and their chat, their pane's header and their project tile say
  "status unknown — probe slow (<why>)". After 5 minutes the label says how long ("status unknown for 7 min — probe slow (…)").
- A session is shown as gone only when a list that answered does not have it.
- The same applies to another machine: when its snapshot's own list failed, or the machine did not answer, its last sessions
  stay and carry the label ("Z8: no answer within 30 s"). The snapshot now says whether its list answered (`probe`). The
  envelope version is unchanged, so an older AFOS still reads it, and a snapshot from before this change is judged by its error.
- Each failed probe writes one line to the server log, with its duration and reason, at most once a minute (the next line counts
  the ones it skipped). A line also marks when the probe answers again.
- `/api/fleet-state` carries `probe` ({ok} or {ok: false, since, why, fails, label}), and every kept session carries `stale`.
### CFG-1772 — People and Entertainment stay still while the page refreshes, and so does the input box (2026-12-25; the owner: "the people and entertainment widgets still keep resizing down and up vertically in random intervals … takes away focus from the inputbox and sets the input box back to the far left")
- A full redraw of the desk (a poll that found the state changed, the load after a click) built People and Entertainment
  anew every time, even with nothing in them changed. Now they stay the same widgets on the page, untouched, at the same
  height; when something in them did change (a person's role, what plays) only that part is drawn new, every other tile and
  button stays, and where People's list was scrolled stays too (`static/keep.js`).
- The chat's input box came back from every full redraw with its focus and caret, but showing the start of a long line again;
  it now stays scrolled where it was. The same for the chat's own and a chat widget's redraws.
- A tile kept across redraws opens the person, project or document as the state has it now.
- People and Entertainment no longer jump in height together (the owner: "both widgets are simultaneously affected the same
  way or by one common cause"). The cause was the browser-extension notice above the taskbar: while it shows, the columns
  under it keep a band free, and it hid on every poll that carried no notice — also one that did not say the paired
  extension is the shipped one — so it flipped on and off and every widget under it jumped. It now goes away only when the
  paired extension is the one that ships, and it shows, hides or changes its words only after two polls in a row agree.
- Reopened 2026-12-26 (the owner: "i still see the strange people widget resizing bug"), reproduced on a copy of his Mixed
  desktop's layout: in a column with heights he dragged, every full redraw (a poll that found the state changed) shrank People
  and Entertainment and grew them back over half a second — measured People 483 → 131 → 483 px, Entertainment 127 → 20 → 127,
  Projects 574 → 1034 → 574. The redrawn Projects was laid out once with its use-sized height before it got his dragged one
  (drawing the browser widget reads the page's layout mid-redraw), and the widgets' height animation ran between the two.
  Every widget now enters the page with its dragged height already set, so no frame shows another height.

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

### CFG-1796 — a turn that ended with only background agents running takes your line at once (2026-12-27; the user: "messages not going through")
- AFOS held a line to a project as "queued — busy, 1 ahead" while its screen showed "Waiting for 2 background agents to finish" over an
  EMPTY prompt; Claude Code takes a typed line during that wait. CFG-1775's "takes no line" was wrong for typed lines.
- A busy or shell record whose transcript says the turn ENDED (turn_duration written) with only background agents pending now reads
  "shell" (free, as CFG-1736's background shell): the line is typed at once, a queued one on the next poll; the wait still rides as
  the label ("waiting for 2 background agents · 17m — it reads your line now; its agents keep running"), the tab's dot is the
  waiting ring. A turn in flight beside the agents stays busy, a held question still holds the line, and the driver types only on
  the transcript's verdict (the screen alone still refuses). The caretaker still never restarts such a session.

### CFG-1775 — a session parked waiting for its background agents is labelled, not treated as idle (2026-12-25; a session sat on "✻ Waiting for N background agent(s) to finish" for ~50 min, unreachable)
- Claude Code holds a turn that ended while background agents still run and takes no line until they end; its record says busy or
  shell, so the CFG-1736 rule (shell = idle) sent the wake word in, to queue there, and AFOS's lines sat as "queued" with no word why.
- The transcript says it exactly — the `turn_duration` row's `pendingBackgroundAgentCount`, the same field the console view already
  draws the wait line from: the fleet's `lib-rs-turn.py` now answers mid-turn for it, and `aos/turn.py` reads it in process (no probe):
  such a session is "busy" with `wait {"kind": "agents", "count", "since", "launched", "oldest"}` for busy AND shell records.
- The chat and the console show the wait's line in place of the working verb — "◯ waiting for 2 background agents · 17m — your line
  waits in its outbox until they finish" — the tab's dot stays the busy pulse, the tile's hover says the same; the driver's probe
  answers `agent-wait` (the screen alone, `lib-rs-wait.py`, where no transcript can be read) and the driver types nothing into it.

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

### CFG-1768 — a line to a free session is typed as its prompt; auto-mode refusals show (2026-12-25; the user: "more refusals in a project despite my explicit orders. afos commands must be on same level as direct console commands")
- A line to a FREE session (idle, a background shell, the workflow wait — no question held or up) is TYPED whole as the
  session's prompt through the driver (`remote-session-nudge.sh --line`: the same checks as the wake word — the record, no
  dialog, no held question, an empty box — then the text and Enter; a line of 64+ bytes as ONE bracketed paste), so Claude
  Code reads it as the user's own prompt with his authority. Since the CFG-1705 mailbox the idle session got one word typed
  and his line as hook text; the auto-mode classifier saw the prompt "afos" and refused what he had ordered (four times).
  No outbox file is written for a typed line (a file would reach the model a second time as hook text).
- The outbox and the hook stay for a session mid-turn (its next tool step) and for a line at a held question; a line the
  driver refuses now (his draft in the box, a dialog that just came up) is parked in the outbox, the label says why
  ("queued — idle, could not type it: …"), and the poll takes it back out and types it every NUDGE_GAP for as long as the
  session is free. One driver per session at a time: a second line waits ("queued — idle, waits for the line being typed")
  and is typed after the first. A verdict that comes late settles the line as before (CFG-1765); a late refusal parks it.
- The auto-mode classifier's refusal during a turn — Claude Code's own row `bash blocked by auto mode · /permissions · Auto
  mode: [<reason>]` above the input box — shows as a line under the working dots in the chat and under the working line in
  the console view, and in the tab's hover; the driver's read-only probe reads it off the busy session's screen every 10 s
  off the request thread (a real 2.1.348 capture: `setup/tests/fixtures/cfg1768/autodeny-turn.txt`).
- The approval prompt for the refused call (its shape COMPOSED until a real capture — `fixtures/cfg1768/README.md`) is the
  session's card: the tool, the call, the classifier's reason and the console's own options; a click presses that option in
  the pane through the driver's answer-dialog (the screen path, a labelled last resort). A dialog the driver cannot name is
  the "answer it in its console" card, never a button that would press a wrong key.
- Review round (2026-12-25): `auto-deny` is named by the refusal header's shape alone (`<Tool> command blocked by auto mode`),
  never by those words in prose — the model's answer about a refusal at an idle prompt, a question that mentions auto mode
  (F1). A free session's line is typed only when no `.json` line of its session is still queued; else it parks behind it, so
  the lines go in his order (F2). "Delivered" needs the driver's PROOF — one pane read after Enter showing the box empty, or
  the transcript showing the line as his prompt since the typing; the Enter write failing or the box not clearing is exit 4,
  refused "press Enter there", never parked as a file (the hook would hand the line to the model a second time) and never
  typed again by itself; a pane in tmux copy mode is never typed into and the line stays retriable (F3). The auto-deny card
  carries the refusal's tool and call back with the click; a dialog on the screen that is not the one the card was drawn
  from is refused as "changed", no key pressed (F4). A refused typing is tried again 10 → 20 → 40 → 60 s after its attempts,
  its reason logged once until it changes, and a reason that can never clear (no tmux pane) ends the attempts — the hook
  takes the line at the session's next step. Follow-up: an auto-deny click that names no dialog (a page older than AFOS)
  is refused "stale — reload", never pressed; the fleet's `lib-rs-screen.py` renderer moved to `lib-rs-render.py` beside it.

### CFG-1808 — a window AFOS takes back shows inside the widget it came from, never hidden (2026-12-29; the owner: "it would be nice for afos to take back it's old windows after a crash or new windows started from the already pseudo-embedded browser, just not hide them" — "Always inside it's source widget")
- A Chrome window he restored from inside a docked browser (History, after a power outage) showed for a moment and vanished:
  the extension took it for a docked window of its record, and AFOS hid it after making itself its owner again.
- An old docked window found again after a browser restart now appears in the widget it was docked in, and a new window opened
  from a docked browser (a History restore, a link into a new window, Ctrl+N or a tab dragged out while that browser had the
  focus) appears in that browser's widget. Several taken into one widget at once: the last one taken is shown, the others are
  its website buttons there. A widget that is no longer on the desktop: the chat.
- The wait for a docked window Chrome has not restored yet keeps its two-minute deadline across extension worker restarts;
  before, every worker restart started the wait again, so a window restored hours later was still taken for the old one.
- `/api/dock`'s mirror marks a window taken back with `taken` until the page has shown or hidden it in its widget; the extension
  tells a new window's source as `from` (once).

### CFG-1814 — an answer the session has not taken yet shows as sent, not as an error (2026-12-31; the owner: "if the waiting period is normal, it should not be shown as error. if it is an error, it seems systematic and must be fixed")
- With AFK on, nearly every answer from a question card first showed "Not sent: the answer was written, but the session has not
  taken it within 5 s — look at its console", and then reached the session a few seconds later anyway: the session's hook looked
  for the card's answer only once per Telegram check (every 6–8 s). It now looks every second, AFK or not; Telegram is still
  checked at its own interval.
- When the session has not taken the answer within AFOS's 5-s wait but is still waiting for it, the card says "Sent — waiting
  for the session" with the note "Sent — the session takes it at its next check." (grey, not the warning colour) and stays,
  sent, until the session takes it. The same for a permission card. Only an answer that could not be written, or a session that
  ended without taking it, is still "Not sent".
### CFG-1715 — one widget kind for chats and websites; widget roles (2026-12-31; the owner: "the plus in the browser widget must offer the same items as the plus in the chat widgets"; CFG-1741: "documents and programs should open in the centrt widget … new agent windows open in the less crowded chat tab of any agents tabs")
- Every "+" — the chat's, a chat widget's, a browser widget's — offers the same items in the same order. In a browser widget a
  website opens there as before (two clicks: + → Website, Q-1715-CLICKS); a project session, an office document or a
  scratchpad first makes the browser widget a chat widget in its very place, its websites with it (POST /api/panes `tochat`).
- Each widget's header tools carry a ▾ with its role (Q-1715-ROLE): Presentation or Agents. One presentation widget per
  desktop: picking Presentation on a widget moves it there; Agents is greyed on the presentation widget itself. Until a widget
  is picked, the presentation widget is the largest browser widget (the server: the first), as before.
- Q-1715-MARK "Small mark in its header": the presentation widget — picked or guessed — shows a small screen mark 🖥 in its
  header, always visible (titled "Presentation widget — documents and programs open here"); it moves with the flag.
- What a session opens (a web page, PDF, office document, text file), a document from the Documents widget, and Chrome or a
  LibreOffice app from the taskbar open in the presentation widget. A browser widget that is the presentation widget becomes
  a chat widget in its place for a document, and stays the presentation widget. No presentation widget: the places as before.
- Q-1715-DOCOPEN "Becomes a tab beside it": the websites of a browser widget that becomes a chat widget for a document stay its
  tabs — the same windows, nothing closed or reopened (the open names the widget it was, `was`, and the page renames their
  place); the document is a new tab beside them, shown when he asked for it (a session's own open stays a background tab,
  CFG-1753). A document that will not open — a text file too large or not UTF-8, one already open, an office document already
  docked or with no LibreOffice helper — converts nothing.
- A new agent chat (a session or persona chat open in no widget yet) opens in the agents widget with the fewest tabs — the
  chat counts Home — a tie going to the leftmost; the chat (on his Mixed desktop the right widget) no longer gets it by default.
### CFG-1507 — the embedded office, server half (2026-12-31; the owner 2026-12-13: "lets use collabora instead (Collabora Online (CODE) is the flagship open-source web version of LibreOffice …)"; Q-1507-GO "Build it now", Q-1507-RETIRE "Yes to both")
- Collabora Online (CODE) runs on the Z8 as a rootless podman container, reached only through AFOS: `tools/office-code.sh pin`
  records the image by digest, `install` puts `setup/config/systemd/afos-office.service` in place (host networking with CODE bound
  to the loopback only, `/office` as its service root, copy-mode jail without SYS_ADMIN, capabilities dropped, admin console and
  update check off, AFOS as the one WOPI host) and writes `AOS_OFFICE_URL` into `afos.env`; `check` verifies the loopback bind,
  the discovery and the capabilities and prints the nft egress rule for its subordinate uids (host networking does not enforce
  "no internet" by itself; the rule is infrastructure's step).
- `/office/*` relays the editor same-origin (`aos/officeproxy.py`): HTTP request by request, the editor's WebSocket spliced; the
  page's Host unchanged, its Cookie and Authorization never upstream, CODE's Set-Cookie never back; the admin doors are 404
  before CODE is asked; a foreign Origin 403; unconfigured 503, CODE silent 502.
- `/wopi/files/<id>[/contents]` serves CODE a document AFOS opened (`aos/wopi.py`): by an opaque id and a per-open token (8 h, one
  file, query or Bearer; a wrong one 401 whether the id exists or not); a PutFile whose stamp is stale is 409 COOLStatusCode 1010
  (CODE asks him); the bytes before every overwrite are kept under `state/office/versions/<id>/` (20); PutFile within 50 MiB and
  with a length only. PostMessageOrigin is the opening page's origin.
- `POST /api/office-doc` opens a document for the page (`aos/officedocs.py`): a Z8 path only under the registry's project checkouts,
  the AFOS inbox and `state/office/` (realpath — no climb, no symlink out); a PC document by its `C:\` path or its recent/pinned id
  over the hop (`aos/officepc.py`, afos-remote.sh's new `win.file` verb — a drive path with an office extension, never UNC or a
  program): fetched once, written straight back on every save with the read's stamp, a change on the PC meanwhile is CODE's
  conflict dialog, the PC off keeps the save on the Z8 as pending and `flush` writes it back later; `new` makes an empty document
  by name and folder (default the project's `docs/`, never overwriting; `aos/blankdocs.py`: docx, xlsx, pptx, odt, ods, odp, odg)
  and answers `need: ["name"]` with the default folder while the name is missing (Q-1507-NAME: the page asks him first). The
  answer carries the form post's token and ttl, the WOPISrc and the editor's page-relative address — never a path. `GET
  /api/office-doc` lists the open documents and what waits for the PC. All of it exists on :8431 only (`server.OFFICE_DOORS`).
- Not in this build: the page's office tab in the presentation widget (C3, after the widget-role work), so nothing opens the
  embedded office from the page yet and `open-file.sh`'s documents still go to the desktop LibreOffice dock; the taskbar's
  Writer/Calc → new embedded document and the retirement of the desktop dock come with C3. The S2 container smoke on the Z8 is the
  owner's go (`office-code.sh pin`, `install`, `check`).
- Fix round after the Fable review (2026-12-31; merge GO-with-fixes, container start NO-GO until HIGH-1 is closed): **HIGH-1** — on
  host networking the container could call every unauthenticated :8431 route (the loopback trust), so a malicious document could
  have read and overwritten PC files through `/api/office-doc` and reached every /api and hop verb: Collabora's WOPI calls now go to
  AFOS's OWN WOPI listener (`server.make_wopi`, 127.0.0.1:8434, `AOS_WOPI_PORT`; `/wopi/files/*` and nothing else — no page, no
  /api, no relay, no static file), :8431 has no /wopi/ door any more, the unit's `aliasgroup1` names the WOPI listener, and — after
  infrastructure's measurement INF-275 (a cgroupv2 rule fails open on the Z8; a whole-subuid-range `skuid` rule would cut off
  z8-llm) — the container runs in a DEDICATED uid/gid slice (`--uidmap 0:60001:2000 --uidmap 53111:62001:1 --uidmap 65534:62002:1`
  + gidmaps = host 160000-162001) that infrastructure's table `inet afos_office_egress` (`/etc/afos-office-egress.nft`, loaded at
  boot) matches — only 127.0.0.1:8434 and the replies on CODE's :9980, everything else rejected (internet, LAN, 127.0.0.53 DNS);
  the unit FAILS CLOSED twice (`ExecStartPre=/usr/bin/test -e /run/afos-office-egress.loaded`, the marker that service writes,
  then `office-code.sh prove-egress`: a throwaway container under the same idmap and network must find DNS and the outside
  refused and the WOPI port open — Fable's fix check: a runtime `nft flush ruleset` keeps the marker but drops the table);
  `office-code.sh check` verifies the marker, every container process in the slice, the table (read-only, says so when it may
  not), the WOPI listener, and probes from inside the running container (the WOPI port reachable; :8431, DNS 127.0.0.53:53 and an
  external host refused), then prints the slice and the rule for the record. **MED-7** — afos-remote.sh's 4 MiB stdout cap cut a `win.file read` of a document over ~3 MiB: the cap is put's
  (50 MiB base64) for that verb, proven with a 5 MiB document through the real helper. **LOW** — the relay refuses any `admin`
  segment under `/office/browser/`. **LOW-8** — `PostMessageOrigin` is the configured page origin (`AOS_OFFICE_PAGE_ORIGIN`, default
  :8431's own), never an opener's Origin header.
### CFG-1507 C3 — the embedded office on the page; the desktop LibreOffice dock retired (2026-12-31; Q-1507-GO "Build it now", Q-1507-RETIRE "Yes to both", Q-1507-NAME, Q-1715-DOCOPEN "Becomes a tab beside it")
- An office document is a tab of the **presentation widget** (CFG-1715's role flag — his ▾ pick, else the largest browser widget; a
  browser widget becomes a chat widget in its place first and its websites stay its tabs, the document in front): a button in the
  widget's tab row (the document icon, three letters, the name in the tooltip, a dot while the editor holds unsaved changes), the
  editor in the tab's body, the Coordinator's input below it (its line names the document). The Documents widget's office files, a
  session's `open-file.sh` document, "+" › Office document and the taskbar's Writer / Calc / Impress / Draw all open here; the
  desktop LibreOffice is never started for a document any more — the dock's code stays behind `server.DESKTOP_DOCK` (off), and
  `/api/office` `open` / `new` answer `retired`.
- **A new document asks its name and folder first** (Q-1507-NAME): a small dialog over the desk — Name, Folder (the project's
  `docs/` prefilled: the session the widget shows, else the Coordinator's project), Cancel / Create, Enter creates, Escape leaves
  everything as it is (no widget is converted before the file exists); a name already taken or a folder outside the checkouts is
  said in the dialog. The taskbar's `soffice.exe` itself opens a Writer document.
- **CFG-1753 kept:** a session's own open arrives as a button in the background with the quiet notice; one he asked for
  (`--ordered`) is shown. A reload keeps the tabs (`/api/state` carries the open documents; the page asks `renew` for a token).
- **The office not running** (`AOS_OFFICE_URL` unset, the container down) or a document it may not take (outside the checkouts):
  one line at the top of the presentation widget — "Embedded office not running — <name> was not opened: …" / "Embedded office
  could not open <name>: …" — and nothing else; a session's open is accepted with that `notice` rather than refused, so
  `open-file.sh` never launches the PC's LibreOffice for it either.
- **Security (review 2026-12-31, C3 design note):** the editor is served from AFOS's **office listener** (`server.make_office`,
  `127.0.0.1:8435`, `AOS_OFFICE_PORT` — `/office/` relayed and nothing else; the page's `:8431` has no `/office/` door any more), so
  the iframe runs in an origin of its own: a compromised editor cannot read the page, and `:8431`'s `/api` is a foreign origin to
  it (CORS lets it read nothing, every origin check refuses it; the Chrome test proves the frame's JSON POST never reaches the
  server). Its own origin was chosen over an opaque (sandboxed-without-same-origin) frame because the editor's own XHR, clipboard
  and storage need a real origin; the frame is sandboxed all the same, never with top navigation. The relay takes the page's
  origin (the SDK's form post that loads the editor — the token travels in the body, never in a URL) and its own, a foreign
  page's never. The page takes the editor's postMessages only from its own frames' windows, from the configured office origin
  (`S.office.origin`, `AOS_OFFICE_ORIGIN` — the PC reaches it through its forward), in the editor→host vocabulary, and posts to
  that origin alone (Host_PostmessageReady at Frame_Ready; Action_Save + Action_Close on the ×); a fresh token is never posted
  into the frame (the 8-h token's expiry is shown instead).
- **The PC's forward** (`tools/afos-forward.sh`, `setup/config/systemd/afos-forward.service`) forwards `:8435` too
  (`AFOS_FORWARD_OFFICE_PORT`); a unit installed before C3 must be reinstalled (`afos-forward.sh install`) or the document tabs
  say the office is not running.
- Tests: `tests/officedocs.test.mjs` (the pure half), `test_officedocs.py` / `test_wopi.py` (renew, place, the lazy place, the
  chat line), `test_office_code_server.py` (the presentation place with `was`, the dialog's `need`, a session's open with the
  notice, the retired dock, the taskbar's answer, the office listener's origin rule), `test_opens.py` / `test_present_opens.py`
  (the embedded office in place of the dock) and three real-Chromium checks against a fake Collabora Online
  (`tests/fake_editor.py`): `office.check.mjs` (the Documents widget, the frame's origin and what its scripts cannot do, the
  handshake, hide without reload, the ×, the not-running notice), `docopen.check.mjs` (the website kept beside the document, a
  background open, the new-document dialog), `opens_office.check.mjs` (the session's widget, the background tab, the closed
  widget's fallback).
