#!/usr/bin/env bash
# Tests for setup/scripts/cswap-fleet.sh — runs claude-swap against the mclaude mirror through a shim
# HOME (CFG-917, docs/pending-cfg917-parallel-accounts.md). Ships with the template since CFG-1174 (S1).
source "$(dirname "$0")/test-helpers.sh"

suite_header "cswap-fleet.sh"

SCRIPT="$REPO_ROOT/setup/scripts/cswap-fleet.sh"

# Fake real home $1 with a mirror config, a stub cswap that reports its environment,
# and a stub mclaude launcher shaped like the real one (unconditional CLAUDE_CONFIG_DIR export).
_setup() {
    local h="$1"
    mkdir -p "$h/.cc-mirror/mclaude/config/plugins" "$h/.local/bin" "$h/.local/share"
    echo '{}' > "$h/.cc-mirror/mclaude/config/.claude.json"
    echo '{}' > "$h/.cc-mirror/mclaude/config/.mcp.json"
    cat > "$h/.local/bin/cswap" <<'STUB'
#!/usr/bin/env bash
echo "HOME=$HOME XDG=${XDG_DATA_HOME:-} CCD=${CLAUDE_CONFIG_DIR:-unset} CLAUDE=$(command -v claude) ARGS=$*"
STUB
    cat > "$h/.local/bin/mclaude" <<STUB
#!/usr/bin/env bash
set -euo pipefail
export CLAUDE_CONFIG_DIR="$h/.cc-mirror/mclaude/config"
echo "LAUNCH CCD=\$CLAUDE_CONFIG_DIR HOME=\$HOME SEC=\${CLAUDE_SECURESTORAGE_CONFIG_DIR-unset} ARGS=\$*"
STUB
    chmod +x "$h/.local/bin/cswap" "$h/.local/bin/mclaude"
}
_run() { local h="$1"; shift; env -u CLAUDE_CONFIG_DIR -u CSWAP_REAL_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME \
    HOME="$h" PATH="/usr/bin:/bin" CSWAP_SYSTEMCTL=true bash "$SCRIPT" "$@" 2>&1; }
SHIM_REL=".cc-mirror/mclaude/cswap-home"

test_shim_home_built() {
    local h="$TEST_TMPDIR/f1"; _setup "$h"; _run "$h" list >/dev/null
    assert_eq "$h/.cc-mirror/mclaude/config" "$(readlink "$h/$SHIM_REL/.claude")" ".claude must link the mirror"
    assert_eq "$h/.cc-mirror/mclaude/config/.claude.json" "$(readlink "$h/$SHIM_REL/.claude.json")"
    [ -x "$h/$SHIM_REL/bin/claude" ] || { echo "bin/claude shim missing"; return 1; }
}
run_test "builds the shim home (.claude, .claude.json → mirror; bin/claude)" test_shim_home_built

test_env_for_cswap() {
    local h="$TEST_TMPDIR/f2"; _setup "$h"
    assert_eq "HOME=$h/$SHIM_REL XDG=$h/.local/share CCD=unset CLAUDE=$h/$SHIM_REL/bin/claude ARGS=list" "$(_run "$h" list)"
}
run_test "cswap runs with shim HOME, real XDG_DATA_HOME, no CLAUDE_CONFIG_DIR, shim claude first" test_env_for_cswap

test_mirror_ccd_dropped() {
    local h="$TEST_TMPDIR/f3"; _setup "$h"
    local out; out=$(CLAUDE_CONFIG_DIR="$h/.cc-mirror/mclaude/config" HOME="$h" PATH="/usr/bin:/bin" bash "$SCRIPT" status)
    assert_contains "$out" "CCD=unset" "a CLAUDE_CONFIG_DIR naming the mirror is the default profile → unset"
}
run_test "CLAUDE_CONFIG_DIR = mirror is dropped (the shim HOME makes it the default)" test_mirror_ccd_dropped

test_session_ccd_kept() {
    local h="$TEST_TMPDIR/f4"; _setup "$h"
    local sess="$h/.local/share/claude-swap/sessions/2-m_example.com"; mkdir -p "$sess"
    local out; out=$(CLAUDE_CONFIG_DIR="$sess" HOME="$h" PATH="/usr/bin:/bin" bash "$SCRIPT" status)
    assert_contains "$out" "CCD=$sess" "inside a cswap session the session dir must reach cswap"
}
run_test "CLAUDE_CONFIG_DIR inside a cswap session dir is kept" test_session_ccd_kept

test_run_allowed() {
    local h="$TEST_TMPDIR/f5"; _setup "$h"
    assert_contains "$(_run "$h" run 2)" "ARGS=run 2"
}
run_test "session mode (run) passes through" test_run_allowed

test_claude_shim_session() {
    local h="$TEST_TMPDIR/f6"; _setup "$h"; _run "$h" list >/dev/null
    local sess="$h/.local/share/claude-swap/sessions/2-m_example.com"; mkdir -p "$sess"
    local out; out=$(CLAUDE_CONFIG_DIR="$sess" CSWAP_REAL_HOME="$h" HOME="$h/$SHIM_REL" PATH="/usr/bin:/bin" \
        "$h/$SHIM_REL/bin/claude" --resume)
    assert_eq "LAUNCH CCD=$sess HOME=$h SEC=unset ARGS=--resume" "$out"
    assert_eq "$h/.cc-mirror/mclaude/config/plugins" "$(readlink "$sess/plugins")" "plugins/ linked into the session"
    assert_eq "$h/.cc-mirror/mclaude/config/.mcp.json" "$(readlink "$sess/.mcp.json")" ".mcp.json linked into the session"
}
run_test "claude shim: real HOME back, session CLAUDE_CONFIG_DIR survives the launcher, extras linked" test_claude_shim_session

test_claude_shim_fast_path() {
    local h="$TEST_TMPDIR/f7"; _setup "$h"; _run "$h" list >/dev/null
    local out; out=$(env -u CLAUDE_CONFIG_DIR CSWAP_REAL_HOME="$h" HOME="$h/$SHIM_REL" PATH="/usr/bin:/bin" \
        "$h/$SHIM_REL/bin/claude")
    assert_eq "LAUNCH CCD=$h/.cc-mirror/mclaude/config HOME=$h SEC=unset ARGS=" "$out"
}
run_test "claude shim without CLAUDE_CONFIG_DIR (cswap fast path) uses the mirror" test_claude_shim_fast_path

# CFG-922: an af session's per-session store (a symlink) rides through cswap as CSWAP_FLEET_STORE and is handed
# back to the claude the shim launches ONLY when the store's target IS that claude's config dir. Otherwise the
# claude (cswap's auth-status probe of another profile, a manual `cswap run Y` inside a session) must use its own
# config dir's store — a foreign store would make the probe report the wrong identity and cswap delete the profile.
test_claude_shim_store_consistent() {
    local h="$TEST_TMPDIR/f15"; _setup "$h"; _run "$h" list >/dev/null
    local sess="$h/.local/share/claude-swap/sessions/1-u_example.com" st="$h/.local/state/cswap-fleet/stores"
    mkdir -p "$sess" "$st"; ln -s "$sess" "$st/sess-a"
    local out; out=$(CLAUDE_CONFIG_DIR="$sess" CSWAP_FLEET_STORE="$st/sess-a" CSWAP_REAL_HOME="$h" HOME="$h/$SHIM_REL" PATH="/usr/bin:/bin" \
        "$h/$SHIM_REL/bin/claude")
    assert_contains "$out" "SEC=$st/sess-a" "store → the same profile the claude runs in: handed back (hot-swappable)"
    out=$(env -u CLAUDE_CONFIG_DIR CSWAP_FLEET_STORE="$st/sess-a" CSWAP_REAL_HOME="$h" HOME="$h/$SHIM_REL" PATH="/usr/bin:/bin" "$h/$SHIM_REL/bin/claude")
    assert_contains "$out" "SEC=unset" "fast path (mirror) with a store pointing at a profile: not handed back"
    ln -sfn "$h/.cc-mirror/mclaude/config" "$st/sess-b"
    out=$(env -u CLAUDE_CONFIG_DIR CSWAP_FLEET_STORE="$st/sess-b" CSWAP_REAL_HOME="$h" HOME="$h/$SHIM_REL" PATH="/usr/bin:/bin" "$h/$SHIM_REL/bin/claude")
    assert_contains "$out" "SEC=$st/sess-b" "fast path with a store pointing at the mirror: handed back"
}
run_test "claude shim hands the per-session store back only when it targets the launched claude's config dir" test_claude_shim_store_consistent

# CFG-922 B1/S5: EVERY default-switch path (switch, confirm, the cswap() function, TUI) runs through this
# script, so this is the one chokepoint: sessions pinned to the target rejoin the default lineage BEFORE
# cswap activates it (cswap only warns for a leased, not-yet-rotated target, switcher.py:7334-7347), the TUI
# is blocked while anything is pinned, and a switch that fails after the unpin re-pins those sessions.
_chokepoint_stubs() {  # $1 home; cswap and store stubs append to one ordered log
    local h="$1"
    cat > "$h/.local/bin/cswap" <<STUB
#!/usr/bin/env bash
echo "CSWAP \$*" >> "$h/calls.log"; exit "\${CSWAP_STUB_RC:-0}"
STUB
    cat > "$h/.local/bin/store" <<STUB
#!/usr/bin/env bash
[ "\$1" = resolve ] || echo "STORE \$*" >> "$h/calls.log"
case "\$1" in
    unpin-all) [ -f "$h/store.ids" ] && cat "$h/store.ids"; exit "\${STORE_STUB_RC:-0}" ;;
    pinned) [ -f "$h/store.pinned" ] && cat "$h/store.pinned"; exit 0 ;;
    holders) f="$h/store.holders.\${2#--}"; [ -f "\$f" ] && cat "\$f"; exit 0 ;;   # "<pid> <slot> <cwd>" lines; --any → store.holders.any
    resolve) case "\$2" in 1|ultra) echo "num=1 email=u@example.com alias=ultra dir=1-u_example.com default=2 registry=2";;
                           2|max) echo "num=2 email=m@example.com alias=max dir=2-m_example.com default=2 registry=2";; esac; exit 0 ;;
