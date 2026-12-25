#!/usr/bin/env bash
# Tests for setup/scripts/remote-session.sh + remote-session-lib.sh + tty-inject.py (CFG-878,
# WSL remote end/exit/cls path). Three layers:
#   A. fixture /proc unit tests — resolution and every refusal, no injection, no root.
#   B. REAL-pty tests — two fake `claude` sessions under script(1) on their own ptys; the
#      injector runs as root (wsl.exe -u root) and types into exactly one. Needs root for
#      TIOCSTI; SKIPPED with a printed reason where no root path exists.
#   C. VM test — layer B's scenario inside a privileged root Podman container (opt-in).
# No real Claude Code session is ever touched: every "claude" here is a bash copy this
# script spawns and kills by recorded PID. Fixtures (a_*, t_*, r_*, b_*): lib-remote-session-fixture.sh.
# Submission (CFG-1006) and the start action (CFG-1004): test-remote-session-submit.sh.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

suite_header "remote-session.sh (WSL remote end/exit/cls)"

# ── Layer A: fixture /proc ────────────────────────────────────────────────────
test_resolve_pid() {
    a_setup
    local out; out=$(rs_resolve 4242); assert_eq 4242 "$out" "a numeric target resolves to itself"
    a_teardown
}
run_test "resolve: a pid resolves to itself" test_resolve_pid

# 2026-12-21 (CFG-1302 S1, measured): the Z8's AFOS types into WSL sessions through afos-remote.sh, a forced ssh command
# whose PATH lacks the Windows dirs — `wsl.exe` was not found, the root probe printed nothing, every pid read "not alive".
test_inject_finds_wsl_exe_without_windows_path() {
    local out
    out=$(env -i HOME="$HOME" PATH=/usr/local/bin:/usr/bin:/bin bash -c 'source "$1" >/dev/null 2>&1; echo "$RS_INJECT"' _ "$LIB")
    assert_contains "$out" "/mnt/c/Windows/System32/wsl.exe -u root" "with no wsl.exe on PATH the injector uses its absolute path (got: $out)"
}
run_test "RS_INJECT: wsl.exe by absolute path when PATH has no Windows dirs (ssh forced command, afos-remote.sh)" test_inject_finds_wsl_exe_without_windows_path

test_resolve_project_single() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/alpha claude)
    local out rc; out=$(rs_resolve alpha); rc=$?
    assert_eq 0 "$rc" "one match resolves"
    assert_eq "$p" "$out" "resolves to the claude whose cwd is that project"
    a_teardown
}
run_test "resolve: project name -> the one live claude in it" test_resolve_project_single

test_resolve_project_none() {
    a_setup
    a_spawn claude /dev/pts/40 /home/user/alpha claude >/dev/null
    local rc; rs_resolve nosuch >/dev/null; rc=$?
    assert_eq 2 "$rc" "no match -> exit 2"
    assert_contains "$RS_REASON" "nosuch" "refusal names the project"
    a_teardown
}
run_test "resolve: project with 0 live claudes -> refuse" test_resolve_project_none

test_resolve_project_ambiguous() {
    a_setup
    a_spawn claude /dev/pts/40 /home/user/alpha claude >/dev/null
    a_spawn claude /dev/pts/41 /home/user/alpha claude >/dev/null
    local rc; rs_resolve alpha >/dev/null; rc=$?
    assert_eq 2 "$rc" ">1 match -> exit 2"
    assert_contains "$RS_REASON" "matches 2" "refusal names the count"
    a_teardown
}
run_test "resolve: project with >1 live claudes -> refuse" test_resolve_project_ambiguous

# CFG-1531 (live 2026-12-14): a session ran EnterWorktree, its cwd became <project>/.claude/worktrees/<name>, and a line sent
# to the project was refused "no live claude session has project …" while it ran. A worktree session is its project's.
test_resolve_worktree_session() {
    a_setup
    local p q w="$TEST_TMPDIR/wts/beta-x" out rc
    p=$(a_spawn claude /dev/pts/40 /home/user/alpha/.claude/worktrees/slice-1 claude)
    out=$(rs_resolve alpha); rc=$?
    echo "  measured: alpha → rc $rc, $out"
    assert_eq 0 "$rc" "a session in <project>/.claude/worktrees/<name> resolves by the project's name"
    assert_eq "$p" "$out" "to that session"
    mkdir -p "$TEST_TMPDIR/beta/.git/worktrees/beta-x" "$w"
    printf 'gitdir: %s/beta/.git/worktrees/beta-x\n' "$TEST_TMPDIR" > "$w/.git"
    q=$(a_spawn claude /dev/pts/41 "$w" claude)
    out=$(rs_resolve beta); rc=$?
    echo "  measured: beta → rc $rc, $out"
    assert_eq 0 "$rc" "a session in a linked git worktree elsewhere resolves by its main checkout's name"
    assert_eq "$q" "$out" "to that session"
    a_spawn claude /dev/pts/42 /home/user/alpha claude >/dev/null
    rs_resolve alpha >/dev/null; rc=$?
    assert_eq 2 "$rc" "one in the worktree and one in the main checkout: two sessions of alpha, refused by name"
    a_teardown
}
run_test "resolve (CFG-1531): a session in a worktree of the project -> resolved to that project" test_resolve_worktree_session

# ── resolution across config dirs (CFG-1032) ──────────────────────────────────
# 2026-11-14/15 (WSL): the caretaker (mclaude mirror) could not reach beta by name — beta runs `af --account max
# --hotswap`, so it records itself in its claude-swap profile — nor beta the caretaker, and both refusals printed an
# empty `remote-session: ` (RS_REASON was set inside $(rs_resolve)). A session records itself in ITS OWN config dir;
# name resolution looks there for every live claude, and reads each record from that dir.
test_resolve_target_in_profile_from_mirror() {
    a_setup; local prof="$TEST_TMPDIR/profile" p out rc
    p=$(a_spawn_in "$prof" claude /dev/pts/40 /home/user/beta claude)
    out=$(rs_resolve beta); rc=$?
    assert_eq 0 "$rc" "a session recorded only in its claude-swap profile resolves from the mirror (reason: ${RS_REASON:-none})"
    assert_eq "$p" "$out" "to that pid"
    out=$(RS_START_PID=1 bash "$RS" beta send hello --dry-run --ordered "test: the user's order" 2>&1); rc=$?
    assert_eq 0 "$rc" "the script resolves it too: $out"
    assert_contains "$out" "pid=$p" "and plans for that pid"
    a_teardown
}
run_test "resolve (CFG-1032): caller on the mirror, target recorded only in a claude-swap profile → found by name" test_resolve_target_in_profile_from_mirror

test_resolve_target_in_mirror_from_profile() {
    a_setup; local prof="$TEST_TMPDIR/profile" p out rc; mkdir -p "$prof/sessions"
    p=$(a_spawn_in "$CC" claude /dev/pts/40 /home/user/fleet-x claude)
    out=$(RS_CC_DIR="$prof" rs_resolve fleet-x); rc=$?
    assert_eq 0 "$rc" "a caller in a profile finds the session recorded in the mirror (reason: ${RS_REASON:-none})"
    assert_eq "$p" "$out" "to that pid"
    out=$(RS_CC_DIR="$prof" RS_START_PID=1 bash "$RS" fleet-x send RESTART --dry-run --ordered "test: the user's order" 2>&1); rc=$?
    assert_eq 0 "$rc" "the script resolves it too: $out"
    assert_contains "$out" "pid=$p" "and plans for that pid"
    a_teardown
}
run_test "resolve (CFG-1032): caller in a claude-swap profile, target recorded only in the mirror → found by name" test_resolve_target_in_mirror_from_profile

test_resolve_not_found_reason_reaches_stderr() {
    a_setup; local out err rc
    a_spawn claude /dev/pts/40 /home/user/alpha claude >/dev/null
    out=$(RS_START_PID=1 bash "$RS" nosuch send hello 2>"$TEST_TMPDIR/err"); rc=$?; err=$(cat "$TEST_TMPDIR/err")
    echo "  measured stderr: $err"
    assert_eq 2 "$rc" "an unknown project → exit 2"
    assert_contains "$err" "no live claude session has project 'nosuch'" "the refusal reason is printed, not an empty 'remote-session: '"
    a_teardown
}
run_test "resolve (CFG-1032): a not-found name → exit 2 with the reason text on stderr" test_resolve_not_found_reason_reaches_stderr

test_resolve_ambiguous_across_dirs() {
    a_setup; local prof="$TEST_TMPDIR/profile" a b err rc
    a=$(a_spawn claude /dev/pts/40 /home/user/alpha claude)
    b=$(a_spawn_in "$prof" claude /dev/pts/41 /home/user/alpha claude)
    rs_resolve alpha >/dev/null; rc=$?
    assert_eq 2 "$rc" "one match in the mirror + one in a profile → refused"
    assert_contains "$RS_REASON" "matches 2" "the refusal counts both"
    RS_START_PID=1 bash "$RS" alpha send hello --dry-run >/dev/null 2>"$TEST_TMPDIR/err"; rc=$?; err=$(cat "$TEST_TMPDIR/err")
    echo "  measured stderr: $err"
    assert_eq 2 "$rc" "the script refuses with exit 2"
    assert_contains "$err" "matches 2 live sessions" "with the reason text"
    assert_contains "$err" "$a@" "naming the mirror's pid"
    assert_contains "$err" "$b@" "and the profile's pid"
    a_teardown
}
run_test "resolve (CFG-1032): two matches across config dirs → refused (exit 2) with the reason text" test_resolve_ambiguous_across_dirs

test_resolve_dedupes_and_reads_own_dir() {
    a_setup; local prof="$TEST_TMPDIR/profile" p q out rc
    p=$(a_spawn_in "$CC" claude /dev/pts/40 /home/user/alpha claude)   # listed in RS_CC_DIR AND found as a claude
    out=$(rs_resolve alpha); rc=$?
    assert_eq 0 "$rc" "a pid found both ways counts once (reason: ${RS_REASON:-none})"; assert_eq "$p" "$out" "to that pid"
    q=$(a_spawn_in "$prof" claude /dev/pts/41 /home/user/beta claude)
    printf '{"pid":%s,"sessionId":"sid-old","cwd":"/home/user/gamma","status":"idle"}\n' "$q" > "$CC/sessions/$q.json"   # an earlier process's
    rs_resolve gamma >/dev/null; rc=$?
    assert_eq 2 "$rc" "a record in the caller's dir is not read for a pid whose own config dir holds its record"
    out=$(rs_resolve beta); rc=$?
    assert_eq 0 "$rc" "its own record decides (reason: ${RS_REASON:-none})"; assert_eq "$q" "$out" "to that pid"
    a_teardown
}
run_test "resolve (CFG-1032): a pid found twice counts once; its record is read from its own config dir" test_resolve_dedupes_and_reads_own_dir

test_resolve_skips_stale_and_noninteractive_records() {
    a_setup; local prof="$TEST_TMPDIR/profile" cur stale bg sdk out rc
    _started() { echo "$1 (claude) S 1 $(printf '0 %.0s' $(seq 1 17))$2" > "$PROC/$1/stat"; }   # stat field 22 = start time
    cur=$(a_spawn_in "$prof" claude /dev/pts/40 /home/user/delta claude); _started "$cur" 777
    stale=$(a_spawn_in "$prof" claude /dev/pts/41 /home/user/delta claude); _started "$stale" 778
    bg=$(a_spawn_in "$prof" claude /dev/pts/42 /home/user/delta claude)
    printf '{"pid":%s,"sessionId":"s1","cwd":"/home/user/delta","procStart":777,"kind":"interactive"}\n' "$cur" > "$prof/sessions/$cur.json"
    printf '{"pid":%s,"sessionId":"s2","cwd":"/home/user/delta","procStart":12}\n' "$stale" > "$prof/sessions/$stale.json"
    printf '{"pid":%s,"sessionId":"s3","cwd":"/home/user/delta","kind":"bg"}\n' "$bg" > "$prof/sessions/$bg.json"
    # CFG-1131: a headless `claude -p` records kind interactive + entrypoint sdk-cli — no terminal to type into either
    sdk=$(a_spawn_in "$prof" claude /dev/pts/43 /home/user/delta claude); _started "$sdk" 779
    printf '{"pid":%s,"sessionId":"s4","cwd":"/home/user/delta","procStart":779,"kind":"interactive","entrypoint":"sdk-cli"}\n' "$sdk" > "$prof/sessions/$sdk.json"
    out=$(rs_resolve delta); rc=$?
    assert_eq 0 "$rc" "an earlier process's record (procStart is not this pid's start), a bg record and a headless sdk-* record are not sessions to type into (reason: ${RS_REASON:-none})"
    assert_eq "$cur" "$out" "the one current interactive record resolves"
    a_teardown
}
run_test "resolve (CFG-1032): records of an earlier process with the pid, or of a bg session, never count (care-watch's rule)" test_resolve_skips_stale_and_noninteractive_records

