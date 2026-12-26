#!/usr/bin/env bash
# Tests for setup/scripts/fleet-session.sh (CFG-1130): the ONE non-interactive command a headless caller
# (a voice assistant's brain, a `claude -p`) uses to list, start, talk to, read, stop fleet project sessions and run caretaking.
# Hermetic: a fixture /proc with fake claudes and their session records (lib-remote-session-fixture.sh, Layer A),
# fixture transcripts, a sandboxed HOME, a fixture registry, and a STUB remote-session.sh (FLEET_SESSION_RS) that
# records every call and answers as scripted — so no real session is typed into, started or stopped, and the real
# ~/.afd-care is never read or written (lib-care.sh's CARE_* path knobs point into the temp dir).
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

FS="$REPO_ROOT/setup/scripts/fleet-session.sh"
REPO_LIB="$REPO_ROOT/global/hooks/lib-care.sh"

suite_header "fleet-session.sh — the headless caller's one command (CFG-1130)"

# ── fixtures ─────────────────────────────────────────────────────────────────
f_setup() {
    a_setup
    export HOME="$TEST_TMPDIR/home"; mkdir -p "$HOME/.claude/logs"
    export RS_REGISTRY="$TEST_TMPDIR/registry.md"
    cat > "$RS_REGISTRY" << 'EOF'
| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|--------------|----------|------|-------|-------|
| alpha | P1 | — | `~/alpha` | | x | code | active | |
| beta | P2 | — | `~/beta` | | x | code | active | |
| fleet-x | P1 | — | `~/fleet-x` | | x | meta | active | |
| corp | P2 | — | `~/corp` | | x | tooling | active | |
| corp-sub | P3 | corp | `~/corp/sub` | | x | business | new | |
| corp-ext | P2 | corp | `~/corp-ext` | | x | code | active | |
| corp-app | P2 | corp | `~/corp/app` | | x | code | active | |
| voice | P2 | — | `~/voice` | | x | code | active | |
EOF
    # The script is run from a tree named fleet-x (setup/scripts linked to the real one), so the caretaker project
    # defaults to that name — the config repo the script lives in (CFG-1174 D7). Its conf is a fixture path: the
    # repo's real setup/config/fleet-session-confidential.conf is never read (absent here = every reply readable, D6).
    mkdir -p "$TEST_TMPDIR/fleet-x/setup"; ln -sfn "$REPO_ROOT/setup/scripts" "$TEST_TMPDIR/fleet-x/setup/scripts"
    FS_RUN="$TEST_TMPDIR/fleet-x/setup/scripts/fleet-session.sh"
    export FLEET_SESSION_CONF="$TEST_TMPDIR/fleet-session-confidential.conf"; rm -f "$FLEET_SESSION_CONF"
    unset FLEET_SESSION_CARETAKER FLEET_SESSION_CONFIDENTIAL_ROOT FLEET_SESSION_CONFIDENTIAL_PARENT
    export FLEET_SESSION_RS="$TEST_TMPDIR/rs-stub" STUB_LOG="$TEST_TMPDIR/rs-calls"
    : > "$STUB_LOG"; rm -f "$STUB_LOG.rc" "$STUB_LOG.out" "$STUB_LOG.err"
    cat > "$FLEET_SESSION_RS" << 'EOF'
#!/usr/bin/env bash
# fixture remote-session.sh: records the exact call (|-separated), answers as scripted, types nowhere
printf '%s|' "$@" >> "$STUB_LOG"; echo >> "$STUB_LOG"
[[ -f "$STUB_LOG.out" ]] && cat "$STUB_LOG.out"
[[ -f "$STUB_LOG.err" ]] && cat "$STUB_LOG.err" >&2
rc=0; [[ -f "$STUB_LOG.rc" ]] && rc=$(cat "$STUB_LOG.rc")
exit "$rc"
EOF
    chmod +x "$FLEET_SESSION_RS"
    # fixture afd: records `afk on` calls, answers with AFD_STUB_RC (default 0) — never the real AFK state
    export FLEET_SESSION_AFD="$TEST_TMPDIR/afd-stub" AFD_LOG="$TEST_TMPDIR/afd-calls"; : > "$AFD_LOG"; unset AFD_STUB_RC
    cat > "$FLEET_SESSION_AFD" << 'EOF'
#!/usr/bin/env bash
printf '%s|' "$@" >> "$AFD_LOG"; echo >> "$AFD_LOG"
[[ "${AFD_STUB_RC:-0}" -eq 0 ]] && echo "AFK mode ON — permissions will route to Telegram" || echo "afd: daemon unreachable" >&2
exit "${AFD_STUB_RC:-0}"
EOF
    chmod +x "$FLEET_SESSION_AFD"
    export CARE_FILE="$TEST_TMPDIR/care" CARE_STATE_DIR="$TEST_TMPDIR/care.d" CARE_AFK_FILE="$TEST_TMPDIR/afk"
    export CARE_LOG="$TEST_TMPDIR/afk.log" CARE_LIB="$REPO_LIB" CARE_PROC="$PROC"
    export RS_GATE_LOG="$TEST_TMPDIR/gate.log" RS_POLL=0.1 FLEET_SESSION_SIDECARS="$TEST_TMPDIR/sidecars"
    mkdir -p "$FLEET_SESSION_SIDECARS"
    unset CARE_DEFAULT_THRESHOLD CARE_CARETAKERS CARE_CLAUDE_PID CLAUDE_CONFIG_DIR FLEET_SESSION_MAX_CHARS
    F_BG=()
}
f_teardown() {
    local p; for p in "${F_BG[@]}"; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
    unset RS_REGISTRY FLEET_SESSION_RS STUB_LOG CARE_FILE CARE_STATE_DIR CARE_AFK_FILE CARE_LOG CARE_LIB CARE_PROC
    unset RS_GATE_LOG RS_POLL FLEET_SESSION_SIDECARS CARE_CLAUDE_PID FLEET_SESSION_MAX_CHARS
    unset FLEET_SESSION_AFD AFD_LOG AFD_STUB_RC FLEET_SESSION_CONF FLEET_SESSION_CARETAKER FLEET_SESSION_CONFIDENTIAL_ROOT FLEET_SESSION_CONFIDENTIAL_PARENT
    a_teardown
}
# f_stub <rc> [stdout] [stderr] — what the stub remote-session answers on its next calls
f_stub() { echo "$1" > "$STUB_LOG.rc"; printf '%s\n' "${2:-}" > "$STUB_LOG.out"; printf '%s\n' "${3:-}" > "$STUB_LOG.err"; }
f_calls() { cat "$STUB_LOG"; }
# f_run <args…> — fleet-session.sh; RC, OUT (stdout), ERR (stderr)
# env -u TMUX: the suite runs inside a tmux job, and a set $TMUX points tmux at that outer server instead of the
# test's private TMUX_TMPDIR server (the show tests failed only in the full suite, 2026-11-30)
f_run() { RC=0; OUT=$(env -u TMUX bash "$FS_RUN" "$@" 2> "$TEST_TMPDIR/err") || RC=$?; ERR=$(cat "$TEST_TMPDIR/err"); }
# f_session <cwd> [status] [tty] — a fake claude with an interactive record in the mirror; echoes its pid
f_session() {
    local p; p=$(a_spawn claude "${3:-/dev/pts/40}" "$1" claude)
    f_record "$p" "status=${2:-idle}" "kind=interactive" "entrypoint=cli"
    echo "$p"
}
# f_record <pid> key=value… — set fields of the fixture record (RS_CC_DIR)
f_record() {
    python3 -c 'import json,sys
p = sys.argv[1]; d = json.load(open(p))
for kv in sys.argv[2:]:
    k, v = kv.split("=", 1); d[k] = v
json.dump(d, open(p, "w"))' "$CC/sessions/$1.json" "${@:2}"
}
# f_transcript <pid> — path of the fixture transcript for that pid's record (created empty)
f_transcript() { mkdir -p "$CC/projects/-x"; local t="$CC/projects/-x/sid-$1.jsonl"; : > "$t"; echo "$t"; }
# f_reply_transcript <transcript> — two turns: a startup, then a question answered after a tool call
f_reply_transcript() {
    t_user "$1" "startup"; t_text "$1" "Startup done."; t_end "$1"
    t_user "$1" "how did last night's run go?"
    t_meta "$1" "<system-reminder>context budget 12 %</system-reminder>"
    t_text "$1" "Let me check the log."; t_tool "$1"; t_result "$1" "run finished 03:12, 0 errors"
    t_text "$1" "Last night's run finished at 03:12 with no errors."
    t_text "$1" "Nothing else to report."
    t_end "$1"
}
f_later() {  # <seconds> <cmd…> — run <cmd> after <seconds>, in the background (killed at teardown)
    local s="$1"; shift; ( sleep "$s"; "$@" ) & F_BG+=("$!")
}

