#!/usr/bin/env bash
# tmp-inode-check.sh — /tmp inode use, and its top consumers when it runs high (CFG-1767).
#
# 2026-12-25 on the Z8: /tmp is a tmpfs with 1,048,576 inodes; it hit 100 % twice (16:2x, 16:4x) — ~788k inodes
# were one project's `pytest -n 8` basetemps (/tmp/pytest-of-<user>), ~117k finished builder boxes' clones — and at
# 100 % every session's temp writes failed ("No space left on device" from git clones). The SessionStart check
# (global/hooks/checks/32-tmp-inodes.sh) and the caretaker's watch (care-watch.sh, with --once) surface the line.
#
# Usage: tmp-inode-check.sh             at or above TMP_INODES_PCT one line, else nothing:
#                                         TMP_INODES: <pct>% — top: <dir> (<n> files), … [— scan cut at <t> s] — <advice>
#        tmp-inode-check.sh --pct       the use percentage alone (nothing when the filesystem counts no inodes)
#        tmp-inode-check.sh --once <f>  as the first, but told once per crossing and again per 5-point rise; <f>
#                                       holds the last told %, removed when use drops below the threshold
# A consumer is an entry directly under the root, counted with everything below it on the same filesystem (find
# -xdev, one pass, cut at TMP_INODES_TIMEOUT); the files directly in the root count together as one.
# Env: TMP_ROOT (default /tmp; tests pass a fixture dir), TMP_INODES_PCT (80), TMP_INODES_TIMEOUT (s, 10).
# Always exit 0, whatever fails: a hook and the care watch call it (fails open).
set -uo pipefail

ROOT="${TMP_ROOT:-/tmp}"
TH="${TMP_INODES_PCT:-80}"; [[ "$TH" =~ ^[0-9]+$ ]] || TH=80
TO="${TMP_INODES_TIMEOUT:-10}"; [[ "$TO" =~ ^[1-9][0-9]*$ ]] || TO=10
STEP=5   # --once: a rise of this many points since the last told is told again

# ti_pct — the root filesystem's inode use in %, as df -i reports it; nothing when unknown
ti_pct() {
    [[ -d "$ROOT" ]] || return 0
    df -iP -- "$ROOT" 2>/dev/null | awk 'NR == 2 { sub(/%$/, "", $5); if ($5 ~ /^[0-9]+$/) print $5 }'
}

# ti_top — TI_TOP: "<count>\t<name>" lines for the top 3 consumers, biggest first ("*" = the files directly in the
# root); TI_CUT=1 when the scan hit its timeout (the counts are then partial). Not in a subshell: it sets globals.
ti_top() {
    local raw   # in memory, never a temp file: this runs when /tmp is (nearly) out of inodes
    TI_TOP="" TI_CUT=""
    raw="$( { timeout -k 2 "$TO" find "$ROOT" -xdev -mindepth 1 -printf '%d\t%y\t%P\n' 2>/dev/null; printf 'RC\t%s\n' "$?"; } \
        | awk -F'\t' '$1 == "RC" { print; next } $1 == 1 { if ($2 != "d") n["*"]++; next } { sub(/\/.*/, "", $3); n[$3]++ }
                      END { for (k in n) printf "%d\t%s\n", n[k], k }')"
    [[ "$raw" =~ (^|$'\n')RC$'\t'(124|137)($'\n'|$) ]] && TI_CUT=1
    TI_TOP="$(printf '%s\n' "$raw" | grep -v '^RC'$'\t' | sort -t$'\t' -k1,1nr | head -n 3)"
}

# ti_line <pct> — the one TMP_INODES line
ti_line() {
    local pct="$1" n k top="" cut=""
    ti_top
    while IFS=$'\t' read -r n k; do
        [[ -n "$k" ]] || continue
        if [[ "$k" == "*" ]]; then top="${top:+$top, }$ROOT ($n top-level files)"
        else top="${top:+$top, }$ROOT/$k ($n files)"; fi
    done <<< "$TI_TOP"
    [[ -n "$TI_CUT" ]] && cut=" — scan cut at $TO s, counts partial"
    printf 'TMP_INODES: %s%% — top: %s%s — at 100 %% every temp write fails; big pytest runs take --basetemp on disk (~/.cache/<project>-pytest), finished boxes go with afx testbox gc (CFG-1767)\n' \
        "$pct" "${top:-none found}" "$cut"
}

# ti_once <pct> <file> — 0 when this reading is to be told (and recorded), 1 when it was told already
ti_once() {
    local pct="$1" f="$2" last=""
    [[ -f "$f" ]] && read -r last < "$f"
    [[ "$last" =~ ^-?[0-9]+$ ]] && (( pct < last + STEP )) && return 1
    mkdir -p -- "$(dirname -- "$f")" 2>/dev/null
    printf '%s\n' "$pct" > "$f" 2>/dev/null
    return 0
}

main() {
    local pct; pct="$(ti_pct)"
    if [[ "${1:-}" == --pct ]]; then [[ -n "$pct" ]] && printf '%s\n' "$pct"; return 0; fi
    if [[ -z "$pct" ]] || (( pct < TH )); then
        [[ "${1:-}" == --once && -n "${2:-}" ]] && rm -f -- "$2"
        return 0
    fi
    if [[ "${1:-}" == --once ]]; then
        [[ -n "${2:-}" ]] || return 0
        ti_once "$pct" "$2" || return 0
    fi
    ti_line "$pct"
}

main "$@"
exit 0
