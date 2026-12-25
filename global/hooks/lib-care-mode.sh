#!/usr/bin/env bash
# lib-care-mode.sh — the caretaker's work mode: tokens burn|save × compute warm|cold (CFG-1761), beside lib-care.sh.
#
# The owner 2026-12-25: "caretakers must try to keep sessions busy with unattended work from backlog if ordered to burn
# tokens, just as it has to keep the gpus warm if ordered to make good use of compute. in other situations the order may be
# save tokens but keep gpus warm, or even vice versa. for all combinations between (high or low on tokens, compute) it should
# be easy to find a better recepie than just letting everything idle." The recipes (Q-CFG-1761, approved as written) are in
# care_mode_recipe and in session-care.md §Work modes.
# State: $CARE_MODE_FILE (default ~/.afd-care.mode, beside ~/.afd-care — NOT in the care state dir, which every arming
# wipes: the mode is the user's standing order and persists until the user changes it, across shifts and `care off`), one
# line "<burn|save> <warm|cold> <epoch set> <by>", by = hook (the user's typed words), cmd (afx care mode), or another
# caller's word. No file, or a malformed one, = save+warm, the default (the least surprising: nothing new is started, what
# runs keeps running) — every reader says so. Writes go through the care lock (lib-care.sh care_locked) and into the AFK log
# as `care-mode by=<by> tokens=<t> compute=<c> from=<old tag>`.
# The user's words: care_mode_match reads a typed line in pure bash (it runs on every Enter through care_on_prompt) — 'burn
# tokens' / 'save tokens' set the tokens axis, 'keep the GPUs warm' / 'free the GPUs' the compute axis (any case, gpu or
# gpus); a phrase preceded by a negation (not, never, don't, no, without, up to two words before it) is no order, both
# phrases of one axis in one line are no order for that axis, a line over 300 chars (a pasted text) is never one.
# Sourced by lib-care.sh (soft: a missing file leaves care itself working, the mode functions absent), care-watch.sh
# (hard: CARE_WATCH_BROKEN) and care-gpu.sh. Knobs: CARE_MODE_FILE; lib-care.sh's CARE_STATE_DIR, CARE_LOG, CARE_FLOCK,
# CARE_LOCK_WAIT. Tests: setup/tests/test-care-mode.sh, test-care-watch.sh (the watch's CARE_MODE and idle lines).

care_mode_paths() { CARE_MF="${CARE_MODE_FILE:-$HOME/.afd-care.mode}"; }

# care_mode_read — CARE_MODE_T (burn|save), CARE_MODE_C (warm|cold), CARE_MODE_AT (epoch), CARE_MODE_BY, CARE_MODE_SRC
# (file | default); 0 from the file, 1 for the default (none, or malformed)
care_mode_read() {
    local t="" c="" at="" by="" rest
    care_mode_paths
    CARE_MODE_T=save CARE_MODE_C=warm CARE_MODE_AT="" CARE_MODE_BY="" CARE_MODE_SRC=default
    { read -r t c at by rest < "$CARE_MF"; } 2>/dev/null || return 1
    [[ ( "$t" == burn || "$t" == save ) && ( "$c" == warm || "$c" == cold ) && "$at" =~ ^[0-9]+$ && -n "$by" ]] || return 1
    CARE_MODE_T=$t CARE_MODE_C=$c CARE_MODE_AT=$at CARE_MODE_BY=$by CARE_MODE_SRC=file
}

care_mode_tag() { care_mode_read || true; echo "$CARE_MODE_T+$CARE_MODE_C"; }   # "burn+warm" — reads the file each time

# care_mode_recipe <burn|save> <warm|cold> — the approved recipe, one sentence (Q-CFG-1761)
care_mode_recipe() {
    case "$1+$2" in
        burn+warm) echo "every idle session gets backlog work, parallel builders allowed, GPU queues kept full" ;;
        burn+cold) echo "builders yes, no GPU jobs started" ;;
        save+warm) echo "no new agents, sessions do only due items, GPU batch jobs (renders, training) kept running" ;;
        save+cold) echo "only due items and the user's messages, nothing started" ;;
    esac
}

# _care_mode_by <by> — who set it, in words
_care_mode_by() { case "$1" in hook) echo "the user's words" ;; cmd) echo "afx care mode" ;; *) echo "$1" ;; esac; }

# care_mode_text — after care_mode_read: the CARE_MODE line's body, "<tag> — <recipe>; set HH:MM by <who>, kept until changed
# (afx care mode <burn|save> <warm|cold>)", or for the default "<tag> (default: no mode was ever set) — <recipe>; …"
care_mode_text() {
    local hm r; r=$(care_mode_recipe "$CARE_MODE_T" "$CARE_MODE_C")
    if [[ "$CARE_MODE_SRC" == file ]]; then
        printf -v hm '%(%H:%M)T' "$CARE_MODE_AT"
        echo "$CARE_MODE_T+$CARE_MODE_C — $r; set $hm by $(_care_mode_by "$CARE_MODE_BY"), kept until changed (afx care mode <burn|save> <warm|cold>)"
    else
        echo "$CARE_MODE_T+$CARE_MODE_C (default: no mode was ever set) — $r; the user's words set it (burn tokens / save tokens / keep the GPUs warm / free the GPUs), or afx care mode <burn|save> <warm|cold>"
    fi
}

