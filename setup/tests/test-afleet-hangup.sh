#!/usr/bin/env bash
# Tests for setup/scripts/afleet-hangup.sh — a closed terminal ends the af session, as it ends plain Claude Code
# (CFG-1150 part A, MG Q-1150-HUP "End with terminal").
#
# af runs Claude Code under script(1); util-linux script survives its terminal's hangup and never passes it on, so
# the session lived on invisibly (VS Code trash icon, 2026-11-29). afleet_hangup_watch runs beside script: when af's
# terminal goes, it hangs up script's own terminal session — what the closed terminal would have done to a plain
# Claude Code. It never fires for a terminal that is still there, nor when af started without one, and it never
# kills Claude Code's shutdown hooks (Fable pass 2, docs/research/cfg1150-fable-review-2026-11-29.md).
# Real processes in a real pty (python3), killed by pid; fake CC = "fakecc-1150 …" (exec -a … ).
source "$(dirname "$0")/test-helpers.sh"

LIB="$REPO_ROOT/setup/scripts/afleet-hangup.sh"
NAME="fakecc-1150"

suite_header "afleet-hangup.sh (a closed terminal ends the af session, CFG-1150)"

# harness <close|keep|interactive> — af's shape in a fresh pty: bash starts the watcher in the background, then runs
# script(1) with the fake CC (HARNESS_INNER, default `exec -a fakecc-1150 sleep 300`) in the foreground. close = the
# terminal is closed after 1 s; keep = it stays open; interactive = an interactive shell with job control runs that
# af line as a foreground job (the shape of every console launch), then the terminal is closed.
# Prints "<af bash pid> <script pid> <cc pid> <watcher pid>" once all are up (before any close).
harness() {
    cat > "$TEST_TMPDIR/h.py" <<'PY'
import os, pty, shlex, sys, time
mode, lib, name, out = sys.argv[1:5]
inner = os.environ.get("HARNESS_INNER") or f"exec -a {name} sleep 300"
afline = (f'source "{lib}"; afleet_hangup_watch $$ & echo "W $!" > "{out}.w"; '
          f'script -q -f -e -c {shlex.quote(inner)} /dev/null; echo "AF_AFTER_SCRIPT $?" > "{out}.after"')
pid, fd = pty.fork()
if pid == 0:
    os.environ["SHELL"] = "/bin/bash"; os.environ.setdefault("AFLEET_HANGUP_POLL", "0.2")
    if mode == "interactive":
        os.environ["PS1"] = "$ "
        os.execvp("bash", ["bash", "--norc", "--noprofile", "-i"])
    os.execvp("bash", ["bash", "-c", afline])
if mode == "interactive":
    time.sleep(0.5)
    os.write(fd, ("bash -c " + shlex.quote(afline) + "\n").encode())
def kids(p):
    try:
        return open(f"/proc/{p}/task/{p}/children").read().split()
    except OSError:
        return []
def desc(p):
    seen, todo = [], [p]
    while todo:
        q = todo.pop(); seen.append(q); todo += kids(q)
    return seen
def comm(p):
    try:
        return open(f"/proc/{p}/comm").read().strip()
    except OSError:
        return ""
a = s = c = ""
for _ in range(150):
    for q in desc(str(pid)):
        if comm(q) == "script":
            s = q
    if s:
        try:
            a = open(f"/proc/{s}/stat").read().rsplit(") ", 1)[1].split()[1]
        except (OSError, IndexError):
            a = ""
        for k in kids(s):
            try:
                if open(f"/proc/{k}/cmdline").read().startswith(name):
                    c = k
            except OSError:
                pass
    if s and c and os.path.exists(out + ".w"):
        break
    time.sleep(0.05)
w = open(out + ".w").read().split()[1] if os.path.exists(out + ".w") else ""
with open(out, "w") as f:
    f.write(f"{a} {s} {c} {w}\n")
if mode in ("close", "interactive"):
    time.sleep(1); os.close(fd); time.sleep(0.3); sys.exit(0)
deadline = time.time() + 120
while time.time() < deadline and os.waitpid(pid, os.WNOHANG) == (0, 0):
    time.sleep(0.2)
PY
    local out="$TEST_TMPDIR/h.out"
    if [[ "$1" != keep ]]; then python3 "$TEST_TMPDIR/h.py" "$1" "$LIB" "$NAME" "$out" >/dev/null 2>&1
    else python3 "$TEST_TMPDIR/h.py" keep "$LIB" "$NAME" "$out" >/dev/null 2>&1 & echo "$!" > "$TEST_TMPDIR/holder"
         local i; for i in $(seq 1 60); do [[ -s "$out" ]] && break; sleep 0.1; done; fi
    cat "$out"
}
# alive <pid> — a zombie (finished, not yet reaped by a parent that exec'd away) counts as gone
alive() {
    local st; st=$({ read -r l < "/proc/$1/stat"; l="${l##*) }"; printf '%s' "${l%% *}"; } 2>/dev/null)
    [[ -n "$st" && "$st" != Z ]] && echo alive || echo gone
}
wait_gone() { local i; for i in $(seq 1 40); do [[ "$(alive "$1")" == gone ]] && return 0; sleep 0.1; done; return 1; }
# reap <pid>… — kill what the harness started, only while it is still the harness's (pids get reused)
reap() {
    local p; for p in "$@" $(cat "$TEST_TMPDIR/holder" 2>/dev/null); do
        [[ "$p" =~ ^[0-9]+$ ]] || continue
        { tr '\0' ' ' < "/proc/$p/cmdline"; } 2>/dev/null | grep -qE "^$NAME|h\.py|^script -q|^bash -c source|afleet-hangup" \
            && kill -KILL "$p" 2>/dev/null
    done; return 0
}

