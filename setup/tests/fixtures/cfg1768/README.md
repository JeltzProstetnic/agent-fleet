# cfg1768 — Claude Code 2.1.348 screens around an auto-mode refusal (CFG-1768)

The owner 2026-12-25 16:3x: "more refusals in a project despite my explicit orders. afos commands must be on same
level as direct console commands." Since the CFG-1705 mailbox his AFOS line reached the session as hook text under a
one-word prompt, and the auto-mode classifier refused what he had ordered; Claude Code then showed the refusal in the
console alone. These screens are what AFOS reads to show it.

- `autodeny-turn.txt` — **REAL** (a `tmux capture-pane -p` of a live 2.1.348 session mid-turn, 2026-12-25; project
  names, task labels, paths and the user's own text genericized, every row kept in place). Claude Code's in-turn
  indicator sits right above the input box while the spinner runs:
  `bash blocked by auto mode · /permissions · Auto mode: [Destructive or Unwanted Act…` (the reason cut by the
  terminal's width). `lib-rs-screen.py autodeny` answers 0 with `where: "turn"`, tool `bash`, reason
  `Destructive or Unwanted Act…`; `dialog` and `workflow` answer 1 (a running turn is no dialog).
- `autodeny-dialog.txt` — **COMPOSED, not captured.** The end-of-turn approval prompt for the refused call was not
  captured; this screen is written in the shape of the real 2.1.348 permission dialog (`cc348/permission-bash.txt`:
  the rule, the tool header, the description, the `╌` box with the command, the question, numbered options, the
  composed hint row `tab to amend · esc to cancel`) with the indicator's own words as its header
  (`Bash command blocked by auto mode`) and reason row (`Auto mode: [<reason>] <detail>`). Replace it with a real
  capture when one is taken; the verdicts below must hold on the real screen: `dialog` → `auto-deny`, `options` →
  `kind=numbered n=3 cursor=1`, `autodeny` → `where: "dialog"`, tool `Bash`, reason `Destructive or Unwanted Action`,
  what `rm -rf build/`.
  If the real prompt turns out to say "Do you want to proceed?" it is Claude Code's ordinary permission dialog
  (`permission`, held for AFOS by afd-permission.sh when the PermissionRequest hook fires) and nothing here applies;
  any other shape stays unnamed and AFOS shows its "answer it in its console" card — never a wrong key.