# ── usage ────────────────────────────────────────────────────────────────────
test_usage() {
    f_setup
    f_run; assert_eq 2 "$RC" "no verb → exit 2"; assert_contains "$ERR" "usage" "stderr shows usage"
    f_run frobnicate; assert_eq 2 "$RC" "unknown verb → exit 2"; assert_contains "$ERR" "frobnicate" "names the verb"
    f_run --help; assert_eq 0 "$RC" "--help → exit 0"; assert_contains "$OUT" "fleet-session.sh" "prints the usage text"
    f_run list --bogus; assert_eq 2 "$RC" "unknown option → exit 2"
    assert_eq "" "$(f_calls)" "usage errors reach remote-session never"
    f_teardown
}
run_test "usage: no verb, unknown verb, unknown option → exit 2; --help → 0; nothing driven" test_usage

# ── list ─────────────────────────────────────────────────────────────────────
test_list() {
    f_setup; local a b c s
    a=$(f_session "$HOME/alpha" idle)
    b=$(f_session "$HOME/beta/.claude/worktrees/agent-abc" busy /dev/pts/41)
    c=$(f_session "$HOME/corp/app" waiting /dev/pts/42)
    s=$(a_spawn claude /dev/pts/43 "$HOME/voice" claude); f_record "$s" "kind=interactive" "entrypoint=sdk-cli" "status=busy"
    printf '{"pct": 42, "used": 1}\n' > "$FLEET_SESSION_SIDECARS/.context-budget-sid-$a.json"
    f_run list
    echo "  measured: $(tr '\n' ';' <<<"$OUT")"
    assert_eq 0 "$RC" "list → exit 0"
    assert_contains "$OUT" "alpha: idle, pid $a, context 42 %" "project, status, pid and context % from the sidecar"
    assert_contains "$OUT" "beta: busy, pid $b, worktree agent-abc" "a worktree session is labelled by its project, its worktree noted (CFG-1531)"
    assert_not_contains "$OUT" "agent-abc:" "never labelled by the worktree dir"
    assert_contains "$OUT" "corp-app: waiting, pid $c" "a nested registry project by its registry name; waiting = a dialog"
    assert_not_contains "$OUT" "$s" "a headless SDK record (entrypoint sdk-cli) is not a session (CFG-1131)"
    assert_not_contains "$OUT" "voice" "and is not listed by name either"
    assert_eq 3 "$(wc -l <<<"$OUT")" "one line per session"
    assert_eq "" "$(f_calls)" "list drives nothing"
    f_teardown
}
run_test "list: project, pid, status, context %; worktree + nested labels; SDK records excluded" test_list

# CFG-1531: a linked git worktree outside the project (af's ~/.afleet-worktrees, `git worktree add`) is its main checkout's
# session too — labelled by that project, noted with its name and branch, and `read <project>` finds it
test_list_git_worktree() {
    f_setup; local w="$HOME/wts/alpha-1" p t
    mkdir -p "$HOME/alpha/.git/worktrees/alpha-1" "$w"
    printf 'gitdir: %s/alpha/.git/worktrees/alpha-1\n' "$HOME" > "$w/.git"
    printf 'ref: refs/heads/feature/x\n' > "$HOME/alpha/.git/worktrees/alpha-1/HEAD"
    p=$(f_session "$w" idle)
    f_run list
    echo "  measured: $OUT"
    assert_eq "alpha: idle, pid $p, worktree alpha-1 on feature/x" "$OUT" "the main checkout's project, the worktree and its branch"
    t=$(f_transcript "$p"); f_record "$p" "sessionId=sid-$p"; t_user "$t" "hi"; t_text "$t" "Hello from the worktree."; t_end "$t"
    f_run read alpha
    assert_eq 0 "$RC" "read <project> finds the worktree session"
    assert_contains "$OUT" "Hello from the worktree." "its reply"
    f_teardown
}
run_test "list/read (CFG-1531): a linked git worktree elsewhere is its main checkout's session, noted with name and branch" test_list_git_worktree

test_list_none() {
    f_setup
    f_run list; assert_eq 0 "$RC" "exit 0"; assert_eq "no live sessions" "$OUT" "says so in one line"
    f_teardown
}
run_test "list: no live session → 'no live sessions'" test_list_none

# CFG-1593 (the user 2026-12-18: "the session just disappeared for a second and the widget showed it has no session"):
# Claude Code deletes and rewrites its own sessions/<pid>.json while it runs (measured on Claude Code 2.1.348: absent at
# 21:19, rewritten 21:25:31, the process alive throughout). A list taken while it is gone or half-written must still show
# the session from its last whole record; the session leaves the list only with its process.
# f_start_time <pid> <ticks> — the fixture /proc stat with field 22 (the process start time) set
f_start_time() { printf '%s (claude) S 1 %s%s\n' "$1" "$(printf '0 %.0s' {1..17})" "$2" > "$PROC/$1/stat"; }
test_list_record_blink() {
    f_setup; local a rec="$TEST_TMPDIR/rec-a"
    a=$(f_session "$HOME/alpha" busy); f_start_time "$a" 4242
    f_run list; assert_eq "alpha: busy, pid $a" "$OUT" "listed while its record is there" || { f_teardown; return 1; }
    mv "$CC/sessions/$a.json" "$rec"
    f_run list; echo "  measured (record gone): $OUT"
    assert_eq "alpha: busy, pid $a" "$OUT" "record missing for a poll, process alive → still listed, as last seen"
    head -c 25 "$rec" > "$CC/sessions/$a.json"
    f_run list; echo "  measured (record half-written): $OUT"
    assert_eq "alpha: busy, pid $a" "$OUT" "record half-written → still listed"
    printf '{"pid":%s,"sessionId":"sid-%s","cwd":"%s","status":"idle","kind":"interactive","entrypoint":"cli"}\n' \
        "$a" "$a" "$HOME/alpha" > "$CC/sessions/$a.json"
    f_run list; assert_eq "alpha: idle, pid $a" "$OUT" "the rewritten record wins again"
    rm -f "$CC/sessions/$a.json"; f_start_time "$a" 9999
    f_run list; echo "  measured (pid reused): $OUT"
    assert_eq "no live sessions" "$OUT" "same pid, another start time = another process: the old record is not its"
    f_start_time "$a" 4242; kill "$a"; wait "$a" 2>/dev/null
    f_run list; echo "  measured (process gone): $OUT"
    assert_eq "no live sessions" "$OUT" "the process is gone → so is the session"
    assert_eq "" "$(ls "$RS_RECORD_CACHE" 2>/dev/null)" "and its kept record is dropped"
    f_teardown
}
run_test "list (CFG-1593): a live session stays listed while its record is missing or half-written, leaves with its process" test_list_record_blink