esac
exit 0
STUB
    chmod +x "$h/.local/bin/cswap" "$h/.local/bin/store"
}
_ck() { local h="$1"; shift; env -u CLAUDE_CONFIG_DIR -u CSWAP_REAL_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME HOME="$h" PATH="/usr/bin:/bin" \
    CSWAP_SYSTEMCTL=true CSWAP_STORE_BIN="$h/.local/bin/store" bash "$SCRIPT" "$@" 2>&1; }

test_switch_unpins_target_first() {
    local h="$TEST_TMPDIR/c1"; _setup "$h"; _chokepoint_stubs "$h"
    _ck "$h" switch max >/dev/null; local rc=$?
    assert_eq "0" "$rc"
    assert_eq "STORE holders max
STORE unpin-all max --ids
CSWAP switch max" "$(cat "$h/calls.log")" "live-holder check, then unpin-all target, BEFORE cswap switch"
}
run_test "chokepoint: switch <target> → store holders + unpin-all <target> first, then cswap switch" test_switch_unpins_target_first

test_confirm_unpins_proposed_target() {
    local h="$TEST_TMPDIR/c2"; _setup "$h"; _chokepoint_stubs "$h"; mkdir -p "$h/.local/state/cswap-fleet"
    echo '{"number": 2, "email": "m@example.com"}' > "$h/.local/state/cswap-fleet/pending.json"
    _ck "$h" confirm >/dev/null
    assert_eq "STORE holders 2
STORE unpin-all 2 --ids
CSWAP switch 2" "$(cat "$h/calls.log")"
    assert_file_not_exists "$h/.local/state/cswap-fleet/pending.json"
}
run_test "chokepoint: confirm unpins the proposed slot before switching" test_confirm_unpins_proposed_target

test_switch_refused_when_unpin_fails() {
    local h="$TEST_TMPDIR/c3"; _setup "$h"; _chokepoint_stubs "$h"
    local out rc; out=$(STORE_STUB_RC=7 _ck "$h" switch max); rc=$?
    assert_eq "7" "$rc" "unpin-all's exit code passes through"
    assert_not_contains "$(cat "$h/calls.log")" "CSWAP switch" "no switch while a pinned session could not be moved"
}
run_test "chokepoint: switch is refused when unpin-all fails (no two-lineage activation)" test_switch_refused_when_unpin_fails

test_switch_failure_repins() {
    local h="$TEST_TMPDIR/c4"; _setup "$h"; _chokepoint_stubs "$h"; echo "s1 s2" > "$h/store.ids"
    local out rc; out=$(CSWAP_STUB_RC=1 _ck "$h" switch max); rc=$?
    assert_neq "0" "$rc"
    assert_eq "STORE holders max
STORE unpin-all max --ids
CSWAP switch max
STORE repin max s1 s2" "$(cat "$h/calls.log")" "a failed switch re-pins the sessions it unpinned (S5 half-state)"
    assert_contains "$out" "re-pinned"
}
run_test "chokepoint: cswap switch fails after the unpin → the moved sessions are re-pinned, loudly" test_switch_failure_repins

test_rotation_switch_refused_while_pinned() {
    local h="$TEST_TMPDIR/c5"; _setup "$h"; _chokepoint_stubs "$h"; echo "s1 ultra" > "$h/store.pinned"
    local out rc; out=$(_ck "$h" switch); rc=$?
    assert_neq "0" "$rc"; assert_not_contains "$(cat "$h/calls.log")" "CSWAP"
    assert_contains "$out" "swap global"
    rm "$h/store.pinned"; : > "$h/calls.log"
    _ck "$h" switch >/dev/null; assert_contains "$(cat "$h/calls.log")" "CSWAP switch"
}
run_test "chokepoint: a target-less switch (rotation/strategy) is refused while any session is pinned" test_rotation_switch_refused_while_pinned

test_tui_blocked_while_pinned() {
    local h="$TEST_TMPDIR/c6"; _setup "$h"; _chokepoint_stubs "$h"; echo "s1 ultra" > "$h/store.pinned"
    local rc; _ck "$h" tui >/dev/null; rc=$?; assert_neq "0" "$rc"
    _ck "$h" menubar >/dev/null; rc=$?; assert_neq "0" "$rc"
    assert_not_contains "$(cat "$h/calls.log" 2>/dev/null)" "CSWAP" "the TUI can switch without the chokepoint — blocked while pinned"
    _ck "$h" list >/dev/null; assert_contains "$(cat "$h/calls.log")" "CSWAP list"
}
run_test "chokepoint: cswap TUI/menubar are blocked while any session is pinned; list still works" test_tui_blocked_while_pinned

test_switch_inside_cswap_session_refused_before_unpin() {
    local h="$TEST_TMPDIR/c7"; _setup "$h"; _chokepoint_stubs "$h"
    local sess="$h/.local/share/claude-swap/sessions/2-m_example.com"; mkdir -p "$sess"
    local rc; env -u XDG_DATA_HOME -u XDG_STATE_HOME -u CSWAP_REAL_HOME CLAUDE_CONFIG_DIR="$sess" HOME="$h" PATH="/usr/bin:/bin" \
        CSWAP_STORE_BIN="$h/.local/bin/store" bash "$SCRIPT" switch max >/dev/null 2>&1; rc=$?
    assert_neq "0" "$rc" "cswap refuses live-store mutation inside a session shell — refuse BEFORE unpinning anyone"
    if [ -f "$h/calls.log" ]; then echo "unpin or switch was attempted: $(cat "$h/calls.log")"; return 1; fi
    echo "  store/cswap calls measured: 0"
}
run_test "chokepoint: switch typed inside a cswap session shell is refused before any unpin" test_switch_inside_cswap_session_refused_before_unpin

# 2026-11-11 (WSL): a session started with `swap ultra` in a plain terminal → `af --account ultra` → cswap
# SESSION mode, CLAUDE_CONFIG_DIR = ultra's profile dir. `swap global ultra` then copied the same refresh generation
# into the mirror ("moved 0 session(s)" + cswap's warning, switched anyway): the mirror refreshed at 01:12, the
# session's copy was invalidated at 01:17 and it lost its login mid-session. B1's unpin-all folds hot-swap PINS; a
# session-mode claude has no store link — its config dir IS the lineage. So: refuse while such a claude lives.
test_switch_refused_while_session_mode_claude_holds_target() {
    local h="$TEST_TMPDIR/c8"; _setup "$h"; _chokepoint_stubs "$h"
    printf '4242 1 /home/x/my alpha\n' > "$h/store.holders.ultra"
    local out rc; out=$(_ck "$h" switch ultra); rc=$?
    assert_eq "9" "$rc" "a live session-mode holder of the target refuses the switch (exit 9 = held)"
    assert_eq "STORE holders ultra" "$(cat "$h/calls.log")" "refused BEFORE unpin-all and before cswap switch"
    assert_contains "$out" "4242" "names the holder's pid"; assert_contains "$out" "/home/x/my alpha" "and its whole cwd (spaces kept)"
    assert_contains "$out" "/exit" "says to end that session first"
    assert_contains "$out" "swap global ultra --force" "and the explicit override"
}
run_test "chokepoint: switch <target> is refused (pid + cwd named, /exit or --force) while a session-mode claude runs on the target" test_switch_refused_while_session_mode_claude_holds_target

test_switch_force_overrides_live_holder() {
    local h="$TEST_TMPDIR/c9"; _setup "$h"; _chokepoint_stubs "$h"
    printf '4242 1 /home/x/my alpha\n' > "$h/store.holders.ultra"
    local out rc; out=$(_ck "$h" switch ultra --force); rc=$?
    assert_eq "0" "$rc" "--force switches anyway: $out"
    assert_eq "STORE holders ultra
STORE unpin-all ultra --ids
CSWAP switch ultra" "$(cat "$h/calls.log")" "--force keeps the normal unpin → switch order and never forwards itself to cswap (whose switch --force skips the login backup)"
    assert_contains "$out" "4242" "the session that will lose its login is still named"
    assert_contains "$out" "/home/x/my alpha" "with its whole cwd"
}
run_test "chokepoint: switch <target> --force is explicit — warns, names the doomed session, then switches" test_switch_force_overrides_live_holder

test_switch_proceeds_when_holder_is_on_another_account() {
    local h="$TEST_TMPDIR/c10"; _setup "$h"; _chokepoint_stubs "$h"
    printf '4242 1 /home/x/alpha\n' > "$h/store.holders.ultra"   # a session on ultra does not hold max's lineage
    local rc; _ck "$h" switch max >/dev/null; rc=$?
    assert_eq "0" "$rc"
    assert_eq "STORE holders max
STORE unpin-all max --ids
CSWAP switch max" "$(cat "$h/calls.log")" "only holders of the TARGET block"
}
run_test "chokepoint: a session-mode claude on another account does not block the switch" test_switch_proceeds_when_holder_is_on_another_account

