#!/usr/bin/env bash
# PreToolUse hook: a Claude Code background Bash call must carry its own deadline.  CFG-1748.
#
# `run_in_background: true` detaches a shell from the turn that started it. One such shell — a
# subagent's `until [ -s file ]; do sleep …; done` with no timeout — waited 22 hours for a file
# that never came, kept the parent session's record at status "shell" (which blocked the care
# watch's restarts, CFG-1700) and survived the parent's /clear as an inherited background task.
# The CLAUDE.md rule ("never run_in_background; long jobs go through afx tmux-launch") loses to
# the Bash tool's own description at the moment of use, so this is a hook: it fires where the
# rule is not loaded, in the main session and in every subagent alike.
#
# BLOCKED (exit 2, one stderr line): tool_input.run_in_background is true and the command does
#   not START with `timeout [options] <duration>` whose duration is 1 s .. 2 h (suffixes s/m/h/d
#   as GNU timeout reads them; `0` disables GNU timeout's limit and is no deadline).
# ALLOWED (exit 0, silent): a foreground call, a call without the field, any other tool, and a
#   payload that cannot be parsed. On its own failure the hook exits 0 — never a lockout.
# Parsers: jq, else python3 -I, else allow. Only the FIRST word counts — `nice … timeout`,
#   `VAR=x timeout` or `a; timeout N b` leave something unbounded and are refused.

# _python3 / _have_python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the
# Microsoft Store stub; everywhere else they are python3 and `command -v python3`, unchanged.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }
type _have_python3 >/dev/null 2>&1 || _have_python3() { command -v python3 >/dev/null 2>&1; }

INPUT=$(cat)

case "$INPUT" in
    *'"tool_name":"Bash"'*|*'"tool_name": "Bash"'*) ;;
    *) exit 0 ;;
esac
case "$INPUT" in
    *run_in_background*) ;;
    *) exit 0 ;;   # the field is not even named: a foreground call, no parser started
esac

# One line: `true`/`false` for the flag, a space, the command with all whitespace runs collapsed
# (the first word is all that is judged below, so newlines in the command do not matter).
_line=""
if command -v jq >/dev/null 2>&1; then
    _line=$(printf '%s' "$INPUT" | jq -r '
        (.tool_input.run_in_background | (. == true or . == "true") | tostring) + " "
        + (.tool_input.command // "" | tostring | gsub("\\s+"; " ") | sub("^ "; ""))' 2>/dev/null)
fi
if [ -z "$_line" ] && _have_python3; then
    _line=$(printf '%s' "$INPUT" | _python3 -I -c '
import json, sys
try:
    ti = json.load(sys.stdin).get("tool_input") or {}
    bg = ti.get("run_in_background")
    print(("true" if bg is True or bg == "true" else "false") + " " + " ".join(str(ti.get("command") or "").split()))
except Exception:
    pass' 2>/dev/null)
fi
case "$_line" in
    "true "?*) ;;          # background, with a command to judge
    *) exit 0 ;;           # foreground, no command, or no parser could read the payload
esac
CMD=${_line#true }

# ── timeout [options] <duration> as the first word ─────────────────────────────
set -f                     # no globbing while the command is split into words
# shellcheck disable=SC2086
set -- $CMD
_why=""
if [ "${1:-}" != "timeout" ]; then
    _why="no leading timeout"
else
    shift
    while [ $# -gt 0 ]; do
        case "$1" in
            -k|--kill-after|-s|--signal) shift 2 2>/dev/null || { set --; break; } ;;   # option with a value; none left = no duration
            -k*|--kill-after=*|-s*|--signal=*|--foreground|--preserve-status|-v|--verbose) shift ;;
            --) shift; break ;;
            *) break ;;
        esac
    done
    _dur=${1:-}
    # GNU timeout's DURATION: a number (fraction allowed) with an optional single suffix s/m/h/d.
    if ! printf '%s' "$_dur" | grep -qE '^([0-9]+\.?[0-9]*|\.[0-9]+)[smhd]?$'; then
        _why="timeout '$_dur' is no duration"
    else
        _unit=${_dur##*[0-9.]}; _num=${_dur%"$_unit"}
        case "$_unit" in ''|s) _mult=1 ;; m) _mult=60 ;; h) _mult=3600 ;; d) _mult=86400 ;; esac
        if ! awk -v n="$_num" -v m="$_mult" 'BEGIN { exit !(n * m > 0 && n * m <= 7200) }' 2>/dev/null; then
            _why="timeout $_dur is 0 (no limit) or over 2 h"
        fi
    fi
fi
[ -z "$_why" ] && exit 0

echo "bg-bash-guard (CFG-1748): BLOCKED — a background Bash call (run_in_background) must start with \`timeout <N>\` of at most 2 h ($_why): wrap it, e.g. \`timeout 600 bash -c '<cmd>'\`, so an open-ended wait cannot outlive its turn (one ran 22 h and blocked the session restarts). For a long job use \`afx tmux-launch <name> \"<label>\" --log /tmp/<name>.log \"<cmd>\"\` and check its log in the foreground." >&2
exit 2
