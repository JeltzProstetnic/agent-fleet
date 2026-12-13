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