# B1 (review 2026-11-11): a TARGET-LESS switch (rotation / --strategy pick) can land on a held account too — with two
# accounts a rotation from max always lands on ultra, the incident again. The rotation target is cswap's to pick
# (strategy, quota), so it is not predicted: refuse while ANY session-mode claude lives (holders --any), name a target.
test_rotation_refused_while_any_session_mode_claude() {
    local h="$TEST_TMPDIR/c12"; _setup "$h"; _chokepoint_stubs "$h"
    printf '4242 1 /home/x/alpha\n' > "$h/store.holders.any"
    local out rc; out=$(_ck "$h" switch); rc=$?
    assert_eq "9" "$rc"; assert_eq "STORE pinned
STORE holders --any" "$(cat "$h/calls.log")" "pinned guard, then the live-holder guard, no cswap call"
    assert_contains "$out" "4242"; assert_contains "$out" "ultra" "the held account is named by alias"
    assert_contains "$out" "swap global" "says to name a target or end the session"
    : > "$h/calls.log"; out=$(_ck "$h" switch --force); rc=$?
    assert_eq "0" "$rc" "switch --force with no target: rotation under --force"
    assert_eq "STORE pinned
STORE holders --any
CSWAP switch" "$(cat "$h/calls.log")" "warned, rotated, --force NOT forwarded to cswap"
    assert_contains "$out" "4242"
}
run_test "chokepoint: a target-less switch is refused while any session-mode claude lives; switch --force rotates and warns" test_rotation_refused_while_any_session_mode_claude

# S1: cswap's own rule (cli.py:98-102) — the FIRST token after `switch` is the target iff it does not start with '-';
# everything else is forwarded verbatim. `switch --strategy best` must stay a rotation with its options, not `holders best`.
test_switch_options_forwarded_not_mistaken_for_target() {
    local h="$TEST_TMPDIR/c13"; _setup "$h"; _chokepoint_stubs "$h"
    _ck "$h" switch --strategy best >/dev/null; local rc=$?
    assert_eq "0" "$rc"
    assert_eq "STORE pinned
STORE holders --any
CSWAP switch --strategy best" "$(cat "$h/calls.log")" "target-less, options reach cswap"
    : > "$h/calls.log"; _ck "$h" switch max --json >/dev/null
    assert_eq "STORE holders max
STORE unpin-all max --ids
CSWAP switch max --json" "$(cat "$h/calls.log")" "target + forwarded option"
    : > "$h/calls.log"; _ck "$h" switch --force --strategy best --model Opus >/dev/null
    assert_eq "STORE pinned
STORE holders --any
CSWAP switch --strategy best --model Opus" "$(cat "$h/calls.log")" "fleet --force stripped, the rest verbatim"
}
run_test "chokepoint: switch --strategy/--model/--json are forwarded to cswap and never read as a target" test_switch_options_forwarded_not_mistaken_for_target

test_flag_spellings_and_auto_go_through_chokepoint() {
    local h="$TEST_TMPDIR/c14"; _setup "$h"; _chokepoint_stubs "$h"
    printf '4242 1 /home/x/alpha\n' > "$h/store.holders.ultra"; cp "$h/store.holders.ultra" "$h/store.holders.any"
    local rc
    _ck "$h" --switch-to ultra >/dev/null; rc=$?; assert_eq "9" "$rc" "--switch-to <held> refused"
    _ck "$h" --switch-to=ultra >/dev/null; rc=$?; assert_eq "9" "$rc" "--switch-to=<held> refused"
    _ck "$h" --switch >/dev/null; rc=$?; assert_eq "9" "$rc" "--switch (rotation) refused while any session-mode claude lives"
    _ck "$h" auto --once >/dev/null; rc=$?; assert_eq "9" "$rc" "a real auto run switches by strategy: refused while held"
    assert_not_contains "$(cat "$h/calls.log")" "CSWAP" "none of them reached cswap"
    _ck "$h" auto --once --dry-run >/dev/null; rc=$?; assert_eq "0" "$rc"
    assert_contains "$(cat "$h/calls.log")" "CSWAP auto --once --dry-run" "the poller's dry run passes (it never switches)"
    : > "$h/calls.log"; rm "$h/store.holders.ultra" "$h/store.holders.any"
    _ck "$h" --switch-to max >/dev/null; assert_contains "$(cat "$h/calls.log")" "CSWAP switch max" "--switch-to <free> switches via the chokepoint"
}
run_test "chokepoint: cswap's --switch / --switch-to[=] flags and non-dry-run auto are guarded, never passed around it" test_flag_spellings_and_auto_go_through_chokepoint

test_tui_blocked_while_held() {  # S2
    local h="$TEST_TMPDIR/c15"; _setup "$h"; _chokepoint_stubs "$h"; printf '4242 1 /home/x/alpha\n' > "$h/store.holders.any"
    local rc; _ck "$h" tui >/dev/null; rc=$?; assert_neq "0" "$rc"
    _ck "$h" menubar >/dev/null; rc=$?; assert_neq "0" "$rc"
    assert_not_contains "$(cat "$h/calls.log" 2>/dev/null)" "CSWAP" "the TUI switches behind the chokepoint — blocked while a session-mode claude lives"
}
run_test "chokepoint: cswap TUI/menubar are blocked while any session-mode claude lives" test_tui_blocked_while_held

test_confirm_refused_while_held_keeps_proposal() {  # N2: --force is bound to the proposal that was refused
    local h="$TEST_TMPDIR/c11"; _setup "$h"; _chokepoint_stubs "$h"; local st="$h/.local/state/cswap-fleet"; mkdir -p "$st"
    echo '{"number": 1, "email": "u@example.com"}' > "$st/pending.json"
    printf '4242 1 /home/x/alpha\n' > "$h/store.holders.1"
    local out rc; out=$(_ck "$h" confirm); rc=$?
    assert_eq "9" "$rc"; assert_not_contains "$(cat "$h/calls.log")" "CSWAP"
    assert_contains "$out" "ultra" "the refused account is shown by alias"; assert_contains "$out" "swap confirm --force" "the matching override"
    assert_file_exists "$st/pending.json" "the proposal survives a refusal"
    echo '{"number": 2, "email": "m@example.com"}' > "$st/pending.json"   # the poller re-proposed another slot meanwhile
    : > "$h/calls.log"; _ck "$h" confirm --force >/dev/null; rc=$?
    assert_neq "0" "$rc" "--force applies only to the proposal that was refused"; assert_not_contains "$(cat "$h/calls.log")" "CSWAP"
    echo '{"number": 1, "email": "u@example.com"}' > "$st/pending.json"
    : > "$h/calls.log"; _ck "$h" confirm --force >/dev/null; rc=$?
    assert_eq "0" "$rc"; assert_contains "$(cat "$h/calls.log")" "CSWAP switch 1"
    assert_file_not_exists "$st/pending.json"; assert_file_not_exists "$st/confirm-refused" "the binding is cleared with the proposal"
}
run_test "chokepoint: confirm refused while held (alias + 'swap confirm --force'); --force bound to that proposal only" test_confirm_refused_while_held_keeps_proposal

test_store_stashed_for_shim() {
    local h="$TEST_TMPDIR/f16"; _setup "$h"
    printf '#!/usr/bin/env bash\necho "SEC=${CLAUDE_SECURESTORAGE_CONFIG_DIR-unset} STASH=${CSWAP_FLEET_STORE-unset}"\n' > "$h/.local/bin/cswap"
    local out; out=$(CLAUDE_SECURESTORAGE_CONFIG_DIR="/x/sess-1" HOME="$h" PATH="/usr/bin:/bin" bash "$SCRIPT" list)
    assert_eq "SEC=unset STASH=/x/sess-1" "$out" "cswap never sees the store; the shim it launches claude through does"
}
run_test "the dropped store is stashed in CSWAP_FLEET_STORE for the claude shim" test_store_stashed_for_shim

test_confirm() {
    local h="$TEST_TMPDIR/f8"; _setup "$h"; mkdir -p "$h/.local/state/cswap-fleet"
    echo '{"number": 2, "email": "m@example.com"}' > "$h/.local/state/cswap-fleet/pending.json"
    assert_contains "$(_run "$h" confirm)" "ARGS=switch 2"
    assert_file_not_exists "$h/.local/state/cswap-fleet/pending.json"
}
run_test "confirm switches to the proposed account and clears the proposal" test_confirm

test_confirm_without_pending() {
    local h="$TEST_TMPDIR/f9"; _setup "$h"
    local out rc; out=$(_run "$h" confirm); rc=$?
    assert_eq "1" "$rc"; case "$out" in *ARGS=*) echo "cswap was called: $out"; return 1;; esac
}
run_test "confirm without a proposal refuses" test_confirm_without_pending

test_no_mirror_passthrough() {
    local h="$TEST_TMPDIR/f10"; mkdir -p "$h/.local/bin"
    printf '#!/usr/bin/env bash\necho "HOME=$HOME ARGS=$*"\n' > "$h/.local/bin/cswap"; chmod +x "$h/.local/bin/cswap"
    assert_eq "HOME=$h ARGS=list" "$(_run "$h" list)"
}
run_test "no mclaude mirror: plain passthrough" test_no_mirror_passthrough

