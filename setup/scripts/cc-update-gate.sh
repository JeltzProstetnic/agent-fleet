#!/usr/bin/env bash
# cc-update-gate.sh — the contract gate before a Claude Code update (CFG-1542 S2; MG Q-1542-2 2026-12-16 "Refuse,
# override flag"). cc-update.sh runs it as Phase 0.5, BEFORE Phase 1 backs anything up: a candidate that fails the
# fleet's no-model contract (setup/scripts/cc-contract.sh) is never installed; only cc-update.sh's
# --accept-contract-failure "<reason>" installs anyway, and that is logged there. cc-update-fleet.sh runs it once on the
# driver and ships the output as the remote wrapper's --contract-verdict. Verb: `afx cc-update-gate`.
#
#   cc-update-gate.sh platform [<uname -s> <uname -m>]
#       The npm platform package suffix for this machine: linux-x64, linux-arm64, darwin-x64, darwin-arm64, win32-x64,
#       win32-arm64 (glibc assumed; CC_GATE_PLATFORM overrides, e.g. linux-x64-musl). cc-update.sh itself never resolves
#       a platform — npm's postinstall picks the optional dependency — so this is the one place that maps it.
#   cc-update-gate.sh fetch <x.y.z>
#       `npm pack @anthropic-ai/claude-code-<platform>@<v>` into a temp dir — the PLATFORM package: the main package's
#       tarball carries a 500-byte shim (measured 2026-09-23) while the platform tarball IS the ELF — its sha512 compared
#       with the registry's `dist.integrity` (a mismatch leaves nothing in the cache), extracted to
#       $CC_CANDIDATES_DIR/<v>/package/claude (default ~/.cache/cfg-agent-fleet/cc-candidates), the tarball dropped, the
#       integrity recorded in <v>/.integrity, then the cache pruned to the newest CC_CANDIDATES_KEEP versions. A cached
#       version is not downloaded again. Prints `GATE candidate: <path> (…)`.
#   cc-update-gate.sh run <x.y.z> [--installed <binary>] [--candidate <binary>] [--here]
#       The gate. In order, stopping at the first failure:
#         box      podman must be here (the candidate is EXECUTED only inside a throwaway fleet testbox), or --here:
#                  run the executing checks in the fleet testbox this already runs in (/etc/fleet-testbox +
#                  FLEET_TESTBOX=1; exit 2 outside one). Checked first, so a machine that cannot gate downloads nothing.
#         fetch    --candidate <binary> (cc-update.sh's --binary, the fleet's staged ELF) is gated as is; else the
#                  cached <v>, else `fetch`.
#         strings  cc-contract.sh strings <candidate> — a byte scan on the host, the binary never runs.
#         diff     cc-contract.sh diff <installed> <candidate> — informational: NEW_SWITCH/GONE_SWITCH lines are printed
#                  for the operator, never a failure; skipped with a note when no --installed binary is given.
#         version  <candidate> --version inside the box must name <v>.
#         pty      cc-contract.sh pty <candidate> inside the box (S1: a seeded start draws no dialog; controls alive).
#         turns    cc-contract.sh turns <candidate> inside the box (S3: AskUserQuestion answered from the AFOS slot).
#       The box: `testbox.sh new <name> --git <this repo> --branch <name> --dir <tmp> --ro <candidate's dir>` (a local
#       clone of this tree at HEAD — nothing can be pushed from it; the candidate read-only at its own path), `exec`
#       per check, `rm` afterwards (also on failure). Last line, always: `CONTRACT_GATE PASS <v>` (exit 0) or
#       `CONTRACT_GATE FAIL <v>: <check> — <detail>; protects <what the check protects>` (exit 1).
#       Exit 2: usage, --here outside a box, cc-contract.sh or a given candidate missing (a broken gate is no verdict).
#   Sourced by cc-update.sh (`source cc-update-gate.sh` — the dispatcher does not run then) for its Phase 0.5:
#       gate_phase05 reads the wrapper's TARGET_VERSION, CURRENT_VERSION, ENTRY_TYPE/ENTRY_POINT, BINARY_SRC, DRY_RUN,
#       ACCEPT_CONTRACT_REASON, CONTRACT_VERDICT_FILE, MIRROR_DIR; prints the Phase 0.5 report and sets GATE_VERDICT.
#       A DOWNGRADE (target < installed, sort -V; the same version is not one) is NOT gated: `CONTRACT_GATE SKIPPED <v>:
#       downgrade from <installed> — the contract gates upgrades only` — the contract can never pass on an older binary
#       (S0: 2.1.280 lacks two later switches), and the emergency rollback must keep its escape hatch. Otherwise the
#       verdict comes from --contract-verdict <file> (a gated driver's output; it must name this target, and a SKIPPED
#       one on what is an upgrade here is a FAIL) or from `${CC_UPDATE_GATE:-this script} run <v> …`. PASS/SKIPPED →
#       0; FAIL → --accept-contract-failure "<reason>" prints CONTRACT_GATE OVERRIDE and returns 0, else REFUSED, 4.
#       Every real run logs its verdict (and an override with its reason) to $MIRROR_DIR/cc-update.log; --dry-run
#       logs nothing.
# Env: CC_CANDIDATES_DIR (the cache), CC_GATE_PLATFORM, CC_GATE_TIMEOUT (seconds per boxed check, default 1500),
#      CC_GATE_CONTRACT / CC_GATE_CONTRACT_IN_BOX / CC_GATE_TESTBOX (test seams: the contract script on the host, its
#      path inside the box's clone, the testbox script).
# Tests: setup/tests/test-cc-update-gate.sh (stubs; one live run on the cached 2.1.348 with --here).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CANDIDATES="${CC_CANDIDATES_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/cfg-agent-fleet/cc-candidates}"
CONTRACT="${CC_GATE_CONTRACT:-$SCRIPT_DIR/cc-contract.sh}"
CONTRACT_IN_BOX="${CC_GATE_CONTRACT_IN_BOX:-setup/scripts/cc-contract.sh}"   # relative to the box's clone (its cwd)
TESTBOX="${CC_GATE_TESTBOX:-$SCRIPT_DIR/testbox.sh}"
BOX_TIMEOUT="${CC_GATE_TIMEOUT:-1500}"
PKG_PREFIX="@anthropic-ai/claude-code"
# How many candidate versions the cache keeps (~160 MB each). MG's answer to Q-1542-8 is pending ("keep the last two"
# recommended); change the number here only.
CC_CANDIDATES_KEEP=2

