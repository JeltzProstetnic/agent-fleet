#!/usr/bin/env bash
# remote-session-proc-lib.sh — the /proc primitives of the remote-session driver (CFG-878; moved out of remote-session-lib.sh
# at the 600-line split, CFG-1765): who a pid is (rs_inspect: tty, exe, cwd, comm, alive — through the root probe on WSL),
# its ancestry and subtree (rs_ancestors, rs_descendants), the other processes on its tty (rs_tty_sharers), the script(1) log
# that shows its screen (rs_script_log). Sourced by remote-session-lib.sh right after its variables (RS_PROC, RS_INJECT,
# RS_PROBE, RS_CLAUDE_EXES, RS_WSL), which every function here reads; never sourced alone.
#
# /proc/<pid>/{stat,comm,cmdline} are world-readable even for another session, so ppid/comm
# and the ancestry walks work unprivileged. But fd/0, exe and cwd are ptrace-gated: under
# yama ptrace_scope=1 a process that is NOT an ancestor of the target (one project's session
# reaching another's, say) cannot read them. rs_inspect reads those through the root probe on
# WSL (CFG-878).
# CFG-1765 (2026-12-25): the walks fork NOTHING per process — builtin reads, one /proc pass, bash's -ef for the tty — after an
# idle wake took 12.3 s with 1,200 processes (a `cat` per process per round in rs_descendants, a `readlink` per process in
# rs_tty_sharers) and AFOS's 8-s wait for the wake ran out. CFG-1738 (2026-12-24) made the same change on its own for
# fleet-session.sh's calls (builtin rs_ppid, one-sweep rs_descendants, no `seq` in the ancestor walk); merged in batch 5.
# Tests: setup/tests/test-remote-session-proc-lib.sh.

# builtin reads, never a cat: these run once per process in the /proc walks below
rs_ppid()  { local s=""; { read -r s < "$RS_PROC/$1/stat" || [[ -n "$s" ]]; } 2>/dev/null || return 1; s="${s##*) }"; s="${s#* }"; echo "${s%% *}"; }
rs_comm()  { local c=""; { read -r c < "$RS_PROC/$1/comm" || [[ -n "$c" ]]; } 2>/dev/null && echo "$c"; return 0; }
rs_alive() { kill -0 "$1" 2>/dev/null; }

rs_is_wsl() {
    case "${RS_WSL:-}" in 1) return 0 ;; 0) return 1 ;; esac
    [[ -e /proc/sys/fs/binfmt_misc/WSLInterop || -n "${WSL_DISTRO_NAME:-}" ]]
}

# rs_inspect <pid> — echo "tty|exe|cwd|comm|alive". On WSL via the root probe (so a
# non-ancestor target is readable); off WSL by direct readlink (fixtures, ancestor targets).
rs_inspect() {
    local pid="$1" tty="" exe="" cwd="" comm="" alive=0 out e
    if rs_is_wsl; then
        out=$($RS_INJECT "$RS_PROBE" inspect "$pid" 2>/dev/null)
        alive=$(sed -n 's/^alive=//p' <<<"$out"); [[ -z "$alive" ]] && alive=0
        tty=$(sed -n 's/^tty=//p' <<<"$out"); exe=$(sed -n 's/^exe=//p' <<<"$out")
        cwd=$(sed -n 's/^cwd=//p' <<<"$out"); comm=$(sed -n 's/^comm=//p' <<<"$out")
    else
        rs_alive "$pid" && alive=1
        tty=$(readlink "$RS_PROC/$pid/fd/0" 2>/dev/null)
        e=$(readlink "$RS_PROC/$pid/exe" 2>/dev/null); e="${e% (deleted)}"; [[ -n "$e" ]] && exe=$(basename "$e")
        cwd=$(readlink "$RS_PROC/$pid/cwd" 2>/dev/null); comm=$(rs_comm "$pid")
    fi
    printf '%s|%s|%s|%s|%s' "$tty" "$exe" "$cwd" "$comm" "$alive"
}