# CFG-1174 D5: a machine without claude-swap (the template's default) gets exit 2 and ONE line naming the install
# verb — not bash's "No such file" exit 127 — before the shim home is built; `af --account` (cswap-launch.sh) surfaces it.
test_no_cswap_installed_refuses_with_setup_hint() {
    local h="$TEST_TMPDIR/g1"; _setup "$h"; rm "$h/.local/bin/cswap"
    local out rc; out=$(_run "$h" list); rc=$?
    assert_eq "2" "$rc" "exit 2, not 127: $out"
    assert_eq "1" "$(printf '%s\n' "$out" | grep -c .)" "exactly one line: $out"
    assert_contains "$out" "claude-swap is not installed"; assert_contains "$out" "afx cswap-setup" "names the install verb"
    [ -e "$h/$SHIM_REL" ] && { echo "the shim home was built although nothing can run"; return 1; }
    out=$(AFLEET_ACCOUNT=max HOME="$h" PATH="/usr/bin:/bin" bash "$REPO_ROOT/setup/scripts/cswap-launch.sh" 2>&1); rc=$?
    assert_eq "2" "$rc" "af --account path: same refusal"; assert_contains "$out" "afx cswap-setup"
}
run_test "no claude-swap installed → exit 2, one line naming afx cswap-setup, nothing built; same through cswap-launch.sh" test_no_cswap_installed_refuses_with_setup_hint

# CFG-1174 D17: native Windows (Git Bash) is unmeasured for the whole layer — refuse before anything else runs.
test_native_windows_refused_first() {
    local h="$TEST_TMPDIR/g2"; _setup "$h"
    local out rc; out=$(PLATFORM=windows _run "$h" list); rc=$?
    assert_eq "2" "$rc"; assert_contains "$out" "Linux/WSL only"
    assert_not_contains "$out" "ARGS=" "cswap was not run"
    [ -e "$h/$SHIM_REL" ] && { echo "shim home built on native Windows"; return 1; }
    echo "  measured: rc=$rc, shim absent"
}
run_test "native Windows (PLATFORM=windows) → exit 2 'Linux/WSL only' before the shim or cswap run" test_native_windows_refused_first

test_launch_runs_account_session() {
    local h="$TEST_TMPDIR/f11"; _setup "$h"
    local out; out=$(AFLEET_ACCOUNT=max HOME="$h" PATH="/usr/bin:/bin" bash "$REPO_ROOT/setup/scripts/cswap-launch.sh" --resume)
    assert_contains "$out" "ARGS=run max -- --resume"
}
run_test "cswap-launch.sh: AFLEET_ACCOUNT → cswap run <alias> -- <claude args>" test_launch_runs_account_session

test_launch_requires_account() {
    local rc; env -u AFLEET_ACCOUNT bash "$REPO_ROOT/setup/scripts/cswap-launch.sh" >/dev/null 2>&1; rc=$?
    assert_eq "2" "$rc" "no AFLEET_ACCOUNT → exit 2"
}
run_test "cswap-launch.sh refuses without AFLEET_ACCOUNT" test_launch_requires_account

test_refresh_after_switch() {
    local h="$TEST_TMPDIR/f12"; _setup "$h"
    printf '#!/usr/bin/env bash\necho "$*" >> "$HOME/systemctl.calls"\n' > "$h/.local/bin/systemctl"; chmod +x "$h/.local/bin/systemctl"
    env -u CLAUDE_CONFIG_DIR HOME="$h" PATH="/usr/bin:/bin" CSWAP_SYSTEMCTL="$h/.local/bin/systemctl" bash "$SCRIPT" switch 2 >/dev/null 2>&1
    env -u CLAUDE_CONFIG_DIR HOME="$h" PATH="/usr/bin:/bin" CSWAP_SYSTEMCTL="$h/.local/bin/systemctl" bash "$SCRIPT" list >/dev/null 2>&1
    assert_grep_count "$h/systemctl.calls" "start --no-block cswap-auto.service" 1
}
run_test "switch refreshes the statusline state at once (one poll), list does not" test_refresh_after_switch

# Transcript dir Claude Code keeps for a cwd: every non-alphanumeric character becomes '-'.
_transcript() {  # $1 home, $2 project dir, $3 touch -d spec
    local enc="${2//[^a-zA-Z0-9]/-}" d="$1/.cc-mirror/mclaude/config/projects"
    mkdir -p "$d/$enc"; touch -d "$3" "$d/$enc/conv.jsonl"
}

test_securestorage_dropped() {
    local h="$TEST_TMPDIR/f14"; _setup "$h"
    printf '#!/usr/bin/env bash\necho "SEC=${CLAUDE_SECURESTORAGE_CONFIG_DIR-unset}"\n' > "$h/.local/bin/cswap"
    local out; out=$(CLAUDE_SECURESTORAGE_CONFIG_DIR="$h/.local/state/cswap-fleet/stores/sess-1" HOME="$h" PATH="/usr/bin:/bin" bash "$SCRIPT" list)
    assert_eq "SEC=unset" "$out" "an af session's per-session store must never reach cswap (store-unmirrored refusals, wrong capture/probe reads)"
}
run_test "CLAUDE_SECURESTORAGE_CONFIG_DIR is dropped before cswap runs (CFG-922)" test_securestorage_dropped

test_launch_continue() {
    local h="$TEST_TMPDIR/f13"; _setup "$h"; local p="$TEST_TMPDIR/proj13"; mkdir -p "$p"
    _transcript "$h" "$p" "5 minutes ago"
    local out; out=$(env -C "$p" AFLEET_ACCOUNT=max AFLEET_CONTINUE=1 HOME="$h" PATH="/usr/bin:/bin" bash "$REPO_ROOT/setup/scripts/cswap-launch.sh")
    assert_contains "$out" "ARGS=run max -- --continue"
}
run_test "cswap-launch.sh: AFLEET_CONTINUE=1 + a conversation from the last 30 min → --continue" test_launch_continue

test_launch_stale_conversation_starts_fresh() {
    local h="$TEST_TMPDIR/f14"; _setup "$h"; local p="$TEST_TMPDIR/proj14"; mkdir -p "$p"
    _transcript "$h" "$p" "3 hours ago"
    local out; out=$(env -C "$p" AFLEET_ACCOUNT=max AFLEET_CONTINUE=1 HOME="$h" PATH="/usr/bin:/bin" bash "$REPO_ROOT/setup/scripts/cswap-launch.sh" 2>&1)
    assert_contains "$out" "ARGS=run max --"
    assert_not_contains "$out" "--continue" "an old conversation must not be resumed"
    assert_contains "$out" "fresh"
}
run_test "cswap-launch.sh: last conversation older than 30 min → fresh session, says so" test_launch_stale_conversation_starts_fresh

test_launch_no_conversation_starts_fresh() {
    local h="$TEST_TMPDIR/f15"; _setup "$h"; local p="$TEST_TMPDIR/proj15"; mkdir -p "$p"
    local out; out=$(env -C "$p" AFLEET_ACCOUNT=max AFLEET_CONTINUE=1 HOME="$h" PATH="/usr/bin:/bin" bash "$REPO_ROOT/setup/scripts/cswap-launch.sh" 2>&1)
    assert_not_contains "$out" "--continue"
}
run_test "cswap-launch.sh: no conversation in this directory → fresh session" test_launch_no_conversation_starts_fresh

# `swap <acct>` / `af --account <acct>` when <acct> IS the current default needs no fleet logic: cswap's own
# same-account fast path (session.py:789-826) prints "Account-N (email) is already the active default login —
# launching claude directly", pops CLAUDE_CONFIG_DIR and execs claude — through our bin/claude shim, i.e. on the
# mirror. A second profile copy of the default's token is never created. cswap-launch.sh therefore passes the
# account through unchanged (test_launch_runs_account_session above); the claude shim's fast-path test covers the rest.

