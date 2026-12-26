# cfg1775 — Claude Code 2.1.348 screen waiting for background agents (CFG-1775)

`agent-wait.txt` is **COMPOSED, not captured** — no capture of this screen exists yet (the session that sat on it from
~21:2x to ~22:1x on 2026-12-25 was read through its transcript, not its pane). It is put together from:

- the wait line's exact text, `✻ Waiting for 2 background agents to finish` — the wording AFOS's console builder
  (`prototypes/aos-shell/aos/ccconsole.py` `_wait`) draws from the real transcript's `turn_duration` row (its
  `pendingBackgroundAgentCount`), and the singular form `Waiting for 1 background agent to finish` seen in a real console
  entry (`prototypes/aos-shell/tests/fixtures/cc_real_entries.json`, 2026-12-09);
- the banner and the rule / `❯` / rule / status-row block from the real `cc348/prompt.txt`;
- the agent rows under the status row (`◯ <type>  <task>… <runtime> · ↓ <tokens> tokens`) from the REAL running-turn capture
  `cfg1752/running-turn-cc348-real.txt`, with the runtimes changed.

**Assumed, to be checked on a real capture** (`tmux capture-pane -p -t <pane>` of a session on that screen; replace the file and
keep the verdicts below): whether the input box (`❯` under a rule) is drawn during this wait — the reader accepts the wait line
within 6 rows above a box, or within 16 rows of the screen's end when no box stands under it; whether the status row carries
`esc to interrupt` — the reader does NOT refuse on it (unlike the workflow rule), because that is unmeasured (CFG-1775 (c)).

Verdicts that must hold on the real screen: `lib-rs-wait.py agents` exits 0 with the wait line and
`{"kind": "agents", "count": N, "oldest": "<longest runtime>"}`; `lib-rs-wait.py wait` the same; `lib-rs-screen.py workflow` exits 1;
`lib-rs-screen.py dialog` exits 1.