rs_tty()      { local r; r=$(rs_inspect "$1"); IFS='|' read -r r _ <<<"$r"; echo "$r"; }
rs_exe_base() { local r; r=$(rs_inspect "$1"); IFS='|' read -r _ r _ <<<"$r"; echo "$r"; }
rs_cwd()      { local r t e c; r=$(rs_inspect "$1"); IFS='|' read -r t e c _ <<<"$r"; echo "$c"; }
rs_is_claude() {
    local b; b=$(rs_exe_base "$1")
    local x; for x in "${RS_CLAUDE_EXES[@]}"; do [[ "$b" == "$x" ]] && return 0; done
    return 1
}

# rs_tty_sharers <tty> — "<pid> <comm>" per process whose fd 0 is <tty> (root probe on WSL,
# so another session's fd table is visible; direct /proc scan off WSL).
rs_tty_sharers() {
    local tty="$1" q
    if rs_is_wsl; then
        $RS_INJECT "$RS_PROBE" sharers "$tty" 2>/dev/null
    elif [[ -e "$tty" ]]; then   # CFG-1765: by inode (bash -ef, no readlink per process) when the pty is there to compare against
        for q in "$RS_PROC"/[0-9]*; do [[ "$q/fd/0" -ef "$tty" ]] && echo "${q##*/} $(rs_comm "${q##*/}")"; done
    else                         # a pty this host does not have (fixtures): the link text decides, as before — read in ONE python
        for q in $(python3 -I -c 'import os, sys
proc, tty = sys.argv[1], sys.argv[2]
for p in sorted(x for x in os.listdir(proc) if x.isdigit()):
    try:
        if os.readlink(os.path.join(proc, p, "fd", "0")) == tty: print(p)
    except OSError: pass' "$RS_PROC" "$tty" 2>/dev/null); do echo "$q $(rs_comm "$q")"; done
    fi
    return 0
}

# rs_ancestors <pid> — " pid ppid ... " up to init
rs_ancestors() {
    local p="$1" out=" " i
    for (( i = 0; i < 32; i++ )); do   # no seq: one fork less per call (CFG-1738)
        [[ -z "$p" || "$p" -le 1 ]] && break
        out+="$p "; p=$(rs_ppid "$p") || break
    done
    echo "$out"
}

# rs_descendants <pid> — " pid child grandchild ... " (the subtree rooted at pid): ONE pass over /proc with builtin reads, the
# closure in memory (CFG-1765: a `cat` per process per round took 13.9 s with 1,200 processes — AFOS's 8-s wait for a wake ran out)
rs_descendants() {
    local set=" $1 " changed=1 d s pid pp pairs=""
    for d in "$RS_PROC"/[0-9]*; do
        pid="${d#"$RS_PROC"/}"; [[ "$pid" == "$1" ]] && continue
        s=""; { read -r s < "$d/stat" || [[ -n "$s" ]]; } 2>/dev/null || continue
        s="${s##*) }"; s="${s#* }"; pairs+="$pid ${s%% *}"$'\n'
    done
    while (( changed )); do
        changed=0
        while read -r pid pp; do
            [[ -n "$pid" && "$set" != *" $pid "* && "$set" == *" $pp "* ]] && { set+="$pid "; changed=1; }
        done <<<"$pairs"
    done
    echo "$set"
}

# rs_script_log <pid> — the script(1) log of the session: walk ancestors to the nearest
# `script` process, echo the last argument of its cmdline (the log path). Return 1 if none.
rs_script_log() {
    local p i last
    for p in $(rs_ancestors "$1"); do
        [[ "$(rs_comm "$p")" == script ]] || continue
        last=""
        while IFS= read -r -d '' a; do last="$a"; done < "$RS_PROC/$p/cmdline"
        [[ -n "$last" ]] && { echo "$last"; return 0; }
    done
    return 1
}
