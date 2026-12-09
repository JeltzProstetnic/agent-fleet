# Multi-Account Swap — several Claude accounts on one machine

<!-- consumed-by: setup/scripts/swap.sh (--help text mirrors the verbs), setup/scripts/cswap-fleet.sh (the D5 refusal names this file), global/knowledge/INDEX.md (row) -->

Load when: `swap`, `cswap`, claude-swap, `af --account`, `af --hotswap`, a statusline segment like `⇄ <acct> 97%` or
`→ <acct>?`, `afx cswap-setup`, `afx cswap-timer`, or a session that lost its login after an account switch.

## What it is

[claude-swap](https://github.com/realiti4/claude-swap) (`cswap`, MIT, PyPI) keeps several Claude accounts and
switches the *default* login. The fleet layer around it (CFG-917/922/946/1022, promoted by CFG-1174):

| Piece | Role |
|---|---|
| `setup/scripts/cswap-fleet.sh` | every cswap call runs through a shim HOME whose `.claude` links the mclaude mirror (cswap hard-codes `~/.claude`); the **chokepoint** for every default switch: refuses while a session holds the target account's lineage, folds hot-swapped sessions back first, re-pins them when the switch fails |
| `setup/scripts/swap.sh` (`swap`, `afx swap`) | the user command — see the verbs below |
| `setup/scripts/cc-account-store.sh` | per-session credential store for `af --hotswap`: a symlink `~/.local/state/cswap-fleet/stores/sess-<id>` → the account's token lineage, retargeted under Claude Code's own locks |
| `setup/scripts/cswap-launch.sh` | what `af --account <acct>` execs: cswap session mode, this terminal only |
| `setup/scripts/cswap-poll.sh` + `setup/config/systemd/cswap-auto.{service,timer}` | every minute: `status.json` for the statusline, and a switch **proposal** (`pending.json`) — it never switches |
| `setup/scripts/cswap-approvals.py` | carries the mirror's folder-trust and CLAUDE.md-imports approvals into an account profile before Claude Code starts there, so an account session opens without dialogs already answered |
| `setup/config/aliases.sh` `cswap()` | routes a bare `cswap` through `cswap-fleet.sh` (via `CFG_FLEET_DIR`, `CONFIG_REPO`, or `~/<config repo>`) |

One rule above all: **every account has exactly one live token lineage directory** — the mirror while it is the
active default, cswap's profile dir (`~/.local/share/claude-swap/sessions/<N>-<email>`) otherwise. Putting one
refresh generation into two places logs one of them out a few minutes later (the 2026-11-11 incident). Everything
in this layer exists to keep that true.

## Install

```
afx cswap-setup        # pipx install claude-swap==1.5.0 when absent; verifies `cswap --version`
afx cswap-timer install  # optional: the poll timer as systemd user units (needs `systemctl --user`)
afx cswap-timer install --status-only  # a SECOND machine on the same accounts (the Z8): status.json only, no proposals
```

One machine proposes switches (Telegram); every further machine on the same accounts installs the timer with
`--status-only`, so the same threshold crossing is not proposed twice (CFG-1301, MG Q-Z8-PROPOSE: WSL proposes, the
Z8 reports status only).

The pin is **1.5.0** (moved from 1.1.0 on 2026-12-09, MG Q-CSWAP-PIN; review `docs/research/cc-2.1.340-cswap-1.5.0-review-2026-12-09.md`): the shim depends on cswap internals (profile dir layout, the same-account fast path, the switch
flag spellings). `cswap-setup` keeps another version but warns; stay on the pin until a configurable profile dir
lands upstream (realiti4/claude-swap#574). Python ≥ 3.12 is required by claude-swap itself. Then add accounts with
`cswap add` (log in as each once); `swap` shows them.

`sync.sh deploy` links `~/.local/bin/swap` → `setup/scripts/swap.sh` (never over an unrelated `swap`); `afx swap`
works regardless.

## The `swap` verbs

| Command | Effect |
|---|---|
| `swap` | dashboard: this session's account (inside an `af --hotswap` session), the accounts with 7-day usage, hot-swapped sessions on this machine |
| `swap <acct>` | **this terminal only.** Inside an `af --hotswap` session (typed with `!`): hot-swap in place, no restart. In a plain terminal: (re)start `af --account <acct> --continue` (continues a conversation under 30 min old) |
| `swap <acct> --new` | fresh conversation on `<acct>` (always a restart) |
| `swap global <acct> [--force]` | switch the **default** account: every session on the default lineage moves; sessions hot-swapped onto `<acct>` rejoin the default first. Refused (exit 9) while a `swap <acct>` / `af --account` session runs on `<acct>` — end it, or `--force` and accept that it loses its login |
| `swap confirm [--force]` | accept the switch the poll timer proposed (statusline `→ <acct>?`) |
| `swap session <project or pid> <acct>` | hot-swap ANOTHER running `af --hotswap` session in place; for any other session: `remote-session.sh <project> relaunch --account <acct>` (ends and restarts it — a care shift or the user's explicit order only) |

`af --hotswap` (or `AFLEET_HOTSWAP=1`) is opt-in: only such a session has a per-session store and can change account
without a restart. A plain `mclaude` session cannot change account by itself: `/exit`, then `swap <acct>` in that terminal.
Never `/login` inside a pinned session — it rewrites the shared identity file; `swap` then refuses every switch with
exit 4 ("disagree") until the default session logs in again and `cswap add --slot N` records it.

## What degrades, and how

| Missing | Effect |
|---|---|
| claude-swap not installed | every `swap` / `cswap` / `af --account` call: exit 2 and one line naming `afx cswap-setup`. `af --hotswap` still works: the store links the mirror, `swap` says "default lineage" |
| no poll timer (`afx cswap-timer` not run, or no systemd user manager) | no `status.json`: the statusline falls back to Claude Code's own 7-day figure; `swap confirm` says "no switch proposed"; care's account events never fire |
| no `afd` CLI (no AFD on this machine) | the proposal is written to `pending.json` and printed to the timer's journal (`journalctl --user -u cswap-auto`), not pushed anywhere; `swap confirm` works the same |
| native Windows (Git Bash) | the whole layer exits 2 "Linux/WSL only for now" — /proc, symlink stores and the systemd timer are unmeasured there; the port is CFG-1178 |

## Failures worth knowing

- **A session lost its login minutes after a switch** → two lineages held one generation. `swap` (dashboard) and
  `cc-account-store.sh status` show a WARNING when the mirror's identity and cswap's registry disagree; repair as above.
- **`swap global` refuses with exit 9** → a `swap <acct>` / `af --account` session (named with pid and cwd) IS the
  lineage; end it first. The TUI (`cswap` bare, `cswap tui`) is blocked for the same reason while anything is pinned.
- **`swap <acct>` says "store locked" (exit 7)** → Claude Code is refreshing or rewriting the store right now; retry
  in a few seconds. Nothing was moved.
- **`af --account` stops at a folder-trust dialog** → the profile lacks the mirror's approvals; the shim carries them
  on the next launch (`cswap-approvals.py`), one stderr line if it cannot (a held config lock, a malformed file).
