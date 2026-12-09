#!/usr/bin/env bash
# cswap-setup.sh — install claude-swap (cswap), the multi-account switcher the swap layer runs on (CFG-1174 D1).
#   afx cswap-setup    no cswap on this machine → `pipx install claude-swap==1.5.0`, then `cswap --version` is checked.
#                      A cswap of another version is KEPT and warned about (exit 0): cswap-fleet.sh's shim depends on
#                      1.5.0 internals (reviewed 2026-12-09, live on WSL since then; profile dir layout, the same-account fast path, the switch flags), so the pin
#                      stays until a configurable profile dir lands upstream (realiti4/claude-swap#574).
#                      Exit 2 when neither cswap nor pipx exists (the install line is printed), 1 when the install fails.
# Linux/WSL only for now (CFG-1178). Doc: knowledge/multi-account.md. Tests: setup/tests/test-cswap-setup.sh
set -uo pipefail

HERE="$(dirname "$(readlink -f "$0")")"
PIN="${CSWAP_SETUP_PIN:-1.5.0}"
CSWAP="${CSWAP_BIN:-$HOME/.local/bin/cswap}"   # where pipx (and uv) put the entry point; the same default as cswap-fleet.sh

case "${1:-}" in -h | --help | help) sed -n '2,8p' "$(readlink -f "$0")" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
source "$HERE/../../global/hooks/lib-portable.sh" 2>/dev/null && _is_native_windows && { echo "cswap-setup: Linux/WSL only for now (native Windows is CFG-1178)" >&2; exit 2; }

version_of() { "$1" --version 2>/dev/null | awk 'NR == 1 { print $NF }'; }   # `cswap 1.1.0` → 1.1.0
check() {  # 0 on the pin; 0 + WARNING on another version; 1 when the binary does not report one
    local v; v=$(version_of "$CSWAP")
    [ -n "$v" ] || { echo "cswap-setup: $CSWAP exists but 'cswap --version' printed nothing" >&2; return 1; }
    if [ "$v" = "$PIN" ]; then
        echo "cswap-setup: claude-swap $v at $CSWAP (the pinned version)"
    else
        echo "cswap-setup: WARNING — claude-swap $v at $CSWAP; the swap layer is built against $PIN. To pin: pipx install --force claude-swap==$PIN" >&2
    fi
}

if [ -x "$CSWAP" ]; then check; exit $?; fi
if ! command -v pipx >/dev/null 2>&1; then
    echo "cswap-setup: no cswap at $CSWAP and no pipx — install pipx (apt/dnf/brew: pipx), then run: pipx install claude-swap==$PIN" >&2; exit 2
fi
echo "cswap-setup: installing claude-swap==$PIN with pipx ..."
pipx install "claude-swap==$PIN" || { echo "cswap-setup: pipx install claude-swap==$PIN failed (rc $?)" >&2; exit 1; }
[ -x "$CSWAP" ] || { echo "cswap-setup: pipx finished but $CSWAP is missing — is $(dirname "$CSWAP") pipx's bin dir?" >&2; exit 1; }
check