t_close_ends_session() {
    local a s c w; read -r a s c w < <(harness close)
    [[ -n "$c" && -n "$w" ]] || { echo "harness: a=$a s=$s c=$c w=$w"; reap "$a" "$s" "$c" "$w"; return 1; }
    wait_gone "$c"; local st_c; st_c=$(alive "$c"); wait_gone "$s"; local st_s; st_s=$(alive "$s")
    wait_gone "$w"; local st_w; st_w=$(alive "$w")
    reap "$a" "$s" "$c" "$w"
    assert_eq "gone" "$st_c" "the Claude Code under script ends when af's terminal is closed" || return 1
    assert_eq "gone" "$st_s" "script(1) ends with it" || return 1
    assert_eq "gone" "$st_w" "and the watcher is gone too"
}
run_test "terminal closed → the session under script(1) ends (as plain Claude Code would)" t_close_ends_session

t_open_terminal_untouched() {
    local a s c w; read -r a s c w < <(harness keep)
    [[ -n "$c" && -n "$w" ]] || { echo "harness: a=$a s=$s c=$c w=$w"; reap "$a" "$s" "$c" "$w"; return 1; }
    sleep 1.5
    local st_c; st_c=$(alive "$c"); local st_w; st_w=$(alive "$w")
    reap "$a" "$s" "$c" "$w"
    assert_eq "alive" "$st_c" "a session whose terminal is open is never touched" || return 1
    assert_eq "alive" "$st_w" "the watcher keeps watching"
}
run_test "terminal still open → nothing happens" t_open_terminal_untouched

t_watcher_ends_with_session() {
    local a s c w; read -r a s c w < <(harness keep)
    [[ -n "$c" && -n "$w" ]] || { echo "harness: a=$a s=$s c=$c w=$w"; reap "$a" "$s" "$c" "$w"; return 1; }
    kill -TERM "$c" 2>/dev/null                 # the session ends on its own (/exit)
    wait_gone "$s"; wait_gone "$w"; local st_w; st_w=$(alive "$w")
    reap "$a" "$s" "$c" "$w"
    assert_eq "gone" "$st_w" "the watcher exits when script does — nothing left behind"
}
run_test "session ends normally → the watcher exits with it" t_watcher_ends_with_session

