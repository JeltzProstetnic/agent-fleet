#!/usr/bin/env bash
# PreToolUse hook on Agent|Task: refuse a subagent launch ONCE when the active Claude account is at or above 90 % of
# its 7-day limit (CFG-1435, owner decision Q-LRN-1210) or 60 % of its 5-hour window (CFG-1452, Q-PRIO-1211B), or when
# 2 or more of this session's subagents already run (CFG-1452: on 2026-12-11 four builders started at once after a look
# at the 7-day figure alone, and with two other sessions they filled the 5-hour window in ~40 min). The budget is the
# cswap status file (`cswap list --json`, written every minute by cswap-poll.sh): the account with `active: true`, else
# the one `activeAccountNumber` names. One refusal names every reason (alias, percentages, reset clocks; the running
# subagents by description) and says: start only what the user explicitly ordered; ask the user first. The identical
# call (same session_id, same tool_input) within 10 minutes passes, once: a marker named by the sha256 of that pair,
# consumed by the retry, pruned after the window. The wording names no person: the hook ships to the public template.
#
# Running subagents count for launches by the session itself (a payload with agent_id comes from inside a subagent: its
# helpers are not capped, the budget still is): <dir>/<sid>/subagents/agent-<id>.{meta.json,jsonl}, Claude Code's own
# files beside the transcript <dir>/<sid>.jsonl. A top-level agent (no parentAgentId) runs unless the transcript holds
# its <task-notification> or foreground tool result and it has not written since (an interim report), or it last wrote
# before the session's process started (AGENT_BUDGET_GATE_SINCE, else the nearest claude ancestor's start in /proc).
# The calls of one message reach the hook before their agents have files, so each launch let through is recorded
# (<state>/launches, 2 minutes) until an agent with its tool_use_id appears, and decisions run one at a time under a
# lock on that directory. Under-counts: an agent started before a /clear writes beside the old transcript.
#
# Fail open, silently: an unreadable or malformed status file drops only the budget reasons; a state dir it cannot
# write (a refusal it cannot record could never be retried), malformed stdin, python missing or failing → pass.
# Knobs: CSWAP_STATUS_FILE (default ${XDG_STATE_HOME:-~/.local/state}/cswap-fleet/status.json, as the statusline reads
# it), AGENT_BUDGET_GATE_STATE_DIR (default …/agent-budget-gate), AGENT_BUDGET_GATE_SINCE (process start epoch; tests).
# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Store stub. Fallback without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

STATE_BASE="${XDG_STATE_HOME:-$HOME/.local/state}"
STATUS="${CSWAP_STATUS_FILE:-$STATE_BASE/cswap-fleet/status.json}"
STATE_DIR="${AGENT_BUDGET_GATE_STATE_DIR:-$STATE_BASE/agent-budget-gate}"

INPUT=$(cat 2>/dev/null) || exit 0

