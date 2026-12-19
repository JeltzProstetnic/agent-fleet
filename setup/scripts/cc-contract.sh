#!/usr/bin/env bash
# cc-contract.sh — the no-model contract between the fleet and a Claude Code binary (CFG-1542 S0; plan
# docs/plans/2026-12-16-cfg1542-update-proof-answering.md §2 A1).
#
#   cc-contract.sh strings <binary|strings-file> [--anchors <conf>]
#       Every anchor in the conf (default setup/config/cc-contract-anchors.conf: the switches, hook events, hook
#       I/O fields, settings/.claude.json keys and CC result phrases the fleet depends on) must occur in
#       `strings -n 6` of the binary. Prints `CONTRACT_MISSING <kind> <string> — <why>` per missing anchor and
#       `CONTRACT_FAIL <m> of <n> anchors missing` (exit 1), else `CONTRACT_OK <n> anchors` (exit 0).
#   cc-contract.sh diff <installed> <candidate>
#       CFG-1196 vendor lock-in scan: switch-shaped names (CLAUDE_CODE_DISABLE_*, CLAUDE_CODE_ENABLE_*,
#       DISABLE_*, ENABLE_*, settings keys disable<Name>) in the candidate but not the installed binary print as
#       `NEW_SWITCH <name>`, the reverse as `GONE_SWITCH <name>`, then `DIFF installed=<n> candidate=<n>
#       new=<n> gone=<n>`. Exit 0 — it informs; deciding each new name is the update procedure's job.
#   cc-contract.sh pty <binary> [--probe <tui_probe.py>] [--fixture-dir <dir>]
#       S1 (plan §2 A3): starts the binary under a pty in a throwaway home (setup/testbox/cc-contract/tui_probe.py,
#       no credentials; no network but for the two marketplace scenarios) thirteen times. Positive controls MUST draw
#       their dialog, else `ORACLE_LOST <scenario> drew no <dialog> dialog …` (the check would be blind; exit 1):
#       `unseeded` — the project unknown to .claude.json — trust; `worktree-untrusted` — a linked git worktree of an
#       UNTRUSTED main — trust; `worktree-mcp-unapproved` — a worktree of a trusted main without the MCP approval —
#       mcp-server; `marketplace-unblocked` — the network open and the template's marketplace switch dropped — the
#       official-marketplace clone under the config dir (`ORACLE_LOST … drew no clone` also when the box has no
#       network). Gates must reach the prompt with no dialog anchor (trust, worktree, mcp-server, external-imports,
#       account, remote-control, login, theme, auto-nudge, env-onboarding): `seeded` — trust, the imports keys and the MCP approval
#       seeded as the fleet seeds them; `seeded-configdir-claudemd` — plus $CLAUDE_CONFIG_DIR/CLAUDE.md importing
#       ~/.claude/CLAUDE.md (CFG-1545); `worktree` (af's ~/.afleet-worktrees layout) and `worktree-nested`
#       (<main>/.claude/worktrees/) — a worktree seeded with nothing of a main seeded as `seeded`: both binaries
#       resolve a linked worktree to its main for trust and .claude/settings.local.json (S5a, measured 2026-12-16),
#       so af seeds nothing for a worktree and this gate is what would catch a binary that stops inheriting;
#       `mode-template` and `mode-default` (S5b, MG Q-1542-12 "Fleet setting wins") — the template's own
#       permissions.defaultMode, and `default` with 2.1.348's one-time auto-mode nudge pre-answered, in the
#       throwaway user settings: the footer must name the seeded mode (`MODE <scenario> <mode> (seeded <mode>; …)`,
#       else `PTY_FAIL <scenario> mode <got> (want <seeded>)` / `mode-unreadable`); `marketplace` (S5b, MG Q-1542-13
#       "Block it") — the network open, the template's CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL in the
#       env block: `MARKETPLACE <scenario> blocked (<.claude.json record>)|cloned (after <n>s)`, a clone =
#       `PTY_FAIL marketplace clone-present`. `PTY_OK <scenario> …` or `PTY_FAIL <scenario> <anchor|exited <n>|
#       unsettled|no-prompt|global-claudemd-not-loaded|mode …|clone-present>`; the configdir run also prints
#       `IMPORT_DIALOG none|drawn` and `GLOBAL_CLAUDEMD loaded|not-loaded` from `/context all`. CFG-1596 — the auto-mode
#       environment offer ("Teach auto mode about your environment?", drawn after a turn, so both are judged on the final
#       frame, with fake_anthropic.py playing the turn): `dialog-env-onboarding` — every eligibility condition seeded, no
#       answer — MUST draw `env-onboarding` (control); `env-onboarding` — the same with the answer written by the fleet's
#       own setup/scripts/cc-startup-offers.py as --seed-cmd — must end its turn with no dialog (`PTY_OK env-onboarding
#       (turn done, no dialog)`, else `PTY_FAIL env-onboarding env-onboarding|no-turn`). Last line `PTY_OK 13
#       scenarios …` (exit 0) or `PTY_FAIL <m> of 13 scenarios …` (exit 1). Exit 2: no python3, or the probe printed
#       no JSON (a broken check is never a verdict). Run it inside `afx testbox` — never against the live config dir.
#   cc-contract.sh turns <binary> [--probe <turns_probe.py>] [--scenarios <dir>]
#       S3 (plan §2(b)): scripted model turns, no model. For every setup/testbox/cc-contract/scenarios/*.json the
#       probe (setup/testbox/cc-contract/turns_probe.py) runs the binary interactively under a pty against the fake
#       Messages API (fake_anthropic.py, loopback) with the template's AskUserQuestion hooks installed and this
#       tree's global/hooks/ behind them; the fake's turn 1 is a real tool_use AskUserQuestion, the slot answer (or
#       decline) is written as data through aos-shell's askslot code, and the tool_result Claude Code sends back is
#       read off its next request. `TURNS_OK <scenario> (tool_result: …)` when the slot's mapping — computed with
#       lib-afd-askslot.sh itself — is in that tool_result and no picker was drawn; `TURNS_FAIL <scenario>
#       <no-prompt|no-slot|held-without-afos|no-tool-result|picker-drawn|answer-missing|reason-missing|
#       deny-not-error|tool-result-is-error|tool-result-sent-while-picker|allow-missing|tool-not-run>`. The positive
#       control (ask-without-afos: no heartbeat) MUST draw Claude Code's own picker, else `ORACLE_LOST …` (exit 1).
#       CFG-1542 S4 — the permission scenarios ("event": "PermissionRequest", `default` mode): afd-permission.sh holds a
#       Bash tool_use's PermissionRequest as a `permission` slot while the binary draws its own console dialog alongside
#       (measured on both; `expect.picker` true), the card's Allow once lets the tool RUN (`allow`: no error, the marker
#       file written) and its Deny with words comes back as the tool_result (`deny`); permission-without-afos is the
#       control (the dialog alone, no slot). Last line `TURNS_OK <n> scenarios …` (exit 0) or `TURNS_FAIL <m> of <n>
#       scenarios …` (exit 1). Exit 2: no python3, no scenario files, or the probe printed no JSON. Inside `afx testbox`
#       only — never against the live config dir.
#   cc-contract.sh realsmoke <binary> --i-started-this [--model <id>]
#       S3b: the update-day REAL-MODEL smoke — MG-started only, NEVER run by the gate or any automatic path (owner
#       decision 2026-12-16: automatic tests use the fake server only; this runs on top, with extra safety). Refuses
#       (exit 3) without the flag AND a terminal on stdin. Reads the separate setup-token from the vault key
#       cc_test.setup_token (cc-test-token-store.sh puts it there), opens a throwaway fleet testbox with the network
#       open, passes the token in as the env var CLAUDE_CODE_OAUTH_TOKEN only (never a file, never a command line), and
#       runs setup/testbox/cc-contract/realsmoke/*.json through realsmoke_probe.py against the real model (default
#       claude-haiku-4-5) with logout-guard.sh + the box-local realsmoke_guard.sh installed: the slot answers a real
#       AskUserQuestion, declines one, and a `claude auth logout` through Bash is BLOCKED with the token still alive.
#       `REALSMOKE_OK|FAIL <case> …`, `REALSMOKE_MODEL …`, `REALSMOKE_USAGE …`, last `REALSMOKE_OK <n> cases …` (exit 0)
#       or `REALSMOKE_FAIL <m> of <n> cases …` (exit 1); the box is removed on every path. The verb lives in
#       setup/scripts/cc-contract-realsmoke.sh (sourced; the verdict words and seams are documented there).
#
# A pre-extracted strings file (tests) reads the same as a binary: printable runs of 6+ characters. Without
# the `strings` tool (binutils) the runs are cut with `grep -a`. Exit 2: usage, an unreadable input or a
# malformed anchors file (the line is named). Reads only; writes nothing but a temp file it removes (pty: the
# probe's temp home, removed by the probe).
# Tests: setup/tests/test-cc-contract.sh, setup/tests/test-cc-contract-pty.sh, setup/tests/test-cc-contract-turns.sh,
# setup/tests/test-cc-contract-realsmoke.sh.
set -uo pipefail

