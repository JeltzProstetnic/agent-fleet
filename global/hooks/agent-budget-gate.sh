#!/usr/bin/env bash
# PreToolUse hook on Agent|Task: refuse a subagent launch ONCE at >= 90 % of the account's 7-day limit (CFG-1435) or
# >= 60 % of its 5-hour window (CFG-1452) — the session's own account when `afx swap session` pinned it, else the active
# one (CFG-1787) — or when 2+ of this session's subagents already run. Budget: the cswap status file; one refusal names
# every reason; the identical call (same session_id, tool_input) within 10 min passes, once. No person named (template).
# Running subagents count for launches by the session itself (a payload with agent_id comes from inside a subagent: its
# helpers are not capped, the budget still is): <dir>/<sid>/subagents/agent-<id>.{meta.json,jsonl}. A top-level agent
# (no parentAgentId) counts only when THIS transcript shows the session started it — its meta toolUseId appears in it,
# or an Agent result names its agentId (CFG-1759: an agent inherited across /clear or a care restart writes beside the
# NEW transcript, but its launch rows are in the old one; it never counts) — and nothing ended it since its last write
# (<task-notification>, foreground result, TaskStop result toolUseResult.task_id, [Subagent hand-back]), and it wrote
# after the process started (AGENT_BUDGET_GATE_SINCE / /proc). Calls of one message reach the hook before their agents
# have files, so each launch let through is recorded (<state>/launches) and counts for START_GRACE seconds only: one
# that a later hook of the chain refused (agent-launch-gate exit 2, CFG-1759) never gets files and stops counting then.
# Decisions are serialised under a lock. Fail open: unreadable status → no budget reason; unwritable state dir, malformed
# stdin, python failure → pass; a missing or malformed transcript proves no start, so nothing counts from it. Knobs:
# CSWAP_STATUS_FILE, AGENT_BUDGET_GATE_STATE_DIR, AGENT_BUDGET_GATE_SINCE (process start epoch; tests), AFLEET_ACCOUNT_STORE
# (the session's store link). _python3 (lib-portable.sh, CFG-1087): native Windows' bare python3 can be the Store stub.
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
WINDOW, START_GRACE, GRACE = 600, 5, 10             # s: a retry's window, a launch record without agent files, write slack
MARKER, AGENT = re.compile(r"^[0-9a-f]{64}$"), re.compile(r"^agent-([A-Za-z0-9_-]{1,64})\.(?:meta\.json|jsonl)$")
TASK = re.compile(rb"<task-id>([A-Za-z0-9_-]{1,64})</task-id>")
HANDBACK = re.compile(rb'<agent-message from=\\?"([A-Za-z0-9_-]{1,64})\\?">(?:\\n|\\r|\s)*\[Subagent hand-back\]')
d = json.load(sys.stdin)
if not isinstance(d, dict) or d.get("tool_name") not in ("Agent", "Task") or not isinstance(d.get("tool_input"), dict):
    sys.exit(0)
ti, now, main = d["tool_input"], time.time(), not d.get("agent_id")

def budget():
    """'<the active account | this session's account> <alias> is at <pct>% of its 7-day limit …', or ''."""
    try:
        with open(status_path) as fh:
            st = json.load(fh)
        accts, num = [a for a in (st.get("accounts") or []) if isinstance(a, dict)], st.get("activeAccountNumber")
        link = os.environ.get("AFLEET_ACCOUNT_STORE") or ""    # CFG-1787: the store link `afx swap session` points
        pin = re.search(r"/claude-swap/sessions/(\d+)-[^/]*$", os.path.realpath(link) if os.path.islink(link) else "")
        a = next((a for a in accts if pin and a.get("number") == int(pin.group(1))), None)
        who = "this session's account" if a is not None else "the active account"
        a = a or next((a for a in accts if a.get("active") is True), None) or next(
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
    return "%s %s is at %s" % (who, alias, " and at ".join(parts)) if parts else ""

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
    known, cand, start, data = [], [], since() if ids else None, b""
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
            cand.append((aid, times[0], str(meta.get("description") or aid)[:60], str(meta.get("toolUseId") or "")))
    if cand:                           # the transcript (tens of MB) is read only when an agent may still run
        try:
            data = open(tr, "rb").read()
        except OSError:
            pass
    started, ended = marks(data)
    return [desc for aid, last, desc, tuid in cand
            if (aid in started or (tuid and tuid.encode() in data))      # CFG-1759: THIS session launched it
            and not (aid in ended and last <= ended[aid] + GRACE)], known

def marks(data):
    """({agentId of every Agent result}, {agent id: when the transcript last ended it}) from the transcript's bytes."""
    started, ended = set(), {}
    for raw in data.split(b"\n"):
        if not (b"<task-id>" in raw or b"[Subagent hand-back]" in raw or (b'"toolUseResult"' in raw and (b'"agentId"' in raw or b'"task_id"' in raw))):
            continue
        try:
            e = json.loads(raw)
            r, t = e.get("toolUseResult"), datetime.datetime.fromisoformat(str(e.get("timestamp")).replace("Z", "+00:00")).timestamp()
        except (ValueError, AttributeError):
            r, t = None, float("inf")
        ends = [i.decode() for i in TASK.findall(raw) + HANDBACK.findall(raw)]
        if isinstance(r, dict) and r.get("agentId"):
            started.add(str(r["agentId"]))                   # the Agent tool's own result (async_launched or final)
            ends += [str(r["agentId"])] if r.get("status") not in (None, "async_launched") else []
        if isinstance(r, dict) and r.get("task_id"):         # CFG-1759(a): TaskStop writes task_id
            ends.append(str(r["task_id"]))
        for i in ends:
            ended[i] = max(ended.get(i, 0), t)
    return started, ended

def pending(ld, sidh, known):
    """This session's launches let through within START_GRACE whose agent has no files yet; older records are pruned."""
    out = []
    for name in os.listdir(ld):
        p = os.path.join(ld, name)
        try:
            at = os.path.getmtime(p)
            if now - at >= START_GRACE:    # CFG-1759: no agent by now — a later hook refused it, or it never started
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
    """Let the call through; a launch by the session itself is recorded and counts (START_GRACE) until its agent has files."""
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
