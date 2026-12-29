#!/usr/bin/env bash
# lib-care-remote.sh — idle sessions on the OTHER machines (CFG-1794; owner-approved 2026-12-26, lrn F2), beside lib-care.sh.
# Cause: 2026-12-26 a project sat idle on the other machine; this machine's watch had no idle line for it, and a hand scan
# dropped it assuming the other machine's caretaker covered it.
#   care_remote_fetch        (the watch's scan, OUTSIDE the care lock: a hop may take seconds) every machine of AFOS's
#                            machines.json other than this one that has a host is asked for `snapshot` over its forced-command
#                            key — read-only, the same hop AFOS uses (ssh BatchMode, 3 s connect, the dedicated key; tests:
#                            CARE_REMOTE_RUNNER <machine> snapshot, the body on stdin) — and its sessions are cached in
#                            $CARE_D/remote.<machine>: "at <epoch>", then "<label> <pid> <sid> <idle-since epoch|-> <caretaker
#                            0|1>" (idle-since = the answer's time minus its idle_s). Unreachable or garbage: nothing written.
#   care_remote_idle_events  (emit, under the lock, after care_idle_events; S is emit's) from caches younger than
#                            CARE_REMOTE_FRESH s (default 3 polls): CARE_IDLE_<label>_<min> <mode> (on <machine>, pid <pid>) at
#                            CARE_IDLE_MIN and every CARE_IDLE_MIN while it stays idle — the local line's rule; never the other
#                            machine's caretaker, a busy session, or a label outside the care scope. Mark "ridle <machine>
#                            <sid> <n>" (n half hours told); a shorter idle time (a new turn) restarts the count silently; marks
#                            of sessions no longer idle in a fresh cache are pruned.
# Knobs: CARE_PEER_MACHINES / CARE_PEER_THIS (as care-peer.sh), CARE_REMOTE_RUNNER, CARE_REMOTE_TIMEOUT (s per hop, 15),
# CARE_REMOTE_FRESH (s, 3 × CARE_POLL), CARE_NOW (tests). Needs lib-care-idle.sh (_CI_IDLE_MIN) and lib-care-mode.sh.
# Tests: setup/tests/test-care-remote.sh.

_cr_dir() { echo "${CARE_D:-${CARE_STATE_DIR:-$HOME/.afd-care.d}}"; }

# care_remote_fetch — the other machines' sessions into $CARE_D/remote.<machine> (see the header); always 0
care_remote_fetch() {
    local d; d=$(_cr_dir)
    [[ -d "$d" ]] || return 0
    CARE_NOW="${CARE_NOW:-}" python3 -I - "${CARE_PEER_MACHINES:-$HOME/.config/afos/machines.json}" "${CARE_PEER_THIS:-}" "$d" \
        "${CARE_REMOTE_RUNNER:-}" "${CARE_REMOTE_TIMEOUT:-15}" <<'PY' >/dev/null 2>&1 || true
import json, os, re, subprocess, sys, time
conf_path, this, d, runner, tmo = sys.argv[1:6]
MACHINE, LABEL = re.compile(r"^[a-z0-9][a-z0-9-]{0,15}$"), re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
try:
    conf = json.load(open(conf_path))
except (OSError, ValueError):
    sys.exit(0)
this = this or conf.get("this")
for m in conf.get("machines", []):
    mid = m.get("id") if isinstance(m, dict) else None
    if not isinstance(mid, str) or not MACHINE.match(mid) or mid == this or not isinstance(m.get("host"), str):
        continue
    if runner:
        argv = [runner, mid, "snapshot"]
    else:
        argv = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=3", "-o", "IdentitiesOnly=yes"]
        if m.get("key"):
            argv += ["-i", os.path.expanduser(m["key"])]
        argv += [(m["user"] + "@" + m["host"]) if m.get("user") else m["host"], "snapshot"]
    try:
        p = subprocess.run(argv, input="{}", capture_output=True, text=True, timeout=float(tmo))
        env = json.loads(p.stdout)
        out = json.loads(env["out"]) if isinstance(env.get("out"), str) else env
        sessions = out["sessions"]
        assert isinstance(sessions, list)
    except Exception:
        continue
    at = int(os.environ.get("CARE_NOW") or time.time())
    lines = ["at %d" % at]
    for s in sessions:
        if not isinstance(s, dict):
            continue
        label, pid, sid = s.get("project"), s.get("pid"), str(s.get("sid") or "-").split(":")[-1]
        if not isinstance(label, str) or not LABEL.match(label) or not isinstance(pid, int) or not LABEL.match(sid or "-"):
            continue
        idle = s.get("idle_s")
        since = str(at - int(idle)) if isinstance(idle, (int, float)) and not isinstance(idle, bool) and idle >= 0 else "-"
        lines.append("%s %d %s %s %d" % (label, pid, sid or "-", since, 1 if s.get("caretaker") is True else 0))
    tmp = os.path.join(d, ".remote.%s.tmp" % mid)
    with open(tmp, "w") as fh:
        fh.write("\n".join(lines) + "\n")
    os.replace(tmp, os.path.join(d, "remote." + mid))
PY
    return 0
}

# care_remote_idle_events — (S is emit's) the remote idle lines (see the header)
care_remote_idle_events() {
    local d f m now at label pid sid since care min n k told tag="" fresh cur=" " _CI_LEDGER_READ=""
    d=$(_cr_dir); printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    fresh="${CARE_REMOTE_FRESH:-$(( 3 * ${CARE_POLL:-120} ))}"; [[ "$fresh" =~ ^[0-9]+$ ]] || fresh=360
    declare -F care_mode_tag >/dev/null && tag=" $(care_mode_tag)"
    for f in "$d"/remote.*; do
        [[ -f "$f" ]] || continue
        m="${f##*/remote.}"
        read -r _ at < "$f" 2>/dev/null; [[ "$at" =~ ^[0-9]+$ ]] && (( now - at <= fresh )) || continue
        while read -r label pid sid since care; do
            [[ "$label" != at && "$since" =~ ^[0-9]+$ && "$care" == 0 ]] || continue
            [[ -z "${CARE_SCOPE:-}" || " $CARE_SCOPE " == *" $label "* ]] || continue
            cur="$cur$m/$sid "
            (( now >= since )) || continue
            min=$(( (now - since) / 60 )); n=$(( min / ${_CI_IDLE_MIN:-30} )); told=0
            for k in "${!S[@]}"; do [[ "$k" == "ridle $m $sid "* ]] && { told="${k##* }"; unset 'S[$k]'; }; done
            if (( n > told && n >= 1 )); then
                echo "CARE_IDLE_${label}_$min$tag (on $m, pid $pid)"
                declare -F care_idle_orders > /dev/null && care_idle_orders "$label"   # CFG-1801: the project's ledger orders
            fi
            S["ridle $m $sid $n"]=1
        done < <(tail -n +2 "$f")
    done
    for k in "${!S[@]}"; do   # prune: no longer idle in a fresh cache of a machine that answered
        [[ "$k" == "ridle "* ]] || continue
        read -r _ m sid _ <<< "$k"
        f="$d/remote.$m"; read -r _ at < "$f" 2>/dev/null || at=0
        [[ "$at" =~ ^[0-9]+$ ]] && (( now - at <= fresh )) || continue
        [[ "$cur" == *" $m/$sid "* ]] || unset 'S[$k]'
    done
    return 0
}