test_cls_restart_profile_target() {
    r_setup; local prof="$TEST_TMPDIR/swap-profile" p out rc   # not $TEST_TMPDIR/acct: r_setup's account-check stub
    p=$(a_spawn_in "$prof" claude /dev/pts/40 /home/user/beta claude)
    mkdir -p "$CC/projects/-p"; : > "$CC/projects/-p/sid-$p.jsonl"   # profiles share the mirror's projects/
    out=$(R_CLEAR_REC="$prof/sessions/$p.json" r_run "$p" cls-restart --end-wait 3 2>&1); rc=$?
    assert_eq 0 "$rc" "/clear is judged from the record in the session's OWN config dir: $out"
    assert_eq "$p cls|$p /clear|$p startup" "$(paste -sd'|' "$R_TYPED")" "cls, /clear, then startup — into that pid"
    rm -f "$R_TYPED" "$R_SUBMITTED"; : > "$R_TYPED"
    printf '{"pid":%s,"sessionId":"sid-%s","cwd":"/home/user/beta","status":"idle"}\n' "$p" "$p" > "$prof/sessions/$p.json"
    out=$(r_run "$p" cls-restart --end-wait 2 2>&1); rc=$?
    assert_eq 4 "$rc" "control: a /clear that never brings a fresh session id is NOT taken as done"
    assert_file_not_exists "$R_SUBMITTED" "and startup is never submitted"
    r_teardown "$p"
}
run_test "cls-restart (CFG-1032): a profile session's old and fresh session ids are read from its own record" test_cls_restart_profile_target

test_relaunch_dir_from_own_record() {
    r_setup; local prof="$TEST_TMPDIR/swap-profile" p out rc
    p=$(a_spawn_in "$prof" claude /dev/pts/40 /home/user/demo claude); rm -f "$PROC/$p/cwd"   # cwd unreadable
    assert_file_exists "$prof/sessions/$p.json" "fixture: the record sits in the profile"
    assert_file_not_exists "$CC/sessions/$p.json" "fixture: and not in the caller's dir"
    out=$(RS_START_PID=1 bash "$RS" "$p" relaunch --dry-run --ordered "test: the user's order" 2>&1); rc=$?
    assert_eq 0 "$rc" "the project dir falls back to the session's own record: $out"
    assert_contains "$out" "af --hotswap demo-app" "the dir read from the profile record"
    r_teardown "$p"
}
run_test "relaunch (CFG-1032): an unreadable cwd falls back to the record in the session's own config dir" test_relaunch_dir_from_own_record

test_safety_not_claude() {
    a_setup
    local p; p=$(a_spawn bash /dev/pts/40 /home/user/x bash)
    local rc; rs_safety_check "$p" 999 0; rc=$?
    assert_eq 3 "$rc" "a non-claude target -> exit 3"
    assert_contains "$RS_REASON" "not a Claude Code session" "refusal says it is not claude"
    a_teardown
}
run_test "safety: target is not a claude binary -> refuse" test_safety_not_claude

test_safety_not_pts() {
    a_setup
    local p; p=$(a_spawn claude /dev/tty3 /home/user/x claude)
    local rc; rs_safety_check "$p" 999 0; rc=$?
    assert_eq 3 "$rc" "a non-pts tty -> exit 3"
    assert_contains "$RS_REASON" "no /dev/pts tty" "refusal names the tty problem"
    a_teardown
}
run_test "safety: target tty is not /dev/pts/N -> refuse" test_safety_not_pts

test_safety_self() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    local rc; rs_safety_check "$p" "$p" 0; rc=$?
    assert_eq 3 "$rc" "target == caller without --self -> exit 3"
    assert_contains "$RS_REASON" "calling session" "refusal names self-targeting"
    local rc2; rs_safety_check "$p" "$p" 1; rc2=$?
    assert_eq 0 "$rc2" "--self allows driving the calling session"
    a_teardown
}
run_test "safety: refuse the calling session unless --self" test_safety_self

test_safety_shared_tty() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    # an unrelated (non-descendant) process reading the same pts
    local q; q=$(a_spawn tail /dev/pts/40 /home/user/y tail)
    local rc; rs_safety_check "$p" 999 0 "test: the user's order"; rc=$?   # past the typing gate (CFG-1028): the tty is judged
    assert_eq 3 "$rc" "a stranger on the same tty -> exit 3"
    assert_contains "$RS_REASON" "shares its tty" "refusal names the tty sharer"
    a_teardown
}
run_test "safety: another process on the target tty -> refuse" test_safety_shared_tty

# CFG-1765: the /proc walks (rs_descendants, rs_tty_sharers) on a crowded /proc are tested in test-remote-session-proc-lib.sh


# CFG-1765: rs_session_field reads a flat record's plain string in bash — no python per call (an idle wake read the record six
# times; the resolve by name once per live session). Anything else — an escaped string, a number, a nested record — is read by
# python exactly as before. The oracle here IS that python.
test_session_field_fast_path_matches_python() {
    a_setup
    local p f oracle got k oldpath="$PATH"
    p=$(a_spawn claude /dev/pts/40 /home/user/x claude); f="$CC/sessions/$p.json"
    oracle() { python3 -I -c 'import json,sys
try: print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))
except Exception: pass' "$f" "$1" 2>/dev/null; }
    printf '{"pid":%s,"sessionId":"sid-%s","cwd":"/home/user/x y","startedAt":1766680000,"procStart":"12345","kind":"interactive","status":"idle","name":"a \\"quoted\\" name \\u00e4","nameSource":"auto","title":"{\\"status\\":\\"busy\\"}"}\n' "$p" "$p" > "$f"
    for k in status sessionId cwd kind procStart startedAt pid name title nameSource missing; do
        got=$(rs_session_field "$p" "$k"); oracle=$(oracle "$k")
        assert_eq "$oracle" "$got" "field $k: as python reads it ('$got')"
    done
    a_count_python "$TEST_TMPDIR/count"
    for k in status sessionId cwd kind; do rs_session_field "$p" "$k" >/dev/null; done
    assert_eq 0 "$(a_python_spawns)" "plain strings of a flat record: no python spawned ($(a_python_spawns))"
    : > "$A_SPAWNS"; rs_session_field "$p" name >/dev/null; rs_session_field "$p" startedAt >/dev/null; rs_session_field "$p" missing >/dev/null
    assert_eq 3 "$(a_python_spawns)" "an escaped string, a number, a missing field: python, as before ($(a_python_spawns))"
    : > "$A_SPAWNS"; rs_session_field "$p" title >/dev/null; rs_session_field "$p" procStart >/dev/null
    assert_eq 1 "$(a_python_spawns)" "a string holding a key-shaped text goes to python; a quoted number is a plain string ($(a_python_spawns))"
    PATH="$oldpath"; unset A_SPAWNS
    printf '{"pid":%s,"meta":{"status":"nested"},"status":"idle"}\n' "$p" > "$f"
    assert_eq "idle" "$(rs_session_field "$p" status)" "a nested record: the top-level field, through python"
    printf '{"pid":%s,"meta":{"status":"nested"}}\n' "$p" > "$f"
    assert_eq "" "$(rs_session_field "$p" status)" "a key that exists only nested is not the top-level field"
    printf '{"pid":%s, "status" : "idle" ,"sessionId":"s"}' "$p" > "$f"   # spaces around the colon, no newline
    assert_eq "idle s" "$(rs_session_field "$p" status) $(rs_session_field "$p" sessionId)" "whitespace around the colon, no trailing newline"
    printf 'not json' > "$f"; assert_eq "" "$(rs_session_field "$p" status)" "garbage: nothing, as before"
    rm -f "$f"; assert_eq "" "$(rs_session_field "$p" status)" "no record: nothing"
    a_teardown
}
run_test "records (CFG-1765): rs_session_field answers as python does, in bash for a flat record's plain strings" test_session_field_fast_path_matches_python

test_safety_descendant_ok() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    # a DESCENDANT of the target sharing the tty must NOT trip the guard
    local c; c=$(a_spawn bash /dev/pts/40 /home/user/x bash "$p")
    local rc; rs_safety_check "$p" 999 0 "test: the user's order"; rc=$?
    assert_eq 0 "$rc" "a child of the target on the same tty is fine (rc=$rc, reason=$RS_REASON)"
    a_teardown
}
run_test "safety: a descendant on the same tty passes" test_safety_descendant_ok

test_safety_pass() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    local rc; rs_safety_check "$p" 999 0 "test: the user's order"; rc=$?
    assert_eq 0 "$rc" "claude + lone pts + not self -> pass with the user's order (reason=$RS_REASON)"
    rs_safety_check "$p" 999 0; rc=$?
    assert_eq 3 "$rc" "the same without an order or a care shift -> the typing gate refuses (CFG-1028; test-remote-session-gate.sh)"
    a_teardown
}
run_test "safety: claude on a lone pts passes" test_safety_pass

test_script_log_resolution() {
    a_setup
    # claude(pid) <- script(parent) whose last cmdline arg is the log path
    local sp; sp=$(a_spawn script /dev/pts/2 /home/user/x script)
    local cp; cp=$(a_spawn claude /dev/pts/40 /home/user/x claude "$sp")
    printf 'script\0-q\0-f\0-e\0-c\0mclaude\0/home/user/x/docs/terminal-logs/s.log\0' > "$PROC/$sp/cmdline"
    local out; out=$(rs_script_log "$cp")
    assert_eq "/home/user/x/docs/terminal-logs/s.log" "$out" "script log = last arg of the script ancestor's cmdline"
    a_teardown
}
run_test "script-log: resolved from the script(1) ancestor's cmdline" test_script_log_resolution

test_screen_text_reaches_the_dialog_mount() {
    # CFG-1390 (live 2026-12-09 08:5x, pid 1929096): Claude Code 2.1.280 draws the screen as ESC[H-anchored diff frames and writes
    # a dialog's rows only in the frame that mounts it; the spinner then adds a tiny frame several times a second. The 20,000-byte
    # tail rs_screen_text handed over reached back ~30 s of that, so a question standing longer read as no dialog, and a tail that
    # began inside a frame read as a garbled one ("shows a Claude Code selector"). The tail must reach the mount: default 1 MB
    # (RS_SCREEN_TAIL), ~25 min at the busiest spinner rate measured, hours while the session idles at the question.
    a_setup
    local sp cp log="$TEST_TMPDIR/screen.log" out rc
    sp=$(a_spawn script /dev/pts/2 /home/user/x script)
    cp=$(a_spawn claude /dev/pts/40 /home/user/x claude "$sp")
    printf 'script\0-q\0-f\0-e\0-c\0mclaude\0%s\0' "$log" > "$PROC/$sp/cmdline"
    python3 - "$log" "$REPO_ROOT/setup/tests/fixtures/cfg1023/16-ask-one-single.txt" <<'PY'
import sys
E = "\x1b"; H = E + "[H"; K = E + "[K"; NL = "\r" + E + "[1B"
rows = [r for r in open(sys.argv[2], encoding="utf-8").read().split("\n") if r.strip()]   # the real one-question dialog's rows
rows = ["  scrolled text row %d" % i for i in range(70 - len(rows))] + rows
mount = E + "[?2026h" + H + "\r" + NL.join(r + K for r in rows) + E + "[70;1H" + E + "[?2026l"
spin = "".join(E + "[?2026h" + H + "\r" + E + "[68B" + g + " Waiting…" + K + E + "[70;1H" + E + "[?2026l" for g in "✢✳✶✻✽·")
with open(sys.argv[1], "w", encoding="utf-8") as fh:
    fh.write("Script started on 2026-12-09 [COLUMNS=\"200\" LINES=\"70\"]\n")
    fh.write(spin * 1500)      # ~450 KB of spinner frames before the dialog
    fh.write(mount)
    fh.write(spin * 2900)      # ~870 KB after it: the question has stood for a while, nothing but the spinner redrawn
PY
    (( $(stat -c %s "$log") > 1200000 )) || { echo "the log is only $(stat -c %s "$log") bytes" >&2; a_teardown; return 1; }
    out=$(rs_screen_dialog "$cp"); rc=$?
    assert_eq 0 "$rc" "the dialog is found through the ~870 KB of spinner frames after its mount (rc $rc)" || { a_teardown; return 1; }
    assert_eq "ask" "$out" "and it is the AskUserQuestion" || { a_teardown; return 1; }
    out=$(RS_SCREEN_TAIL=20000 rs_screen_dialog "$cp"); rc=$?
    assert_eq 1 "$rc" "with the old 20,000-byte tail the mount is out of reach: no dialog (rc $rc, '$out')" || { a_teardown; return 1; }
    a_teardown
}
run_test "CFG-1390: rs_screen_text's tail reaches a dialog's mount frame through ~870 KB of later spinner frames (RS_SCREEN_TAIL, default 1 MB)" test_screen_text_reaches_the_dialog_mount

test_caller_pid_walk() {
    a_setup
    local cl; cl=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    local sh; sh=$(a_spawn bash /dev/pts/40 /home/user/x bash "$cl")
    local out; out=$(RS_START_PID="$sh" rs_caller_pid)
    assert_eq "$cl" "$out" "caller pid walks up the shell to the claude that launched it"
    a_teardown
}
run_test "caller-pid: walks up to the launching claude" test_caller_pid_walk

test_injector_parse_refusals() {
    a_setup
    local rc
    python3 "$INJ" /dev/tty "x" >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "injector refuses a non-/dev/pts path (exit 2)"
    python3 "$INJ" /dev/pts/3 "bad$(printf '\t')tab" >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "injector refuses control characters in TEXT (exit 2)"
    python3 "$INJ" --expect-pid notanum /dev/pts/3 x >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "injector refuses a non-numeric --expect-pid (exit 2)"
    a_teardown
}
run_test "injector: parse-level refusals need no device" test_injector_parse_refusals

