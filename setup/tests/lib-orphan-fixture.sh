#!/usr/bin/env bash
# lib-orphan-fixture.sh — real fleet-shaped sessions for the CFG-1150 tests: script(1) running a fake Claude Code
# (argv0 "$ORPHAN_CC_NAME", matched by _CC_PROC_RE) in a fresh terminal, either still ATTACHED (a holder process
# keeps the terminal open) or ORPHANED (the terminal was closed: script survives the hangup with no terminal, its
# child lives on — exactly what VS Code's trash icon left behind on 2026-11-29). Sourced by test files; needs python3.
# Every pid it starts is recorded in $TEST_TMPDIR/orphan-pids and killed by orphan_cleanup — tests kill only what they made.

ORPHAN_CC_NAME="${ORPHAN_CC_NAME:-fakecc-1150}"

_orphan_py() {
    cat > "$TEST_TMPDIR/orphan-fixture.py" <<'PY'
import os, pty, sys, time
mode, cwd, name, extra = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
pid, fd = pty.fork()
if pid == 0:
    os.chdir(cwd)
    os.environ["SHELL"] = "/bin/bash"
    os.execvp("script", ["script", "-q", "-f", "-e", "-c", f"{extra} exec -a {name} sleep 300", "/dev/null"])
cc = ""
for _ in range(100):
    try:
        with open(f"/proc/{pid}/task/{pid}/children") as f:
            kids = f.read().split()
    except OSError:
        kids = []
    if kids:
        try:
            if open(f"/proc/{kids[0]}/cmdline").read().startswith(name):
                cc = kids[0]; break
        except OSError:
            pass
    time.sleep(0.05)
if mode == "orphan":
    os.close(fd)                      # the terminal is closed
    time.sleep(0.5)
    print(pid, cc, 0, flush=True)
    sys.exit(0)
print(pid, cc, os.getpid(), flush=True)
sys.stdout.close()
try:                                  # attached: keep the terminal open until killed, script ends, or 10 min
    deadline = time.time() + 600
    while time.time() < deadline:
        if os.waitpid(pid, os.WNOHANG) != (0, 0):
            break                     # script is gone (and reaped): nothing left to hold
        time.sleep(0.2)
finally:
    try:
        os.close(fd)                  # never outlive the test holding a terminal master
    except OSError:
        pass
PY
}

# orphan_spawn <orphan|attached> <cwd> [shell prefix run before the exec, e.g. 'trap "" HUP TERM;'] →
# prints "<script pid> <cc pid> <holder pid or 0>"
orphan_spawn() {
    local out="$TEST_TMPDIR/orphan-spawn.$RANDOM" line
    local ORPHAN_PIDS_FILE="$TEST_TMPDIR/orphan-pids"   # per test: never cached across tests
    [[ -f "$TEST_TMPDIR/orphan-fixture.py" ]] || _orphan_py
    if [[ "$1" == orphan ]]; then
        python3 "$TEST_TMPDIR/orphan-fixture.py" "$1" "$2" "$ORPHAN_CC_NAME" "${3:-}" > "$out" 2>/dev/null
    else
        python3 "$TEST_TMPDIR/orphan-fixture.py" "$1" "$2" "$ORPHAN_CC_NAME" "${3:-}" > "$out" 2>/dev/null &
        local i; for i in $(seq 1 100); do [[ -s "$out" ]] && break; sleep 0.1; done   # ≤ 10 s on a slow box
    fi
    line="$(head -1 "$out")"
    printf '%s\n' $line >> "$ORPHAN_PIDS_FILE"
    printf '%s\n' "$line"
    [[ "$line" =~ ^[0-9]+\ [0-9]+\  ]]   # rc 1 when no fake CC started (callers check the pid: got)
}

orphan_cleanup() {
    local p
    local ORPHAN_PIDS_FILE="$TEST_TMPDIR/orphan-pids"   # the file orphan_spawn appends to, in this test
    [[ -f "$ORPHAN_PIDS_FILE" ]] || return 0
    while read -r p; do
        [[ "$p" =~ ^[0-9]+$ && "$p" != 0 ]] || continue
        # only a process that is still ours: the fake CC, its script, or the fixture's holder (pids get reused)
        { tr '\0' ' ' < "/proc/$p/cmdline"; } 2>/dev/null | grep -qE "$ORPHAN_CC_NAME|orphan-fixture\.py|^script -q -f -e -c" \
            && kill -KILL "$p" 2>/dev/null
    done < "$ORPHAN_PIDS_FILE"
    rm -f "$ORPHAN_PIDS_FILE"
    return 0
}
