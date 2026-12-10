# AFOS alpha 0.1 — release notes

AFOS (Agent Fleet Operating System) is the agent fleet's desktop in your browser: one page on `127.0.0.1` that shows your
Coordinator chat, your Claude Code sessions and their questions, your projects and what is next, and lets you arrange all
of it into desktops. It reads the fleet's own files at runtime and keeps what it learns about your use in its own state
folder. Needs: UN-131 ("afos needs to become available as alpha 0.1 to all agent fleet users"), tracked as CFG-1327.

This is an **alpha**: it works, it is rough in places, and its parts are labelled "not yet implemented" where a need is
specified but not built (each with its UN/CFG id). The release is tagged `afos-alpha-0.1` once its first three slices are
in (Q-1327-7): this core (S1), the first-run onboarding (S2) and session care on by default (S3).

## Install and run

The fleet installer asks whether you want AFOS; the default is **no**, and AFOS never starts by itself (Q-1327-9). Say yes
there, or later:

```
bash setup/scripts/afos.sh install    # the `afos` command into ~/.local/bin, the marker ~/.config/afos/installed
afos start                            # http://127.0.0.1:8431/  (a tmux service: tmux-launch.sh)
afos open                             # in your browser
afos status | afos stop | afos restart | afos version
```

`AFOS_INSTALL=1` says yes without a terminal (scripted and corporate setups).

**The first run (UN-091, S2).** A fresh AFOS shows the chat only, with the DON'T PANIC art, and walks four steps before the
full desk: start your Coordinator (if it is not running), the fleet's own setup in that chat (skipped when `afleet` already
did it — no `.setup-pending` in the fleet repository), what AFOS may read (only what exists on your machine, your
`~/.ssh/config` machines among it), and a desk proposal with what comes first. The Coordinator and the setup steps can be
skipped. "Run onboarding again" in your account (the chip with your name) starts it over.

**Platforms (Q-1327-8):** WSL2 and Linux desktops. Native Windows comes later, macOS after that.
**Requirements:** Python 3.10+ (the server is standard library only), tmux, a Chromium-based browser. Optional: Node.js
(for the page's tests), `numpy` + `faster-whisper` (voice input), `icalendar` (calendar).

## What is in alpha 0.1

- **The Coordinator chat** — your Coordinator session's conversation, typed into and answered in the page; its tabs for
  every live session (sessions open and close by themselves as they come and go), the console view with diffs and the
  status line, and a **question card** for every open AskUserQuestion, wherever you are in AFOS.
- **The team** — five roles you can rename (Q-1327-1, Q-1327-2): Coordinator, Companion, Designer, Coder, Legal advisor.
  Each has its own chats on the fleet's Claude, its session dots (who is working, who waits with a question) and its
  colours. Faces are drawn by the shell; the generated portraits in `assets/personas/` are offered later (Q-1327-3).
- **Projects** and **What's next** — your registry's projects sized by use and activity; open handovers, dated items and
  recent changes as cards.
- **Desktops** — one desktop by default (Q-1327-12); copies of it, filtered to work only or private only, each with its own
  layout, filter and learned weights. Columns or a tiled mosaic; widgets by drag and drop; auto-collapse edge panels.
- **Websites** — website widgets and the **docked browser** (Q-1327-15): a website tab is a Chrome window placed over the
  chat by the `afos-hands` extension, so the fleet can help on a page you have open.
- **The rest of the desk** — recent files, folders, the taskbar and Start menu, attachments and drop areas, background jobs
  and agents of each session, the top bar's Performance and Infrastructure panels, versions of the fleet's tools, the
  phone view.

## Privacy and safety

- Loopback only: the server refuses to bind anything else and answers 403 to a foreign `Host`; POSTs must be JSON.
- Your machines in `~/.ssh/config` are probed only after you allow it (Q-1327-16; the first run asks, S2).
- A test instance (any port but 8431) refuses every action that would open or start something on your desktop.
- Nothing of yours is in this repository: AFOS reads your fleet's files at runtime and keeps its own state in
  `prototypes/aos-shell/state/` (git-ignored).

## Not yet (later slices)

- **S3** session care on by default (CFG-1325).
- **CFG-1220** a setup prompt that steers or overrules the onboarding (corporate and repeatable setups), and the fuller
  onboarding (Q-1327-6: alpha 0.1 carries the UN-091 minimum).
- **S4** optional modules that say "needs X" when X is missing: a local model endpoint, Perplexity, voice input, Home
  Assistant (its preset shows once its address is set), GPU leases, an ICS calendar.
- **S5** voices (Q-1327-4): the browser voice works today; cloned voices need a local TTS worker.

## Feedback

Issues and wishes go to the agent-fleet repository's issue tracker.