# ── start ────────────────────────────────────────────────────────────────────
test_start_needs_ordered() {
    f_setup
    f_run start alpha
    assert_eq 3 "$RC" "start without --ordered → exit 3"
    assert_contains "$ERR" "--ordered" "names the missing --ordered"
    assert_eq "" "$(f_calls)" "remote-session was NOT called"
    f_run start alpha --ordered "   "
    assert_eq 3 "$RC" "blank words are no order"; assert_eq "" "$(f_calls)" "still nothing driven"
    f_teardown
}
run_test "start: refused (exit 3) before anything runs without --ordered" test_start_needs_ordered

test_start_ok() {
    f_setup
    f_stub 0 "start done: new pid 777 in $HOME/alpha on the default lineage (af --hotswap); submitted (confirmed in its transcript): startup"
    f_run start alpha --ordered "yes, start alpha"
    assert_eq 0 "$RC" "exit 0: $ERR"
    assert_eq "start|alpha|--then|startup|--ordered|yes, start alpha|" "$(f_calls)" "remote-session start <project> --then startup --ordered <words>, nothing else"
    assert_eq "started alpha: pid 777, startup submitted" "$OUT" "one speakable line with the pid"
    f_setup
    f_stub 0 "start done: new pid 778 in $HOME/alpha on max (af --hotswap); queued (session busy) — confirmed in its queue, not run yet: startup"
    f_run start alpha --ordered "yes"
    assert_eq "started alpha: pid 778, startup queued" "$OUT" "a queued startup is said"
    f_teardown
}
run_test "start: --ordered passes through to remote-session start --then startup; reports pid + submitted/queued" test_start_ok

# CFG-1151: --headless starts the session in a detached tmux session, no window — a headless caller passes it while
# a game runs, because a Windows Terminal tab always takes the foreground
test_start_headless() {
    f_setup
    f_stub 0 "start done: new pid 779 in $HOME/alpha on the default lineage (af --hotswap, headless: tmux attach -t=fleet-alpha); submitted (confirmed in its transcript): startup"
    f_run start alpha --headless --ordered "yes, start alpha"
    assert_eq 0 "$RC" "exit 0: $ERR"
    assert_eq "start|alpha|--headless|--then|startup|--ordered|yes, start alpha|" "$(f_calls)" "--headless reaches remote-session start" || { f_teardown; return 1; }
    assert_eq "started alpha headless (no window): pid 779, startup submitted — see it with: tmux attach -t=fleet-alpha" "$OUT" \
        "one speakable line that says there is no window and how to see the session" || { f_teardown; return 1; }
    f_run send alpha "hi" --headless --ordered "yes"
    assert_eq 2 "$RC" "--headless belongs to start only"
    f_teardown
}
run_test "start --headless: passed to remote-session start; the line says 'no window' and names tmux attach" test_start_headless

# CFG-1398: remote-session start goes headless BY ITSELF while a game or VR runs (its own game check). fleet-session passes
# no flag for that, carries remote-session's game note into its own line, and passes --window (the user's choice of a tab).
test_start_game_note() {
    f_setup
    f_stub 0 "start done: new pid 780 in $HOME/alpha on the default lineage (af --hotswap; X4.exe is running: started headless — attach with: tmux attach -t=fleet-alpha); submitted (confirmed in its transcript): startup"
    f_run start alpha --ordered "yes"
    assert_eq 0 "$RC" "exit 0: $ERR" || { f_teardown; return 1; }
    assert_eq "start|alpha|--then|startup|--ordered|yes|" "$(f_calls)" "no flag of its own: remote-session checks for the game" || { f_teardown; return 1; }
    assert_eq "started alpha: pid 780, startup submitted — X4.exe is running: started headless — attach with: tmux attach -t=fleet-alpha" "$OUT" \
        "the line says why there is no window and how to see the session" || { f_teardown; return 1; }
    f_stub 0 "start done: new pid 781 in $HOME/alpha on the default lineage (af --hotswap; the game check failed (it timed out after 6 s) and no check in the last 30 min saw a game: opened a window as before); submitted (confirmed in its transcript): startup"
    f_run start alpha --ordered "yes"
    assert_eq "started alpha: pid 781, startup submitted — the game check failed (it timed out after 6 s) and no check in the last 30 min saw a game: opened a window as before" "$OUT" \
        "a failed check is said too"
    f_teardown
}
run_test "start: remote-session's game note (headless by itself, or a failed check) reaches fleet-session's line" test_start_game_note

test_start_window() {
    f_setup
    f_stub 0 "start done: new pid 782 in $HOME/alpha on the default lineage (af --hotswap); submitted (confirmed in its transcript): startup"
    f_run start alpha --window --ordered "yes, with a window"
    assert_eq 0 "$RC" "exit 0: $ERR" || { f_teardown; return 1; }
    assert_eq "start|alpha|--window|--then|startup|--ordered|yes, with a window|" "$(f_calls)" "--window reaches remote-session start" || { f_teardown; return 1; }
    assert_eq "started alpha: pid 782, startup submitted" "$OUT" || { f_teardown; return 1; }
    : > "$STUB_LOG"
    f_run start alpha --window --headless --ordered "yes"
    assert_eq 2 "$RC" "--window and --headless exclude each other" || { f_teardown; return 1; }
    f_run send alpha "hi" --window --ordered "yes"; assert_eq 2 "$RC" "--window belongs to start and care on" || { f_teardown; return 1; }
    f_run list --window; assert_eq 2 "$RC" "list takes no --window" || { f_teardown; return 1; }
    f_run care off --window --ordered "yes"; assert_eq 2 "$RC" "care off takes no --window" || { f_teardown; return 1; }
    assert_eq "" "$(f_calls)" "the refused calls reached remote-session never"
    f_teardown
}
run_test "start --window: passed to remote-session start; refused with --headless and on other verbs" test_start_window

# ── show (CFG-1152): a headless session becomes visible as a Windows Terminal tab attached to it ─────────────────
# the voice assistant calls it when the game closes, or on the user's word ("show voice"). It types nothing (no --ordered).
# tmux on a PRIVATE server (TMUX_TMPDIR); the tab opener is a stub (FLEET_SESSION_SHOW_OPENER) — no window opens.
fs_priv_tmux() { mkdir -p "$TEST_TMPDIR/tmux"; env -u TMUX TMUX_TMPDIR="$TEST_TMPDIR/tmux" tmux "$@"; }

test_show_opens_attached_tab() {
    f_setup; fs_priv_tmux new-session -d -s fleet-voice sleep 60
    local op="$TEST_TMPDIR/show-opener" rec="$TEST_TMPDIR/show.args"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" > %q\n' "$rec" > "$op"; chmod +x "$op"
    TMUX_TMPDIR="$TEST_TMPDIR/tmux" FLEET_SESSION_SHOW_OPENER="$op" RS_WSL=1 f_run show voice
    fs_priv_tmux kill-server 2>/dev/null
    assert_eq 0 "$RC" "show: $ERR" || { f_teardown; return 1; }
    assert_eq "voice tmux attach -t=fleet-voice" "$(cat "$rec" 2>/dev/null)" "one tab, titled with the project, attached to fleet-<project>" || { f_teardown; return 1; }
    assert_contains "$OUT" "fleet-voice" "the line names the session it shows" || { f_teardown; return 1; }
    assert_eq "" "$(f_calls)" "nothing typed: remote-session not called"
    f_teardown
}
run_test "show <project>: one Windows Terminal tab attached to tmux session fleet-<project>, nothing typed" test_show_opens_attached_tab