t_no_terminal_never_fires() {
    # af started with no terminal at all (setsid: tty 0 from the start) — the watcher must not read that as a hangup
    ( setsid bash -c "source '$LIB'; AFLEET_HANGUP_POLL=0.2 afleet_hangup_watch \$\$ & echo \$! > '$TEST_TMPDIR/w2'; exec -a $NAME sleep 300" \
        </dev/null >/dev/null 2>&1 & echo $! > "$TEST_TMPDIR/c2" )
    sleep 1.2
    local c w; c=$(cat "$TEST_TMPDIR/c2"); w=$(cat "$TEST_TMPDIR/w2" 2>/dev/null)
    local st_c; st_c=$(alive "$c"); local st_w; st_w=$(alive "${w:-0}")
    reap "$c" "$w"
    assert_eq "alive" "$st_c" "nothing is hung up" || return 1
    assert_eq "gone" "$st_w" "the watcher stands down at once (no terminal to lose, no script to watch)"
}
run_test "af started without a terminal → the watcher stands down, never fires" t_no_terminal_never_fires

t_interactive_shell_shape() {
    local a s c w; read -r a s c w < <(harness interactive)
    [[ -n "$c" && -n "$w" ]] || { echo "harness: a=$a s=$s c=$c w=$w"; reap "$a" "$s" "$c" "$w"; return 1; }
    wait_gone "$c"; local st_c; st_c=$(alive "$c")
    reap "$a" "$s" "$c" "$w"
    assert_eq "gone" "$st_c" "af run from an interactive shell with job control (a console launch) ends with its terminal"
}
run_test "interactive shell (job control, af a foreground job) → the session ends with the terminal" t_interactive_shell_shape

t_shutdown_hooks_not_killed() {
    # Claude Code answers SIGHUP with a graceful shutdown and runs its SessionEnd hooks as children in its own process
    # group (rotation, deploy, commit — up to ~55 s). The watcher must send nothing more while that shutdown runs: the
    # old code TERMed the whole group 10 s after the HUP (Fable pass 2, MAJOR 1). The fake CC's hook runs 12 s and CC
    # exits after it, as Claude Code does; within the default exit grace nothing may cut it.
    local done_f="$TEST_TMPDIR/hook.done"
    local inner="exec -a $NAME bash -c 'on_hup() { ( sleep 12; echo done > $done_f ) & wait \$!; exit 0; }; trap on_hup HUP; while :; do sleep 0.1; done'"
    local a s c w; read -r a s c w < <(HARNESS_INNER="$inner" harness close)
    [[ -n "$c" ]] || { echo "harness: a=$a s=$s c=$c w=$w"; reap "$a" "$s" "$c" "$w"; return 1; }
    local i; for i in $(seq 1 160); do [[ -s "$done_f" ]] && break; sleep 0.1; done
    local got; got=$(cat "$done_f" 2>/dev/null)
    reap "$a" "$s" "$c" "$w"
    assert_eq "done" "$got" "the shutdown hook finished — nothing cut CC's graceful shutdown"
}
run_test "a SessionEnd-style hook running 12 s after the hangup finishes (no TERM to CC's group within the grace)" t_shutdown_hooks_not_killed

t_guard_refuses_stranger() {
    # pid reuse: the script pid may belong to a stranger within one poll — the hangup goes only to a process that is
    # still `script` in the process group recorded at start
    local out; out=$(bash -c 'source "$1"; _ahw_still_script "$$" "$(_ahw_stat $$ 5)" && echo ours || echo stranger' _ "$LIB")
    assert_eq "stranger" "$out" "a process that is not script(1) is never hung up as one" || return 1
    script -q -c "sleep 30" /dev/null </dev/null >/dev/null 2>&1 & local p=$!
    sleep 0.3
    out=$(bash -c 'source "$1"; _ahw_still_script "$2" 999999 && echo ours || echo stranger' _ "$LIB" "$p")
    local own; own=$(bash -c 'source "$1"; _ahw_still_script "$2" "$(_ahw_stat "$2" 5)" && echo ours || echo stranger' _ "$LIB" "$p")
    kill "$p" 2>/dev/null; wait "$p" 2>/dev/null
    assert_eq "stranger" "$out" "nor a script in another process group" || return 1
    assert_eq "ours" "$own" "while script in the recorded group is"
}
run_test "the hangup goes only to a process that is still script(1) in af's process group (pid reuse)" t_guard_refuses_stranger

suite_summary