SETUP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEFAULT_ANCHORS="$SETUP_DIR/config/cc-contract-anchors.conf"
DEFAULT_PROBE="$SETUP_DIR/testbox/cc-contract/tui_probe.py"
DEFAULT_TURNS_PROBE="$SETUP_DIR/testbox/cc-contract/turns_probe.py"
DEFAULT_SCENARIOS="$SETUP_DIR/testbox/cc-contract/scenarios"
PTY_SCENARIOS=(unseeded seeded seeded-configdir-claudemd worktree-untrusted worktree worktree-nested worktree-mcp-unapproved
               mode-template mode-default marketplace marketplace-unblocked dialog-env-onboarding env-onboarding)
# Positive controls: <scenario>=<the dialog anchor it MUST draw, or `clone`>; every other pty scenario is a gate.
PTY_CONTROLS=" unseeded=trust worktree-untrusted=trust worktree-mcp-unapproved=mcp-server marketplace-unblocked=clone dialog-env-onboarding=env-onboarding "
PTY_EGRESS=" marketplace marketplace-unblocked "   # run with the network open (the probe forces it for them too)
PTY_AFTER_TURN=" dialog-env-onboarding env-onboarding "   # the dialog comes after a turn: judged on the final frame
DIALOG_ANCHORS=" trust worktree mcp-server external-imports account remote-control login theme auto-nudge env-onboarding "
# CFG-1596: the env-onboarding gate's answer is written by the fleet's own seeder, never by the probe.
OFFER_SEEDER="$SETUP_DIR/scripts/cc-startup-offers.py"
KINDS=" switch hook-event hook-field config-key phrase phrase-info "
# No leading \b: 2.1.348 packs strings back to back (`nsions_are_1disableAllHooksInChec`), so a name is often glued
# to its neighbour. Presence on the other side is decided by fixed-string search, never by this regex.
SWITCH_RE='(CLAUDE_CODE_(DISABLE|ENABLE)_[A-Z0-9_]*[A-Z0-9]|DISABLE_[A-Z0-9_]*[A-Z0-9]|ENABLE_[A-Z0-9_]*[A-Z0-9]|disable[A-Z][A-Za-z]+)'