test_show_no_headless_session() {
    f_setup; mkdir -p "$TEST_TMPDIR/tmux"   # a missing TMUX_TMPDIR dir falls back to the DEFAULT server (Fable m6)
    local op="$TEST_TMPDIR/show-opener"; printf '#!/usr/bin/env bash\ntouch %q\n' "$TEST_TMPDIR/opened" > "$op"; chmod +x "$op"
    TMUX_TMPDIR="$TEST_TMPDIR/tmux" FLEET_SESSION_SHOW_OPENER="$op" RS_WSL=1 f_run show voice
    assert_eq 2 "$RC" "no tmux session fleet-voice → exit 2" || { f_teardown; return 1; }
    assert_contains "$ERR" "fleet-voice" "names the session it looked for" || { f_teardown; return 1; }
    assert_eq "no" "$([[ -e "$TEST_TMPDIR/opened" ]] && echo yes || echo no)" "no tab opened"
    f_teardown
}
run_test "show: no headless session of that name → exit 2, no tab" test_show_no_headless_session

test_show_off_wsl_names_attach() {
    f_setup; fs_priv_tmux new-session -d -s fleet-voice sleep 60
    TMUX_TMPDIR="$TEST_TMPDIR/tmux" RS_WSL=0 f_run show voice
    fs_priv_tmux kill-server 2>/dev/null
    assert_eq 0 "$RC" "off WSL: $ERR" || { f_teardown; return 1; }
    assert_contains "$OUT" "tmux attach -t=fleet-voice" "names the attach command (no window to open off WSL)"
    f_teardown
}
run_test "show off WSL: names 'tmux attach -t=fleet-<project>' instead of opening a tab" test_show_off_wsl_names_attach

test_show_resolves_registry_name() {
    # start resolves the project as af does (exact ignoring case, else a unique prefix) and names the tmux session from
    # the REGISTRY name; show must find the same session for the same words (Fable pass 3, M4)
    f_setup; fs_priv_tmux new-session -d -s fleet-voice sleep 60
    TMUX_TMPDIR="$TEST_TMPDIR/tmux" RS_WSL=0 f_run show Voice
    local rc1=$RC out1=$OUT
    TMUX_TMPDIR="$TEST_TMPDIR/tmux" RS_WSL=0 f_run show voi
    fs_priv_tmux kill-server 2>/dev/null
    assert_eq 0 "$rc1" "'Voice' finds fleet-voice: $ERR" || { f_teardown; return 1; }
    assert_contains "$out1" "tmux attach -t=fleet-voice" "named by the registry project" || { f_teardown; return 1; }
    assert_eq 0 "$RC" "a unique prefix ('voi') finds it too: $ERR"
    f_teardown
}
run_test "show resolves the project as start does (case, unique prefix) → the same fleet-<project>" test_show_resolves_registry_name

test_headless_with_care_and_list() {
    # the voice assistant turns caretaking on in game: the caretaker's session must start headless too, or the window steals focus (M2)
    f_setup
    f_session "$HOME/beta" idle >/dev/null
    f_stub 0 "start done: new pid 802 in $HOME/fleet-x on the default lineage (af --hotswap, headless: tmux attach -t=fleet-fleet-x); submitted (confirmed in its transcript): care alpha beta 70"
    f_run care on alpha beta 70 --headless --ordered "yes"
    assert_eq 0 "$RC" "care on --headless: $ERR" || { f_teardown; return 1; }
    assert_eq "start|fleet-x|--headless|--then|care alpha beta 70|--ordered|yes|" "$(f_calls)" \
        "the caretaker's session is started headless with the care line" || { f_teardown; return 1; }
    f_run list --headless
    assert_eq 2 "$RC" "--headless means nothing for list → usage"
    f_teardown
}
run_test "care on --headless starts the caretaker's session headless; list refuses --headless" test_headless_with_care_and_list

test_care_on_game_note_and_window() {
    # CFG-1398: the caretaker's session started while a game runs goes headless by itself (remote-session's check); --window
    # passes the user's choice of a tab through
    f_setup
    f_stub 0 "start done: new pid 803 in $HOME/fleet-x on the default lineage (af --hotswap; vrserver.exe is running: started headless — attach with: tmux attach -t=fleet-fleet-x); submitted (confirmed in its transcript): care alpha"
    f_run care on alpha --ordered "yes"
    assert_eq 0 "$RC" "care on: $ERR" || { f_teardown; return 1; }
    assert_eq "start|fleet-x|--then|care alpha|--ordered|yes|" "$(f_calls)" "no flag of its own" || { f_teardown; return 1; }
    assert_contains "$OUT" "fleet-x started (pid 803) with: care alpha — vrserver.exe is running: started headless — attach with: tmux attach -t=fleet-fleet-x" \
        "the line carries the game note" || { f_teardown; return 1; }
    : > "$STUB_LOG"
    f_run care on alpha --window --ordered "yes"
    assert_eq "start|fleet-x|--window|--then|care alpha|--ordered|yes|" "$(f_calls)" "--window reaches remote-session start"
    f_teardown
}
run_test "care on: the game note reaches the line; --window passes through" test_care_on_game_note_and_window

test_start_passthrough_codes() {
    f_setup
    f_stub 3 "" "remote-session: a Claude Code session already runs in $HOME/alpha (pid 55) — drive it with remote-session.sh <pid> send (care shift or the user's explicit order only), or pass --allow-second to open another"
    f_run start alpha --ordered "yes"
    assert_eq 3 "$RC" "a remote-session refusal → exit 3"
    assert_contains "$ERR" "already runs" "with its reason"
    assert_not_contains "$ERR" "remote-session: " "the inner prefix is dropped"
    f_stub 2 "" "remote-session: no project 'alphx' in the registry (registry.md) — nothing done"
    f_run start alphx --ordered "yes"
    assert_eq 2 "$RC" "an unknown project → exit 2"; assert_contains "$ERR" "alphx" "named"
    f_stub 4 "" "remote-session: start step 'prompt': new pid 9 is not idle at its prompt (last status: waiting) — NOT typing into it"
    f_run start alpha --ordered "yes"
    assert_eq 4 "$RC" "a failed action → exit 4"; assert_contains "$ERR" "not idle" "message passed through"
    # CFG-1699: a project dir that is no git checkout — the whole refusal line (dir, machine, where registry.md lists it, the
    # caretaker told) reaches the caller unchanged: AFOS shows it as the start's error
    local line="project 'voice': $HOME/voice on z8 is not a git checkout (no .git) — nothing started; registry.md lists it on: wsl-jeltz; the caretaker (fleet-x, pid 77) is told at its next poll"
    f_stub 2 "" "remote-session: $line"
    f_run start voice --ordered "start voice on z8 (clicked in aos-shell)"
    assert_eq 2 "$RC" "no checkout there → exit 2"
    assert_eq "fleet-session: $line" "$ERR" "the refusal line passes through word for word"
    f_teardown
}
run_test "start: remote-session's exit 2/3/4 and reason pass through" test_start_passthrough_codes