_PY=$(cat <<'PY'
import datetime, hashlib, json, math, os, re, sys, time
fcntl = __import__("fcntl") if os.name == "posix" else None   # native Windows: no lock, the rest still works
status_path, state_dir, since_env = sys.argv[1:4]
LIMIT_7D, LIMIT_5H, MAX_RUNNING = 90.0, 60.0, 2    # percent, percent, this session's subagents at once
WINDOW, LAUNCH_TTL, GRACE = 600, 120, 10            # s: a retry's window, a launch record's life, write slack
MARKER, AGENT = re.compile(r"^[0-9a-f]{64}$"), re.compile(r"^agent-([A-Za-z0-9_-]{1,64})\.(?:meta\.json|jsonl)$")
TASK = re.compile(rb"<task-id>([A-Za-z0-9_-]{1,64})</task-id>")

d = json.load(sys.stdin)
if not isinstance(d, dict) or d.get("tool_name") not in ("Agent", "Task") or not isinstance(d.get("tool_input"), dict):
    sys.exit(0)
ti, now, main = d["tool_input"], time.time(), not d.get("agent_id")


def budget():
    """'the active account <alias> is at <pct>% of its 7-day limit (resets …) and at …', or '' (none, or unreadable)."""
    try:
        with open(status_path) as fh:
            st = json.load(fh)
        accts, num = [a for a in (st.get("accounts") or []) if isinstance(a, dict)], st.get("activeAccountNumber")
        a = next((a for a in accts if a.get("active") is True), None) or next(
            (a for a in accts if num is not None and a.get("number") == num), None)
        parts, usage = [], a.get("usage") or {}
        for key, limit, what in (("sevenDay", LIMIT_7D, "7-day limit"), ("fiveHour", LIMIT_5H, "5-hour window")):
            w = usage.get(key) or {}
            p, reset = w.get("pct"), w.get("clock") or w.get("resetsAt")
            if not isinstance(p, bool) and isinstance(p, (int, float)) and not math.isnan(p) and p >= limit:
                parts.append("%s%% of its %s%s" % (("%.1f" % p).rstrip("0").rstrip("."), what, " (resets %s)" % reset if reset else ""))
        alias = a.get("alias") or "account #%s" % a.get("number")
    except Exception:
        return ""
    return "the active account %s is at %s" % (alias, " and at ".join(parts)) if parts else ""


def since():
    """When this session's process started: the knob, else the nearest claude ancestor's start (/proc), else None."""
    if since_env:
        try:
            return float(since_env) or None
        except ValueError:
            return None
    pid = os.getppid()
    try:
        while pid > 1:
            with open("/proc/%d/stat" % pid) as fh:
                s = fh.read()
            f = s[s.rindex(")") + 2:].split()
            if s[s.index("(") + 1:s.rindex(")")].startswith("claude"):
                with open("/proc/stat") as fh:
                    return next(int(l.split()[1]) for l in fh if l.startswith("btime")) + int(f[19]) / os.sysconf("SC_CLK_TCK")
            pid = int(f[1])
    except (OSError, ValueError, IndexError, StopIteration, AttributeError):
        pass
    return None


def agents():
    """([descriptions of this session's running top-level subagents], [(toolUseId, description, created) of every one])."""
    tr = d.get("transcript_path") or ""
    sub = tr[:-len(".jsonl")] + os.sep + "subagents" if tr.endswith(".jsonl") else ""
    try:
        ids = sorted({m.group(1) for m in map(AGENT.match, os.listdir(sub)) if m}) if sub else []
    except OSError:
        ids = []
    known, cand, start, ended, data = [], [], since() if ids else None, {}, b""
    for aid in ids:
        base = os.path.join(sub, "agent-" + aid)
        try:
            with open(base + ".meta.json") as fh:
                meta = json.load(fh)
        except (OSError, ValueError):
            meta = {}
        meta = meta if isinstance(meta, dict) else {}
        times = [os.path.getmtime(p) for p in (base + ".jsonl", base + ".meta.json") if os.path.exists(p)]
        if times:                      # times[0]: its own transcript's last write (the meta is written once, at the start)
            known.append((meta.get("toolUseId"), meta.get("description"), min(times)))
        if times and not meta.get("parentAgentId") and not (start and times[0] < start - GRACE):
            cand.append((aid, times[0], str(meta.get("description") or aid)[:60]))
    try:
        if cand:                       # the transcript (tens of MB) is read only when an agent may still run
            with open(tr, "rb") as fh:
                data = fh.read()
    except OSError:
        pass
    for raw in data.split(b"\n"):
        if b"<task-id>" not in raw and not (b'"toolUseResult"' in raw and b'"agentId"' in raw):
            continue
        try:
            e = json.loads(raw)
            r, t = e.get("toolUseResult"), datetime.datetime.fromisoformat(str(e.get("timestamp")).replace("Z", "+00:00")).timestamp()
        except (ValueError, AttributeError):
            r, t = None, float("inf")
        ends = [i.decode() for i in TASK.findall(raw)]
        if isinstance(r, dict) and r.get("agentId") and r.get("status") not in (None, "async_launched"):
            ends.append(r["agentId"])
        for i in ends:
            ended[i] = max(ended.get(i, 0), t)
    return [desc for aid, last, desc in cand if not (aid in ended and last <= ended[aid] + GRACE)], known


def pending(ld, sidh, known):
    """This session's launches let through whose agent has no files yet; records older than LAUNCH_TTL are pruned."""
    out = []
    for name in os.listdir(ld):
        p = os.path.join(ld, name)
        try:
            at = os.path.getmtime(p)
            if now - at >= LAUNCH_TTL:
                os.remove(p)
            elif name.startswith(sidh + "-"):
                with open(p) as fh:
                    tuid, desc = (fh.read().split("\t", 1) + [""])[:2]
                if not any((k[0] == tuid) if tuid else (k[1] == desc and k[2] >= at - 1) for k in known):
                    out.append(desc[:60] or "a launch on its way")
        except OSError:
            pass
    return out


def launched():
    """Let the call through; a launch by the session itself is recorded and counts until its agent has files."""
    if main:
        key = str(d.get("tool_use_id") or json.dumps(ti, sort_keys=True))
        with open(os.path.join(ld, "%s-%s" % (sidh, hashlib.sha256(key.encode()).hexdigest()[:24])), "w") as fh:
            fh.write("%s\t%s" % (d.get("tool_use_id") or "", ti.get("description") or ""))
    sys.exit(0)


ld = os.path.join(state_dir, "launches")
os.makedirs(ld, mode=0o700, exist_ok=True)
if fcntl:                              # one decision at a time: the calls of one message reach the hook together
    fcntl.flock(os.open(ld, os.O_RDONLY), fcntl.LOCK_EX)
sidh = hashlib.sha256(str(d.get("session_id")).encode()).hexdigest()[:16]
reasons = [r for r in [budget()] if r]
if main:
    running, known = agents()
    busy = running + pending(ld, sidh, known)
    if len(busy) >= MAX_RUNNING:
        reasons.append("this session already runs %d subagents (%s; at most %d at once, or wait until one finishes)"
                       % (len(busy), ", ".join(busy), MAX_RUNNING))
if not reasons:
    launched()
for name in os.listdir(state_dir):
    try:
        if MARKER.match(name) and now - os.path.getmtime(os.path.join(state_dir, name)) >= WINDOW:
            os.remove(os.path.join(state_dir, name))
    except OSError:
        pass
key = json.dumps({"session_id": d.get("session_id"), "tool_input": ti}, sort_keys=True, ensure_ascii=True)
marker = os.path.join(state_dir, hashlib.sha256(key.encode()).hexdigest())
if os.path.exists(marker):
    os.remove(marker)                  # the retry: one warning buys one launch
    launched()
with open(marker, "w") as fh:         # record first: a refusal that is not on record could never be retried
    fh.write("%d\n" % now)
print("agent-budget-gate (CFG-1435): BLOCKED once — %s: start only what the user explicitly ordered; ask the user "
      "first. If the user ordered this launch, repeat the identical call within 10 minutes and it goes through."
      % "; ".join(reasons))
PY
)

VERDICT=$(printf '%s' "$INPUT" | _python3 -I -c "$_PY" "$STATUS" "$STATE_DIR" "${AGENT_BUDGET_GATE_SINCE:-}" 2>/dev/null) || exit 0
[ -n "$VERDICT" ] || exit 0
printf '%s\n' "$VERDICT" >&2
exit 2