test_dry_run_plans_without_injecting() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/alpha claude)
    # the WSL path with a live tripwire root-exec: it answers the probe from the fixture /proc and
    # records every injection — dry-run must never inject
    local stub="$TEST_TMPDIR/rootstub"; a_root_stub "$stub"
    local out; out=$(RS_WSL=1 RS_INJECT="$stub" RS_START_PID=1 bash "$RS" "$p" cls-restart --dry-run --ordered "test: the user's order" 2>&1); local rc=$?
    assert_eq 0 "$rc" "dry-run exits 0: $out"
    assert_contains "$out" "DRY-RUN" "dry-run announces itself"
    assert_contains "$out" "pid=$p" "dry-run names the resolved pid"
    assert_contains "$out" "/clear" "dry-run shows the cls-restart plan"
    assert_file_not_exists "$stub.calls" "dry-run injected nothing"
    # positive control: the same tripwire DOES fire on a real run, so the check above can fail
    RS_WSL=1 RS_INJECT="$stub" RS_START_PID=1 bash "$RS" "$p" exit --max-wait 0 --ordered "test: the user's order" >/dev/null 2>&1
    assert_file_contains "$stub.calls" "--expect-pid $p /dev/pts/40 /exit" "a real exit is recorded by the tripwire"
    a_teardown
}
run_test "dry-run: resolves and prints the plan, injects nothing" test_dry_run_plans_without_injecting

# A tmux mock: `display -p -t <pane> '#{pane_tty}'` echoes a configured tty; everything else
# (send-keys) is logged to $TEST_TMPDIR/tmux.log. The configured tty decides match/mismatch.
make_tmux_mock() {
    export TMPDIR_X="$TEST_TMPDIR"; echo "$1" > "$TEST_TMPDIR/pane-tty"; : > "$TEST_TMPDIR/tmux.log"
    cat > "$TEST_TMPDIR/tmux" << 'EOF'
#!/usr/bin/env bash
echo "$*" >> "$TMPDIR_X/tmux.log"
[[ "$1" == display ]] && { cat "$TMPDIR_X/pane-tty"; exit 0; }
[[ "$1" == capture-pane ]] && { cat "$TMPDIR_X/screen" 2>/dev/null; exit 0; }
exit 0
EOF
    chmod +x "$TEST_TMPDIR/tmux"; export RS_TMUX="$TEST_TMPDIR/tmux"
}

test_pane_accepted_when_tty_matches() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    printf 'TMUX_PANE=%%7\0' > "$PROC/$p/environ"
    make_tmux_mock /dev/pts/40            # pane_tty == target's own tty
    local out; out=$(rs_tmux_pane "$p")
    assert_eq "%7" "$out" "a pane whose pane_tty is the target's tty is accepted"
    unset RS_TMUX TMPDIR_X
    a_teardown
}
run_test "pane gate: accepted when pane_tty is the target's tty" test_pane_accepted_when_tty_matches

test_pane_accepted_via_script_ancestor() {
    a_setup
    local sp; sp=$(a_spawn script /dev/pts/4 /home/user/x script)
    local p;  p=$(a_spawn claude /dev/pts/40 /home/user/x claude "$sp")
    printf 'TMUX_PANE=%%7\0' > "$PROC/$p/environ"
    make_tmux_mock /dev/pts/4             # pane_tty == the script ancestor's tty (af layering)
    local out; out=$(rs_tmux_pane "$p")
    assert_eq "%7" "$out" "a pane driving the target's script ancestor is accepted"
    unset RS_TMUX TMPDIR_X
    a_teardown
}
run_test "pane gate: accepted when pane_tty is the script ancestor's tty" test_pane_accepted_via_script_ancestor

test_pane_rejected_when_inherited() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    printf 'TMUX_PANE=%%7\0' > "$PROC/$p/environ"
    make_tmux_mock /dev/pts/999           # inherited pane: drives neither target nor ancestor
    local out rc; out=$(rs_tmux_pane "$p"); rc=$?
    assert_eq "" "$out" "an inherited pane that drives neither target nor ancestor is rejected"
    assert_neq 0 "$rc" "rejection is signalled (non-zero, empty output)"
    unset RS_TMUX TMPDIR_X
    a_teardown
}
run_test "pane gate: rejected when pane_tty drives neither target nor ancestor" test_pane_rejected_when_inherited

test_type_line_uses_matching_pane() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    printf 'TMUX_PANE=%%7\0' > "$PROC/$p/environ"
    make_tmux_mock /dev/pts/40
    rs_gate_arm "$p"   # what the caller's rs_safety_check does before any key (CFG-1083 F1)
    rs_type_line "$p" "/exit"
    assert_file_contains "$TEST_TMPDIR/tmux.log" "send-keys -t %7 -l -- /exit" "a validated pane is typed into via send-keys"
    unset RS_TMUX TMPDIR_X
    a_teardown
}
run_test "pane gate: a matching pane takes the tmux send-keys path" test_type_line_uses_matching_pane

test_type_line_mismatch_falls_to_injector() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    printf 'TMUX_PANE=%%7\0' > "$PROC/$p/environ"
    make_tmux_mock /dev/pts/999                    # inherited pane -> must be rejected
    # dual stub: answers the root probe (inspect, reading the fixture /proc) AND records injects
    export RSP="$PROC" INJLOG="$TEST_TMPDIR/inject.log"; : > "$INJLOG"
    cat > "$TEST_TMPDIR/dual" << 'EOF'
#!/usr/bin/env bash
case "$1" in
  probe)
    if [[ "$2" == inspect ]]; then d="$RSP/$3"
      if [[ -d "$d" ]]; then printf 'alive=1\ntty=%s\nexe=%s\ncwd=%s\ncomm=%s\n' \
        "$(readlink "$d/fd/0" 2>/dev/null)" "$(basename "$(readlink "$d/exe" 2>/dev/null)")" \
        "$(readlink "$d/cwd" 2>/dev/null)" "$(cat "$d/comm" 2>/dev/null)"
      else echo alive=0; fi
    fi ;;
  inject) echo "pid=$3 tty=$4 text=${5:-ENTER}" >> "$INJLOG" ;;
esac
EOF
    chmod +x "$TEST_TMPDIR/dual"
    export RS_WSL=1 RS_INJECT="$TEST_TMPDIR/dual" RS_PROBE=probe RS_INJECTOR=inject
    rs_gate_arm "$p"   # CFG-1083 F1
    rs_type_line "$p" "/exit"
    assert_file_not_contains "$TEST_TMPDIR/tmux.log" "send-keys" "an inherited pane is never typed into"
    assert_file_contains "$INJLOG" "tty=/dev/pts/40 text=/exit" "/exit routes to the target's own pts via the injector"
    unset RS_WSL RS_INJECT RS_PROBE RS_INJECTOR RS_TMUX TMPDIR_X RSP INJLOG
    a_teardown
}
run_test "pane gate: an inherited pane falls through to the WSL injector" test_type_line_mismatch_falls_to_injector

# ── shutdown detection (CFG-1001) ─────────────────────────────────────────────
# A shutdown is finished only when the session's TRANSCRIPT, after the injection offset, holds
# an ended turn (system/turn_duration) whose final assistant text has a line starting with
# "Shutdown complete". Screen text never decides: on tmux/Konsole it is the whole screen,
# so an old line still on display looked like a new one. t_* append real CC JSONL shapes.

test_shutdown_reported_final_text() {
    a_setup; local t="$TEST_TMPDIR/t.jsonl"; : > "$t"; local off; off=$(t_size "$t")
    t_text "$t" "Working on the checklist."; t_tool "$t"; t_result "$t" "ok"
    t_text "$t" $'**Social repo:** committed, pushed.\n\nShutdown complete. Next: /exit'; t_end "$t"
    assert_success rs_shutdown_reported "$t" "$off"
    a_teardown
}
run_test "shutdown: ended turn whose final text says 'Shutdown complete' → done" test_shutdown_reported_final_text

test_shutdown_not_reported_from_tool_output() {
    a_setup; local t="$TEST_TMPDIR/t.jsonl"; : > "$t"; local off; off=$(t_size "$t")
    t_tool "$t"; t_result "$t" $'grep hit:\nShutdown complete. Next: /exit'
    assert_failure rs_shutdown_reported "$t" "$off"   # a tool result is not the session talking
    t_text "$t" "Which backlog item should I close?"; t_end "$t"
    assert_failure rs_shutdown_reported "$t" "$off"   # the turn ended on a question, not on completion
    a_teardown
}
run_test "shutdown: the phrase in a tool result, turn ending on a question → NOT done" test_shutdown_not_reported_from_tool_output

test_shutdown_not_reported_mid_turn() {
    a_setup; local t="$TEST_TMPDIR/t.jsonl"; : > "$t"; local off; off=$(t_size "$t")
    t_text "$t" "Shutdown complete. Next: /exit"; t_tool "$t"   # said it, then kept working — no turn end yet
    assert_failure rs_shutdown_reported "$t" "$off"
    t_text "$t" "I will print 'Shutdown complete' at the very end."; t_end "$t"
    assert_failure rs_shutdown_reported "$t" "$off"   # quoting the phrase mid-line is not the completion line
    a_teardown
}
run_test "shutdown: completion line before more work, or only quoted → NOT done" test_shutdown_not_reported_mid_turn

test_shutdown_old_completion_ignored() {
    a_setup; local t="$TEST_TMPDIR/t.jsonl"; : > "$t"
    t_text "$t" "Shutdown complete. Next: /clear"; t_end "$t"   # an EARLIER shutdown, before the injection
    local off; off=$(t_size "$t")
    assert_failure rs_shutdown_reported "$t" "$off"
    t_text "$t" "Starting the shutdown checklist."; t_tool "$t"
    assert_failure rs_shutdown_reported "$t" "$off"
    assert_failure rs_shutdown_reported "$TEST_TMPDIR/missing.jsonl" 0   # no transcript → never done
    a_teardown
}
run_test "shutdown: a completion written before the offset, or no transcript → NOT done" test_shutdown_old_completion_ignored

test_wait_shutdown_ignores_old_screen_line() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    printf 'TMUX_PANE=%%7\0' > "$PROC/$p/environ"
    make_tmux_mock /dev/pts/40
    printf 'Shutdown complete. Next: /exit\n❯ end\n' > "$TEST_TMPDIR/screen"   # old line still on screen, status idle
    local t="$TEST_TMPDIR/t.jsonl"; t_text "$t" "Shutdown complete. Next: /clear"; t_end "$t"
    local off; off=$(t_size "$t")
    export RS_POLL=0.1
    local s=$SECONDS; rs_wait_shutdown "$p" "$t" "$off" 1; local rc=$?
    assert_eq 1 "$rc" "tmux path: an old 'Shutdown complete' on screen does NOT end the wait (timeout → 1)"
    assert_neq 0 "$(( SECONDS - s ))" "it waited instead of returning at the first poll"
    t_text "$t" "Shutdown complete. Next: /exit"; t_end "$t"
    rs_wait_shutdown "$p" "$t" "$off" 2; rc=$?
    assert_eq 0 "$rc" "a NEW completion in the transcript ends the wait"
    unset RS_TMUX TMPDIR_X RS_POLL
    a_teardown
}
run_test "shutdown wait: decided by the transcript, never by an old line on a tmux screen" test_wait_shutdown_ignores_old_screen_line

test_wait_shutdown_reads_status_from_own_profile() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    local prof="$TEST_TMPDIR/profile"; mkdir -p "$prof/sessions"
    printf 'PWD=/home/user/x\0CLAUDE_CONFIG_DIR=%s\0' "$prof" > "$PROC/$p/environ"
    printf '{"pid":%s,"sessionId":"sid-%s","status":"busy"}\n' "$p" "$p" > "$prof/sessions/$p.json"
    local t="$TEST_TMPDIR/t.jsonl"; : > "$t"; t_text "$t" "Shutdown complete. Next: /exit"; t_end "$t"
    export RS_POLL=0.1
    rs_wait_shutdown "$p" "$t" 0 1; local rc=$?
    assert_eq 1 "$rc" "an --account session busy in ITS OWN profile record is not done (RS_CC_DIR says idle)"
    unset RS_POLL
    a_teardown
}
run_test "shutdown wait: status comes from the session's own config dir" test_wait_shutdown_reads_status_from_own_profile

test_transcript_of_finds_profile_and_default() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    mkdir -p "$CC/projects/-home-jeltz-x"; : > "$CC/projects/-home-jeltz-x/sid-$p.jsonl"
    assert_eq "$CC/projects/-home-jeltz-x/sid-$p.jsonl" "$(rs_transcript_of "$p")" "default config dir: sessions/<pid>.json → projects/*/<sid>.jsonl"
    local q; q=$(a_spawn claude /dev/pts/41 /home/user/x claude)
    local prof="$TEST_TMPDIR/profile"; mkdir -p "$prof/sessions"; rm -f "$CC/sessions/$q.json"
    printf 'CLAUDE_CONFIG_DIR=%s\0' "$prof" > "$PROC/$q/environ"
    printf '{"pid":%s,"sessionId":"sid-acct"}\n' "$q" > "$prof/sessions/$q.json"
    : > "$CC/projects/-home-jeltz-x/sid-acct.jsonl"
    assert_eq "$CC/projects/-home-jeltz-x/sid-acct.jsonl" "$(rs_transcript_of "$q")" "profile session id, transcript found under the shared mirror"
    local r; r=$(a_spawn claude /dev/pts/42 /home/user/x claude)
    assert_failure rs_transcript_of "$r"
    a_teardown
}
run_test "shutdown: rs_transcript_of resolves the session id in its own profile, transcript in either dir" test_transcript_of_finds_profile_and_default