# ── send ─────────────────────────────────────────────────────────────────────
test_send() {
    f_setup
    f_run send alpha "how did it go?"
    assert_eq 3 "$RC" "send without --ordered → exit 3"; assert_eq "" "$(f_calls)" "nothing driven"
    f_run send alpha "" --ordered "yes"
    assert_eq 2 "$RC" "empty text → exit 2"; assert_eq "" "$(f_calls)" "nothing driven"
    f_run send alpha --ordered "yes"
    assert_eq 2 "$RC" "no text → exit 2"
    f_stub 0 "" "remote-session: submitted to pid 777 (confirmed in its transcript after 1 Enter press(es)): how did it go? and the log"
    f_run send alpha $'how did it go?\n\tand the log\r\n' --ordered "yes, ask it"
    assert_eq 0 "$RC" "exit 0: $ERR"
    assert_eq "alpha|send|how did it go? and the log|--ordered|yes, ask it|" "$(f_calls)" "ONE line: newlines and tabs flattened to single spaces, trimmed"
    assert_eq "sent to alpha (pid 777)" "$OUT" "reports submitted with the pid"
    f_setup
    f_stub 0 "" "remote-session: queued (session busy) — confirmed in its queue of pid 777, not run yet (1 Enter press(es)): hi"
    f_run send alpha hi --ordered "yes"
    assert_eq "queued in alpha (pid 777): it is busy, the line has not run yet" "$OUT" "a queued line is said"
    f_stub 2 "" "remote-session: no live claude session has project 'alpha'"
    f_run send alpha hi --ordered "yes"
    assert_eq 2 "$RC" "no live session → exit 2"; assert_contains "$ERR" "no live claude session" "reason passed"
    f_stub 3 "" "remote-session: refused: pid 777 shows a dialog (record status waiting), whose selector acts on single keys — nothing typed"
    f_run send alpha hi --ordered "yes"
    assert_eq 3 "$RC" "a dialog refusal → exit 3"
    f_teardown
}
run_test "send: needs --ordered and text; flattens to one line; submitted/queued/refused reported" test_send

# ── read ─────────────────────────────────────────────────────────────────────
test_read_reply() {
    f_setup; local p t
    p=$(f_session "$HOME/alpha" idle); t=$(f_transcript "$p"); f_reply_transcript "$t"
    f_run read alpha
    echo "  measured: $(tr '\n' ';' <<<"$OUT")"
    assert_eq 0 "$RC" "exit 0: $ERR"
    assert_eq $'Last night\'s run finished at 03:12 with no errors.\nNothing else to report.' "$OUT" "the text blocks of the final assistant turn after the latest real prompt"
    assert_not_contains "$OUT" "Let me check" "a preamble before a tool call is not the reply"
    assert_not_contains "$OUT" "0 errors" "tool output is never read out"
    assert_not_contains "$OUT" "Startup done" "an earlier turn is not the reply"
    assert_eq "" "$(f_calls)" "read drives nothing (read-only, no --ordered needed)"
    f_run read "$p"
    assert_eq 0 "$RC" "a pid works as the target"; assert_contains "$OUT" "03:12" "same reply"
    f_teardown
}
run_test "read: the final assistant text after the latest real user prompt; never tool output; read-only" test_read_reply

test_read_cap() {
    f_setup; local p t long
    p=$(f_session "$HOME/alpha" idle); t=$(f_transcript "$p")
    long=$(printf 'x%.0s' $(seq 1 120))
    t_user "$t" "q"; t_text "$t" "$long"; t_end "$t"
    FLEET_SESSION_MAX_CHARS=100 f_run read alpha
    assert_eq 0 "$RC" "exit 0"
    local first="${OUT%%$'\n'*}"
    assert_eq 100 "${#first}" "cut at the cap: first line is 100 characters (whole output ${#OUT})"
    assert_contains "$OUT" "cut" "says it was cut"; assert_contains "$OUT" "20" "and how much is missing"
    f_teardown
}
run_test "read: a long reply is cut at FLEET_SESSION_MAX_CHARS (default 4000) and says so" test_read_cap

test_read_busy_and_wait() {
    f_setup; local p t
    p=$(f_session "$HOME/alpha" busy); t=$(f_transcript "$p"); f_reply_transcript "$t"
    f_run read alpha
    assert_eq 0 "$RC" "busy without --wait → exit 0"
    assert_eq "alpha: busy, no finished reply yet" "$OUT" "says busy, reads no half-finished text"
    f_run read alpha --wait 1
    assert_eq 0 "$RC" "still busy after the wait → exit 0"
    assert_eq "alpha: still busy after 1 s, no finished reply yet" "$OUT" "says how long it waited"
    f_later 0.5 f_record "$p" "status=idle"
    f_run read alpha --wait 5
    assert_eq 0 "$RC" "idle within the wait → exit 0"
    assert_contains "$OUT" "03:12" "then the reply is read"
    f_run read alpha --wait x
    assert_eq 2 "$RC" "--wait needs seconds → exit 2"
    f_teardown
}
run_test "read: busy → said; --wait S waits for the record to turn idle, then reads; still busy → said" test_read_busy_and_wait

test_read_waiting_and_empty() {
    f_setup; local p t q
    p=$(f_session "$HOME/alpha" waiting); t=$(f_transcript "$p"); f_reply_transcript "$t"
    f_run read alpha
    assert_eq 0 "$RC" "exit 0"
    assert_contains "$OUT" "alpha: waiting at a dialog" "a dialog is named first"
    assert_contains "$OUT" "03:12" "the last finished reply follows"
    q=$(f_session "$HOME/beta" idle /dev/pts/41); f_transcript "$q" >/dev/null
    f_run read beta
    assert_eq 0 "$RC" "an empty transcript → exit 0"
    assert_eq "beta: idle, no reply yet" "$OUT" "says there is no reply"
    f_teardown
}
run_test "read: a waiting session names the dialog, then the last reply; no reply yet → said" test_read_waiting_and_empty

# CFG-1174 D6: the confidential family comes from setup/config/fleet-session-confidential.conf (confidential_root, confidential_parent) —
# FLEET_SESSION_CONF here, so the repo's real conf is never read. Comments, blank lines and ~ are allowed in it.
test_read_confidential_family_status_only() {
    f_setup; local a b c d t
    printf '# the confidential family\n\nconfidential_root=~/corp\nconfidential_parent = corp\n' > "$FLEET_SESSION_CONF"
    a=$(f_session "$HOME/corp/sub" idle); t=$(f_transcript "$a"); f_reply_transcript "$t"
    b=$(f_session "$HOME/corp-ext" busy /dev/pts/41); t=$(f_transcript "$b"); f_reply_transcript "$t"
    c=$(f_session "$HOME/corp" idle /dev/pts/42); t=$(f_transcript "$c"); f_reply_transcript "$t"
    d=$(f_session "$HOME/alpha" idle /dev/pts/43); t=$(f_transcript "$d"); f_reply_transcript "$t"
    f_run read corp-sub
    assert_eq 0 "$RC" "exit 0"
    assert_eq "corp-sub: idle (a confidential session: its content stays there, status only)" "$OUT" "a project nested under confidential_root: status only"
    f_run read corp-ext
    assert_eq "corp-ext: busy (a confidential session: its content stays there, status only)" "$OUT" "a registry child of confidential_parent outside confidential_root: status only"
    f_run read corp --wait 1
    assert_eq "corp: idle (a confidential session: its content stays there, status only)" "$OUT" "the private parent itself: status only, --wait or not"
    f_run read "$a"
    assert_not_contains "$OUT" "03:12" "by pid too: no text"
    f_run read alpha
    assert_contains "$OUT" "03:12" "a project outside the family: its text is read (control)"
    f_teardown
}
run_test "read: a session of the conf's confidential family (under confidential_root or a registry child of confidential_parent) returns status only, never text" test_read_confidential_family_status_only