PROTECTS_strings="the switches, hook fields, settings keys and result phrases the fleet's answering hooks depend on (S0)"
PROTECTS_version="that the candidate is the version asked for"
PROTECTS_pty="a seeded start that reaches the prompt with no trust, MCP, imports, account or Remote Control dialog (S1), in the template's own permission mode, with the official plugin marketplace never cloned into the config dir (S5b)"
PROTECTS_turns="an AskUserQuestion answered from the AFOS slot, and a decline reaching the model, never a console picker (S3)"
PROTECTS_box="the pty and turns checks: they execute the candidate and run only inside a fleet testbox"

HERE=false; VERSION=""; INSTALLED=""; CANDIDATE=""; BOX_NAME=""; BOX_TMP=""; BOX_OPEN=""

usage() {
    printf 'Usage: %s platform [<uname -s> <uname -m>]\n' "$(basename "$0")" >&2
    printf '       %s fetch <x.y.z>\n' "$(basename "$0")" >&2
    printf '       %s run <x.y.z> [--installed <binary>] [--candidate <binary>] [--here]\n' "$(basename "$0")" >&2
    exit 2
}
die2() { printf 'cc-update-gate: %s\n' "$1" >&2; exit 2; }
is_version() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; }
in_fleet_testbox() { [[ -f /etc/fleet-testbox && "${FLEET_TESTBOX:-}" == 1 ]]; }

# candidate_platform [<os> <arch>] → the npm platform package suffix (CC_GATE_PLATFORM wins)
candidate_platform() {
    [[ -n "${CC_GATE_PLATFORM:-}" ]] && { printf '%s\n' "$CC_GATE_PLATFORM"; return 0; }
    local os="${1:-$(uname -s)}" arch="${2:-$(uname -m)}" o a
    case "$os" in
        Linux*) o=linux ;; Darwin*) o=darwin ;; MINGW*|MSYS*|CYGWIN*|Windows*) o=win32 ;;
        *) die2 "unsupported OS '$os' — set CC_GATE_PLATFORM to the npm suffix (e.g. linux-x64)" ;;
    esac
    case "$arch" in
        x86_64|amd64) a=x64 ;; aarch64|arm64) a=arm64 ;;
        *) die2 "unsupported arch '$arch' — set CC_GATE_PLATFORM to the npm suffix (e.g. linux-arm64)" ;;
    esac
    printf '%s-%s\n' "$o" "$a"
}