# ── CFG-1022: the mirror's per-project approvals reach an account profile ──────────────────────────────────────
# 2026-11-14 (WSL): `remote-session.sh start life --account max` stopped at Claude Code's folder-trust dialog, then at
# the CLAUDE.md external-imports dialog — the max profile's .claude.json knew 2 projects, the mirror 51 (44 trusted).
# cswap-approvals.py (run by the bin/claude shim) carries the APPROVAL keys of every mirror project into the profile:
# grant-only, the profile's own answer always wins, under Claude Code's own config lock, never failing the launch.
# Carried: folder trust + the CLAUDE.md imports pair ONLY. Review 2026-11-14 (F2): CC 2.1.280 reads .mcp.json answers
# from settings files only, moves legacy projects.<dir> MCP lists into <project>/.claude/settings.local.json on every
# launch and deletes them, and strips hasCompletedProjectOnboarding on every save — carrying those loops.
# The helper's tests live here, beside its caller's (precedent: cc-account-holders.py in test-cc-account-store.sh).
APPROVALS="$REPO_ROOT/setup/scripts/cswap-approvals.py"
APPROVAL_KEYS='hasTrustDialogAccepted hasClaudeMdExternalIncludesApproved hasClaudeMdExternalIncludesWarningShown'
_cfg() { python3 -c 'import ast,json,sys; json.dump(ast.literal_eval(sys.argv[2]), open(sys.argv[1], "w"), indent=2)' "$1" "$2"; }
_get() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(eval(sys.argv[2]), sort_keys=True))' "$1" "$2"; }
_sig() { stat -c '%i %y %s %a' "$1"; }   # inode, mtime (ns), size, mode: "no write" means all four unchanged
# A mirror shaped like the real one: account data at top level, approvals + statistics per project. /p/corp trusts
# its subtree (Claude Code walks up to it), /p/home approves nothing; the legacy MCP lists and hasCompletedProjectOnboarding
# it still holds must NOT travel (F2).
_mirror_cfg() { _cfg "$1" '{"numStartups": 9, "userID": "u-mirror", "oauthAccount": {"emailAddress": "mirror@example.com"},
 "projects": {
  "/p/life": {"allowedTools": [], "mcpServers": {}, "enabledMcpjsonServers": ["github"], "disabledMcpjsonServers": ["jira"],
              "hasTrustDialogAccepted": True, "hasClaudeMdExternalIncludesApproved": True,
              "hasClaudeMdExternalIncludesWarningShown": True, "hasCompletedProjectOnboarding": True,
              "lastCost": 1.5, "lastSessionId": "s-mirror"},
  "/p/corp": {"hasTrustDialogAccepted": True, "hasClaudeMdExternalIncludesApproved": False,
                 "hasClaudeMdExternalIncludesWarningShown": False},
  "/p/corp/sub": {"hasTrustDialogAccepted": False, "hasClaudeMdExternalIncludesApproved": True,
                       "hasClaudeMdExternalIncludesWarningShown": True},
  "/p/home": {"hasTrustDialogAccepted": False, "hasClaudeMdExternalIncludesApproved": False,
              "hasClaudeMdExternalIncludesWarningShown": False, "enabledMcpjsonServers": [], "disabledMcpjsonServers": []},
  "/p/alpha": {"enabledMcpjsonServers": ["github", "serena"], "disabledMcpjsonServers": ["jira", "fetch"],
                  "hasTrustDialogAccepted": True, "hasClaudeMdExternalIncludesApproved": True,
                  "hasClaudeMdExternalIncludesWarningShown": True}}}'; }
# An account profile that answered some things itself: /p/alpha DECLINED the imports (its legacy MCP lists are
# Claude Code's to migrate, never ours to touch); /p/social is the account's own (absent from the mirror).
_profile_cfg() { _cfg "$1" '{"numStartups": 2, "userID": "u-max", "hasCompletedOnboarding": True,
 "oauthAccount": {"emailAddress": "max@example.com", "organizationUuid": "org-1"},
 "projects": {
  "/p/social": {"allowedTools": [], "mcpServers": {"x": {"command": "y"}}, "enabledMcpjsonServers": [],
                "disabledMcpjsonServers": [], "hasTrustDialogAccepted": True, "hasClaudeMdExternalIncludesApproved": True,
                "hasClaudeMdExternalIncludesWarningShown": True, "lastCost": 0.25},
  "/p/alpha": {"allowedTools": ["Bash(ls:*)"], "mcpContextUris": [], "mcpServers": {}, "enabledMcpjsonServers": ["jira"],
                  "disabledMcpjsonServers": ["github"], "hasTrustDialogAccepted": True,
                  "hasClaudeMdExternalIncludesApproved": False, "hasClaudeMdExternalIncludesWarningShown": True,
                  "lastSessionId": "s-max"}}}'; }
_approve() {  # $1 dir with mirror.json + profile/.claude.json (made here); runs the helper; stderr → $1/err
    _mirror_cfg "$1/mirror.json"; mkdir -p "$1/profile"; _profile_cfg "$1/profile/.claude.json"; chmod 600 "$1/profile/.claude.json"
    python3 "$APPROVALS" "$1/mirror.json" "$1/profile/.claude.json" 2>"$1/err"
}

test_approvals_missing_copied() {
    local d="$TEST_TMPDIR/a1" rc; mkdir -p "$d"; _approve "$d"; rc=$?
    local p="$d/profile/.claude.json"
    assert_eq "0" "$rc" "carried: $(cat "$d/err")"
    assert_eq '{"allowedTools": [], "disabledMcpjsonServers": [], "enabledMcpjsonServers": [], "hasClaudeMdExternalIncludesApproved": true, "hasClaudeMdExternalIncludesWarningShown": true, "hasTrustDialogAccepted": true, "mcpContextUris": [], "mcpServers": {}}' \
        "$(_get "$p" 'd["projects"]["/p/life"]')" "a mirror project the profile lacks: Claude Code's own empty entry + trust + imports — no MCP answers, no onboarding flag, no statistics"
    assert_eq "true" "$(_get "$p" 'd["projects"]["/p/corp"]["hasTrustDialogAccepted"]')" "a trusted PARENT is carried (Claude Code walks up to it)"
    assert_eq "[true, true, false]" "$(_get "$p" '[d["projects"]["/p/corp/sub"][k] for k in ("hasClaudeMdExternalIncludesApproved", "hasClaudeMdExternalIncludesWarningShown", "hasTrustDialogAccepted")]')" \
        "imports approved in the mirror are carried; a false is never written as an answer"
    assert_eq "false" "$(_get "$p" '"/p/home" in d["projects"]')" "a mirror project that approves nothing creates no entry"
    assert_eq "" "$(cat "$d/err")" "a successful carry prints nothing"
}
run_test "approvals: every mirror project's missing approvals land in the profile, new entries shaped as Claude Code makes them" test_approvals_missing_copied

test_approvals_grant_one_project() {   # CFG-1619: fleet-care's first start needs its own dir approved, no mirror to copy from
    local d="$TEST_TMPDIR/g1" rc=0 p; mkdir -p "$d"; p="$d/.claude.json"
    _profile_cfg "$p"; chmod 600 "$p"
    python3 "$APPROVALS" --grant /home/x/fleet-care "$p" 2>"$d/err" || rc=$?
    assert_eq "0" "$rc" "granted (err: $(cat "$d/err"))"
    assert_eq '{"allowedTools": [], "disabledMcpjsonServers": [], "enabledMcpjsonServers": [], "hasClaudeMdExternalIncludesApproved": true, "hasClaudeMdExternalIncludesWarningShown": true, "hasTrustDialogAccepted": true, "mcpContextUris": [], "mcpServers": {}}' \
        "$(_get "$p" 'd["projects"]["/home/x/fleet-care"]')" "a new entry shaped as Claude Code makes it, with trust + imports approved"
    assert_eq "600" "$(stat -c %a "$p")" "the file keeps its mode"
    assert_eq "false" "$(_get "$p" 'd["projects"]["/p/alpha"]["hasClaudeMdExternalIncludesApproved"]')" "other projects untouched (a decline stays)"
    python3 "$APPROVALS" --grant /p/alpha "$p" 2>"$d/err2"
    assert_eq "false" "$(_get "$p" 'd["projects"]["/p/alpha"]["hasClaudeMdExternalIncludesApproved"]')" "grant-only: an answered imports dialog (a decline) is never flipped"
    local before; before=$(_sig "$p")
    python3 "$APPROVALS" --grant /home/x/fleet-care "$p" 2>/dev/null
    assert_eq "$before" "$(_sig "$p")" "nothing missing: no write"
    rc=0; python3 "$APPROVALS" --grant relative/dir "$p" 2>/dev/null || rc=$?
    assert_eq "2" "$rc" "a relative dir is a usage error"
}
run_test "approvals --grant <dir> (CFG-1619): one project trusted + imports approved, grant-only, same lock" test_approvals_grant_one_project

test_approvals_never_revoked() {
    local d="$TEST_TMPDIR/a2"; mkdir -p "$d"; _approve "$d"; local p="$d/profile/.claude.json"
    assert_eq '[["jira"], ["github"]]' "$(_get "$p" '[d["projects"]["/p/alpha"][k] for k in ("enabledMcpjsonServers", "disabledMcpjsonServers")]')" \
        "MCP answers are never carried or merged: the profile's legacy lists stay exactly as they were"
    assert_eq "[false, true]" "$(_get "$p" '[d["projects"]["/p/alpha"][k] for k in ("hasClaudeMdExternalIncludesApproved", "hasClaudeMdExternalIncludesWarningShown")]')" \
        "imports the account DECLINED (warning shown, not approved) stay declined"
    assert_eq '{"allowedTools": [], "disabledMcpjsonServers": [], "enabledMcpjsonServers": [], "hasClaudeMdExternalIncludesApproved": true, "hasClaudeMdExternalIncludesWarningShown": true, "hasTrustDialogAccepted": true, "lastCost": 0.25, "mcpServers": {"x": {"command": "y"}}}' \
        "$(_get "$p" 'd["projects"]["/p/social"]')" "a project only the account knows is untouched"
    _cfg "$d/m2.json" '{"projects": {"/p/social": {"hasTrustDialogAccepted": False, "hasClaudeMdExternalIncludesApproved": False, "hasClaudeMdExternalIncludesWarningShown": False, "enabledMcpjsonServers": [], "disabledMcpjsonServers": []}}}'
    local before; before=$(_sig "$p"); python3 "$APPROVALS" "$d/m2.json" "$p" 2>/dev/null
    assert_eq "$before" "$(_sig "$p")" "a mirror holding false / empty lists for a project the account approved changes nothing — no write at all"
}
run_test "approvals: grant-only — the account's own answers (incl. a decline) are never flipped or removed" test_approvals_never_revoked