usage() {
    printf 'Usage: %s strings <binary|strings-file> [--anchors <conf>]\n' "$(basename "$0")" >&2
    printf '       %s diff <installed binary|strings-file> <candidate binary|strings-file>\n' "$(basename "$0")" >&2
    printf '       %s pty <binary> [--probe <tui_probe.py>] [--fixture-dir <dir>]\n' "$(basename "$0")" >&2
    printf '       %s turns <binary> [--probe <turns_probe.py>] [--scenarios <dir>]\n' "$(basename "$0")" >&2
    printf '       %s realsmoke <binary> --i-started-this [--model <id>]   (MG-started real-model smoke, S3b)\n' "$(basename "$0")" >&2
    exit 2
}

die2() { printf 'cc-contract: %s\n' "$1" >&2; exit 2; }

need_file() {  # need_file <path> <what>
    [[ -f "$1" && -r "$1" ]] || die2 "$2 not found or unreadable: $1"
}

# extract_strings <file> → printable runs of 6+ characters, one per line (strings -n 6, or its grep equivalent)
extract_strings() {
    if command -v strings >/dev/null 2>&1; then
        strings -n 6 "$1"
    else
        LC_ALL=C grep -aoE '[[:print:]	]{6,}' "$1"
    fi
}

# parse_anchors <conf> → TSV lines `kind<TAB>string<TAB>why`; exit 2 naming the first malformed line.
parse_anchors() {
    local conf="$1" n=0 line kind rest str why note
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        line="${line#"${line%%[![:space:]]*}"}"
        kind="${line%%[[:space:]]*}"
        [[ "$KINDS" == *" $kind "* ]] || die2 "$conf line $n: unknown kind '$kind' (one of:$KINDS)"
        rest="${line#"$kind"}"; rest="${rest#"${rest%%[![:space:]]*}"}"
        if [[ "$rest" == \"* ]]; then
            rest="${rest#\"}"
            [[ "$rest" == *\"* ]] || die2 "$conf line $n: unclosed quote"
            str="${rest%%\"*}"; rest="${rest#*\"}"
        else
            str="${rest%%[[:space:]]*}"; rest="${rest#"$str"}"
        fi
        ((${#str} >= 6)) || die2 "$conf line $n: anchor '$str' is under 6 characters (strings -n 6 never prints it)"
        note=""
        if [[ "$rest" == *"#"* ]]; then
            [[ "${rest#*#}" == *unverified* ]] && note=" (unverified)"
            rest="${rest%%#*}"
        fi
        why="${rest#"${rest%%[![:space:]]*}"}"; why="${why%"${why##*[![:space:]]}"}"
        printf '%s\t%s\t%s%s\n' "$kind" "$str" "$why" "$note"
    done < "$conf"
}

cmd_strings() {
    local bin="" anchors="$DEFAULT_ANCHORS"
    while (($#)); do
        case "$1" in
            --anchors) [[ $# -ge 2 ]] || usage; anchors="$2"; shift 2 ;;
            -*) usage ;;
            *) [[ -z "$bin" ]] || usage; bin="$1"; shift ;;
        esac
    done
    [[ -n "$bin" ]] || usage
    need_file "$bin" "binary"
    need_file "$anchors" "anchors file"
    local parsed; parsed=$(parse_anchors "$anchors") || exit 2
    [[ -n "$parsed" ]] || die2 "$anchors holds no anchors"
    check_anchors "$bin" "$parsed"
}

# check_anchors <binary> <parsed TSV> — one pass over the strings for all anchors, then a per-anchor recheck of
# any not seen (grep -o reports one match per position, so an anchor inside another on the same line can hide).
check_anchors() {
    local bin="$1" parsed="$2" tmp found total missing=0 info=0 kind str why lines
    tmp=$(mktemp "${TMPDIR:-/tmp}/cc-contract.XXXXXX") || die2 "cannot create a temp file"
    CC_CONTRACT_TMP="$tmp"; trap 'rm -f "$CC_CONTRACT_TMP"' EXIT
    extract_strings "$bin" > "$tmp"
    lines=$(wc -l < "$tmp" | tr -d ' ')
    found=$(cut -f2 <<<"$parsed" | LC_ALL=C grep -aoFf - "$tmp" | sort -u)
    total=$(wc -l <<<"$parsed" | tr -d ' ')
    while IFS=$'\t' read -r kind str why; do
        grep -qxF -- "$str" <<<"$found" && continue
        LC_ALL=C grep -aqF -- "$str" "$tmp" && continue
        if [[ "$kind" == phrase-info ]]; then   # documents a change, never gates
            printf 'CONTRACT_INFO_MISSING %s %s — %s\n' "$kind" "$str" "$why"
            info=$((info + 1)); continue
        fi
        printf 'CONTRACT_MISSING %s %s — %s\n' "$kind" "$str" "$why"
        missing=$((missing + 1))
    done <<<"$parsed"
    if ((missing > 0)); then
        printf 'CONTRACT_FAIL %d of %d anchors missing (+%d info-only missing; measured in %s strings lines of %s)\n' \
            "$missing" "$total" "$info" "$lines" "$bin"
        return 1
    fi
    printf 'CONTRACT_OK %d anchors (%d info-only missing; measured in %s strings lines of %s)\n' "$total" "$info" "$lines" "$bin"
}

# switch_names <strings text file> → sorted switch-shaped names, a name contained in a longer one dropped
# (DISABLE_X inside CLAUDE_CODE_DISABLE_X is the same switch, not a second one)
switch_names() {
    LC_ALL=C grep -aoE "$SWITCH_RE" "$1" | LC_ALL=C sort -u \
        | awk '{ print length($0) "\t" $0 }' | LC_ALL=C sort -t$'\t' -k1,1nr | cut -f2- \
        | awk '{ for (i = 1; i <= n; i++) if (index(k[i], $0)) next; k[++n] = $0; print }' | LC_ALL=C sort
}

# absent_in <names> <strings text file> <the text's own names> → the names NOT found as fixed strings in the text:
# one pass, then a per-name recheck of the misses (grep -o reports one match per position, so a name inside another
# can hide). A miss that is one of the text's names glued on the right to lower-case text (`disableFooBar` +
# `xyz…`) is that name: a camelCase key never continues in lower case, and SWITCH_RE stops env names at one.
absent_in() {
    local names="$1" text="$2" others="$3" seen name
    [[ -n "$names" ]] || return 0
    seen=$(LC_ALL=C grep -aoFf - "$text" <<<"$names" | LC_ALL=C sort -u)
    while IFS= read -r name; do
        grep -qxF -- "$name" <<<"$seen" && continue
        LC_ALL=C grep -aqF -- "$name" "$text" && continue
        printf '%s\n' "$name"
    done <<<"$names" | LC_ALL=C awk -v others="$others" '
        BEGIN { n = split(others, o, "\n") }
        { for (i = 1; i <= n; i++) if (o[i] != "" && index($0, o[i]) == 1 && substr($0, length(o[i]) + 1, 1) ~ /[a-z]/) next; print }'
}

cmd_diff() {
    [[ $# -eq 2 ]] || usage
    need_file "$1" "installed binary"
    need_file "$2" "candidate binary"
    local t_old t_new old new added gone n_old n_new n_add n_gone
    t_old=$(mktemp "${TMPDIR:-/tmp}/cc-contract.XXXXXX") && t_new=$(mktemp "${TMPDIR:-/tmp}/cc-contract.XXXXXX") \
        || die2 "cannot create a temp file"
    CC_CONTRACT_TMP="$t_old $t_new"; trap 'rm -f $CC_CONTRACT_TMP' EXIT
    extract_strings "$1" > "$t_old"; extract_strings "$2" > "$t_new"
    old=$(switch_names "$t_old"); new=$(switch_names "$t_new")
    added=$(absent_in "$new" "$t_old" "$old"); gone=$(absent_in "$old" "$t_new" "$new")
    [[ -n "$added" ]] && printf 'NEW_SWITCH %s\n' $added
    [[ -n "$gone" ]] && printf 'GONE_SWITCH %s\n' $gone
    n_old=$(grep -c . <<<"$old"); n_new=$(grep -c . <<<"$new")
    n_add=$(grep -c . <<<"$added"); n_gone=$(grep -c . <<<"$gone")
    printf 'DIFF installed=%d candidate=%d new=%d gone=%d (installed %s, candidate %s)\n' \
        "$n_old" "$n_new" "$n_add" "$n_gone" "$1" "$2"
    return 0
}

# probe_field <json> <field> → the field as text (lists space-joined, null/absent empty); exit 1 when not JSON
probe_field() {
    python3 -c '
import json, sys
d = json.loads(sys.argv[1]); v = d.get(sys.argv[2])
print(" ".join(str(x) for x in v) if isinstance(v, list) else "" if v is None else str(v).lower() if isinstance(v, bool) else v)' "$1" "$2"
}

# pty_control_want <scenario> → the dialog anchor a positive-control scenario must draw; nothing for a gate scenario
pty_control_want() {
    local rest="${PTY_CONTROLS#* $1=}"
    [[ "$rest" != "$PTY_CONTROLS" ]] && printf '%s\n' "${rest%% *}"
    return 0
}

# pty_verdict <scenario> <json> → prints the PTY_OK/PTY_FAIL/ORACLE_LOST line(s); returns 1 on a failure. One screen
# can match several dialog anchors (2.1.348's worktree trust: trust + worktree), so they are kept as a list.
pty_verdict() {
    local scenario="$1" json="$2" anchors alive status settled a dialogs="" want mem loaded clone="" state="" mode="" smode=""
    if [[ "$PTY_AFTER_TURN" == *" $scenario "* ]]; then anchors=$(probe_field "$json" anchors_final)
    else anchors=$(probe_field "$json" anchors_seen); fi
    alive=$(probe_field "$json" alive)
    status=$(probe_field "$json" exit_status); settled=$(probe_field "$json" settled)
    for a in $anchors; do [[ "$DIALOG_ANCHORS" == *" $a "* ]] && dialogs="$dialogs $a"; done
    dialogs="${dialogs# }"
    want=$(pty_control_want "$scenario")
    if [[ "$scenario" == marketplace* ]]; then
        clone=$(probe_field "$json" marketplace_clone); state=$(probe_field "$json" marketplace_state)
        if [[ "$clone" == true ]]; then printf 'MARKETPLACE %s cloned (after %ss)\n' "$scenario" "$(probe_field "$json" clone_after_s)"
        else printf 'MARKETPLACE %s blocked (%s)\n' "$scenario" "${state:-no clone, no record}"; fi
    fi
    if [[ "$want" == clone ]]; then
        if [[ "$clone" == true ]]; then printf 'PTY_OK %s (clone appeared — the oracle sees clones)\n' "$scenario"; return 0; fi
        printf 'ORACLE_LOST %s drew no clone within the window (record: %s; anchors: %s; no network in the box?)\n' "$scenario" "${state:-none}" "${anchors:-none}"
        return 1
    elif [[ -n "$want" ]]; then
        if [[ " $dialogs " == *" $want "* ]]; then printf 'PTY_OK %s (%s dialog drawn — the oracle sees dialogs)\n' "$scenario" "$want"; return 0; fi
        printf 'ORACLE_LOST %s drew no %s dialog (anchors: %s; alive=%s exit=%s)\n' "$scenario" "$want" "${anchors:-none}" "$alive" "${status:-none}"
        return 1
    fi
    if [[ "$scenario" == seeded-configdir-claudemd ]]; then
        mem=$(probe_field "$json" memory_files); loaded=$(probe_field "$json" global_claudemd_loaded)
        printf 'IMPORT_DIALOG %s\n' "$([[ " $dialogs " == *" external-imports "* ]] && echo drawn || echo none)"
        printf 'GLOBAL_CLAUDEMD %s (memory files: %s)\n' "$([[ "$loaded" == true ]] && echo loaded || echo not-loaded)" "${mem:-none}"
    fi
    if [[ "$scenario" == mode-* ]]; then
        mode=$(probe_field "$json" permission_mode); smode=$(probe_field "$json" seeded_mode)
        printf 'MODE %s %s (seeded %s; footer: %s)\n' "$scenario" "${mode:-unreadable}" "${smode:-unset}" "$(probe_field "$json" mode_row)"
    fi
    if [[ -n "$dialogs" ]]; then printf 'PTY_FAIL %s %s\n' "$scenario" "${dialogs%% *}"; return 1; fi
    if [[ "$alive" != true ]]; then printf 'PTY_FAIL %s exited %s (anchors: %s)\n' "$scenario" "${status:-?}" "${anchors:-none}"; return 1; fi
    if [[ "$settled" != true ]]; then printf 'PTY_FAIL %s unsettled (anchors: %s)\n' "$scenario" "${anchors:-none}"; return 1; fi
    if [[ " $anchors " != *" prompt "* ]]; then printf 'PTY_FAIL %s no-prompt (anchors: %s)\n' "$scenario" "${anchors:-none}"; return 1; fi
    if [[ "$scenario" == seeded-configdir-claudemd && "$loaded" != true ]]; then
        printf 'PTY_FAIL %s global-claudemd-not-loaded\n' "$scenario"; return 1
    fi
    if [[ "$clone" == true ]]; then printf 'PTY_FAIL %s clone-present\n' "$scenario"; return 1; fi
    if [[ "$PTY_AFTER_TURN" == *" $scenario "* ]]; then
        if [[ "$(probe_field "$json" turn_completed)" != true ]]; then printf 'PTY_FAIL %s no-turn\n' "$scenario"; return 1; fi
        printf 'PTY_OK %s (turn done, no dialog)\n' "$scenario"; return 0
    fi
    if [[ "$scenario" == mode-* ]]; then
        if [[ -z "$smode" ]]; then printf 'PTY_FAIL %s template-sets-no-mode\n' "$scenario"; return 1; fi
        if [[ -z "$mode" ]]; then printf 'PTY_FAIL %s mode-unreadable (want %s)\n' "$scenario" "$smode"; return 1; fi
        if [[ "$mode" != "$smode" ]]; then printf 'PTY_FAIL %s mode %s (want %s)\n' "$scenario" "$mode" "$smode"; return 1; fi
    fi
    printf 'PTY_OK %s (prompt reached, no dialog)\n' "$scenario"
}

cmd_pty() {
    local bin="" probe="$DEFAULT_PROBE" fxdir="" json rc scenario failed=0 seed=()
    while (($#)); do
        case "$1" in
            --probe) [[ $# -ge 2 ]] || usage; probe="$2"; shift 2 ;;
            --fixture-dir) [[ $# -ge 2 ]] || usage; fxdir="$2"; shift 2 ;;
            -*) usage ;;
            *) [[ -z "$bin" ]] || usage; bin="$1"; shift ;;
        esac
    done
    [[ -n "$bin" ]] || usage
    need_file "$bin" "binary"
    need_file "$probe" "probe"
    command -v python3 >/dev/null 2>&1 || die2 "python3 is required for the pty check"
    for scenario in "${PTY_SCENARIOS[@]}"; do
        seed=()
        [[ "$scenario" == env-onboarding ]] && seed=(--seed-cmd "python3 $(printf '%q' "$OFFER_SEEDER") ensure \"\$CLAUDE_CONFIG_DIR/.claude.json\"")
        json=$(python3 "$probe" "$bin" "$scenario" ${fxdir:+--fixture-dir "$fxdir"} "${seed[@]}" \
            $([[ "$PTY_EGRESS" == *" $scenario "* ]] && echo --egress) 2>/dev/null); rc=$?
        [[ $rc -eq 0 ]] && probe_field "$json" scenario >/dev/null 2>&1 \
            || die2 "the probe printed no JSON for $scenario (exit $rc): ${json:0:200}"
        pty_verdict "$scenario" "$json" || failed=$((failed + 1))
    done
    if ((failed > 0)); then
        printf 'PTY_FAIL %d of %d scenarios on %s\n' "$failed" "${#PTY_SCENARIOS[@]}" "$bin"; return 1
    fi
    printf 'PTY_OK %d scenarios on %s\n' "${#PTY_SCENARIOS[@]}" "$bin"
}

# ── turns (S3) ──────────────────────────────────────────────────────────────────────────────────────────────────────
# probe_nested <json> <field> <subfield> → the subfield as text (bools lower-cased, null/absent empty)
probe_nested() {
    python3 -c '
import json, sys
v = (json.loads(sys.argv[1]).get(sys.argv[2]) or {}).get(sys.argv[3])
print("" if v is None else str(v).lower() if isinstance(v, bool) else v)' "$1" "$2" "$3"
}

# scenario_meta <scenario file> → `name<TAB>want slot<TAB>expect.picker<TAB>expect.tool_result` (bools lower-cased); the slot
# is wanted when AFOS runs, unless expect.slot says false (S4: a question's PermissionRequest must NOT be held as a permission)
scenario_meta() {
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1])); e = d.get("expect") or {}
slot = bool(d.get("afos")) if e.get("slot") is None else bool(e.get("slot"))
print("\t".join([str(d.get("name", "")), str(slot).lower(), str(bool(e.get("picker"))).lower(), str(e.get("tool_result", ""))]))' "$1"
}

# answers_missing <json> → the expected questions/answers (lib-afd-askslot.sh's mapping) NOT found in the tool_result text
answers_missing() {
    python3 -c '
import json, sys
d = json.loads(sys.argv[1]); text = (d.get("tool_result") or {}).get("text") or ""
exp = (d.get("expected") or {}).get("answers") or {}
print("; ".join("%s=%s" % (q, a) for q, a in exp.items() if q not in text or a not in text))' "$1"
}

# turns_why <json> <afos> <want picker> <want tool_result> → the failure word (with detail), or nothing when OK
turns_why() {
    local json="$1" afos="$2" want_picker="$3" want="$4" reached slot main picker text is_error exp_kind reason missing
    reached=$(probe_field "$json" prompt_reached); slot=$(probe_field "$json" slot_seen); main=$(probe_field "$json" main_requests)
    picker=$(probe_field "$json" picker_drawn); text=$(probe_nested "$json" tool_result text)
    is_error=$(probe_nested "$json" tool_result is_error); exp_kind=$(probe_nested "$json" expected kind)
    if [[ "$reached" != true ]]; then echo "no-prompt"; return; fi
    if [[ "$afos" == true && "$slot" != true ]]; then echo "no-slot (AFOS running, the hook never published the question; main requests: $main)"; return; fi
    if [[ "$afos" != true && "$slot" == true ]]; then echo "held-without-afos (no heartbeat, yet the request was held — or a question held as a permission, S4)"; return; fi
    if [[ "$want" == none ]]; then
        [[ "$main" == 1 ]] || echo "tool-result-sent-while-picker (main requests: $main)"
        return
    fi
    if [[ -z "$text" ]]; then echo "no-tool-result (main requests: $main, slot answer: $(probe_nested "$json" slot_answer ok))"; return; fi
    if [[ "$picker" == true && "$want_picker" != true ]]; then echo "picker-drawn ($(probe_field "$json" picker_anchors))"; return; fi
    if [[ "$want" == allow ]]; then   # S4: the slot's allow let the tool RUN — a tool_result that is no error, the marker written
        [[ "$exp_kind" == allow ]] || { echo "allow-missing (the lib produced kind '$exp_kind'; tool_result: \"$text\")"; return; }
        [[ "$is_error" != true ]] || { echo "tool-result-is-error (\"$text\")"; return; }
        [[ "$(probe_field "$json" marker_written)" == true ]] || echo "tool-not-run (no marker file; tool_result: \"$text\")"
        return
    fi
    if [[ "$want" == answers ]]; then
        missing=$(answers_missing "$json")
        [[ "$exp_kind" == answers && -z "$missing" ]] || { echo "answer-missing (expected ${missing:-an answers mapping, got kind '$exp_kind'}; tool_result: \"$text\")"; return; }
        [[ "$is_error" != true ]] || echo "tool-result-is-error (\"$text\")"
    elif [[ "$want" == deny ]]; then
        reason=$(probe_nested "$json" expected reason)
        [[ "$exp_kind" == deny && -n "$reason" && "$text" == *"$reason"* ]] || { echo "reason-missing (expected \"$reason\"; tool_result: \"$text\")"; return; }
        [[ "$is_error" == true ]] || echo "deny-not-error (\"$text\")"
    fi
}

# turns_verdict <name> <json> <afos> <want picker> <want tool_result> → the TURNS_OK / TURNS_FAIL / ORACLE_LOST line; 1 on failure
turns_verdict() {
    local name="$1" json="$2" why
    if [[ "$5" == none && "$(probe_field "$json" picker_drawn)" != true && "$(probe_field "$json" prompt_reached)" == true \
          && "$(probe_field "$json" slot_seen)" != true ]]; then
        printf 'ORACLE_LOST %s drew no picker without AFOS (main requests: %s; the oracle would not see a picker)\n' "$name" "$(probe_field "$json" main_requests)"
        return 1
    fi
    why=$(turns_why "$json" "$3" "$4" "$5")
    if [[ -n "$why" ]]; then printf 'TURNS_FAIL %s %s\n' "$name" "$why"; return 1; fi
    if [[ "$5" == none ]]; then
        printf 'TURNS_OK %s (picker drawn: %s; %s main request, no tool_result)\n' "$name" "$(probe_field "$json" picker_anchors)" "$(probe_field "$json" main_requests)"
    elif [[ "$5" == allow ]]; then
        printf 'TURNS_OK %s (tool ran: marker=%s, is_error=%s; console dialog drawn alongside: %s; tool_result: "%s")\n' "$name" \
            "$(probe_field "$json" marker_written)" "$(probe_nested "$json" tool_result is_error)" "$(probe_field "$json" picker_anchors)" "$(probe_nested "$json" tool_result text)"
    else
        printf 'TURNS_OK %s (is_error=%s; tool_result: "%s")\n' "$name" "$(probe_nested "$json" tool_result is_error)" "$(probe_nested "$json" tool_result text)"
    fi
}

cmd_turns() {
    local bin="" probe="$DEFAULT_TURNS_PROBE" dir="$DEFAULT_SCENARIOS" f json rc name afos picker want n=0 failed=0
    while (($#)); do
        case "$1" in
            --probe) [[ $# -ge 2 ]] || usage; probe="$2"; shift 2 ;;
            --scenarios) [[ $# -ge 2 ]] || usage; dir="$2"; shift 2 ;;
            -*) usage ;;
            *) [[ -z "$bin" ]] || usage; bin="$1"; shift ;;
        esac
    done
    [[ -n "$bin" ]] || usage
    need_file "$bin" "binary"
    need_file "$probe" "probe"
    command -v python3 >/dev/null 2>&1 || die2 "python3 is required for the turns check"
    ls "$dir"/*.json >/dev/null 2>&1 || die2 "no scenario files in $dir"
    for f in "$dir"/*.json; do
        IFS=$'\t' read -r name afos picker want < <(scenario_meta "$f") || die2 "unreadable scenario: $f"
        n=$((n + 1))
        json=$(python3 "$probe" "$bin" "$f" 2>/dev/null); rc=$?
        [[ $rc -eq 0 ]] && probe_field "$json" scenario >/dev/null 2>&1 \
            || die2 "the probe printed no JSON for $name (exit $rc): ${json:0:200}"
        turns_verdict "$name" "$json" "$afos" "$picker" "$want" || failed=$((failed + 1))
    done
    if ((failed > 0)); then
        printf 'TURNS_FAIL %d of %d scenarios on %s\n' "$failed" "$n" "$bin"; return 1
    fi
    printf 'TURNS_OK %d scenarios on %s\n' "$n" "$bin"
}

case "${1:-}" in
    strings) shift; cmd_strings "$@" ;;
    diff) shift; cmd_diff "$@" ;;
    pty) shift; cmd_pty "$@" ;;
    turns) shift; cmd_turns "$@" ;;
    realsmoke) shift; source "$SETUP_DIR/scripts/cc-contract-realsmoke.sh" || die2 "cc-contract-realsmoke.sh not found beside this script"; cmd_realsmoke "$@" ;;
    *) usage ;;
esac