cached_binary() { printf '%s' "$CANDIDATES/$1/package/claude"; }
sha512_integrity() {   # <file> → sha512-<base64>, the shape of npm's dist.integrity
    python3 -c 'import base64, hashlib, sys; print("sha512-" + base64.b64encode(hashlib.sha512(open(sys.argv[1], "rb").read()).digest()).decode())' "$1"
}

# prune_candidates — keep the newest CC_CANDIDATES_KEEP version dirs, remove and name the rest
prune_candidates() {
    local v n
    n=$(ls -1 "$CANDIDATES" 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | wc -l | tr -d ' ')
    ((n > CC_CANDIDATES_KEEP)) || return 0
    while IFS= read -r v; do
        [[ -n "$v" ]] || continue
        rm -rf "${CANDIDATES:?}/$v"
        printf 'GATE cache: pruned %s (keeping the newest %d versions, CC_CANDIDATES_KEEP)\n' "$v" "$CC_CANDIDATES_KEEP"
    done < <(ls -1 "$CANDIDATES" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | head -n "-$CC_CANDIDATES_KEEP")
}

# fetch_candidate <version> → prints GATE lines ending in the binary path; returns 1 (nothing cached) on any failure
fetch_candidate() {
    local v="$1" plat pkg tmp tgz want got dest
    dest="$CANDIDATES/$v"
    if [[ -x "$dest/package/claude" ]]; then printf 'GATE candidate: %s (cached)\n' "$dest/package/claude"; return 0; fi
    plat=$(candidate_platform) || return 2
    pkg="$PKG_PREFIX-$plat@$v"
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/cc-candidate.XXXXXX") || { echo "GATE fetch: cannot create a temp dir"; return 1; }
    want=$(npm view "$pkg" dist.integrity 2>/dev/null | tr -d '[:space:]"')
    if [[ "$want" != sha512-* ]]; then
        printf 'GATE fetch: npm view %s dist.integrity gave %s — no registry integrity, nothing fetched\n' "$pkg" "'${want:-nothing}'"; rm -rf "$tmp"; return 1
    fi
    if ! npm pack "$pkg" --pack-destination "$tmp" >/dev/null 2>&1; then
        printf 'GATE fetch: npm pack %s failed — nothing cached\n' "$pkg"; rm -rf "$tmp"; return 1
    fi
    tgz=$(ls "$tmp"/*.tgz 2>/dev/null | head -1)
    [[ -f "$tgz" ]] || { printf 'GATE fetch: npm pack %s left no tarball\n' "$pkg"; rm -rf "$tmp"; return 1; }
    got=$(sha512_integrity "$tgz")
    if [[ "$got" != "$want" ]]; then
        printf 'GATE fetch: integrity MISMATCH for %s — the registry says %s, the tarball is %s; nothing cached\n' "$pkg" "$want" "$got"
        rm -rf "$tmp"; return 1
    fi
    mkdir -p "$tmp/x" && tar -xzf "$tgz" -C "$tmp/x" 2>/dev/null && [[ -f "$tmp/x/package/claude" ]] \
        || { printf 'GATE fetch: %s does not extract to package/claude\n' "$(basename "$tgz")"; rm -rf "$tmp"; return 1; }
    rm -rf "$dest"; mkdir -p "$dest" && mv "$tmp/x/package" "$dest/package" && chmod +x "$dest/package/claude" \
        && printf '%s\n' "$want" > "$dest/.integrity" || { rm -rf "$dest" "$tmp"; echo "GATE fetch: cannot place $dest"; return 1; }
    rm -rf "$tmp"
    printf 'GATE candidate: %s (fetched %s, sha512 verified against the registry)\n' "$dest/package/claude" "$pkg"
    prune_candidates
}

cmd_platform() { [[ $# -eq 0 || $# -eq 2 ]] || usage; candidate_platform "$@"; }

cmd_fetch() {
    [[ $# -eq 1 ]] || usage
    is_version "$1" || die2 "fetch needs a concrete x.y.z version, got '$1'"
    fetch_candidate "$1"
}

# ── run ──────────────────────────────────────────────────────────────────────────────────────────────────────────
indent() { sed 's/^/  /'; }

# fail <check> <detail> — closes the box, prints the verdict line LAST, exit 1
fail() {
    local p="PROTECTS_$1"
    box_close
    printf 'CONTRACT_GATE FAIL %s: %s — %s; protects %s\n' "$VERSION" "$1" "$2" "${!p}"
    exit 1
}

# box_open <candidate> — a throwaway fleet testbox: a local clone of this tree (nothing pushable) + the candidate's
# directory read-only at its own path. Sets BOX_NAME/BOX_TMP/BOX_OPEN. With --here nothing is made.
box_open() {
    $HERE && { printf 'GATE box: here (inside the fleet testbox this runs in)\n'; return 0; }
    local cdir out
    cdir="$(cd "$(dirname "$1")" && pwd)"
    BOX_NAME="ccgate-$$-$(date +%s)"
    BOX_TMP=$(mktemp -d "${TMPDIR:-/tmp}/cc-gate.XXXXXX") || fail box "cannot create a temp dir for the box's clone"
    if ! out=$(bash "$TESTBOX" new "$BOX_NAME" --git "$REPO_ROOT" --branch "$BOX_NAME" --dir "$BOX_TMP/tree" --ro "$cdir" 2>&1); then
        printf '%s\n' "$out" | indent; rm -rf "$BOX_TMP"
        fail box "could not start a fleet testbox ($(printf '%s\n' "$out" | tail -1))"
    fi
    BOX_OPEN=1
    printf 'GATE box: %s (clone of %s at HEAD; %s read-only)\n' "$BOX_NAME" "$REPO_ROOT" "$cdir"
}
box_close() {
    [[ -n "$BOX_OPEN" ]] || return 0
    bash "$TESTBOX" rm "$BOX_NAME" >/dev/null 2>&1
    rm -rf "$BOX_TMP"; BOX_OPEN=""
}
box_exec() {   # <cmd…> — inside the box (cwd = the clone), or right here with --here; bounded
    if $HERE; then timeout "$BOX_TIMEOUT" "$@"
    else timeout "$BOX_TIMEOUT" bash "$TESTBOX" exec "$BOX_NAME" -- "$@"; fi
}
box_contract() { if $HERE; then printf '%s' "$CONTRACT"; else printf '%s' "$CONTRACT_IN_BOX"; fi; }

check_strings() {
    local out
    out=$(bash "$CONTRACT" strings "$CANDIDATE" 2>&1); local rc=$?
    printf '%s\n' "$out" | indent
    [[ $rc -eq 0 ]] && { printf 'GATE strings: OK\n'; return 0; }
    local first m
    first=$(printf '%s\n' "$out" | grep -m1 '^CONTRACT_MISSING ' | sed 's/^CONTRACT_MISSING //')
    m=$(printf '%s\n' "$out" | grep -m1 -oE '^CONTRACT_FAIL [0-9]+ of [0-9]+ anchors missing' | sed 's/^CONTRACT_FAIL //')
    fail strings "${first:-cc-contract.sh strings exited $rc}${m:+ ($m)}"
}

check_diff() {   # informational: NEW_SWITCH / GONE_SWITCH lines for the operator; never a failure
    if [[ -z "$INSTALLED" ]]; then printf 'GATE diff: skipped (no --installed binary — the CFG-1196 switch diff needs one)\n'; return 0; fi
    [[ -f "$INSTALLED" ]] || { printf 'GATE diff: skipped (installed binary %s is not a file)\n' "$INSTALLED"; return 0; }
    local out; out=$(bash "$CONTRACT" diff "$INSTALLED" "$CANDIDATE" 2>&1) || true
    printf '%s\n' "$out" | grep -E '^(NEW_SWITCH|GONE_SWITCH) ' || true
    printf 'GATE diff: %s (informational — decide each NEW_SWITCH in the update procedure)\n' "$(printf '%s\n' "$out" | grep -m1 '^DIFF ' || echo "no DIFF line: $(tail -1 <<<"$out")")"
}

check_version() {
    local out; out=$(box_exec "$CANDIDATE" --version 2>&1 </dev/null) || true
    [[ "$out" == *"$VERSION"* ]] || fail version "the candidate reports '${out:-nothing}', not $VERSION"
    printf 'GATE version: %s\n' "$out"
}

check_boxed() {   # <pty|turns> — the cc-contract verb inside the box; its first per-scenario failure names the verdict
    local verb="$1" out rc first
    out=$(box_exec bash "$(box_contract)" "$verb" "$CANDIDATE" 2>&1); rc=$?
    printf '%s\n' "$out" | indent
    if [[ $rc -eq 0 ]]; then printf 'GATE %s: %s\n' "$verb" "$(printf '%s\n' "$out" | grep -m1 -E "^(PTY|TURNS)_OK [0-9]+ scenarios" || echo OK)"; return 0; fi
    first=$(printf '%s\n' "$out" | grep -m1 -E '^(PTY_FAIL [a-z]|TURNS_FAIL [a-z]|ORACLE_LOST )')
    [[ -n "$first" ]] || first="cc-contract.sh $verb exited $rc without a verdict (timeout $BOX_TIMEOUT s, or a broken check)"
    fail "$verb" "$first"
}

cmd_run() {
    while (($#)); do
        case "$1" in
            --installed) [[ $# -ge 2 ]] || usage; INSTALLED="$2"; shift 2 ;;
            --candidate) [[ $# -ge 2 ]] || usage; CANDIDATE="$2"; shift 2 ;;
            --here) HERE=true; shift ;;
            -*) usage ;;
            *) [[ -z "$VERSION" ]] || usage; VERSION="$1"; shift ;;
        esac
    done
    [[ -n "$VERSION" ]] || usage
    is_version "$VERSION" || die2 "run needs a concrete x.y.z version, got '$VERSION'"
    [[ -f "$CONTRACT" ]] || die2 "cc-contract.sh not found at $CONTRACT"
    [[ -z "$CANDIDATE" || -f "$CANDIDATE" ]] || die2 "--candidate $CANDIDATE does not exist"
    if $HERE; then
        in_fleet_testbox || die2 "--here runs the executing checks in the fleet testbox this already runs in, and this is not one (/etc/fleet-testbox + FLEET_TESTBOX=1); without --here the gate makes its own box"
    elif ! command -v podman >/dev/null 2>&1; then
        fail box "no podman on this machine, so pty and turns were not run (nothing was downloaded); manual path: afx cc-update-gate run $VERSION on a machine with podman, or inside a fleet testbox with --here"
    fi
    trap 'box_close' EXIT
    if [[ -n "$CANDIDATE" ]]; then printf 'GATE candidate: %s (given)\n' "$CANDIDATE"
    else
        local out last; out=$(fetch_candidate "$VERSION"); local rc=$?
        printf '%s\n' "$out"; last=$(tail -1 <<<"$out")
        [[ $rc -eq 0 ]] || fail fetch "${last:-fetch exited $rc (see stderr)}"
        CANDIDATE="$(cached_binary "$VERSION")"
    fi
    check_strings
    check_diff
    box_open "$CANDIDATE"
    check_version
    check_boxed pty
    check_boxed turns
    box_close
    printf 'CONTRACT_GATE PASS %s\n' "$VERSION"
}
PROTECTS_fetch="the whole contract: without a verified candidate nothing can be checked"

# ── gate_phase05: cc-update.sh's Phase 0.5, sourced from here (CFG-1542 S2) ──────────────────────────────────────
GATE_SELF="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
gate_log() {   # <line> — appended with a UTC stamp to the wrapper's log
    local f="${MIRROR_DIR:-$HOME/.cc-mirror/mclaude}/cc-update.log"
    mkdir -p "$(dirname "$f")" 2>/dev/null; printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$f" 2>/dev/null || true
}
gate_is_downgrade() { [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" == "$1" ]]; }   # <target> <installed>

# gate_obtain_verdict — the gate's or the verdict file's output, indented; GATE_VERDICT = its CONTRACT_GATE line for
# TARGET_VERSION. Unreadable, another version, or a driver's SKIPPED on what is an upgrade here = FAIL, never a pass.
gate_obtain_verdict() {
    local out inst=""
    [[ "${ENTRY_TYPE:-}" == native && -f "${ENTRY_POINT:-}" ]] && inst="$ENTRY_POINT"
    if [[ -n "${CONTRACT_VERDICT_FILE:-}" ]]; then
        if [[ -f "$CONTRACT_VERDICT_FILE" ]]; then out=$(cat "$CONTRACT_VERDICT_FILE")
        else out="CONTRACT_GATE FAIL $TARGET_VERSION: verdict — --contract-verdict $CONTRACT_VERDICT_FILE is not a file; protects the whole contract"; fi
    else
        out=$(bash "${CC_UPDATE_GATE:-$GATE_SELF}" run "$TARGET_VERSION" ${inst:+--installed "$inst"} ${BINARY_SRC:+--candidate "$BINARY_SRC"} 2>&1) || true
    fi
    printf '%s\n' "$out" | indent
    GATE_VERDICT=$(printf '%s\n' "$out" | grep -E '^CONTRACT_GATE (PASS|FAIL|SKIPPED) ' | tail -1)
    case "$GATE_VERDICT" in
        "CONTRACT_GATE PASS $TARGET_VERSION"|"CONTRACT_GATE FAIL $TARGET_VERSION:"*) ;;
        "") GATE_VERDICT="CONTRACT_GATE FAIL $TARGET_VERSION: gate — no CONTRACT_GATE line in the gate's output; protects the whole contract" ;;
        "CONTRACT_GATE SKIPPED $TARGET_VERSION:"*)
            GATE_VERDICT="CONTRACT_GATE FAIL $TARGET_VERSION: gate — the shipped verdict skipped the gate as a downgrade ($GATE_VERDICT), but here $TARGET_VERSION is an upgrade from ${CURRENT_VERSION:-?}; protects that every upgrade is gated" ;;
        *) GATE_VERDICT="CONTRACT_GATE FAIL $TARGET_VERSION: gate — the verdict is for another version ($GATE_VERDICT); protects that the proof is about THIS target" ;;
    esac
}

# gate_phase05 — the Phase 0.5 report; 0 on PASS, SKIPPED (downgrade) or OVERRIDE, 4 when the update must be refused
gate_phase05() {
    printf "Phase 0.5: contract gate for %s (CFG-1542 — strings, switch diff, then version/pty/turns in a fleet testbox)\n" "$TARGET_VERSION"
    if gate_is_downgrade "$TARGET_VERSION" "${CURRENT_VERSION:-}"; then
        GATE_VERDICT="CONTRACT_GATE SKIPPED $TARGET_VERSION: downgrade from $CURRENT_VERSION — the contract gates upgrades only"
        printf '  %s\n' "$GATE_VERDICT"
    else
        gate_obtain_verdict
    fi
    ${DRY_RUN:-false} || gate_log "$GATE_VERDICT"
    [[ "$GATE_VERDICT" == "CONTRACT_GATE FAIL "* ]] || return 0
    if [[ -n "${ACCEPT_CONTRACT_REASON:-}" ]]; then
        printf "  CONTRACT_GATE OVERRIDE %s: %s (--accept-contract-failure; overrides: %s)\n" \
            "$TARGET_VERSION" "$ACCEPT_CONTRACT_REASON" "${GATE_VERDICT#CONTRACT_GATE FAIL "$TARGET_VERSION": }"
        ${DRY_RUN:-false} || gate_log "CONTRACT_GATE OVERRIDE $TARGET_VERSION: $ACCEPT_CONTRACT_REASON"
        return 0
    fi
    printf "\nREFUSED before anything was installed: %s\n" "$GATE_VERDICT"
    printf "  The installed %s is untouched (no backup, no install). Only --accept-contract-failure \"<reason>\" installs anyway; that use is logged in %s/cc-update.log.\n" \
        "${CURRENT_VERSION:-?}" "${MIRROR_DIR:-$HOME/.cc-mirror/mclaude}"
    return 4
}

# Run as a script: dispatch. Sourced (cc-update.sh, for gate_phase05): define only.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    case "${1:-}" in
        platform) shift; cmd_platform "$@" ;;
        fetch) shift; cmd_fetch "$@" ;;
        run) shift; cmd_run "$@" ;;
        *) usage ;;
    esac
fi
