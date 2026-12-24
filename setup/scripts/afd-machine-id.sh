#!/usr/bin/env bash
# afd-machine-id.sh — the ONE fleet machine id this host speaks as to the AFD server (CFG-1664 S0, review H3).
# Usage: bash afd-machine-id.sh            prints the id; exit 1 (nothing printed) when none can be derived
#        bash afd-machine-id.sh --explain  prints "<id> <why>"
# Rule: the machine overlay (sync-lib/common.sh detect_machine_dir: FLEET_MACHINE, else machine-map.conf) names the
# id — unless the overlay dir holds a file `afd-machine`: its first line is the id, or `@hostname` = this host's
# short lowercase hostname (an overlay several machines share — steamos: both Decks must have distinct ids, never
# the overlay's name). No overlay → the short lowercase hostname. Lowercase, the first dot-label, [a-z0-9-].
# This is the WRITERS' source (vault-manage.sh deploy_afd_token and sync-lib/deploy.sh deploy_afd_machine write it
# into ~/.afd-env as AFD_MACHINE); the readers (the afd client, afleet.sh) read ~/.afd-env and never derive an id —
# SCHED_MACHINE is the overlay's name and is NOT an id. MACHINE_OVERRIDE="host:user" (tests) decides host and map.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
EXPLAIN=0
[[ "${1:-}" == --explain ]] && EXPLAIN=1

norm() {  # <name> → lowercase first label, [a-z0-9-] only (anything else, "_" included, becomes "-")
    local n="${1%%.*}"
    n="${n,,}"
    n="${n//[^a-z0-9-]/-}"
    printf '%s' "$n"
}

host_name() {
    if [[ -n "${MACHINE_OVERRIDE:-}" ]]; then printf '%s' "${MACHINE_OVERRIDE%%:*}"; return; fi
    hostname 2>/dev/null || cat /etc/hostname 2>/dev/null || cat /proc/sys/kernel/hostname 2>/dev/null || echo ""
}

overlay=""
if [[ -f "$ROOT/sync-lib/common.sh" ]]; then
    overlay=$( set +eu; SCRIPT_DIR="$ROOT"; GLOBAL_DIR="$ROOT/global"
        source "$ROOT/sync-lib/common.sh" >/dev/null 2>&1 || exit 0
        detect_machine_dir 2>/dev/null ) || overlay=""
fi

id=""; why=""; fallback=0
marker="$ROOT/setup/config/machines/${overlay:-/}/afd-machine"
if [[ -n "$overlay" && -f "$marker" ]]; then
    # the first line that is not blank or a comment, its trailing comment and whitespace stripped
    first=$(sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//' "$marker" | grep -m1 . || true)
    if [[ "$first" == "@hostname" ]]; then
        id=$(norm "$(host_name)"); why="overlay $overlay is shared (afd-machine: @hostname): the short hostname"
    elif [[ -n "$first" ]]; then
        id=$(norm "$first"); why="overlay $overlay names it in afd-machine"
    fi
fi
if [[ -z "$id" && -n "$overlay" ]]; then id=$(norm "$overlay"); why="the machine overlay"; fi
if [[ -z "$id" ]]; then id=$(norm "$(host_name)"); why="no machine overlay matches: the short hostname"; fallback=1; fi
[[ -n "$id" && "$id" != unknown ]] || exit 1
if (( EXPLAIN )); then printf '%s %s\n' "$id" "$why"; else printf '%s\n' "$id"; fi
exit $(( fallback ? 10 : 0 ))