# F2: what a Claude Code launch does to the profile after a carry — moves non-empty legacy MCP lists to settings.local.json
# and deletes them, strips hasCompletedProjectOnboarding — must leave the NEXT launch a no-op, or the two rewrite forever.
_cc_save() {  # $1 profile .claude.json: apply what CC 2.1.280's launch + save do to project entries (atomic replace)
    python3 - "$1" <<'PY'
import json, os, sys
p = sys.argv[1]; d = json.load(open(p))
for e in d["projects"].values():
    for k in ("enabledMcpjsonServers", "disabledMcpjsonServers"):
        if e.get(k): del e[k]
    e.pop("hasCompletedProjectOnboarding", None); e.pop("enableAllProjectMcpServers", None)
json.dump(d, open(p + ".cc", "w"), indent=2); os.replace(p + ".cc", p)
PY
}
test_approvals_noop_after_cc_migrated_mcp_lists() {
    local d="$TEST_TMPDIR/a2b" rc before; mkdir -p "$d"; _approve "$d"; local p="$d/profile/.claude.json"
    _cc_save "$p"; before=$(_sig "$p"); sleep 0.05
    python3 "$APPROVALS" "$d/mirror.json" "$p" 2>"$d/err2"; rc=$?
    assert_eq "0" "$rc"
    assert_eq "$before" "$(_sig "$p")" "the next launch after Claude Code migrated the lists: no write (inode, mtime, size, mode)"
    assert_eq "" "$(cat "$d/err2")" "and silent"
    assert_eq "false" "$(_get "$p" 'any(k in e for e in d["projects"].values() for k in ("hasCompletedProjectOnboarding", "enableAllProjectMcpServers"))')" \
        "no key Claude Code strips was ever re-added"
}
run_test "approvals: once Claude Code has migrated the legacy MCP lists and stripped onboarding, the next launch is a no-op (F2)" test_approvals_noop_after_cc_migrated_mcp_lists

test_approvals_unrelated_keys_identical() {
    local d="$TEST_TMPDIR/a3"; mkdir -p "$d"; _mirror_cfg "$d/mirror.json"; mkdir -p "$d/profile"
    _profile_cfg "$d/profile/.claude.json"; cp "$d/profile/.claude.json" "$d/before.json"
    python3 "$APPROVALS" "$d/mirror.json" "$d/profile/.claude.json" 2>/dev/null
    assert_eq "true" "$(_get "$d/profile/.claude.json" '"/p/life" in d["projects"]')" "precondition: the file WAS rewritten (else this test proves nothing)"
    local verdict; verdict=$(python3 - "$d/before.json" "$d/profile/.claude.json" "$APPROVAL_KEYS" <<'PY'
import json, sys
b, a, keys = json.load(open(sys.argv[1])), json.load(open(sys.argv[2])), set(sys.argv[3].split())
skeleton = {"allowedTools": [], "mcpContextUris": [], "mcpServers": {}, "enabledMcpjsonServers": [],
            "disabledMcpjsonServers": []}   # Claude Code's empty entry minus the approval keys
strip = lambda e: {k: v for k, v in e.items() if k not in keys}
bad = [k for k in set(a) | set(b) if k != "projects" and a.get(k) != b.get(k)]
bad += [p for p in b["projects"] if strip(a["projects"][p]) != strip(b["projects"][p])]
bad += [p for p in a["projects"] if p not in b["projects"] and strip(a["projects"][p]) != skeleton]
print("same" if not bad else "changed: %s" % bad)
PY
)
    assert_eq "same" "$verdict" "outside projects.<dir>.<approval keys> nothing differs (new entries carry only Claude Code's empty defaults)"
}
run_test "approvals: every key outside projects.<dir>.<approval keys> is unchanged (parsed JSON compared)" test_approvals_unrelated_keys_identical

test_approvals_no_write_when_nothing_missing() {
    local d="$TEST_TMPDIR/a4" rc; mkdir -p "$d"; _approve "$d"; local p="$d/profile/.claude.json" before
    before=$(_sig "$p"); sleep 0.05
    python3 "$APPROVALS" "$d/mirror.json" "$p" 2>"$d/err2"; rc=$?
    assert_eq "0" "$rc"; assert_eq "$before" "$(_sig "$p")" "second run: inode, mtime, size and mode unchanged"
    assert_eq "" "$(cat "$d/err2")" "and silent"
    assert_eq "" "$(find "$d/profile" -mindepth 1 -not -name .claude.json)" "no lock dir and no temp file left behind"
}
run_test "approvals: nothing missing → no write (inode + mtime unchanged), no lock taken, nothing left behind" test_approvals_no_write_when_nothing_missing

test_approvals_mode_preserved() {
    local d="$TEST_TMPDIR/a5" m; mkdir -p "$d"; _mirror_cfg "$d/mirror.json"; mkdir -p "$d/profile"
    for m in 640 600; do
        _profile_cfg "$d/profile/.claude.json"; chmod "$m" "$d/profile/.claude.json"
        python3 "$APPROVALS" "$d/mirror.json" "$d/profile/.claude.json" 2>/dev/null
        assert_eq "true" "$(_get "$d/profile/.claude.json" 'd["projects"]["/p/life"]["hasTrustDialogAccepted"]')" "written (mode $m)"
        assert_eq "$m" "$(stat -c %a "$d/profile/.claude.json")" "the file keeps its mode $m"
    done
}
run_test "approvals: the rewritten file keeps its mode" test_approvals_mode_preserved

_one_line_unchanged() {  # $1 profile path, $2 mirror, $3 label [$4 file to fingerprint, default $1] — exit 1, one line, untouched
    local f="${4:-$1}" before rc err; before=$(sha256sum "$f" 2>/dev/null)
    err=$(python3 "$APPROVALS" "$2" "$1" 2>&1 >/dev/null); rc=$?
    assert_eq "1" "$rc" "$3: skipped (exit 1)"
    assert_eq "1" "$(printf '%s\n' "$err" | grep -c .)" "$3: exactly one stderr line: $err"
    assert_eq "$before" "$(sha256sum "$f" 2>/dev/null)" "$3: the profile is not touched"
}
test_approvals_bad_inputs_one_line() {
    local d="$TEST_TMPDIR/a6"; mkdir -p "$d/profile"; local p="$d/profile/.claude.json"
    _mirror_cfg "$d/mirror.json"; _profile_cfg "$p"
    _one_line_unchanged "$p" "$d/nosuch.json" "missing mirror"
    printf '{"projects": {' > "$d/broken.json"; _one_line_unchanged "$p" "$d/broken.json" "malformed mirror"
    printf '{"oauthAccount": {"emailAddress": "max@exa' > "$p"; _one_line_unchanged "$p" "$d/mirror.json" "malformed profile"
    _cfg "$p" '{"projects": ["not", "a", "map"]}'; _one_line_unchanged "$p" "$d/mirror.json" "profile projects not a map"
    rm -f "$p"; _one_line_unchanged "$p" "$d/mirror.json" "missing profile"
    assert_file_not_exists "$p" "a missing profile .claude.json is never created (cswap owns its bootstrap)"
    _profile_cfg "$d/elsewhere.json"; ln -s "$d/elsewhere.json" "$p"; _one_line_unchanged "$p" "$d/mirror.json" "symlinked profile" "$d/elsewhere.json"
    [ -L "$p" ] || { echo "the symlink was replaced"; return 1; }
}
run_test "approvals: missing / malformed mirror or profile, or a symlinked profile → exit 1, one stderr line, nothing written" test_approvals_bad_inputs_one_line

test_approvals_honours_config_lock() {
    local d="$TEST_TMPDIR/a7" rc t0 err; mkdir -p "$d"; _mirror_cfg "$d/mirror.json"; mkdir -p "$d/profile"
    local p="$d/profile/.claude.json"; _profile_cfg "$p"; local before; before=$(sha256sum "$p")
    mkdir "$p.lock"; touch -d '1 hour ago' "$p.lock"   # held — even a STALE-looking one is never taken over
    t0=$(date +%s%N); err=$(CSWAP_APPROVALS_LOCK_WAIT=0.4 python3 "$APPROVALS" "$d/mirror.json" "$p" 2>&1); rc=$?
    assert_eq "1" "$rc" "a held config lock: skipped"; assert_contains "$err" ".claude.json.lock" "the line names the lock"
    assert_eq "$before" "$(sha256sum "$p")" "nothing written while Claude Code's lock is held"
    assert_dir_exists "$p.lock" "the lock is not taken over or removed"
    echo "  measured: gave up after $(( ($(date +%s%N) - t0) / 1000000 )) ms (budget 400 ms + start-up)"
    assert_contains "$err" "stale" "F6: a lock older than 10 s is called stale"
    [[ "$err" =~ 36[0-9][0-9]\ s\ old ]] || { echo "    F6: the line gives the lock's age (~3600 s): $err"; return 1; }
    assert_contains "$err" "next Claude Code save" "and says when it clears"
    rmdir "$p.lock"; mkdir "$p.lock"   # a FRESH lock: a Claude Code is writing right now
    err=$(CSWAP_APPROVALS_LOCK_WAIT=0.3 python3 "$APPROVALS" "$d/mirror.json" "$p" 2>&1)
    assert_contains "$err" "a Claude Code is writing" "F6: a fresh lock is reported as held by a writer: $err"
    assert_not_contains "$err" "stale" "and not as stale"
    ( sleep 0.3; rmdir "$p.lock" ) & local bg=$!
    CSWAP_APPROVALS_LOCK_WAIT=3 python3 "$APPROVALS" "$d/mirror.json" "$p" 2>/dev/null; rc=$?; wait "$bg"
    assert_eq "0" "$rc" "the lock released while waiting → carried"
    assert_eq "true" "$(_get "$p" 'd["projects"]["/p/life"]["hasTrustDialogAccepted"]')"
    assert_eq "" "$(find "$d/profile" -mindepth 1 -not -name .claude.json)" "its own lock released, no temp file left"
}
run_test "approvals: Claude Code's config lock (<file>.lock dir) is waited for briefly and never stolen" test_approvals_honours_config_lock

