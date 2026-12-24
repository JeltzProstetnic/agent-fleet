# cfg1752 — Claude Code 2.1.348 screens around a running Workflow (CFG-1752)

Both files are **composed, not captured** — written from rows the coordinator observed and quoted, with the banner taken
from the real `cc348/prompt.txt` capture. Replace each with a real `tmux capture-pane -p -t <pane>` when one is taken; the
verdicts below must hold on the real screens.

- `workflow-wait.txt` — the turn over while a Workflow it started still runs, as seen on a live session 2026-12-24 ~18:5x:
  `✻ Waiting for 1 dynamic workflow to finish`, then a rule, the empty `❯` box, a rule, the status row
  `⏵⏵ auto mode on (shift+tab to cycle)` (no "esc to interrupt") and the progress row
  `◯ <name>  ▰▰▰▱▱ 1/2 · 55m50s · ↓ 340.3k tokens`. `lib-rs-screen.py workflow` answers 0 (the wait line).
- `running-turn-cc348.txt` — a turn in flight, from the rows of a live mid-turn capture quoted in the CFG-1752 review
  (the real file was not present on the build machine): the spinner line `✽ Orchestrating… (23m 23s · ↓ 13.5k tokens ·
  thought for 5s)` and the status row `⏵⏵ auto mode on · 4 background tasks · esc to interrupt · ↓ to manage`.
  `lib-rs-screen.py workflow` answers 1 — on the esc hint and, independently, on the spinner's running timer.

- `running-turn-cc348-real.txt`: a REAL Claude Code 2.1.348 running-turn screen (bottom rows of a live capture, 2026-12-24 21:0x; project and task labels genericized). `workflow` and `dialog` must both exit 1 on it.
