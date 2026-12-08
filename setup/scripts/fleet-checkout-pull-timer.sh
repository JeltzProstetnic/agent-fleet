#!/usr/bin/env bash
# fleet-checkout-pull-timer.sh — the fleet checkout auto-pull timer as systemd USER units (CFG-1359).
#   afx fleet-pull-timer install   writes ~/.config/systemd/user/fleet-checkout-pull.{service,timer}
#                                  from setup/config/systemd/ with ExecStart pointing at THIS repo's
#                                  fleet-checkout-pull.sh --notify, then daemon-reload + enable --now
#   afx fleet-pull-timer remove    disable --now, removes both files, daemon-reload — idempotent
#   afx fleet-pull-timer status    show timer status (is-active + next elapse)
# Needs a systemd user manager: exit 2 without one (no systemctl, or `systemctl --user` does not answer).
# Linux/WSL only. Tests: setup/tests/test-fleet-checkout-pull-timer.sh
set -uo pipefail

HERE="$(dirname "$(readlink -f "$0")")"
REPO="$(readlink -f "$HERE/../..")"
SRC="$REPO/setup/config/systemd"
UDIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
SYSTEMCTL="${FLEET_PULL_SYSTEMCTL:-systemctl}"
UNIT="fleet-checkout-pull"
usage() { sed -n '2,9p' "$(readlink -f "$0")" | sed 's/^# \{0,1\}//'; }

case "${1:-}" in -h | --help | help) usage; exit 0 ;; esac
source "$HERE/../../global/hooks/lib-portable.sh" 2>/dev/null && _is_native_windows && { echo "fleet-pull-timer: Linux/WSL only" >&2; exit 2; }
case "${1:-}" in install | remove | status) ;; *) usage >&2; exit 2 ;; esac

have_systemctl() { command -v "$SYSTEMCTL" >/dev/null 2>&1; }
need_user_manager() {
    have_systemctl || { echo "fleet-pull-timer: no systemctl — needs a systemd user manager; nothing written" >&2; return 2; }
    "$SYSTEMCTL" --user show-environment >/dev/null 2>&1 \
        || { echo "fleet-pull-timer: 'systemctl --user' does not answer (no user manager?); nothing written" >&2; return 2; }
}

do_install() {
    need_user_manager || return 2
    [ -f "$SRC/$UNIT.service" ] && [ -f "$SRC/$UNIT.timer" ] || { echo "fleet-pull-timer: $SRC/$UNIT.{service,timer} missing" >&2; return 1; }
    mkdir -p "$UDIR" || return 1
    rm -f "$UDIR/$UNIT.service" "$UDIR/$UNIT.timer"
    sed "s|^ExecStart=.*|ExecStart=/bin/bash $REPO/setup/scripts/fleet-checkout-pull.sh --notify|" "$SRC/$UNIT.service" > "$UDIR/$UNIT.service.tmp" \
        && mv "$UDIR/$UNIT.service.tmp" "$UDIR/$UNIT.service" || { rm -f "$UDIR/$UNIT.service.tmp"; return 1; }
    cp "$SRC/$UNIT.timer" "$UDIR/$UNIT.timer" || return 1
    "$SYSTEMCTL" --user daemon-reload || { echo "fleet-pull-timer: systemctl --user daemon-reload failed" >&2; return 1; }
    "$SYSTEMCTL" --user enable --now "$UNIT.timer" || { echo "fleet-pull-timer: systemctl --user enable --now $UNIT.timer failed" >&2; return 1; }
    echo "fleet-pull-timer: installed $UDIR/$UNIT.{service,timer} (ExecStart → $REPO/setup/scripts/fleet-checkout-pull.sh --notify); timer enabled and started"
}

do_remove() {
    if have_systemctl; then "$SYSTEMCTL" --user disable --now "$UNIT.timer" >/dev/null 2>&1 || :; fi
    rm -f "$UDIR/$UNIT.service" "$UDIR/$UNIT.timer"
    if have_systemctl; then "$SYSTEMCTL" --user daemon-reload >/dev/null 2>&1 || :; fi
    echo "fleet-pull-timer: removed $UDIR/$UNIT.{service,timer}"
}

do_status() {
    need_user_manager || return 2
    "$SYSTEMCTL" --user is-active "$UNIT.timer" 2>&1 || true
    "$SYSTEMCTL" --user list-timers "$UNIT.timer" 2>&1 || true
}

case "$1" in
    install) do_install ;;
    remove)  do_remove ;;
    status)  do_status ;;
esac
