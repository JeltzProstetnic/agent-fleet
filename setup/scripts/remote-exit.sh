#!/usr/bin/env bash
# remote-exit.sh — thin alias for `remote-session.sh <project|pid> exit` (CFG-878).
# Exits ONE other Claude Code session by typing /exit into it. The caller decides about
# shutdown; this only /exits. See remote-session.sh for the safety model and options.
#   remote-exit.sh <project|pid> [--dry-run] [--self] [--max-wait S] [--ordered "<the user's words>"] [--caretaker <pid>]
# Typing into another session passes the gate (CFG-1028): --ordered "<the user's words>" outside a care shift, --caretaker
# <pid> for the caretaker's tmux job during one; --self for your own session.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ $# -ge 1 && "$1" != -* ]] || { echo "usage: remote-exit.sh <project|pid> [--dry-run] [--self] [--max-wait S] [--ordered \"<the user's words>\"] [--caretaker <pid>]" >&2; exit 2; }
target="$1"; shift
exec "$SCRIPT_DIR/remote-session.sh" "$target" exit "$@"