test_read_no_conf_everything_readable() {
    f_setup; local a b t
    a=$(f_session "$HOME/corp/sub" idle); t=$(f_transcript "$a"); f_reply_transcript "$t"
    b=$(f_session "$HOME/corp-ext" idle /dev/pts/41); t=$(f_transcript "$b"); f_reply_transcript "$t"
    assert_file_not_exists "$FLEET_SESSION_CONF" "no conf in this fixture"
    f_run read corp-sub
    assert_eq 0 "$RC" "exit 0"; assert_contains "$OUT" "03:12" "without a conf no session is private: the text is read"
    f_run read corp-ext
    assert_contains "$OUT" "03:12" "a registry child too"
    : > "$FLEET_SESSION_CONF"
    f_run read corp-sub
    assert_contains "$OUT" "03:12" "an empty conf is the same as none"
    FLEET_SESSION_CONFIDENTIAL_ROOT="$HOME/corp" f_run read corp-sub
    assert_eq "corp-sub: idle (a confidential session: its content stays there, status only)" "$OUT" "FLEET_SESSION_CONFIDENTIAL_ROOT alone makes the family"
    FLEET_SESSION_CONFIDENTIAL_PARENT=corp f_run read corp-ext
    assert_eq "corp-ext: idle (a confidential session: its content stays there, status only)" "$OUT" "FLEET_SESSION_CONFIDENTIAL_PARENT alone too"
    printf 'confidential_root=~/elsewhere\n' > "$FLEET_SESSION_CONF"
    FLEET_SESSION_CONFIDENTIAL_ROOT="$HOME/corp" f_run read corp-sub
    assert_contains "$OUT" "status only" "the env overrides the conf"
    f_teardown
}
run_test "read: no conf or an empty one → every session's reply is readable; FLEET_SESSION_CONFIDENTIAL_ROOT/_PARENT override" test_read_no_conf_everything_readable

test_read_resolution() {
    f_setup; local a b
    f_run read alpha
    assert_eq 2 "$RC" "no live session → exit 2"; assert_contains "$ERR" "alpha" "named"
    a=$(f_session "$HOME/alpha" idle); b=$(f_session "$HOME/alpha" idle /dev/pts/41)
    f_run read alpha
    assert_eq 2 "$RC" "two live sessions → exit 2"
    assert_contains "$ERR" "$a" "both pids named"; assert_contains "$ERR" "$b" "both pids named"
    f_run read 999999
    assert_eq 2 "$RC" "a pid with no live session → exit 2"
    f_run read
    assert_eq 2 "$RC" "read needs a target → exit 2"
    f_teardown
}
run_test "read: 0 or 2 live sessions, a dead pid, no target → exit 2 with the reason" test_read_resolution

# ── stop ─────────────────────────────────────────────────────────────────────
test_stop() {
    f_setup
    f_run stop alpha
    assert_eq 3 "$RC" "stop without --ordered → exit 3"; assert_eq "" "$(f_calls)" "nothing driven"
    f_stub 0 "" "remote-session: typed end into pid 777; waiting up to 1200s
remote-session: pid 777 reported Shutdown complete
remote-session: typed /exit into pid 777
remote-session: end-exit: pid 777 gone. last output: bye|"
    f_run stop alpha --ordered "yes, stop alpha"
    assert_eq 0 "$RC" "exit 0: $ERR"
    assert_eq "alpha|end-exit|--ordered|yes, stop alpha|" "$(f_calls)" "remote-session <project> end-exit --ordered <words>"
    assert_eq "stopped alpha: pid 777 gone" "$OUT" "one line with the pid"
    f_setup
    f_stub 0 "" "remote-session: end-exit: pid 5 gone. last output: x"
    f_run stop alpha --ordered "yes" --end-wait 30
    assert_eq "alpha|end-exit|--ordered|yes|--end-wait|30|" "$(f_calls)" "--end-wait passes through"
    f_stub 4 "" "remote-session: NOT typing /exit: end WAS submitted (its transcript records it); the shutdown has not reported done ('Shutdown complete') within 30s — nothing cleared. Read its transcript (/x) before running this again — never repeat blind"
    f_run stop alpha --ordered "yes"
    assert_eq 4 "$RC" "a failed stop → exit 4"; assert_contains "$ERR" "never repeat blind" "the full message passes through"
    f_stub 3 "" "remote-session: pid 777 has no transcript — cannot tell when its shutdown ends; nothing typed"
    f_run stop alpha --ordered "yes"
    assert_eq 3 "$RC" "a refusal → exit 3"
    f_teardown
}
run_test "stop: needs --ordered; remote-session end-exit; reports the pid gone; 3/4 pass through" test_stop

# ── interrupt (CFG-1451) ─────────────────────────────────────────────────────
test_interrupt() {
    f_setup
    f_run interrupt alpha
    assert_eq 3 "$RC" "interrupt without --ordered → exit 3"; assert_eq "" "$(f_calls)" "nothing driven"
    f_stub 0 "" "remote-session: interrupt: ended the end-exit driver (pid 900) of pid 777
remote-session: interrupt: Esc into pid 777; idle after 1s
remote-session: interrupt done: pid 777 stays; told it the shutdown was interrupted"
    f_run interrupt alpha --ordered "yes, interrupt alpha's shutdown"
    assert_eq 0 "$RC" "exit 0: $ERR"
    assert_eq "alpha|interrupt|--ordered|yes, interrupt alpha's shutdown|" "$(f_calls)" "remote-session <project> interrupt --ordered <words>"
    assert_eq "interrupted alpha's shutdown: pid 777 stays; told it the shutdown was interrupted" "$OUT" "one line: the driver's done line"
    f_run interrupt alpha extra --ordered "yes"
    assert_eq 2 "$RC" "interrupt takes one project → exit 2"
    f_stub 3 "" "remote-session: no shutdown is running in pid 777 (not busy, no driver, no watcher) — nothing typed"
    f_run interrupt alpha --ordered "yes"
    assert_eq 3 "$RC" "a refusal → exit 3"; assert_contains "$ERR" "no shutdown is running" "the reason passes through"
    f_stub 4 "" "remote-session: interrupt: Esc went into pid 777, but it is still busy 15s later — the line NOT sent. Read its transcript (/x) before running this again — never repeat blind"
    f_run interrupt alpha --ordered "yes"
    assert_eq 4 "$RC" "a failed interrupt → exit 4"; assert_contains "$ERR" "still busy" "the full message passes through"
    f_teardown
}
run_test "interrupt: needs --ordered; remote-session interrupt; reports the done line; 2/3/4 pass through" test_interrupt

# ── care on ──────────────────────────────────────────────────────────────────
test_care_on_needs_ordered_and_valid_words() {
    f_setup
    f_run care on beta 80
    assert_eq 3 "$RC" "care on without --ordered → exit 3"; assert_eq "" "$(f_calls)" "nothing driven"
    f_run care on nosuch --ordered "yes"
    assert_eq 2 "$RC" "an unknown project → exit 2"; assert_contains "$ERR" "nosuch" "named"
    f_run care on beta 49 --ordered "yes"
    assert_eq 2 "$RC" "a threshold outside 50-90 → exit 2"
    f_run care on beta 80 85 --ordered "yes"
    assert_eq 2 "$RC" "two thresholds → exit 2"
    f_run care on co --ordered "yes"
    assert_eq 2 "$RC" "a prefix shared by corp, corp-sub, corp-ext and corp-app → exit 2"; assert_contains "$ERR" "corp-sub" "lists the candidates"
    assert_eq "" "$(f_calls)" "no bad word reached remote-session"
    f_teardown
}
run_test "care on: needs --ordered; unknown project, bad threshold, shared prefix → exit 2, nothing driven" test_care_on_needs_ordered_and_valid_words