test_end_exit_refuses_without_transcript() {
    a_setup
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    local typed="$TEST_TMPDIR/typed"; : > "$typed"
    local out rc
    out=$( source "$RS"; rs_type_line() { echo "$1 $2" >> "$typed"; }; rs_type_text() { echo "$1 $2" >> "$typed"; }
           rs_press_enter() { echo "$1 Enter" >> "$typed"; }; rs_clear_input() { echo "$1 clear" >> "$typed"; }
           RS_START_PID=1 main "$p" end-exit --end-wait 1 --max-wait 1 --ordered "test: the user's order" 2>&1 ); rc=$?
    assert_eq 3 "$rc" "no transcript → cannot tell when the shutdown ends → exit 3 (nothing typed)"
    assert_contains "$out" "transcript" "the reason names the missing transcript"
    assert_eq "" "$(cat "$typed")" "nothing typed — not even end, not even the line clear"
    a_teardown
}
run_test "end-exit: refuse before typing when the session has no transcript (exit 3)" test_end_exit_refuses_without_transcript

test_relaunch_without_transcript_untouched() {
    r_setup; local old; old=$(a_spawn claude /dev/pts/40 /home/user/demo claude)   # r_old minus the transcript
    printf '%s\0' "$BIN/claude" > "$PROC/$old/cmdline"; printf 'PWD=%s\0' /home/user/demo > "$PROC/$old/environ"
    local out rc; out=$(R_SPAWN=1 r_run "$old" relaunch --start-wait 5 --end-wait 1 --max-wait 5 2>&1); rc=$?
    assert_eq 3 "$rc" "no transcript → refused before anything was typed → exit 3: $out"
    assert_contains "$out" "untouched" "the report says the session was not touched"
    assert_not_contains "$out" "did not complete" "not reported as an end-exit that ran and failed"
    assert_eq "" "$(cat "$R_TYPED")" "nothing typed"
    assert_file_not_exists "$R_CLEARED" "not even the line clear"
    assert_file_not_exists "$R_LOG" "no new terminal opened"
    r_teardown "$old"
}
run_test "relaunch: a session without a transcript is refused untouched (exit 3), no terminal opened" test_relaunch_without_transcript_untouched

# ── relaunch (Layer A) ────────────────────────────────────────────────────────
# `relaunch [--account <acct>]` = end-exit the session, open a NEW terminal running `af --hotswap [--account <acct>]
# <project>`, wait for a new claude in the same project dir to sit idle at its prompt, type `startup` into THAT pid.
# Fixture /proc (RS_WSL=0). Typing and the shutdown wait are stubbed in a subshell that sources remote-session.sh (a
# typed /exit kills its target). RS_LAUNCH plays the new terminal: R_SPAWN=1 starts a fake claude in the same dir whose
# CLAUDE_CONFIG_DIR is a separate profile dir (an --account session records itself there, not in RS_CC_DIR).
# r_setup / r_old / r_run / r_teardown: lib-remote-session-fixture.sh.

test_relaunch_happy_path() {
    r_setup; local old; old=$(r_old)
    local out rc; out=$(R_SPAWN=1 r_run "$old" relaunch --account ultra --start-wait 10 --max-wait 10 2>&1); rc=$?
    local new; new=$(cat "$R_NEW" 2>/dev/null)
    assert_eq 0 "$rc" "relaunch completes: $out"
    assert_neq "" "$new" "the launcher started a new session"
    assert_eq "$old end|$old /exit|$new startup" "$(paste -sd'|' "$R_TYPED")" "end + /exit into the OLD pid, then startup into the NEW pid, in that order"
    assert_eq "/home/user/demo|af --hotswap --account ultra demo-app" "$(cat "$R_LOG")" \
        "the new terminal runs af --hotswap --account <acct> <registry name of the project dir> in that dir"
    assert_contains "$out" "old pid $old" "report names the old pid"
    assert_contains "$out" "new pid $new" "report names the new pid"
    assert_contains "$out" "ultra" "report names the account"
    r_teardown "$old"
}
run_test "relaunch: end-exit, af --hotswap --account in a new terminal, startup typed into the NEW pid" test_relaunch_happy_path

test_relaunch_without_account() {
    r_setup; local old; old=$(r_old)
    local rc; R_SPAWN=1 r_run "$old" relaunch --start-wait 10 --max-wait 10 >/dev/null 2>&1; rc=$?
    assert_eq 0 "$rc" "relaunch without --account completes"
    assert_eq "/home/user/demo|af --hotswap demo-app" "$(cat "$R_LOG")" "no --account → plain af --hotswap (default lineage)"
    r_teardown "$old"
}
run_test "relaunch without --account: af --hotswap <project>" test_relaunch_without_account

test_relaunch_no_new_session() {
    r_setup; local old; old=$(r_old)
    local out rc; out=$(r_run "$old" relaunch --account ultra --start-wait 1 --max-wait 10 2>&1); rc=$?
    assert_eq 4 "$rc" "no new claude in the project dir → exit 4"
    assert_contains "$out" "new-session" "the failing step is named"
    assert_file_contains "$R_LOG" "af --hotswap --account ultra" "the terminal was launched"
    assert_file_not_contains "$R_TYPED" "startup" "nothing typed when no new session appeared"
    r_teardown "$old"
}
run_test "relaunch: no new pid appears → exit 4 naming the step, startup never typed" test_relaunch_no_new_session

test_relaunch_new_session_not_idle() {
    r_setup; local old; old=$(r_old)
    local out rc; out=$(R_SPAWN=1 R_STATUS=waiting r_run "$old" relaunch --start-wait 1 --max-wait 10 2>&1); rc=$?
    assert_eq 4 "$rc" "a new session showing a dialog (status waiting) is not at its prompt → exit 4"
    assert_contains "$out" "waiting" "the observed status is reported"
    assert_file_not_contains "$R_TYPED" "startup" "Enter is never typed into a dialog"
    r_teardown "$old"
}
run_test "relaunch: new session not idle (status waiting) → exit 4, startup never typed" test_relaunch_new_session_not_idle

test_relaunch_end_exit_failure_no_launch() {
    r_setup; local old; old=$(r_old)
    local out rc; out=$(R_SPAWN=1 R_END_FAIL=1 r_run "$old" relaunch --account ultra --start-wait 5 --end-wait 1 --max-wait 5 2>&1); rc=$?
    assert_eq 4 "$rc" "end-exit did not complete → exit 4"
    assert_contains "$out" "end-exit" "the failing step is named"
    assert_file_not_exists "$R_LOG" "no new terminal while the old session is still there"
    assert_eq "$old end" "$(paste -sd'|' "$R_TYPED")" "only end was typed — no /exit, no startup"
    assert_success kill -0 "$old"
    r_teardown "$old"
}
run_test "relaunch: end-exit failure → exit 4, nothing launched" test_relaunch_end_exit_failure_no_launch

test_relaunch_dry_run() {
    r_setup; local old; old=$(r_old)
    local stub="$TEST_TMPDIR/rootstub"; a_root_stub "$stub"
    local out rc; out=$(RS_WSL=1 RS_INJECT="$stub" RS_START_PID=1 bash "$RS" "$old" relaunch --account ultra --dry-run --ordered "test: the user's order" 2>&1); rc=$?
    assert_eq 0 "$rc" "dry-run exits 0: $out"
    assert_contains "$out" "DRY-RUN" "dry-run announces itself"
    assert_contains "$out" "af --hotswap --account ultra demo-app" "dry-run prints the launch command"
    assert_contains "$out" "startup" "dry-run shows the whole plan"
    assert_file_not_exists "$R_LOG" "dry-run launched nothing"
    assert_file_not_exists "$stub.calls" "dry-run injected nothing (WSL path, live canary)"
    assert_success kill -0 "$old"
    r_teardown "$old"
}
run_test "relaunch --dry-run: prints the plan with the launch command, launches and injects nothing" test_relaunch_dry_run

test_relaunch_launcher_and_refusals() {
    r_setup; local old; old=$(r_old); unset RS_LAUNCH
    local cmd; cmd=$( (source "$RS"; RS_WSL=1; ACCOUNT=ultra; launch_cmd /home/user/demo demo-app; printf '%s|' "${LAUNCH[@]}") )
    assert_eq "env|-C|/mnt/c|wt.exe|-w|0|nt|--title|demo-app|--suppressApplicationTitle|wsl.exe|--cd|/home/user/demo|--|bash|-l|-c|af --hotswap --account ultra demo-app|" "$cmd" \
        "WSL: a new Windows Terminal tab in the project dir (afleet-nav's form), started from a Windows cwd, titled with the project name and kept so (the owner, 2026-11-14)"
    # 2026-12-21: no terminal launcher (not WSL, no RS_LAUNCH — the Z8) is no longer a refusal: the relaunch goes headless
    local out rc; out=$(TMUX_TMPDIR="$TEST_TMPDIR/tmux" RS_WSL=0 r_run "$old" relaunch --account ultra --dry-run 2>&1); rc=$?
    assert_eq 0 "$rc" "no terminal launcher on this platform → a headless plan, not exit 4 ($out)"
    assert_contains "$out" "detached tmux session" "the plan is a detached tmux session"
    assert_contains "$out" "af --hotswap --account ultra demo-app" "the exact command is printed for a human"
    assert_eq "" "$(cat "$R_TYPED")" "the session was not touched"
    export RS_LAUNCH="$TEST_TMPDIR/launch"
    out=$(r_run "$old" relaunch --account nosuch 2>&1); rc=$?
    assert_eq 2 "$rc" "an unknown account is refused before the session is ended"
    assert_eq "" "$(cat "$R_TYPED")" "nothing typed for an unknown account"
    assert_file_not_exists "$R_LOG" "nothing launched for an unknown account"
    r_run "$old" exit --account ultra >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "--account belongs to relaunch only"
    assert_success kill -0 "$old"
    r_teardown "$old"
}
run_test "relaunch: WSL launcher form; no launcher / unknown account refused before the session is touched" test_relaunch_launcher_and_refusals

# ── CFG-1277: the driver marker, and the /exit that was taken but whose pid outlives --max-wait ──────────────────────
# 2026-12-04 09:52 (WSL): the caretaker's relaunch typed `end`; the session's own Stop hook armed the shutdown-follow
# watcher on the completion; the driver AND the watcher typed /exit into one input line → `/exit/exit` went out as a
# message; the driver waited its 90 s and gave up (exit 4, no new terminal), the pid died 7 s later on a clean /exit
# typed 40 s before — Claude Code's SessionEnd hooks take ~55 s here. Two fixes: (1) the driver holds driver.<pid>
# (remote-session-follow-lib.sh) from before its `end` / `cls` until it exits, and the hooks and the watcher stand down
# while it lives (their suites test that side); (2) a /exit the session TOOK — no prompt went out, no dialog, and Claude
# Code's exit-time rows in the transcript (or its record gone) — gets RS_EXIT_GRACE more seconds for SessionEnd.
test_end_exit_holds_driver_marker() {
    r_setup; local old; old=$(r_old); export SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/sf-state"
    local rc; r_run "$old" end-exit --end-wait 5 --max-wait 5 >/dev/null 2>&1; rc=$?
    assert_eq 0 "$rc" "end-exit completes"
    assert_file_exists "$R_TYPED.marker" "the marker was there when 'end' went in"
    local dpid; dpid=$(sed -n 1p "$R_TYPED.marker")
    assert_eq 1 "$(( dpid > 0 ))" "line 1 names a pid ($dpid)"; assert_success kill -0 "$dpid"
    assert_eq "$(sed -n 's/^[^)]*) //p' "/proc/$dpid/stat" | awk '{print $20}')" "$(sed -n 2p "$R_TYPED.marker")" "line 2: that pid's start ticks (a reused pid is not the driver)"
    assert_eq end-exit "$(sed -n 3p "$R_TYPED.marker")" "line 3: the action"
    assert_file_not_exists "$SHUTDOWN_FOLLOW_DIR/driver.$old" "released when the driver exits (success)"
    r_teardown "$old"; r_setup; old=$(r_old); export SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/sf-state"
    R_END_FAIL=1 r_run "$old" end-exit --end-wait 1 --max-wait 1 >/dev/null 2>&1; rc=$?
    assert_eq 4 "$rc"; assert_file_exists "$R_TYPED.marker" "held before 'end' on the failing run too"
    assert_file_not_exists "$SHUTDOWN_FOLLOW_DIR/driver.$old" "released on the exit-4 path (trap)"
    r_teardown "$old"; r_setup; old=$(r_old); export SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/sf-state"
    r_status "$old" waiting   # a dialog: `end` refused before any key (exit 3)
    r_run "$old" end-exit --end-wait 1 --max-wait 1 >/dev/null 2>&1; rc=$?
    assert_eq 3 "$rc" "refused at a dialog"; assert_file_not_exists "$SHUTDOWN_FOLLOW_DIR/driver.$old" "no marker left behind a refusal"
    unset SHUTDOWN_FOLLOW_DIR; r_teardown "$old"
}
run_test "CFG-1277: end-exit holds driver.<pid> (driver pid, start ticks, action) from before 'end' and releases it on every exit path" test_end_exit_holds_driver_marker