# F3: a writer that ignores the lock (Claude Code's own fallback write takes none) changes the file between the
# helper's under-lock read and its rename. CSWAP_APPROVALS_TEST_HOOK=<prefix> (tests only) parks the helper there:
# it creates <prefix>.ready and waits for <prefix>.go. The writer's version must survive, ours must not land.
_race() {  # $1 dir with mirror.json + profile/.claude.json, $2 writer command (run at .ready); stderr → $1/err
    local h="$1/hook" bg; rm -f "$h.ready" "$h.go"
    ( for _ in $(seq 1 100); do [ -e "$h.ready" ] && break; sleep 0.05; done; eval "$2"; touch "$h.go" ) & bg=$!
    CSWAP_APPROVALS_TEST_HOOK="$h" python3 "$APPROVALS" "$1/mirror.json" "$1/profile/.claude.json" 2>"$1/err"; local rc=$?
    wait "$bg"; return "$rc"
}
test_approvals_file_changed_in_window() {
    local d="$TEST_TMPDIR/a8" rc p; mkdir -p "$d/profile"; p="$d/profile/.claude.json"; _mirror_cfg "$d/mirror.json"
    local how want; for how in replace in-place; do
        _profile_cfg "$p"; _cfg "$d/theirs.json" '{"numStartups": 77, "projects": {}}'
        if [ "$how" = replace ]; then want=77; _race "$d" "cp '$d/theirs.json' '$p.new' && mv '$p.new' '$p'"; rc=$?
        else want=2; _race "$d" "printf ' ' >> '$p'"; rc=$?; fi
        assert_eq "1" "$rc" "$how: the file changed after the under-lock read → skipped"
        assert_eq "1" "$(grep -c . "$d/err")" "$how: one stderr line: $(cat "$d/err")"
        assert_contains "$(cat "$d/err")" "changed after it was read under the lock" "$how: the identity check (inode, mtime, size) fired, not the lock check"
        assert_eq "$want" "$(_get "$p" 'd["numStartups"]')" "$how: the other writer's file is the one left"
        assert_eq "false" "$(_get "$p" '"/p/life" in d["projects"]')" "$how: our version did not land over it"
        assert_eq "" "$(find "$d/profile" -mindepth 1 -not -name .claude.json)" "$how: temp file removed, lock released"
    done
}
run_test "approvals: a file replaced or rewritten between the under-lock read and the rename → skipped, theirs kept (F3)" test_approvals_file_changed_in_window

test_approvals_lone_surrogate_and_nan() {
    local d="$TEST_TMPDIR/a9" rc; mkdir -p "$d/profile"; local p="$d/profile/.claude.json"; _mirror_cfg "$d/mirror.json"
    _cfg "$p" '{"userID": "u-max", "note": "\ud800half", "projects": {}}'
    python3 "$APPROVALS" "$d/mirror.json" "$p" 2>"$d/err"; rc=$?
    assert_eq "0" "$rc" "a lone surrogate in the profile: carried anyway: $(cat "$d/err")"
    assert_eq "true" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(str(d["note"] == "\ud800half" and d["projects"]["/p/life"]["hasTrustDialogAccepted"]).lower())' "$p")" \
        "the surrogate survives as a \\u escape (ensure_ascii retry) and life is trusted"
    printf '{"userID": "u-max", "lastCost": NaN, "projects": {}}' > "$p"
    _one_line_unchanged "$p" "$d/mirror.json" "NaN in the profile (not JSON Claude Code can read; allow_nan=False)"
}
run_test "approvals: a lone surrogate is written as an escape; NaN/Infinity is refused with one line (F5)" test_approvals_lone_surrogate_and_nan

test_approvals_odd_project_skipped_alone() {
    local d="$TEST_TMPDIR/a10" rc; mkdir -p "$d/profile"; local p="$d/profile/.claude.json"
    _cfg "$d/mirror.json" '{"projects": {"/p/life": {"hasTrustDialogAccepted": True}, "/p/odd-mirror": "not an entry",
        "/p/odd-value": {"hasTrustDialogAccepted": True}, "/p/null": {"hasTrustDialogAccepted": True},
        "/p/odd-own": {"hasTrustDialogAccepted": "yes"}}}'
    _cfg "$p" '{"projects": {"/p/odd-value": {"hasTrustDialogAccepted": "maybe"}, "/p/null": None}}'
    python3 "$APPROVALS" "$d/mirror.json" "$p" 2>"$d/err"; rc=$?
    assert_eq "0" "$rc" "odd entries are skipped one by one, the rest carried"
    assert_eq "true" "$(_get "$p" 'd["projects"]["/p/life"]["hasTrustDialogAccepted"]')" "a normal project is still carried"
    assert_eq '{"/p/null": null, "/p/odd-value": {"hasTrustDialogAccepted": "maybe"}}' \
        "$(_get "$p" '{k: v for k, v in d["projects"].items() if k != "/p/life"}')" "odd profile entries are left exactly as they were; nothing made from odd mirror ones"
    assert_eq "1" "$(grep -c . "$d/err")" "one stderr line names them: $(cat "$d/err")"
    local x; for x in /p/odd-mirror /p/odd-value /p/null /p/odd-own; do assert_contains "$(cat "$d/err")" "$x"; done
    assert_contains "$(cat "$d/err")" "carried for 1 project(s); 4 project(s) skipped" "N3: says what WAS carried"
    python3 "$APPROVALS" "$d/mirror.json" "$p" 2>"$d/err2"; rc=$?   # the next launch: nothing missing any more
    assert_eq "0" "$rc"; assert_eq "1" "$(grep -c . "$d/err2")" "still one line: $(cat "$d/err2")"
    assert_contains "$(cat "$d/err2")" "nothing carried; 4 project(s) skipped" "N3: never claims a carry that did not happen"
}
run_test "approvals: a project whose entry holds unexpected types is skipped alone, named in one line (F5)" test_approvals_odd_project_skipped_alone

test_approvals_null_is_unanswered() {   # N3: a null approval is no answer — carried over, never skipped for good
    local d="$TEST_TMPDIR/a11" rc; mkdir -p "$d/profile"; local p="$d/profile/.claude.json"
    _cfg "$d/mirror.json" '{"projects": {"/p/life": {"hasTrustDialogAccepted": True, "hasClaudeMdExternalIncludesApproved": True,
        "hasClaudeMdExternalIncludesWarningShown": True}}}'
    _cfg "$p" '{"projects": {"/p/life": {"hasTrustDialogAccepted": None, "hasClaudeMdExternalIncludesWarningShown": None, "lastCost": 2}}}'
    python3 "$APPROVALS" "$d/mirror.json" "$p" 2>"$d/err"; rc=$?
    assert_eq "0" "$rc"; assert_eq "" "$(cat "$d/err")" "no 'skipped' line for a null"
    assert_eq '{"hasClaudeMdExternalIncludesApproved": true, "hasClaudeMdExternalIncludesWarningShown": true, "hasTrustDialogAccepted": true, "lastCost": 2}' \
        "$(_get "$p" 'd["projects"]["/p/life"]')" "null trust and null imports-seen read as unanswered: carried"
}
run_test "approvals: a null approval value in the profile is unanswered, not odd — carried, no line (N3)" test_approvals_null_is_unanswered

# F1: setup/scripts is a guarded dir — template-push refuses every push while a file there has no manifest row.
# Proven with template-push.sh's OWN functions (extracted read-only: the script runs main when sourced).
test_manifest_rows_for_cswap_approvals() {
    local tp="$REPO_ROOT/setup/scripts/template-push.sh" out
    out=$( CFG_REPO="$REPO_ROOT"; log_error() { echo "ERR $*"; }
        # shellcheck source=/dev/null
        source <(sed -n -e '/^get_identical_files() {/,/^}/p' -e '/^get_intentional_files() {/,/^}/p' \
            -e '/^get_excluded_entries() {/,/^}/p' -e '/^GUARDED_DIRS=(/,/)$/p' -e '/^validate_manifest_coverage() {/,/^}/p' "$tp")
        declare -F get_excluded_entries validate_manifest_coverage >/dev/null || { echo "EXTRACT-FAILED"; exit; }
        echo "excluded: $(get_excluded_entries | grep -cxF setup/scripts/cswap-approvals.py)"
        echo "tracked: $( { get_identical_files; get_intentional_files; } | grep -cxF setup/scripts/cswap-approvals.py)"
        validate_manifest_coverage | grep -F 'UNTRACKED: setup/scripts/cswap' )
    assert_not_contains "$out" "EXTRACT-FAILED" "template-push.sh's manifest functions were extracted"
    assert_contains "$out" "tracked: 1" "cswap-approvals.py has a 'Must Be Identical' row (ships with the cswap layer, CFG-1174 S1)"
    assert_contains "$out" "excluded: 0" "and is no longer listed as Intentionally Not Propagated"
    assert_not_contains "$out" "UNTRACKED" "validate_manifest_coverage reports no cswap* file under the guarded dirs"
}
if [ -f "$REPO_ROOT/setup/scripts/template-push.sh" ]; then
    run_test "manifest: cswap-approvals.py is tracked for propagation by template-push's own coverage functions (F1, CFG-1174)" test_manifest_rows_for_cswap_approvals