# care_mode_brief — for the CARE_ARMED / CARE_ACTIVE / CARE_TAKEOVER lines: "burn+warm — <recipe>; set HH:MM by <who>" or
# "save+warm (default, never set) — <recipe>"
care_mode_brief() {
    local hm r
    care_mode_read || true; r=$(care_mode_recipe "$CARE_MODE_T" "$CARE_MODE_C")
    if [[ "$CARE_MODE_SRC" == file ]]; then printf -v hm '%(%H:%M)T' "$CARE_MODE_AT"; echo "$CARE_MODE_T+$CARE_MODE_C — $r; set $hm by $(_care_mode_by "$CARE_MODE_BY")"
    else echo "$CARE_MODE_T+$CARE_MODE_C (default, never set) — $r"; fi
}

# care_mode_set <burn|save|""> <warm|cold|""> <by> — set one or both axes (an empty or other word keeps that axis) under the
# care lock; prints one CARE_MODE line (… unchanged when nothing changed; FAILED when the lock is busy or the write failed)
care_mode_set() {
    local rc=0
    care_paths; care_mode_paths
    care_locked _care_mode_set_locked "$@" || rc=$?
    (( rc != CARE_LOCK_BUSY )) || echo "CARE_MODE: FAILED — the care lock is busy (or flock is missing); the mode is unchanged. Run afx care mode again."
    return 0
}
_care_mode_set_locked() {
    local t="${1:-}" c="${2:-}" by="${3:-cmd}" old now tmp
    care_mode_read || true
    old="$CARE_MODE_T+$CARE_MODE_C"
    [[ "$t" == burn || "$t" == save ]] || t="$CARE_MODE_T"
    [[ "$c" == warm || "$c" == cold ]] || c="$CARE_MODE_C"
    if [[ "$CARE_MODE_SRC" == file && "$t+$c" == "$old" ]]; then
        tmp=$(care_mode_text); echo "CARE_MODE $t+$c unchanged — ${tmp#* — }"; return 0
    fi
    printf -v now '%(%s)T' -1
    tmp="$CARE_MF.tmp.$$"
    if ! { printf '%s %s %s %s\n' "$t" "$c" "$now" "$by" > "$tmp" && mv -f "$tmp" "$CARE_MF"; } 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null
        echo "CARE_MODE: FAILED — $CARE_MF could not be written; the mode is unchanged ($old)."; return 0
    fi
    care_log "care-mode by=$by tokens=$t compute=$c from=$old"
    care_mode_read || true
    echo "CARE_MODE $(care_mode_text)"
}

# care_mode_match <prompt> — CARE_MODE_WORDS_T (burn|save|"") and CARE_MODE_WORDS_C (warm|cold|"") from the user's phrases in
# the line; 0 when at least one axis is ordered. Pure bash.
_CARE_MODE_NEG='(^|[^a-z])(not|never|don'"'"'t|dont|no|without)( +[a-z]+){0,2} +$'
care_mode_match() {
    local t="${1-}" b=0 s=0 w=0 f=0
    CARE_MODE_WORDS_T="" CARE_MODE_WORDS_C=""
    (( ${#t} <= 300 )) || return 1
    t="${t,,}"; t="${t//[[:space:]]/ }"
    _care_mode_phrase "$t" "burn tokens" && b=1
    _care_mode_phrase "$t" "save tokens" && s=1
    { _care_mode_phrase "$t" "keep the gpus warm" || _care_mode_phrase "$t" "keep the gpu warm"; } && w=1
    { _care_mode_phrase "$t" "free the gpus" || _care_mode_phrase "$t" "free the gpu"; } && f=1
    (( b && ! s )) && CARE_MODE_WORDS_T=burn
    (( s && ! b )) && CARE_MODE_WORDS_T=save
    (( w && ! f )) && CARE_MODE_WORDS_C=warm
    (( f && ! w )) && CARE_MODE_WORDS_C=cold
    [[ -n "$CARE_MODE_WORDS_T$CARE_MODE_WORDS_C" ]]
}
# _care_mode_phrase <lower-cased text> <phrase> — the phrase occurs, and its first occurrence is not negated just before it
_care_mode_phrase() {
    local before
    [[ "$1" == *"$2"* ]] || return 1
    before="${1%%"$2"*}"
    [[ "$before" =~ $_CARE_MODE_NEG ]] && return 1
    return 0
}

# care_mode_start_line — the watch, right after CARE_START: the shift's mode (the default said so), marked in the seen file so
# care_mode_events repeats nothing for it
care_mode_start_line() {
    care_mode_read || true
    echo "CARE_MODE $(care_mode_text)"
    mkdir -p "$CARE_D" 2>/dev/null; printf 'mode %s+%s\n' "$CARE_MODE_T" "$CARE_MODE_C" >> "$CARE_D/seen" 2>/dev/null || true
}

# care_mode_events — (S is emit's) CARE_MODE once per change of the mode file: the mark "mode <tag>" is the mode last told; a
# mode file never told is told at the first poll; no file and no mark = the default, said at CARE_START — silent
care_mode_events() {
    local cur k old=""
    care_mode_read || true
    cur="mode $CARE_MODE_T+$CARE_MODE_C"
    for k in "${!S[@]}"; do [[ "$k" == "mode "* ]] && old="$k"; done
    [[ -z "$old" && "$CARE_MODE_SRC" == default ]] && return 0
    [[ "$old" == "$cur" ]] && return 0
    [[ -n "$old" ]] && unset 'S[$old]'
    S["$cur"]=1
    echo "CARE_MODE $(care_mode_text)"
    return 0
}