test_cls_restart_and_relaunch_hold_driver_marker() {
    r_setup; local old; old=$(r_old); export SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/sf-state"
    local rc; R_CLEAR_REC="$CC/sessions/$old.json" r_run "$old" cls-restart --end-wait 5 >/dev/null 2>&1; rc=$?
    assert_eq 0 "$rc" "cls-restart completes"
    assert_eq cls-restart "$(sed -n 3p "$R_TYPED.marker")" "held before 'cls', naming the action"
    assert_file_not_exists "$SHUTDOWN_FOLLOW_DIR/driver.$old" "released after"
    r_teardown "$old"; r_setup; old=$(r_old); export SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/sf-state"
    R_SPAWN=1 r_run "$old" relaunch --start-wait 10 --max-wait 10 >/dev/null 2>&1; rc=$?
    assert_eq 0 "$rc" "relaunch completes"
    assert_eq relaunch "$(sed -n 3p "$R_TYPED.marker")" "relaunch's end-exit holds it as 'relaunch'"
    assert_file_not_exists "$SHUTDOWN_FOLLOW_DIR/driver.$old" "released (the end-exit subshell's trap)"
    unset SHUTDOWN_FOLLOW_DIR; r_teardown "$old"
}
run_test "CFG-1277: cls-restart and relaunch hold the marker under their own action name and release it" test_cls_restart_and_relaunch_hold_driver_marker

test_exit_acted_judge() {
    a_setup; local tr="$TEST_TMPDIR/t.jsonl" off
    t_user "$tr" "end"; t_text "$tr" "Shutdown complete. Next: /exit"; t_end "$tr"; off=$(t_size "$tr")
    assert_eq quiet "$(rs_exit_acted "$tr" "$off")" "nothing after the offset: quiet (the box may still hold the text)"
    printf '{"type":"cost-state","sessionId":"s"}\n' >> "$tr"
    assert_eq quiet "$(rs_exit_acted "$tr" "$off")" "a cost-state alone (a turn's end lands one too) is not the exit"
    t_exit_rows "$tr"
    assert_eq acted "$(rs_exit_acted "$tr" "$off")" "Claude Code's exit-time rows, no prompt: the /exit was taken"
    t_user "$tr" "/exit/exit"
    assert_eq prompt "$(rs_exit_acted "$tr" "$off")" "a user prompt after the offset (the merged text) — not clean, whatever else landed"
    : > "$tr"; off=0; t_queued "$tr" "/exit"
    assert_eq prompt "$(rs_exit_acted "$tr" "$off")" "a queued prompt is a prompt"
    : > "$tr"; t_blocks "$tr" "/exi t"; assert_eq prompt "$(rs_exit_acted "$tr" 0)" "a garbled line went out as text blocks: prompt"
    : > "$tr"; t_meta "$tr" "x"; t_result "$tr" "y"; t_exit_rows "$tr"
    assert_eq acted "$(rs_exit_acted "$tr" 0)" "a meta row or a tool result is not a prompt"
    assert_eq quiet "$(rs_exit_acted "$TEST_TMPDIR/none.jsonl" 0)" "no transcript: quiet"
    a_teardown
}
run_test "CFG-1277: rs_exit_acted — prompt (merged/garbled/queued went out) | acted (exit-time rows, no prompt) | quiet" test_exit_acted_judge

test_exit_grace_when_taken() {
    # taken: exit rows after /exit, the pid alive past --max-wait, dead within RS_EXIT_GRACE → the relaunch goes on
    r_setup; local old; old=$(r_old); local out rc t0 took; t0=$SECONDS
    out=$(R_SPAWN=1 R_EXIT_ROWS=1 R_EXIT_DELAY=3 RS_EXIT_GRACE=20 r_run "$old" relaunch --start-wait 10 --max-wait 1 2>&1); rc=$?
    took=$(( SECONDS - t0 )); echo "  measured: relaunch took ${took}s with --max-wait 1, the pid dying 3 s after /exit"
    assert_eq 0 "$rc" "the /exit was taken: waited past --max-wait, the pid died, the relaunch completed: $out"
    assert_contains "$out" "SessionEnd" "the note says why it keeps waiting"
    assert_eq "$old end|$old /exit|$(cat "$R_NEW") startup" "$(paste -sd'|' "$R_TYPED")" "/exit typed ONCE, then startup into the new pid"
    assert_eq 2 "$(grep -c clear "$R_CLEARED")" "two clears — before end and before /exit — and no give-up clear: nothing of ours is in the box"
    r_teardown "$old"
    # taken, by the record alone: no exit rows (another Claude Code), the session record gone while the pid lives
    r_setup; old=$(r_old)
    ( for _ in $(seq 1 100); do grep -q "/exit" "$R_TYPED" 2>/dev/null && break; sleep 0.05; done; rm -f "$CC/sessions/$old.json" ) &
    out=$(R_EXIT_DELAY=3 RS_EXIT_GRACE=20 r_run "$old" end-exit --max-wait 1 2>&1); rc=$?; wait
    assert_eq 0 "$rc" "record gone + no prompt → taken → waited → done: $out"
    assert_eq 2 "$(grep -c clear "$R_CLEARED")" "no give-up clear"
    r_teardown "$old"
}
run_test "CFG-1277: a /exit the session took (exit rows, or its record gone) but a pid alive at --max-wait → waits RS_EXIT_GRACE more, then goes on" test_exit_grace_when_taken

test_exit_no_grace_when_not_taken() {
    # merged: `/exit/exit` went out as a message — fails at --max-wait as before (exit 4, MERGED), nothing launched
    r_setup; local old; old=$(r_old); local out rc t0 took; t0=$SECONDS
    out=$(R_SPAWN=1 R_EXIT_MERGED=1 R_EXIT_DELAY=30 RS_EXIT_GRACE=20 r_run "$old" relaunch --start-wait 10 --max-wait 1 2>&1); rc=$?
    took=$(( SECONDS - t0 )); echo "  measured: gave up after ${took}s (--max-wait 1, grace 20 NOT used)"
    assert_eq 4 "$rc" "exit 4: $out"; assert_contains "$out" "MERGED" "the transcript's merged line is reported"
    (( took < 10 )) || { echo "    waited ${took}s — the grace must not apply to a merged /exit"; return 1; }
    assert_file_not_exists "$R_LOG" "no new terminal"
    r_teardown "$old"
    # nothing in the transcript, the record still there: as today — the line may sit unsent → cleared, exit 4, no grace
    r_setup; old=$(r_old); t0=$SECONDS
    out=$(R_EXIT_DELAY=30 RS_EXIT_GRACE=20 r_run "$old" end-exit --max-wait 1 2>&1); rc=$?; took=$(( SECONDS - t0 ))
    assert_eq 4 "$rc"; assert_contains "$out" "NOT in its transcript" "reported as possibly unsent"
    assert_eq 3 "$(grep -c clear "$R_CLEARED")" "and cleared at the give-up (a third clear after end's and /exit's), as before"
    (( took < 10 )) || { echo "    waited ${took}s — no grace without evidence the /exit was taken"; return 1; }
    r_teardown "$old"
    # a dialog after /exit: fails as before
    r_setup; old=$(r_old)
    out=$(R_EXIT_ROWS=1 R_EXIT_DELAY=30 R_DIALOG_AFTER=/exit RS_EXIT_GRACE=20 RS_DIALOG_WAIT=1 r_run "$old" end-exit --max-wait 1 2>&1); rc=$?
    assert_eq 4 "$rc" "a dialog up after /exit: exit 4, no grace: $out"
    r_teardown "$old"
    # taken, but the pid outlives --max-wait AND the grace: exit 4 naming the whole wait, nothing cleared
    r_setup; old=$(r_old)
    out=$(R_EXIT_ROWS=1 R_EXIT_DELAY=30 RS_EXIT_GRACE=1 r_run "$old" end-exit --max-wait 1 2>&1); rc=$?
    assert_eq 4 "$rc"; assert_contains "$out" "2s after it" "the report names max-wait + grace"
    assert_contains "$out" "nothing cleared" "a taken /exit leaves nothing of ours in the box"
    assert_eq 2 "$(grep -c clear "$R_CLEARED")" "no give-up clear"
    r_teardown "$old"
}
run_test "CFG-1277: no grace for a /exit that went out merged, left no trace, or met a dialog; a taken one past the grace → exit 4 naming the wait" test_exit_no_grace_when_not_taken

# ── a new session stuck at a Claude Code dialog (CFG-1022) ────────────────────
# 2026-11-14 (WSL): `start delta --account max` waited 180 s and exited 4 "no new Claude Code session in ~/delta"
# although claude pid 511128 ran there: it sat at the folder-trust dialog, and Claude Code writes no
# sessions/<pid>.json while a startup dialog is up. start/relaunch now read that claude's screen and name the dialog
# and the pid — typing nothing into it (its selector acts on single keys; Enter on the trust dialog = "No, exit").
# d_* (dialog screens as a script(1) log holds them), R_NOREC / R_SCREEN: lib-remote-session-fixture.sh.

test_screen_dialog_names() {
    a_setup; local f="$TEST_TMPDIR/screen.log" rc
    sd() { ( rs_screen_text() { cat "$f"; }; rs_screen_dialog 4242 ); }
    d_trust > "$f";    assert_eq folder-trust "$(sd)" "the folder-trust dialog, its words joined by cursor moves"
    d_imports > "$f";  assert_eq external-imports "$(sd)" "the CLAUDE.md external-imports dialog"
    d_mcp > "$f";      assert_eq mcp-server "$(sd)" "one new .mcp.json server"
    d_mcp_many > "$f"; assert_eq mcp-server "$(sd)" "several new .mcp.json servers"
    # d_selector draws the first-run theme picker's words — named `theme` by content since CFG-1542 S6 (a list with no content
    # anchor is the bare `selector`, test-rs-screen.sh); the point here is the same: never the named dialog drawn earlier
    d_selector > "$f"; assert_eq theme "$(sd)" "the theme picker's option list, by its content words"
    { d_trust; d_imports; } > "$f"; assert_eq external-imports "$(sd)" "the LAST dialog drawn is the one up (trust was answered)"
    { d_trust; d_filler 120; d_selector; } > "$f"; assert_eq theme "$(sd)" "a hint row drawn long after a named dialog belongs to the later dialog, never to the trust dialog"
    d_prompt > "$f"; sd >/dev/null; rc=$?; assert_eq 1 "$rc" "a prompt is no dialog"
    : > "$f"; sd >/dev/null; rc=$?; assert_eq 1 "$rc" "an empty screen is no dialog"
    # CFG-1023 slice-2 review finding 2: the checklist's guide ("Space to select · Esc to reject all") was not a guide
    # here, so an ANSWERED checklist still read as up until ~3000 characters followed it — on the WSL path (the
    # script(1) log keeps the dialog in its tail) answer-dialog then reported exit 4 although the servers were enabled.
    local fx="$REPO_ROOT/setup/tests/fixtures/cfg1023"
    cat "$fx/04-mcp-many.raw" > "$f"; assert_eq mcp-server "$(sd)" "the real MCP checklist capture (CC 2.1.280) is up"
    { cat "$fx/04-mcp-many.raw"; d_repl; } > "$f"; sd >/dev/null; rc=$?
    assert_eq 1 "$rc" "the real checklist followed by the banner Claude Code draws once it is answered: not up"
    { d_mcp_many; d_repl; } > "$f"; sd >/dev/null; rc=$?
    assert_eq 1 "$rc" "the same for the synthetic checklist"
    # Re-review MINOR 1 (2026-11-28): each untick redraw draws `[ ]`, whose `[` and `]` were foreign to the all-ticked
    # dialog's own words — 9 unticks (18 characters) read the checklist that is still up as gone. Drawn as Claude Code
    # draws a box flip: the item's row rewritten in place (up to it, back down), the rest of the dialog untouched.
    { cat "$fx/04-mcp-many.raw"; local i; for (( i = 0; i < 9; i++ )); do printf '\e[4A\e[3G❯\e[5G[ ]\e[9Gdummy-b\e[K\e[4B\r'; done; } > "$f"
    assert_eq mcp-server "$(sd)" "the checklist after 9 untick redraws is still up"
    # CFG-1292 (measured 2026-12-06 11:0x, pid 1929096): queued-message notices drawn UNDER an open question's guide read
    # as foreign text → "pid shows no question"; the same day at 20:14 (pid 3332114, af --hotswap) a guide line that lost a
    # letter in a partial redraw ("Esc  o cancel") read its own remaining words as foreign → "shows no dialog".
    { d_ask1; d_notice; } > "$f";       assert_eq ask "$(sd)" "notices under the guide: the question is still up"
    { d_ask1; d_notice; d_repl; } > "$f"; sd >/dev/null; rc=$?; assert_eq 1 "$rc" "the banner under the notices: not up"
    cat "$fx/27-ask-tabs-guide-glitch.txt" > "$f"; assert_eq ask "$(sd)" "the real 20:14 screen, its guide line glitched: up"
    cat "$fx/24-ask-notices.txt" > "$f"; assert_eq ask "$(sd)" "the real 11:0x screen with two notices under the guide: up"
    # Review finding 1(c): an AskUserQuestion's guide ends "Esc to cancel" too, so the last NAMED dialog above it — the
    # startup trust dialog, ~3.3k characters back in a real log — was reported as up, and answer-dialog would have
    # pressed keys into the question. The latest guide being "Enter to select" means an AskUserQuestion: `ask`.
    cat "$fx/08-ask-single.raw" > "$f"; assert_eq ask "$(sd)" "the real AskUserQuestion log (trust dialog drawn earlier) is an ask, not folder-trust"
    cat "$fx/09-ask-multi.raw" > "$f";  assert_eq ask "$(sd)" "the real multi-select question too"
    { d_trust; d_ask1; } > "$f";        assert_eq ask "$(sd)" "a one-question AskUserQuestion (no tab row) below the trust dialog"
    { d_ask1; d_trust; } > "$f";        assert_eq folder-trust "$(sd)" "a dialog drawn AFTER a question is the one up"
    { d_ask1; d_repl; } > "$f"; sd >/dev/null; rc=$?; assert_eq 1 "$rc" "an answered question below the banner is not up"
    a_teardown
}
run_test "screen: rs_screen_dialog names folder-trust / external-imports / mcp-server / selector from a raw script(1) log" test_screen_dialog_names