else   # the push tooling and its ledger are the config repo's; a deployed template has neither
    skip_test "manifest: cswap-approvals.py is tracked for propagation (F1)" "template-push.sh is not in this checkout (cfg-only tooling)"
fi

_fake_python() {  # $1 home: a python3 first on PATH that logs each call, then runs the real one
    mkdir -p "$1/fakebin"
    printf '#!/usr/bin/env bash\necho "$*" >> "%s/python.calls"\nexec /usr/bin/python3 "$@"\n' "$1" > "$1/fakebin/python3"
    chmod +x "$1/fakebin/python3"
}
_shim() { local h="$1"; shift; CSWAP_REAL_HOME="$h" HOME="$h/$SHIM_REL" PATH="$h/fakebin:/usr/bin:/bin" "$h/$SHIM_REL/bin/claude" "$@"; }

test_shim_carries_approvals_at_launch() {
    local h="$TEST_TMPDIR/s1"; _setup "$h"; _fake_python "$h"; _run "$h" list >/dev/null
    _mirror_cfg "$h/.cc-mirror/mclaude/config/.claude.json"
    local sess="$h/.local/share/claude-swap/sessions/2-m_example.com"; mkdir -p "$sess"; _profile_cfg "$sess/.claude.json"
    local out; out=$(CLAUDE_CONFIG_DIR="$sess" _shim "$h" --resume 2>"$h/err")
    assert_eq "LAUNCH CCD=$sess HOME=$h SEC=unset ARGS=--resume" "$out" "claude still launches, args intact"
    assert_eq "true" "$(_get "$sess/.claude.json" 'd["projects"]["/p/life"]["hasTrustDialogAccepted"]')" "the mirror's trust for life reached the profile"
    assert_eq "" "$(cat "$h/err")" "silent on success"
    local before; before=$(_sig "$sess/.claude.json"); : > "$h/python.calls"
    CLAUDE_CONFIG_DIR="$sess" _shim "$h" auth status --json >/dev/null 2>&1
    assert_eq "" "$(cat "$h/python.calls")" "cswap's auth-status probe (claude auth status) runs no helper"
    _mirror_cfg "$h/m.json"; cp "$h/m.json" "$h/.cc-mirror/mclaude/config/.claude.json"
    CLAUDE_CONFIG_DIR="$h/.cc-mirror/mclaude/config" _shim "$h" >/dev/null 2>&1
    assert_eq "" "$(cat "$h/python.calls")" "CLAUDE_CONFIG_DIR = the mirror: nothing to carry, no python run"
    assert_eq "$(sha256sum < "$h/m.json")" "$(sha256sum < "$h/.cc-mirror/mclaude/config/.claude.json")" "the mirror is never written"
    assert_eq "$before" "$(_sig "$sess/.claude.json")" "neither run touched the profile"
}
run_test "claude shim: carries the mirror's approvals into the profile before exec; skips the auth probe and the mirror" test_shim_carries_approvals_at_launch

test_shim_launches_despite_failure() {
    local h="$TEST_TMPDIR/s2"; _setup "$h"; _run "$h" list >/dev/null; _mirror_cfg "$h/.cc-mirror/mclaude/config/.claude.json"
    local sess="$h/.local/share/claude-swap/sessions/2-m_example.com"; mkdir -p "$sess"; printf '{"broken' > "$sess/.claude.json"
    local out; out=$(CLAUDE_CONFIG_DIR="$sess" _shim "$h" -p hi 2>"$h/err")
    assert_eq "LAUNCH CCD=$sess HOME=$h SEC=unset ARGS=-p hi" "$out" "a malformed profile never stops the launch, and nothing reaches stdout"
    assert_eq "1" "$(grep -c . "$h/err")" "one stderr line: $(cat "$h/err")"
    assert_eq '{"broken' "$(cat "$sess/.claude.json")" "the malformed file is left as it was"
    ln -sfn "$h/.cc-mirror/mclaude/config" "$h/via-link"; : > "$h/err"
    out=$(CLAUDE_CONFIG_DIR="$h/via-link" _shim "$h" 2>"$h/err")
    assert_contains "$out" "LAUNCH" "a profile path that IS the mirror (through a link) launches"
    assert_eq "" "$(cat "$h/err")" "same file as the mirror: nothing to carry, no warning"
}
run_test "claude shim: a failed carry is one stderr line and Claude Code launches anyway" test_shim_launches_despite_failure

# CFG-1596: an account profile is a config dir of its own, so the auto-mode environment offer ("Teach auto mode about
# your environment?") is answered there too, by cc-startup-offers.py, before Claude Code starts; silent on success.
test_shim_answers_startup_offers_in_the_profile() {
    local h="$TEST_TMPDIR/s4"; _setup "$h"; _run "$h" list >/dev/null; _mirror_cfg "$h/.cc-mirror/mclaude/config/.claude.json"
    local sess="$h/.local/share/claude-swap/sessions/2-m_example.com"; mkdir -p "$sess"; _profile_cfg "$sess/.claude.json"
    local out before; out=$(CLAUDE_CONFIG_DIR="$sess" _shim "$h" --resume 2>"$h/err")
    echo "    measured: out=$out; err=$(cat "$h/err"); dismissed=$(_get "$sess/.claude.json" 'd.get("autoModeEnvSetup", {}).get("dismissed")')"
    assert_eq "LAUNCH CCD=$sess HOME=$h SEC=unset ARGS=--resume" "$out" "claude still launches, args intact"
    assert_eq "true" "$(_get "$sess/.claude.json" 'd.get("autoModeEnvSetup", {}).get("dismissed")')" "the profile carries the answer"
    assert_eq "" "$(cat "$h/err")" "silent on success"
    before=$(_sig "$sess/.claude.json")
    CLAUDE_CONFIG_DIR="$sess" _shim "$h" >/dev/null 2>&1
    assert_eq "$before" "$(_sig "$sess/.claude.json")" "an answered profile is not rewritten"
    assert_file_contains "$h/$SHIM_REL/bin/claude" "cc-startup-offers.py" "the shim calls the repo's seeder"
}
run_test "claude shim: answers the auto-mode environment offer in the account profile before exec (CFG-1596)" test_shim_answers_startup_offers_in_the_profile

test_shim_offer_failure_is_one_line_and_launches() {
    local h="$TEST_TMPDIR/s5"; _setup "$h"; _run "$h" list >/dev/null; _mirror_cfg "$h/.cc-mirror/mclaude/config/.claude.json"
    local sess="$h/.local/share/claude-swap/sessions/2-m_example.com"; mkdir -p "$sess"
    printf '{"projects": {}, "autoModeEnvSetup": "odd"}\n' > "$sess/.claude.json"
    local out; out=$(CLAUDE_CONFIG_DIR="$sess" _shim "$h" -p hi 2>"$h/err")
    echo "    measured: err=$(cat "$h/err")"
    assert_eq "LAUNCH CCD=$sess HOME=$h SEC=unset ARGS=-p hi" "$out" "an unanswerable offer never stops the launch"
    assert_contains "$(cat "$h/err")" "SKIPPED" "the reason reaches stderr"
    assert_contains "$(cat "$h/err")" "autoModeEnvSetup is not an object"
}
run_test "claude shim: an offer that cannot be answered is a stderr line, Claude Code launches anyway (CFG-1596)" test_shim_offer_failure_is_one_line_and_launches

test_shim_generation_idempotent() {
    local h="$TEST_TMPDIR/s3"; _setup "$h"; _run "$h" list >/dev/null
    local first; first=$(sha256sum < "$h/$SHIM_REL/bin/claude")
    _run "$h" list >/dev/null
    assert_eq "$first" "$(sha256sum < "$h/$SHIM_REL/bin/claude")" "build_shim rewrites bin/claude byte-identically"
    assert_file_contains "$h/$SHIM_REL/bin/claude" "$APPROVALS" "and it calls the repo's approvals helper by absolute path"
    bash -n "$h/$SHIM_REL/bin/claude" || { echo "generated shim has a syntax error"; return 1; }
}
run_test "claude shim: generation is idempotent and wires cswap-approvals.py" test_shim_generation_idempotent

# CFG-1087 slice 2: the mclaude launcher is found through lib-portable (_cc_launcher_find), so a
# ~/.cc-mirror/bin/mclaude.cmd — cc-mirror's location on native Windows — also yields mclaude-keep-ccd.
test_cmd_launcher_generates_keep_ccd() {
    local h="$TEST_TMPDIR/f-cmd"; _setup "$h"
    mkdir -p "$h/.cc-mirror/bin"; mv "$h/.local/bin/mclaude" "$h/.cc-mirror/bin/mclaude.cmd"
    _run "$h" list >/dev/null
    [ -x "$h/$SHIM_REL/bin/mclaude-keep-ccd" ] || { echo "mclaude-keep-ccd was not generated from the .cmd launcher (hardcoded ~/.local/bin/mclaude?)"; return 1; }
    assert_file_contains "$h/$SHIM_REL/bin/mclaude-keep-ccd" 'CLAUDE_CONFIG_DIR:-' "the generated launcher keeps cswap's CLAUDE_CONFIG_DIR"
}
run_test "launcher at ~/.cc-mirror/bin/mclaude.cmd yields mclaude-keep-ccd (native Windows location)" test_cmd_launcher_generates_keep_ccd

suite_summary
