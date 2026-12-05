#!/usr/bin/env bash
# cswap-timer.sh — the claude-swap poll timer as systemd USER units (CFG-1174 D3; the job is cswap-poll.sh).
#   afx cswap-timer install   writes ~/.config/systemd/user/cswap-auto.{service,timer} from setup/config/systemd/ with
#                             ExecStart pointing at THIS repo's cswap-poll.sh (replacing any hand-made symlink there),
#                             then `systemctl --user daemon-reload` and `enable --now cswap-auto.timer`
#   afx cswap-timer install --status-only   the same, but the poller only keeps status.json fresh: no switch
#                             proposal, no Telegram (CFG-1301 — a second machine on the same accounts, e.g. the Z8)
#   afx cswap-timer remove    `disable --now`, removes both files, daemon-reload — idempotent
# Needs a systemd user manager: exit 2 without one (no systemctl, or `systemctl --user` does not answer), nothing written.
# Without the timer nothing breaks: the statusline shows Claude Code's own 7-day figure and `swap confirm` says
# "no switch proposed". Linux/WSL only for now (CFG-1178). Doc: knowledge/multi-account.md. Tests: setup/tests/test-cswap-timer.sh
set -uo pipefail

HERE="$(dirname "$(readlink -f "$0")")"
REPO="$(readlink -f "$HERE/../..")"
SRC="$REPO/setup/config/systemd"
UDIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
SYSTEMCTL="${CSWAP_SYSTEMCTL:-systemctl}"   # tests inject a stub, as cswap-fleet.sh does
usage() { sed -n '2,11p' "$(readlink -f "$0")" | sed 's/^# \{0,1\}//'; }

case "${1:-}" in -h | --help | help) usage; exit 0 ;; esac
source "$HERE/../../global/hooks/lib-portable.sh" 2>/dev/null && _is_native_windows && { echo "cswap-timer: Linux/WSL only for now (native Windows is CFG-1178)" >&2; exit 2; }
case "${1:-}" in install | remove) ;; *) usage >&2; exit 2 ;; esac
POLL_ARGS=""
case "$1 ${2:-}" in
    "install ") ;;
    "install --status-only") POLL_ARGS=" --status-only" ;;
    "remove ") ;;
    *) usage >&2; exit 2 ;;
esac

have_systemctl() { command -v "$SYSTEMCTL" >/dev/null 2>&1; }
need_user_manager() {  # a read-only probe before anything is written
    have_systemctl || { echo "cswap-timer: no systemctl — the poll timer needs a systemd user manager (systemctl --user); nothing written" >&2; return 2; }
    "$SYSTEMCTL" --user show-environment >/dev/null 2>&1 \
        || { echo "cswap-timer: 'systemctl --user' does not answer (no user manager in this session?); nothing written" >&2; return 2; }
}

do_install() {
    need_user_manager || return 2
    [ -f "$SRC/cswap-auto.service" ] && [ -f "$SRC/cswap-auto.timer" ] || { echo "cswap-timer: $SRC/cswap-auto.{service,timer} missing" >&2; return 1; }
    mkdir -p "$UDIR" || return 1
    # A hand-made symlink into a repo checkout would be written THROUGH — remove first, then write real files.
    rm -f "$UDIR/cswap-auto.service" "$UDIR/cswap-auto.timer"
    sed "s|^ExecStart=.*|ExecStart=/bin/bash $REPO/setup/scripts/cswap-poll.sh$POLL_ARGS|" "$SRC/cswap-auto.service" > "$UDIR/cswap-auto.service.tmp" \
        && mv "$UDIR/cswap-auto.service.tmp" "$UDIR/cswap-auto.service" || { rm -f "$UDIR/cswap-auto.service.tmp"; return 1; }
    cp "$SRC/cswap-auto.timer" "$UDIR/cswap-auto.timer" || return 1
    "$SYSTEMCTL" --user daemon-reload || { echo "cswap-timer: systemctl --user daemon-reload failed" >&2; return 1; }
    "$SYSTEMCTL" --user enable --now cswap-auto.timer || { echo "cswap-timer: systemctl --user enable --now cswap-auto.timer failed" >&2; return 1; }
    local mode="status + switch proposals"; [ -n "$POLL_ARGS" ] && mode="status only, no switch proposals"
    echo "cswap-timer: installed $UDIR/cswap-auto.{service,timer} (ExecStart → $REPO/setup/scripts/cswap-poll.sh$POLL_ARGS — $mode); timer enabled and started"
}

do_remove() {
    if have_systemctl; then "$SYSTEMCTL" --user disable --now cswap-auto.timer >/dev/null 2>&1 || :; fi
    rm -f "$UDIR/cswap-auto.service" "$UDIR/cswap-auto.timer"
    if have_systemctl; then "$SYSTEMCTL" --user daemon-reload >/dev/null 2>&1 || :; fi
    echo "cswap-timer: removed $UDIR/cswap-auto.{service,timer}"
}

case "$1" in
    install) do_install ;;
    remove)  do_remove ;;
esac