# CFG-1162 (2026-11-30 21:24): `fleet-session send` typed into a headless caller's OPEN AskUserQuestion (up from
# 21:01 to 21:48) and the user's words were lost. rs_dialog_up trusted only the record's status "waiting", which Claude
# Code derives from an internal "blocked" state that did not hold for the whole time the question was up. An
# AskUserQuestion tool_use with no tool_result in the transcript now counts as a dialog, whatever the record says.
# The screen is deliberately NOT read (Fable review 2026-11-30): our own typed text can carry the guide's words.
test_dialog_up_reads_transcript() {
    a_setup; local trx="$TEST_TMPDIR/t.jsonl" f="$TEST_TMPDIR/screen.log" rc
    du() { ( rs_cc_dir_of() { echo "$TEST_TMPDIR"; }; rs_session_field() { echo "$REC"; }
             rs_transcript_of() { [[ -f "$trx" ]] && echo "$trx"; }   # not $tr: rs_dialog_up has a local tr (dynamic scope); rs_screen_text() { cat "$f" 2>/dev/null; }
             rs_dialog_up 4242; rc=$?; echo "rc=$rc ev=$RS_DIALOG_EVIDENCE" ); }
    ask='{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_Q1","name":"AskUserQuestion","input":{}}]}}'
    ans='{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_Q1","content":"answered"}]}}'
    bash_='{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_B1","name":"Bash","input":{}}]}}'
    REC=idle; printf '%s\n' "$ask" > "$trx"
    assert_contains "$(du)" "rc=0 ev=an unanswered AskUserQuestion" "record idle, question asked and not answered: a dialog is up (the CFG-1162 shape)" || return 1
    REC=busy; assert_contains "$(du)" "rc=0" "record busy, question unanswered: still a dialog" || return 1
    REC=idle; printf '%s\n%s\n' "$ask" "$ans" > "$trx"
    assert_contains "$(du)" "rc=1" "the question was answered: no dialog, typing allowed" || return 1
    printf '%s\n' "$bash_" > "$trx"; assert_contains "$(du)" "rc=1" "another tool still running is no dialog" || return 1
    rm -f "$trx"; assert_contains "$(du)" "rc=1" "no transcript (record only): no dialog" || return 1
    printf 'not json\n{broken\n' > "$trx"; assert_contains "$(du)" "rc=1" "an unparsable transcript: no dialog, no error" || return 1
    REC=waiting; rm -f "$trx"; assert_contains "$(du)" "rc=0 ev=record status waiting" "the record's waiting still counts on its own" || return 1
    # Fable review case E: our own text in the input box can read like a question's guide; with no question pending the
    # screen must not block (it is not read at all).
    REC=idle; printf '%s\n%s\n' "$ask" "$ans" > "$trx"; cat "$REPO_ROOT/setup/tests/fixtures/cfg1023/08-ask-single.raw" > "$f"
    assert_contains "$(du)" "rc=1" "a question-looking screen with no question pending in the transcript does not block"
    a_teardown
}
run_test "CFG-1162: an unanswered AskUserQuestion in the transcript blocks typing even when the record says idle or busy" test_dialog_up_reads_transcript

st_dir() {  # r_setup + registry project "delta" at a directory that exists → its path
    local dir="$TEST_TMPDIR/delta"; mkdir -p "$dir/.git"; printf '| delta | P1 | — | `%s` |\n' "$dir" >> "$RS_REGISTRY"; echo "$dir"   # a git checkout (CFG-1699)
}

test_start_new_session_stuck_at_dialog() {
    r_setup; local dir stub="$TEST_TMPDIR/rootstub" scr="$TEST_TMPDIR/screen.log" out rc new; dir=$(st_dir)
    a_root_stub "$stub"; d_trust > "$scr"
    out=$(R_SPAWN=1 R_NOREC=1 R_SCREEN="$scr" RS_WSL=1 RS_INJECT="$stub" RS_START_PID=1 \
          bash "$RS" start delta --account max --then startup --ordered "start delta with startup" --start-wait 1 2>&1); rc=$?
    new=$(cat "$R_NEW" 2>/dev/null)
    assert_eq 4 "$rc" "a terminal was opened but its session never reached the prompt → exit 4: $out"
    assert_contains "$out" "step 'new-session'" "the step is named"
    assert_contains "$out" "folder-trust dialog" "the dialog is named"
    assert_contains "$out" "pid $new " "and the pid"
    assert_contains "$out" "remote-session.sh $new send startup" "and what to run once a human has answered it"
    assert_not_contains "$out" "start it by hand" "a session runs there: never advice to start another"
    assert_file_not_exists "$stub.calls" "NOTHING typed — no clear, no text, no Enter (the WSL path's live canary)"
    assert_success kill -0 "$new"
    r_teardown
}
run_test "start: a new claude that keeps no record and shows the folder-trust dialog → exit 4 naming dialog + pid, nothing typed" test_start_new_session_stuck_at_dialog

test_start_new_session_no_record_no_dialog() {
    r_setup; local dir scr="$TEST_TMPDIR/screen.log" out rc new; dir=$(st_dir); d_prompt > "$scr"
    out=$(R_SPAWN=1 R_NOREC=1 R_SCREEN="$scr" r_run start delta --then "startup, then report" --start-wait 1 2>&1); rc=$?
    new=$(cat "$R_NEW" 2>/dev/null)
    assert_eq 4 "$rc" "no record and no dialog on its screen → the old exit 4"
    assert_contains "$out" "no new Claude Code session in $dir" "the old report stands"
    assert_contains "$out" "$new" "and names the record-less claude running there"
    assert_eq "" "$(cat "$R_TYPED")" "nothing typed"
    r_teardown
}
run_test "start: a record-less claude whose screen shows no dialog → the old 'no new session' report, naming that pid" test_start_new_session_no_record_no_dialog

# CFG-1137 (2026-11-26): a headless caller with no Windows interop (env -i: no WSL_INTEROP, no /mnt/c dirs on PATH)
# got NOTHING back — the opener failed, the script waited out --start-wait, the caller had already given up. The opener is
# now checked before anything is touched, and an opener that could not even run (exit 126/127) ends the start at once.
test_start_opener_unreachable() {
    r_setup; local dir out rc t0; dir=$(st_dir); t0=$SECONDS
    out=$(RS_LAUNCH="$TEST_TMPDIR/no-such-opener" r_run start delta --then startup --start-wait 30 2>&1); rc=$?
    assert_eq 4 "$rc" "an opener that is not there → exit 4: $out"
    assert_contains "$out" "cannot open a window: no-such-opener not reachable" "one speakable line naming the opener"
    (( SECONDS - t0 < 10 )) || { echo "    waited $((SECONDS - t0)) s — must fail at once, not after --start-wait"; return 1; }
    assert_eq "" "$(cat "$R_TYPED")" "nothing typed"
    r_teardown
}
run_test "start: an opener that is not reachable → exit 4 at once with 'cannot open a window: <opener> not reachable' (CFG-1137)" test_start_opener_unreachable

test_start_opener_cannot_run() {
    r_setup; local dir out rc t0 op="$TEST_TMPDIR/broken-opener"; dir=$(st_dir); t0=$SECONDS
    printf '#!/usr/bin/env bash\nexit 127\n' > "$op"; chmod +x "$op"
    out=$(RS_LAUNCH="$op" r_run start delta --then startup --start-wait 30 2>&1); rc=$?
    assert_eq 4 "$rc" "an opener that exits 127 → exit 4: $out"
    assert_contains "$out" "cannot open a window: broken-opener could not run (rc 127)"
    (( SECONDS - t0 < 10 )) || { echo "    waited $((SECONDS - t0)) s — a launcher that could not run must not wait out --start-wait"; return 1; }
    r_teardown
}
run_test "start: an opener that exits 126/127 ends the start at once with exit 4 (CFG-1137)" test_start_opener_cannot_run

test_relaunch_opener_unreachable_touches_nothing() {
    r_setup; local old out rc; old=$(r_old)
    out=$(RS_LAUNCH="$TEST_TMPDIR/no-such-opener" r_run "$old" relaunch --start-wait 10 --max-wait 10 2>&1); rc=$?
    assert_eq 4 "$rc" "relaunch with no reachable opener → exit 4: $out"
    assert_contains "$out" "cannot open a window"
    assert_eq "" "$(cat "$R_TYPED")" "the old session is NOT ended when no new one could be opened"
    assert_success kill -0 "$old"
    r_teardown "$old"
}
run_test "relaunch: an unreachable opener is refused BEFORE the old session is ended (CFG-1137)" test_relaunch_opener_unreachable_touches_nothing

test_wsl_opener_named() {
    local name rc out
    name=$( (source "$RS"; LAUNCH=(env -C /mnt/c wt.exe -w 0 nt --title x); launch_opener) )
    assert_eq "wt.exe" "$name" "the WSL form's opener is wt.exe behind env -C /mnt/c"
    out=$( (source "$RS"; LAUNCH=(env -C /mnt/c no-such-wt.exe -w 0); launch_reachable; echo "rc=$? $RS_REASON") )
    assert_contains "$out" "rc=1 cannot open a window: no-such-wt.exe not reachable" "a missing .exe is named"
    assert_contains "$out" "Windows" "and the likely cause (no Windows interop / dirs on PATH) is said"
}
run_test "launch_opener finds wt.exe past env -C; launch_reachable names a missing .exe and the interop cause (CFG-1137)" test_wsl_opener_named

test_relaunch_new_session_stuck_at_dialog() {
    r_setup; local old scr="$TEST_TMPDIR/screen.log" out rc new; old=$(r_old); d_imports > "$scr"
    out=$(R_SPAWN=1 R_NOREC=1 R_SCREEN="$scr" r_run "$old" relaunch --account max --start-wait 1 --max-wait 5 2>&1); rc=$?
    new=$(cat "$R_NEW" 2>/dev/null)
    assert_eq 4 "$rc" "relaunch: the new session sits at a dialog → exit 4: $out"
    assert_contains "$out" "external-imports dialog" "the dialog is named"
    assert_contains "$out" "remote-session.sh $new send startup" "pid + the line to send once it is answered"
    assert_eq "$old end|$old /exit" "$(paste -sd'|' "$R_TYPED")" "end + /exit into the OLD pid — nothing into the new one"
    assert_file_not_exists "$R_SUBMITTED" "startup never submitted"
    assert_file_not_contains "$R_CLEARED" "$new clear" "not even its input line cleared"
    assert_success kill -0 "$new"
    r_teardown "$old"
}
run_test "relaunch: the new session stuck at the external-imports dialog → exit 4 naming it, nothing typed into it" test_relaunch_new_session_stuck_at_dialog

test_start_refuses_beside_stuck_session() {
    r_setup; local dir scr="$TEST_TMPDIR/screen.log" out rc stuck new; dir=$(st_dir); d_mcp > "$scr"
    R_SPAWN=1 R_NOREC=1 R_SCREEN="$scr" R_PTS=/dev/pts/42 "$RS_LAUNCH" "$dir" earlier; stuck=$(cat "$R_NEW"); rm -f "$R_LOG"
    out=$(R_SPAWN=1 r_run start delta --then startup --start-wait 5 2>&1); rc=$?
    assert_eq 3 "$rc" "a claude already sits at a dialog in that dir → refused before launching (exit 3): $out"
    assert_contains "$out" "MCP-server approval dialog" "names the dialog"
    assert_contains "$out" "remote-session.sh $stuck send startup (care shift or the user's explicit order only)" "and the pid, with what to run once answered — scoped (CFG-1028)"
    assert_contains "$out" "--allow-second" "and how to open another anyway"
    assert_file_not_exists "$R_LOG" "no second terminal stacked on the stuck one"
    out=$(R_SPAWN=1 r_run start delta --then startup --allow-second --start-wait 5 2>&1); rc=$?; new=$(cat "$R_NEW")
    assert_eq 0 "$rc" "--allow-second opens another: $out"
    assert_eq "$new startup" "$(cat "$R_SUBMITTED")" "startup goes to the NEW pid, never the stuck one"
    r_teardown "$stuck"
}
run_test "start: refuses (exit 3) while a record-less claude sits at a dialog in that dir, unless --allow-second" test_start_refuses_beside_stuck_session

# ── start --headless (CFG-1151): no window — af in a detached tmux session fleet-<project> ───────────────────────
# A Windows Terminal tab always takes the foreground (a game dropped out of exclusive fullscreen when a voice assistant started a
# session in game). RS_LAUNCH still plays the opener here (the tmux form itself: test-remote-session-launch.sh);
# these cover the flag, the refusal when fleet-<project> already exists, and the attach hint. tmux runs on a PRIVATE
# server (TMUX_TMPDIR in the test dir) — the user's own sessions are never touched.
rs_priv_tmux() { mkdir -p "$TEST_TMPDIR/tmux"; env -u TMUX TMUX_TMPDIR="$TEST_TMPDIR/tmux" tmux "$@"; }

