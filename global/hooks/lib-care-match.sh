#!/usr/bin/env bash
# lib-care-match.sh — what counts as a `care` command (CFG-1021). Sourced by lib-care.sh only.
#
# care_match tells, in pure bash, whether a prompt is a care command (it runs on every Enter);
# care_resolve_words turns the words after `care` into a restart threshold and a scope (registry
# projects, as remote-session.sh resolves them); care_caretakers names the intended caretakers.
# Knobs: CARE_REGISTRY (default: the config repo's registry.md), CARE_CARETAKERS.

# care_match <prompt> — CARE_MATCH = arm | off | "" and CARE_WORDS (an array) = the words after
# `care`. The WHOLE message must be the command: surrounding whitespace, any case, a trailing . or !
# allowed. A long prompt is rejected by its length first.
_CARE_RE_WORDS='^ *care( .*)?$'
_CARE_RE_BARE='^ *care[.!]+ *$'
care_match() {
    local t="${1-}" rest=""
    CARE_MATCH="" CARE_WORDS=()
    (( ${#t} <= 300 )) || return 0
    t="${t,,}"; t="${t//[[:space:]]/ }"
    if [[ "$t" =~ $_CARE_RE_WORDS ]]; then rest="${BASH_REMATCH[1]-}"
    elif ! [[ "$t" =~ $_CARE_RE_BARE ]]; then return 0; fi
    while [[ "$rest" == *[.!\ ] ]]; do rest="${rest%?}"; done
    read -r -a CARE_WORDS <<< "$rest" || true
    if [[ "${#CARE_WORDS[@]}" -eq 1 && "${CARE_WORDS[0]}" == off ]]; then CARE_MATCH=off; return 0; fi
    CARE_MATCH=arm
    return 0
}

# care_registry_rows — "name|dir" for every project of the registry (CARE_REGISTRY, else the config
# repo's registry.md), parsed as afleet-lib.sh's parse_registry reads it (P1-P5 rows, ~ = $HOME).
care_registry_rows() {
    local reg="${CARE_REGISTRY:-}"
    if [[ -z "$reg" ]] && source "$(dirname "${BASH_SOURCE[0]}")/lib-detect-repo.sh" 2>/dev/null; then
        reg="$(_detect_config_repo)/registry.md"
    fi
    [[ -f "$reg" ]] || return 0
    awk -F'|' -v h="$HOME" '/^\|/ {
        p = $3; gsub(/^[ \t]+|[ \t]+$/, "", p); if (p !~ /^P[1-5]$/) next
        n = $2; d = $5; gsub(/^[ \t]+|[ \t]+$/, "", n); gsub(/^[ \t]+|[ \t]+$/, "", d); gsub(/`/, "", d)
        sub(/^~/, h, d); sub(/\/+$/, "", d); if (n != "" && d != "") print n "|" d }' "$reg" 2>/dev/null
}

# care_resolve_project <word> <rows> — the label (dir basename) of the project <word> names, as
# remote-session.sh resolves it: exact name, else a unique prefix, ignoring case; 1 for none/ambiguous.
care_resolve_project() {
    local m
    m=$(awk -F'|' -v w="$1" 'tolower($1) == tolower(w) { print; exit }' <<< "$2")
    [[ -n "$m" ]] || m=$(awk -F'|' -v w="$1" 'index(tolower($1), tolower(w)) == 1' <<< "$2")
    [[ -n "$m" && "$m" != *$'\n'* ]] || return 1
    m="${m#*|}"
    echo "${m##*/}"
}

# care_resolve_words <word…> — CARE_NEW_THRESHOLD / CARE_NEW_SCOPE / CARE_NEW_AT_AFK: each word is a threshold 50–90 (an
# optional %; CFG-1458), `afk` (the shift waits for AFK) or a registry project; 1 for any other word or a second threshold (a sentence, not a command).
care_resolve_words() {
    local w label rows="" loaded=0
    CARE_NEW_THRESHOLD="" CARE_NEW_SCOPE="" CARE_NEW_AT_AFK=""
    for w in "$@"; do
        # the owner 2026-12-20: the shift starts at once unless the user explicitly says it waits for AFK — `care … afk`
        if [[ "$w" == afk ]]; then CARE_NEW_AT_AFK=1; continue; fi
        if [[ "$w" =~ ^(5[0-9]|6[0-9]|7[0-9]|8[0-9]|90)%?$ ]]; then
            [[ -z "$CARE_NEW_THRESHOLD" ]] || return 1
            CARE_NEW_THRESHOLD="${BASH_REMATCH[1]}"
            continue
        fi
        (( loaded )) || { rows=$(care_registry_rows); loaded=1; }
        label=$(care_resolve_project "$w" "$rows") || return 1
        [[ " $CARE_NEW_SCOPE " == *" $label "* ]] || CARE_NEW_SCOPE="${CARE_NEW_SCOPE:+$CARE_NEW_SCOPE }$label"
    done
    return 0
}

# care_caretakers — the projects meant to caretake: CARE_CARETAKERS (the install's list, set in the settings env —
# setup/config/settings.json; CFG-1571), else the config repo and a dedicated `caretaker` project.
care_caretakers() {
    local repo=""
    if [[ -n "${CARE_CARETAKERS:-}" ]]; then echo "$CARE_CARETAKERS"; return 0; fi
    source "$(dirname "${BASH_SOURCE[0]}")/lib-detect-repo.sh" 2>/dev/null && repo=$(basename "$(_detect_config_repo)")
    echo "${repo:+$repo }caretaker"
}