test_care_on_live_cfg_session() {
    f_setup; local c
    c=$(f_session "$HOME/fleet-x" idle)
    f_session "$HOME/beta" idle /dev/pts/41 >/dev/null
    f_stub 0 "" "remote-session: submitted to pid $c (confirmed in its transcript after 1 Enter press(es)): care beta 80"
    f_run care on bet 80 --ordered "yes, take care of beta"
    assert_eq 0 "$RC" "exit 0: $ERR"
    assert_eq "$c|send|care beta 80|--ordered|yes, take care of beta|" "$(f_calls)" "the care line is SENT to the live caretaker session by pid; a unique prefix resolves to the registry name"
    assert_eq $'care line sent to fleet-x (pid '"$c"$'): care beta 80\nAFK on: the shift starts now' "$OUT" "says what went where and that the shift starts now"
    assert_eq "afk|on|" "$(cat "$AFD_LOG")" "care on also switches AFK on (decision E58), once, after the care line"
    f_setup; c=$(f_session "$HOME/fleet-x" busy)
    f_stub 0 "" "remote-session: queued (session busy) — confirmed in its queue of pid $c, not run yet (1 Enter press(es)): care"
    f_run care on --ordered "yes"
    assert_eq "$c|send|care|--ordered|yes|" "$(f_calls)" "bare care on = every live session, default threshold"
    assert_contains "$OUT" "queued in fleet-x (pid $c): care" "a queued care line is said"
    f_teardown
}
run_test "care on: a live fleet-x session gets the care line by send" test_care_on_live_cfg_session

# CFG-1458 (MG Q-CTX-THRESH 2026-12-11 "At 50 %"): the restart threshold range starts at 50 — 50 goes on the care line.
test_care_on_threshold_50() {
    f_setup; local c
    c=$(f_session "$HOME/fleet-x" idle)
    f_session "$HOME/beta" idle /dev/pts/41 >/dev/null
    f_stub 0 "" "remote-session: submitted to pid $c (confirmed in its transcript after 1 Enter press(es)): care beta 50"
    f_run care on beta 50 --ordered "yes"
    assert_eq 0 "$RC" "care on beta 50 exits 0 (measured $RC; err: $ERR)"
    assert_eq "$c|send|care beta 50|--ordered|yes|" "$(f_calls)" "50 is a restart threshold: the care line carries it"
    f_teardown
}
run_test "care on: a restart threshold of 50 is taken (CFG-1458)" test_care_on_threshold_50

test_care_on_no_cfg_session() {
    f_setup
    f_session "$HOME/beta" idle >/dev/null
    f_stub 0 "start done: new pid 801 in $HOME/fleet-x on the default lineage (af --hotswap); submitted (confirmed in its transcript): care alpha beta 70"
    f_run care on alpha beta 70 --ordered "yes"
    assert_eq 0 "$RC" "exit 0: $ERR"
    assert_eq "start|fleet-x|--then|care alpha beta 70|--ordered|yes|" "$(f_calls)" "no live caretaker session: start one with the care line as its first line"
    assert_contains "$OUT" "fleet-x started (pid 801) with: care alpha beta 70" "says it was started"
    f_stub 3 "" "remote-session: refused: no care shift is active; typing into a Claude Code session is for the caretaker during an active care shift or for an order the user gave — pass --ordered \"<the user's words>\" for that order (CFG-1028) — nothing typed, nothing launched"
    : > "$AFD_LOG"
    f_run care on --ordered "yes"
    assert_eq 3 "$RC" "a gate refusal passes through as exit 3"
    assert_eq "" "$(cat "$AFD_LOG")" "a refused care line leaves AFK alone"
    f_teardown
}
run_test "care on: no live fleet-x session → remote-session start fleet-x --then 'care …'" test_care_on_no_cfg_session

test_care_on_afk_fails() {
    f_setup; local c
    c=$(f_session "$HOME/fleet-x" idle)
    f_stub 0 "" "remote-session: submitted to pid $c (confirmed in its transcript after 1 Enter press(es)): care"
    export AFD_STUB_RC=1
    f_run care on --ordered "yes"
    assert_eq 4 "$RC" "care armed but AFK could not be switched on → exit 4"
    assert_contains "$OUT$ERR" "AFK could not be switched on" "says AFK failed"
    assert_contains "$OUT$ERR" "starts at the next afk" "says when the shift will start instead"
    f_teardown
}
run_test "care on: AFK switch-on failure is reported (exit 4), the care line already went" test_care_on_afk_fails

# ── care off / care status ───────────────────────────────────────────────────
test_care_off() {
    f_setup; local owner
    owner=$(f_session "$HOME/fleet-x" idle)
    printf 'active 1700000000 %s fleet-x sid-cfg 80 beta\n' "$owner" > "$CARE_FILE"
    f_run care off
    assert_eq 3 "$RC" "care off without --ordered → exit 3 (a state change, E47)"
    assert_file_exists "$CARE_FILE" "care unchanged"
    mkdir -p "$PROC/4242"; printf 'claude\n' > "$PROC/4242/comm"; printf 'claude\0-p\0' > "$PROC/4242/cmdline"
    CARE_CLAUDE_PID=4242 f_run care off --ordered "yes, care off"
    assert_eq 0 "$RC" "exit 0: $ERR"
    assert_contains "$OUT" "CARE_OFF: caretaking ended" "care.sh's own CARE_OFF line is the answer"
    assert_file_not_exists "$CARE_FILE" "the care state is gone"
    assert_file_exists "$CARE_FILE.off.$owner" "the caretaker (another session) gets its tombstone, as from any other session"
    assert_eq "" "$(f_calls)" "care off never types into a session"
    assert_contains "$(cat "$RS_GATE_LOG")" "care-off" "the order's words are logged"
    CARE_CLAUDE_PID=4242 f_run care off --ordered "yes"
    assert_eq 0 "$RC" "exit 0 when care was not on"; assert_contains "$OUT" "was not on" "and says so"
    if f_claude_above; then
        echo "  (the no-Claude-ancestor case is not testable here: this test itself runs under a claude)"
    else
        f_run care off --ordered "yes"
        assert_eq 4 "$RC" "no Claude Code process above the caller (care.sh exit 3) → exit 4"
        assert_contains "$ERR" "no Claude Code process" "with care.sh's message"
    fi
    f_teardown
}
# f_claude_above — 0 when a process above this shell runs claude (care_my_pid would find it)
f_claude_above() {
    local p=$$ c s
    while [[ "$p" =~ ^[0-9]+$ && "$p" -gt 1 ]]; do
        read -r c < "/proc/$p/comm" 2>/dev/null || return 1
        [[ "$c" == claude* ]] && return 0
        read -r s < "/proc/$p/stat" 2>/dev/null || return 1; s="${s##*) }"; s="${s#* }"; p="${s%% *}"
    done
    return 1
}
run_test "care off: needs --ordered; care.sh off ends any session's care (tombstone for the caretaker); never types" test_care_off

test_care_status() {
    f_setup; local owner
    f_run care status
    assert_eq 0 "$RC" "exit 0"; assert_eq "care: off" "$OUT" "no state file → off"
    owner=$(f_session "$HOME/fleet-x" idle)
    printf 'active 1700000000 %s fleet-x sid-cfg 80 beta alpha\n' "$owner" > "$CARE_FILE"; : > "$CARE_AFK_FILE"
    f_run care status
    assert_eq "care: active, caretaker fleet-x pid $owner (alive), threshold 80 %, scope beta alpha, AFK on" "$OUT" "state, caretaker alive, threshold, scope, AFK"
    printf 'armed 1700000000 999999 fleet-x sid-cfg 75\n' > "$CARE_FILE"; rm -f "$CARE_AFK_FILE"
    f_run care status
    assert_eq "care: armed, caretaker fleet-x pid 999999 (gone), threshold 75 %, scope every live session, AFK off" "$OUT" "a dead caretaker is said"
    f_run care bogus
    assert_eq 2 "$RC" "an unknown care verb → exit 2"
    assert_eq "" "$(f_calls)" "status drives nothing"
    f_teardown
}
run_test "care status: off | state, caretaker pid alive/gone, threshold, scope, AFK" test_care_status