test_start_headless_names_attach() {
    r_setup; local dir out rc; dir=$(st_dir); mkdir -p "$TEST_TMPDIR/tmux"
    out=$(TMUX_TMPDIR="$TEST_TMPDIR/tmux" R_SPAWN=1 r_run start delta --headless --start-wait 10 2>&1); rc=$?
    local new; new=$(cat "$R_NEW" 2>/dev/null)
    assert_eq 0 "$rc" "a headless start completes: $out" || { r_teardown "$new"; return 1; }
    assert_contains "$out" "tmux attach -t=fleet-delta" "the success line says how to see the session" || { r_teardown "$new"; return 1; }
    assert_contains "$out" "headless" "and that it was started without a window"
    r_teardown "$new"
}
run_test "start --headless: the success line names 'tmux attach -t=fleet-<project>'" test_start_headless_names_attach

test_start_headless_refuses_taken() {
    r_setup; local dir out rc; dir=$(st_dir)
    rs_priv_tmux new-session -d -s fleet-delta sleep 60
    out=$(TMUX_TMPDIR="$TEST_TMPDIR/tmux" R_SPAWN=1 r_run start delta --headless --start-wait 5 2>&1); rc=$?
    rs_priv_tmux kill-server 2>/dev/null
    assert_eq 3 "$rc" "a tmux session fleet-delta already exists → refused before launching (exit 3): $out" || { r_teardown; return 1; }
    assert_contains "$out" "tmux attach -t=fleet-delta" "naming how to look at the one that is there" || { r_teardown; return 1; }
    assert_file_not_exists "$R_LOG" "nothing launched"
    r_teardown
}
run_test "start --headless: refused (exit 3) while tmux session fleet-<project> exists" test_start_headless_refuses_taken

test_start_headless_dry_run() {
    r_setup; local dir out rc; dir=$(st_dir); unset RS_LAUNCH
    out=$(RS_WSL=1 r_run start delta --headless --dry-run 2>&1); rc=$?
    assert_eq 0 "$rc" "dry run: $out" || { r_teardown; return 1; }
    assert_contains "$out" "tmux session fleet-delta" "the plan names the tmux session, not a terminal window" || { r_teardown; return 1; }
    assert_not_contains "$out" "wt.exe" "no Windows Terminal in a headless plan"
    r_teardown
}
run_test "start --headless --dry-run: the plan names the tmux session fleet-<project>, no window" test_start_headless_dry_run

test_start_headless_stall_names_attach() {
    # Fable pass 3, M5: a headless af that never brings up a claude (it waits at one of af's own prompts) is invisible;
    # "start it by hand" was wrong advice — the session exists, in tmux. The report must say where to look.
    r_setup; local dir out rc; dir=$(st_dir); mkdir -p "$TEST_TMPDIR/tmux"
    local op="$TEST_TMPDIR/silent-opener"; printf '#!/usr/bin/env bash\nexit 0\n' > "$op"; chmod +x "$op"
    out=$(TMUX_TMPDIR="$TEST_TMPDIR/tmux" RS_LAUNCH="$op" r_run start delta --headless --start-wait 1 2>&1); rc=$?
    assert_eq 4 "$rc" "no new claude → exit 4: $out" || { r_teardown; return 1; }
    assert_contains "$out" "tmux attach -t=fleet-delta" "the report says where the headless session is" || { r_teardown; return 1; }
    assert_not_contains "$out" "start it by hand" "and does not send the caller to start a second one"
    r_teardown
}
run_test "start --headless that never shows a claude → exit 4 naming 'tmux attach -t=fleet-<project>' (M5)" test_start_headless_stall_names_attach

test_relaunch_headless_dry_run() {
    # Fable pass 3, M3: relaunching a headless session must not open a window
    r_setup; local old; old=$(r_old)
    local stub="$TEST_TMPDIR/rootstub"; a_root_stub "$stub"
    local out rc; out=$(RS_WSL=1 RS_INJECT="$stub" RS_START_PID=1 bash "$RS" "$old" relaunch --headless --dry-run --ordered "test: the user's order" 2>&1); rc=$?
    assert_eq 0 "$rc" "relaunch --headless is accepted: $out" || { r_teardown "$old"; return 1; }
    assert_contains "$out" "tmux session fleet-demo-app" "the plan names the tmux session, not a terminal window" || { r_teardown "$old"; return 1; }
    assert_file_not_exists "$R_LOG" "dry-run launched nothing"
    r_teardown "$old"
}
run_test "relaunch --headless --dry-run: the plan names tmux session fleet-<project> (M3)" test_relaunch_headless_dry_run

test_relaunch_keeps_headless() {
    # a session that runs in its project's headless tmux session is relaunched headless without being told (M3)
    local tm="$TEST_TMPDIR/tmux-stub"; printf '#!/usr/bin/env bash\necho "$RS_STUB_SESSION"\n' > "$tm"; chmod +x "$tm"
    local yes no other
    yes=$(RS_TMUX="$tm" RS_STUB_SESSION=fleet-demo-app bash -c 'source "$1"; rs_tmux_pane() { echo %5; }; rs_in_headless 4242 demo-app && echo y || echo n' _ "$RS")
    other=$(RS_TMUX="$tm" RS_STUB_SESSION=work bash -c 'source "$1"; rs_tmux_pane() { echo %5; }; rs_in_headless 4242 demo-app && echo y || echo n' _ "$RS")
    no=$(RS_TMUX="$tm" RS_STUB_SESSION=fleet-demo-app bash -c 'source "$1"; rs_tmux_pane() { return 1; }; rs_in_headless 4242 demo-app && echo y || echo n' _ "$RS")
    assert_eq "y|n|n" "$yes|$other|$no" "headless only when its pane is in tmux session fleet-<project> (not the user's own tmux, not a window)"
}
run_test "relaunch stays headless when the old session runs in tmux session fleet-<project> (M3)" test_relaunch_keeps_headless

# F4: a dialog drawn early is reported once it has stood RS_DIALOG_GRACE seconds (default 10), not after the whole
# --start-wait (180 s by default) — and a dialog a human answers within the grace does not abort the start.
test_start_dialog_reported_early() {
    r_setup; local dir scr="$TEST_TMPDIR/screen.log" out rc t0 took; dir=$(st_dir); d_trust > "$scr"
    t0=$SECONDS
    out=$(RS_DIALOG_GRACE=1 R_SPAWN=1 R_NOREC=1 R_SCREEN="$scr" r_run start delta --start-wait 60 2>&1); rc=$?
    took=$(( SECONDS - t0 )); echo "  measured: reported after ${took}s of a 60s --start-wait (grace 1s)"
    assert_eq 4 "$rc" "exit 4 at step new-session: $out"
    assert_contains "$out" "folder-trust dialog" "the dialog is named"
    (( took < 20 )) || { echo "    reported after ${took}s — not early"; return 1; }
    assert_eq "" "$(cat "$R_TYPED")" "nothing typed"
    r_teardown
}
run_test "start: a dialog that stands RS_DIALOG_GRACE seconds is reported long before --start-wait (F4)" test_start_dialog_reported_early

test_start_dialog_answered_within_grace() {
    r_setup; local dir scr="$TEST_TMPDIR/screen.log" out rc new; dir=$(st_dir); d_trust > "$scr"
    ( for _ in $(seq 1 100); do [ -s "$R_NEW" ] && break; sleep 0.05; done; sleep 1   # a human answers after ~1 s
      p=$(cat "$R_NEW"); printf '{"pid":%s,"sessionId":"sid-new","status":"idle"}\n' "$p" > "$R_PROFILE/sessions/$p.json" ) & local bg=$!
    out=$(RS_DIALOG_GRACE=6 R_SPAWN=1 R_NOREC=1 R_SCREEN="$scr" r_run start delta --then startup --start-wait 30 2>&1); rc=$?; wait "$bg"
    new=$(cat "$R_NEW")
    assert_eq 0 "$rc" "answered within the grace → the start completes: $out"
    assert_eq "$new startup" "$(cat "$R_SUBMITTED")" "startup submitted once the prompt was up"
    r_teardown
}
run_test "start: a dialog answered within the grace does not abort the start (F4)" test_start_dialog_answered_within_grace

# F7: a claude whose ancestor is another claude (a hook's or a tool's `claude -p`) is that session's child, never a
# new session stuck at a dialog — even though it keeps no record and its terminal shows one.
test_stuck_claude_ignores_claude_children() {
    a_setup; local dir="$TEST_TMPDIR/delta" log="$TEST_TMPDIR/screen.log" s parent child lone; mkdir -p "$dir"; d_trust > "$log"
    s=$(a_spawn script /dev/pts/40 "$dir" script); printf 'script\0-q\0-f\0-c\0af\0%s\0' "$log" > "$PROC/$s/cmdline"
    _claude_in() {  # $1 ppid → a claude in $dir under it (argv0 + PWD), its record removed
        local p; p=$(a_spawn claude /dev/pts/40 "$dir" claude "$1")
        printf '%s\0-p\0x\0' "$BIN/claude" > "$PROC/$p/cmdline"; printf 'PWD=%s\0' "$dir" > "$PROC/$p/environ"
        rm -f "$CC/sessions/$p.json"; echo "$p"
    }
    parent=$(_claude_in "$s"); printf '{"pid":%s,"sessionId":"sid-p","status":"waiting"}\n' "$parent" > "$CC/sessions/$parent.json"
    child=$(_claude_in "$parent")
    rs_stuck_claude "$dir" " "; local rc=$?
    assert_eq 1 "$rc" "only a claude-child is record-less there → nothing stuck (got pid ${RS_STUCK_PID:-none})"
    assert_not_contains "$RS_NORECORD" " $child " "the child is not even listed as a record-less session"
    lone=$(_claude_in "$s")   # control: a record-less claude with no claude above it
    rs_stuck_claude "$dir" " "; rc=$?
    assert_eq 0 "$rc" "the control is found"; assert_eq "$lone" "$RS_STUCK_PID" "and it is the lone one, not the child"
    a_teardown
}
run_test "stuck claude: a claude with a claude ancestor (a hook's claude -p) is never taken for a new stuck session (F7)" test_stuck_claude_ignores_claude_children

# ── Layer B: real ptys + root injector ────────────────────────────────────────
# HAVE_ROOT / ROOT_INJECT / b_spawn / b_teardown: lib-remote-session-fixture.sh.
if (( HAVE_ROOT )); then

test_real_exit_targets_one_only() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA tty1=$B_TTY recv1=$B_RECV
    b_spawn two "$cc"; local two=$B_CLA recv2=$B_RECV
    assert_neq "" "$one" "fake #1 launched under script on its own pty"
    assert_neq "" "$two" "fake #2 launched"
    assert_neq "$tty1" "$B_TTY" "the two fakes have different ptys"
    env RS_PROC=/proc RS_WSL=1 RS_CC_DIR="$cc" RS_QDBUS=/bin/true RS_POLL=0.3 RS_INJECT="$ROOT_INJECT" RS_START_PID=1 \
        bash "$RS" "$one" exit --max-wait 20 --ordered "test: the user's order" >/dev/null 2>&1
    local i; for i in $(seq 1 40); do kill -0 "$one" 2>/dev/null || break; sleep 0.2; done
    assert_failure kill -0 "$one"   # fake #1 received /exit and exited
    assert_file_contains "$recv1" "/exit" "fake #1 recorded the /exit it was typed"
    assert_success kill -0 "$two"   # fake #2 is untouched and still alive
    assert_file_not_contains "$recv2" "/exit" "fake #2 received nothing"
    b_teardown
}
run_test "real pty: exit types /exit into only the target session" test_real_exit_targets_one_only

test_real_shared_tty_refused() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA tty1=$B_TTY recv1=$B_RECV
    # a stranger reading the same pts (not a descendant of the target)
    setsid sh -c 'exec sleep 300' <"$tty1" >/dev/null 2>&1 & local sp=$!; BPIDS+=("$sp")
    sleep 0.3
    local out rc
    out=$(env RS_PROC=/proc RS_WSL=1 RS_CC_DIR="$cc" RS_QDBUS=/bin/true RS_POLL=0.3 RS_INJECT="$ROOT_INJECT" RS_START_PID=1 \
        bash "$RS" "$one" exit --max-wait 5 --ordered "test: the user's order" 2>&1); rc=$?
    assert_eq 3 "$rc" "a shared tty is refused (exit 3)"
    assert_contains "$out" "shares its tty" "refusal names the tty sharer"
    assert_file_not_contains "$recv1" "/exit" "nothing was typed into the shared-tty session"
    assert_success kill -0 "$one"   # the target was left alive
    b_teardown
}
run_test "real pty: refuse when a stranger shares the target tty" test_real_shared_tty_refused

test_real_injector_verify_refuses_mismatch() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA tty1=$B_TTY recv1=$B_RECV
    local rc
    $ROOT_INJECT "$INJ" --expect-pid 999999 "$tty1" "/exit" >/dev/null 2>&1; rc=$?
    assert_eq 3 "$rc" "injector refuses when --expect-pid does not own the tty (exit 3)"
    assert_file_not_contains "$recv1" "/exit" "a refused verify injected nothing"
    # and the matching pid injects for real
    $ROOT_INJECT "$INJ" --expect-pid "$one" "$tty1" "/exit" >/dev/null 2>&1; rc=$?
    assert_eq 0 "$rc" "injector types when the pid owns the tty (exit 0)"
    local i; for i in $(seq 1 30); do kill -0 "$one" 2>/dev/null || break; sleep 0.2; done
    assert_file_contains "$recv1" "/exit" "the verified injection reached the session"
    b_teardown
}
run_test "real pty: injector --expect-pid closes the pid-reuse race" test_real_injector_verify_refuses_mismatch

