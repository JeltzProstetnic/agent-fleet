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

### CFG-1547 — no logout from AFOS (2026-12-16; the owner: "Logout prevention is top priority")
- A chat line `/logout` (or a slash prefix of it) is refused before anything is typed (`why: logout`, shown in the tab or
  the coordinator chat); only the user's own console logs a session out.