# ── caretaker project (CFG-1174 D7) and platform (D17) ───────────────────────
test_caretaker_is_the_config_repo_or_env() {
    f_setup; local b me
    b=$(f_session "$HOME/beta" idle)
    f_stub 0 "" "remote-session: submitted to pid $b (confirmed in its transcript after 1 Enter press(es)): care"
    FLEET_SESSION_CARETAKER=beta f_run care on --ordered "yes"
    assert_eq 0 "$RC" "exit 0: $ERR"
    assert_eq "$b|send|care|--ordered|yes|" "$(f_calls)" "FLEET_SESSION_CARETAKER names the caretaker project"
    assert_contains "$OUT" "care line sent to beta (pid $b)" "and the report says so"
    # the real path: the repo this script lives in, by its directory name — no project name is hard-coded
    f_setup; me=$(basename "$REPO_ROOT")
    b=$(f_session "$HOME/$me" idle)
    f_stub 0 "" "remote-session: submitted to pid $b (confirmed in its transcript after 1 Enter press(es)): care"
    FS_RUN="$FS" f_run care on --ordered "yes"
    assert_eq 0 "$RC" "exit 0: $ERR"
    assert_eq "$b|send|care|--ordered|yes|" "$(f_calls)" "run from $REPO_ROOT the caretaker is '$me'"
    assert_contains "$OUT" "care line sent to $me (pid $b)" "named in the report"
    f_teardown
}
run_test "care on: the caretaker project is the config repo's own name (its directory); FLEET_SESSION_CARETAKER overrides" test_caretaker_is_the_config_repo_or_env

# CFG-1174 D17: native Windows is unmeasured — refuse before anything is read or driven.
test_native_windows_refused() {
    f_setup
    PLATFORM=windows f_run list
    assert_eq 2 "$RC" "exit 2"; assert_contains "$ERR" "Linux/WSL only" "names the scope"
    PLATFORM=windows f_run care status
    assert_eq 2 "$RC" "every verb"; assert_eq "" "$(f_calls)" "nothing driven"
    f_teardown
}
run_test "native Windows (PLATFORM=windows) → exit 2 'Linux/WSL only'; nothing driven" test_native_windows_refused

# ── structure (CFG-171) ──────────────────────────────────────────────────────
test_structure() {
    local lines longest
    lines=$(wc -l < "$FS")
    assert_eq 1 "$(( lines < 400 ))" "script under 400 lines (measured $lines)"
    longest=$(awk '/^[a-z_]+\(\) *\{/ { n = 0; name = $1 } n >= 0 { n++ } /^\}/ { if (n > max) { max = n; who = name }; n = -1 } END { print max " " who }' "$FS")
    assert_eq 1 "$(( ${longest%% *} <= 52 ))" "every function at most 50 body lines (longest: $longest)"
    bash -n "$FS"; assert_eq 0 "$?" "bash -n passes"
}
run_test "structure: under 400 lines, functions at most 50 lines, syntax ok" test_structure

# CFG-1705 S4: `nudge <project> --ordered W` wakes an idle session with one word through remote-session-nudge.sh (the stub
# here records the call); the gate's --ordered is required as for send; its refusal reason passes through with its exit 3.
test_nudge_verb() {
    f_setup
    export FLEET_SESSION_NUDGE="$TEST_TMPDIR/nudge-stub" NUDGE_LOG="$TEST_TMPDIR/nudge-calls"; : > "$NUDGE_LOG"
    cat > "$FLEET_SESSION_NUDGE" << 'EOF'
#!/usr/bin/env bash
printf '%s|' "$@" >> "$NUDGE_LOG"; echo >> "$NUDGE_LOG"
if [[ -f "$NUDGE_LOG.rc" ]]; then echo "remote-session: not woken: pid 777's input box is not empty — the line waits in its outbox until the box is clear" >&2; exit "$(cat "$NUDGE_LOG.rc")"; fi
echo "woke pid 777 with 'afos' (2 writes, no clear)"
EOF
    chmod +x "$FLEET_SESSION_NUDGE"
    local out rc=0
    out=$(bash "$FS_RUN" nudge alpha --ordered "please run the suite" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 0 "$rc" "nudge → rc 0 (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "alpha|--ordered|please run the suite|" "$(cat "$NUDGE_LOG")" "the nudge script gets the project and the order"
    assert_contains "$out" "woke alpha" "stdout names the project (out: $out)"
    rc=0; out=$(bash "$FS_RUN" nudge alpha 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 3 "$rc" "without --ordered: exit 3 (the gate)"
    assert_eq 1 "$(grep -c . "$NUDGE_LOG")" "the nudge script was not run"
    echo 3 > "$NUDGE_LOG.rc"; rc=0
    out=$(bash "$FS_RUN" nudge alpha --ordered "x" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 3 "$rc" "a refusal passes its exit 3 through"
    assert_file_contains "$TEST_TMPDIR/err" "input box is not empty" "with its reason, without the remote-session prefix"
    rc=0; out=$(bash "$FS_RUN" nudge 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 2 "$rc" "nudge without a project → usage"
    unset FLEET_SESSION_NUDGE NUDGE_LOG
    f_teardown
}
run_test "nudge: one project + --ordered → remote-session-nudge.sh; refusals pass through with exit 3" test_nudge_verb

# CFG-1768: `nudge <project> --ordered W --line "<text>"` types his WHOLE line as the free session's prompt (remote-session-nudge.sh
# --line) instead of the wake word; the text is ONE line (control characters become spaces, as send's take_text does).
test_nudge_line() {
    f_setup
    export FLEET_SESSION_NUDGE="$TEST_TMPDIR/nudge-stub" NUDGE_LOG="$TEST_TMPDIR/nudge-calls"; : > "$NUDGE_LOG"
    cat > "$FLEET_SESSION_NUDGE" << 'EOF'
#!/usr/bin/env bash
printf '%s|' "$@" >> "$NUDGE_LOG"; echo >> "$NUDGE_LOG"
if [[ -f "$NUDGE_LOG.rc" ]]; then echo "remote-session: not typed: pid 777's input box is not empty — the line waits in AFOS until the box is clear" >&2; exit "$(cat "$NUDGE_LOG.rc")"; fi
echo "typed the line into pid 777 (13 chars, 2 writes, no clear)"
EOF
    chmod +x "$FLEET_SESSION_NUDGE"
    local out rc=0
    out=$(bash "$FS_RUN" nudge alpha --ordered "run the suite" --line "run the suite" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 0 "$rc" "nudge --line → rc 0 (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "alpha|--ordered|run the suite|--line|run the suite|" "$(cat "$NUDGE_LOG")" "the nudge script gets the project, the order and the line"
    assert_contains "$out" "typed the line into alpha" "stdout says the line was typed (out: $out)"
    : > "$NUDGE_LOG"; rc=0
    out=$(bash "$FS_RUN" nudge alpha --ordered "x" --line $'first\nsecond\tthird' 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "alpha|--ordered|x|--line|first second third|" "$(cat "$NUDGE_LOG")" "control characters become spaces: one line, never an Enter mid-order"
    rc=0; out=$(bash "$FS_RUN" nudge alpha --ordered "x" --line "   " 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 2 "$rc" "an empty --line is a usage error (rc $rc)"
    echo 3 > "$NUDGE_LOG.rc"; rc=0
    out=$(bash "$FS_RUN" nudge alpha --ordered "x" --line "later" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 3 "$rc" "a refusal passes its exit 3 through"
    assert_file_contains "$TEST_TMPDIR/err" "input box is not empty" "with its reason, without the remote-session prefix"
    unset FLEET_SESSION_NUDGE NUDGE_LOG
    f_teardown
}
run_test "CFG-1768: nudge --line hands his whole line to remote-session-nudge.sh as one line; empty is usage; refusals pass through" test_nudge_line

suite_summary