test_real_end_exit_flow() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA recv1=$B_RECV
    env RS_PROC=/proc RS_WSL=1 RS_CC_DIR="$cc" RS_QDBUS=/bin/true RS_POLL=0.3 RS_INJECT="$ROOT_INJECT" RS_START_PID=1 \
        bash "$RS" "$one" end-exit --end-wait 20 --max-wait 20 --ordered "test: the user's order" >/dev/null 2>&1
    local i; for i in $(seq 1 40); do kill -0 "$one" 2>/dev/null || break; sleep 0.2; done
    assert_failure kill -0 "$one"   # end-exit ended with the session gone
    local seq; seq=$(grep -E '^(end|/exit)$' "$recv1" | paste -sd'|')
    assert_eq "end|/exit" "$seq" "end was typed, THEN /exit after 'Shutdown complete'"
    b_teardown
}
run_test "real pty: end-exit types end, waits for shutdown, then /exit" test_real_end_exit_flow

# CFG-1277 on real ptys: the driver's end-exit against a fake whose exit takes FAKE_EXIT_DELAY s (its SessionEnd), the
# REAL Stop hook run on the completion (as Claude Code fires it at turn end) with this tree's watcher and judge, the
# fake's input reaching it through the root injector. One /exit must reach the fake; the driver's --max-wait (2 s) is
# shorter than the fake's exit, so the driver also has to recognise the taken /exit and wait on.
test_real_end_exit_one_exit_slow_session() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    export FAKE_EXIT_DELAY=5; b_spawn one "$cc"; unset FAKE_EXIT_DELAY; local one=$B_CLA recv1=$B_RECV
    export SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/sf-state" SHUTDOWN_FOLLOW_LOG="$TEST_TMPDIR/sf.log" SHUTDOWN_FOLLOW_PID="$one"
    export SHUTDOWN_FOLLOW_SCRIPT="$REPO_ROOT/setup/scripts/shutdown-follow.sh" SHUTDOWN_FOLLOW_LIB="$REPO_ROOT/setup/scripts/remote-session-follow-lib.sh"
    export SHUTDOWN_FOLLOW_WAIT=30 SHUTDOWN_FOLLOW_EXIT_WAIT=20 "${B_RS_ENV[@]}" RS_CC_DIR="$cc" RS_EXIT_GRACE=20
    mkdir -p "$SHUTDOWN_FOLLOW_DIR" "$HOME/.local/bin"; printf '#!/usr/bin/env bash\nexit 0\n' > "$HOME/.local/bin/afd"; chmod +x "$HOME/.local/bin/afd"
    bash "$RS" "$one" end-exit --end-wait 20 --max-wait 2 --ordered "test: the user's order" >"$TEST_TMPDIR/drv.out" 2>&1 & local drv=$!
    local tr="$cc/projects/-fake/sid-init.jsonl" i
    for i in $(seq 1 200); do grep -q turn_duration "$tr" 2>/dev/null && break; sleep 0.1; done
    assert_file_contains "$recv1" "end" "the driver typed end and the fake completed its shutdown (transcript: $(wc -c < "$tr") bytes)"
    python3 -c 'import json,sys
print(json.dumps({"hook_event_name": "Stop", "session_id": "sid-init", "transcript_path": sys.argv[1], "cwd": "/x", "stop_hook_active": False,
                  "last_assistant_message": "Shutdown complete. Next: /exit"}))' "$tr" | bash "$REPO_ROOT/global/hooks/shutdown-follow-stop.sh" 2>>"$TEST_TMPDIR/hook.err"
    local rc; wait "$drv"; rc=$?
    sleep 1
    assert_eq 0 "$rc" "end-exit completed although the fake outlived --max-wait 2 (its exit took 5 s): $(cat "$TEST_TMPDIR/drv.out")"
    assert_eq 1 "$(grep -cx '/exit' "$recv1")" "the fake received /exit exactly once (recv: $(paste -sd'|' "$recv1"); log: $(grep -v tty-inject "$SHUTDOWN_FOLLOW_LOG" 2>/dev/null | paste -sd'|'))"
    assert_failure kill -0 "$one"
    rm -f "$SHUTDOWN_FOLLOW_DIR"/* 2>/dev/null
    unset SHUTDOWN_FOLLOW_DIR SHUTDOWN_FOLLOW_LOG SHUTDOWN_FOLLOW_PID SHUTDOWN_FOLLOW_SCRIPT SHUTDOWN_FOLLOW_LIB SHUTDOWN_FOLLOW_WAIT SHUTDOWN_FOLLOW_EXIT_WAIT
    unset RS_PROC RS_WSL RS_QDBUS RS_TMUX RS_POLL RS_INJECT RS_START_PID RS_SUBMIT_WAIT RS_CC_DIR RS_EXIT_GRACE
    b_teardown
}
run_test "real pty (CFG-1277): end-exit + the Stop hook on the completion → one /exit; a slow exit past --max-wait still completes" test_real_end_exit_one_exit_slow_session

test_real_cls_restart_flow() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA recv1=$B_RECV
    env RS_PROC=/proc RS_WSL=1 RS_CC_DIR="$cc" RS_QDBUS=/bin/true RS_POLL=0.3 RS_INJECT="$ROOT_INJECT" RS_START_PID=1 \
        bash "$RS" "$one" cls-restart --end-wait 20 --ordered "test: the user's order" >/dev/null 2>&1
    sleep 0.5
    local seq; seq=$(grep -E '^(cls|/clear|startup)$' "$recv1" | paste -sd'|')
    assert_eq "cls|/clear|startup" "$seq" "cls -> (shutdown) -> /clear -> (reset) -> startup, in order"
    assert_success kill -0 "$one"   # cls-restart leaves the SAME pid alive (restarted, not exited)
    assert_file_not_contains "$recv1" "/exit" "cls-restart never types /exit"
    b_teardown
}
run_test "real pty: cls-restart runs cls, /clear, startup; pid survives" test_real_cls_restart_flow

test_real_timeout_never_exits() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA recv1=$B_RECV
    touch "$recv1.ignore"   # fake will NOT print "Shutdown complete"
    local rc
    env RS_PROC=/proc RS_WSL=1 RS_CC_DIR="$cc" RS_QDBUS=/bin/true RS_POLL=0.3 RS_INJECT="$ROOT_INJECT" RS_START_PID=1 \
        bash "$RS" "$one" end-exit --end-wait 2 --max-wait 2 --ordered "test: the user's order" >/dev/null 2>&1; rc=$?
    assert_eq 4 "$rc" "no 'Shutdown complete' within --end-wait -> abort (exit 4)"
    assert_file_contains "$recv1" "end" "end was typed"
    assert_file_not_contains "$recv1" "/exit" "a session that never confirmed shutdown is NEVER /exit-ed"
    assert_success kill -0 "$one"   # the session is left alive on a timeout
    b_teardown
}
run_test "real pty: shutdown timeout aborts before /exit" test_real_timeout_never_exits

test_remote_exit_alias() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA recv1=$B_RECV
    env RS_PROC=/proc RS_WSL=1 RS_CC_DIR="$cc" RS_QDBUS=/bin/true RS_POLL=0.3 RS_INJECT="$ROOT_INJECT" RS_START_PID=1 \
        bash "$EXIT_SH" "$one" --max-wait 20 --ordered "test: the user's order" >/dev/null 2>&1
    local i; for i in $(seq 1 40); do kill -0 "$one" 2>/dev/null || break; sleep 0.2; done
    assert_failure kill -0 "$one"   # remote-exit.sh alias exits the session
    assert_file_contains "$recv1" "/exit" "the alias typed /exit"
    b_teardown
}
run_test "real pty: remote-exit.sh is a working alias for 'exit'" test_remote_exit_alias

else
    skip_test "real pty: exit targets one session only"  "$ROOT_WHY"
    skip_test "real pty: refuse shared tty"              "$ROOT_WHY"
    skip_test "real pty: injector --expect-pid race"     "$ROOT_WHY"
    skip_test "real pty: end-exit flow"                  "$ROOT_WHY"
    skip_test "real pty: end-exit + Stop hook, one /exit (CFG-1277)" "$ROOT_WHY"
    skip_test "real pty: cls-restart flow"               "$ROOT_WHY"
    skip_test "real pty: shutdown timeout"               "$ROOT_WHY"
    skip_test "real pty: remote-exit.sh alias"           "$ROOT_WHY"
fi

# ── Layer C: VM / privileged root Podman container (opt-in via RS_E2E=1) ───────
# The targeting test runs inside a container booted as container-root, where the injector
# holds CAP_SYS_ADMIN and TIOCSTI is permitted. Skipped (with the exact reason) when root
# podman is unavailable; never installs anything.
podman_root() { env -C /mnt/c wsl.exe -u root -e podman "$@" 2>&1 | tr -d '\r'; }
test_container_targeting() {
    if [[ "${RS_E2E:-0}" != 1 ]]; then skip_test "container: inject targets one fake session" "set RS_E2E=1 to run (multi-minute image build)"; return; fi
    if ! env -C /mnt/c wsl.exe -u root -e podman info >/dev/null 2>&1; then
        skip_test "container: inject targets one fake session" "root podman unavailable"; return; fi
    local img=localhost/rs-e2e:latest
    if ! podman_root image exists "$img" >/dev/null 2>&1; then
        # A file, not stdin: the Containerfile did not survive the pipe through wsl.exe (measured 2026-11-11).
        local ctx; ctx=$(mktemp -d "${TEST_TMPDIR:-/tmp}/rs-ctx.XXXXXX")
        printf 'FROM docker.io/library/fedora:42\nRUN dnf -y install util-linux util-linux-script procps-ng python3 bash && dnf clean all\nCMD ["/bin/sleep","600"]\n' > "$ctx/Containerfile"
        env -C /mnt/c wsl.exe -u root -e podman build --network host -q -t "$img" -f "$ctx/Containerfile" "$ctx" >/dev/null 2>&1 \
            || { skip_test "container: inject targets one fake session" "image build failed (no network?)"; return; }
    fi
    # --network host: root podman on WSL lacks the netavark backend (measured 2026-11-11), and the
    # scenario needs no network of its own.
    local name="rs-e2e-$$"
    podman_root run -d --network host --name "$name" --privileged -v "$REPO_ROOT/setup/scripts:/rs:ro,Z" "$img" >/dev/null 2>&1
    # run the two-fake scenario inside the container, injector as container root
    local out
    out=$(env -C /mnt/c wsl.exe -u root -e podman exec "$name" bash -c '
      set -u; d=/tmp/t; rm -rf $d; mkdir -p $d; cp /bin/bash $d/claude
      cat > $d/f.sh <<EOF
out=\$1; : > \$out.ready
while IFS= read -r l; do printf "%s\n" "\$l" >> \$out; [[ \$l == /exit ]] && exit 0; done
EOF
      spawn() { mkfifo $d/$1.fifo; setsid bash -c "exec script -q -f -e -c \"$d/claude $d/f.sh $d/$1.recv\" $d/$1.log" <>$d/$1.fifo >/dev/null 2>&1 & for i in $(seq 1 50); do [[ -f $d/$1.recv.ready ]] && break; sleep 0.1; done; }
      findpid() { for p in /proc/[0-9]*; do pp=${p#/proc/}; [[ "$(basename "$(readlink $p/exe 2>/dev/null)" 2>/dev/null)" == claude ]] && grep -qa "$d/$1.recv" $p/cmdline 2>/dev/null && { echo $pp; return; }; done; }
      spawn one; spawn two
      o=$(findpid one); t=$(findpid two)
      tty1=$(readlink /proc/$o/fd/0)
      python3 /rs/tty-inject.py --expect-pid $o $tty1 /exit >/dev/null 2>&1
      for i in $(seq 1 30); do kill -0 $o 2>/dev/null || break; sleep 0.1; done
      echo "one_alive=$(kill -0 $o 2>/dev/null && echo Y || echo N) two_alive=$(kill -0 $t 2>/dev/null && echo Y || echo N) one_got=$(cat $d/one.recv 2>/dev/null | grep -c /exit) two_got=$(cat $d/two.recv 2>/dev/null | grep -c /exit) two_recv_file=$([[ -e $d/two.recv ]] && echo present || echo absent)"
    ' 2>&1 | tr -d "\r")
    podman_root rm -f "$name" >/dev/null 2>&1
    assert_contains "$out" "one_alive=N" "container: the targeted fake exited"
    assert_contains "$out" "two_alive=Y" "container: the other fake survived"
    assert_contains "$out" "one_got=1" "container: target received /exit"
    assert_contains "$out" "two_got=0" "container: non-target received nothing"
}
run_test "container: inject targets exactly one fake session" test_container_targeting

# ── CFG-1174 D17: native Windows is unmeasured — the driver refuses before resolving or typing anything ──────────
test_native_windows_refused() {
    a_setup
    local p out rc; p=$(a_spawn claude /dev/pts/40 /home/user/alpha claude)
    out=$(PLATFORM=windows RS_START_PID=1 bash "$RS" "$p" exit --dry-run --ordered "test: the user's order" 2>&1); rc=$?
    assert_eq 2 "$rc" "exit 2"; assert_contains "$out" "Linux/WSL only" "names the scope"
    assert_not_contains "$out" "DRY-RUN" "nothing resolved or planned"
    out=$(PLATFORM=windows bash "$EXIT_SH" "$p" --dry-run --ordered "test: the user's order" 2>&1); rc=$?
    assert_eq 2 "$rc" "remote-exit.sh reaches the same guard"
    a_teardown
}
run_test "native Windows (PLATFORM=windows) → exit 2 'Linux/WSL only' before anything is resolved" test_native_windows_refused

suite_summary
