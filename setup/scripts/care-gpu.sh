#!/usr/bin/env bash
# care-gpu.sh — `afx care gpu` (CFG-1761): a READ-ONLY summary of the fleet's GPU resources for the caretaker.
#
# The owner 2026-12-25: a caretaker ordered to keep the GPUs warm keeps the GPU queues full (session-care.md §Work modes).
# This is its one-command view, reached through `care.sh gpu`: every `kind: gpu` resource the AFD registry lists (a server's
# cards, a desktop's card — whatever `afd res register` named), its leases and queue, and — for THIS machine's cards only, the
# probe is local — the card's own memory from nvidia-smi, with what is held beyond the leases. It never claims, renews or
# releases a lease and never starts a job: the recipe tells the caretaker to ask the session that owns a free card's queue.
#   CARE_GPU <id> (<machine>[, card <i>]): <busy | partly leased | free> — <used>/<capacity> <unit> leased to <project>/<job>
#       <amount> <unit>[, …] | , nobody leases it; queue <n>[ (<project>/<job> <amount> <unit>, …)]; card <used>/<total> MiB
#       used[, ~<g> GiB held without a lease] | card not probed (on <machine>, this is <here>) | card probe failed
#     busy = less than a quarter of the capacity free, or a job waiting; free = nothing leased, nobody waiting; else partly
#   CARE_GPU_SUMMARY <n> GPUs: <b> busy, <p> partly leased, <f> free; mode <t>+<c>[ (default)] — <the mode's GPU half>
#   CARE_GPU_SUMMARY 0 GPUs registered; mode … — nothing to fill: register the cards with afd res register first
#   CARE_GPU_UNREACHABLE: AFD did not answer — lease state unknown; nothing probed, nothing started     (exit 20)
# Sources: GET /api/resources through afd-res-lib.sh (the lib lease-run.sh uses; CARE_GPU_JSON=<file> replaces the call —
# tests), nvidia-smi through the lib's afd_res_gpu_card (AFD_RES_NVSMI stand-in), the mode through lib-care-mode.sh.
# This machine: CARE_GPU_THIS, else AFD_RES_MACHINE, else machines.json `this` (CARE_PEER_MACHINES, default
# ~/.config/afos/machines.json), else hostname -s. A resource without a machine is probed as the first card here, as the lib does.
# Exit: 0; 20 AFD unreachable (30 auth, 40 no registry: the same line names the reason); 1 the list is not a JSON array; 4 a
# lib is missing. Env: AFD_RES_LIB, AFD_URL, AFD_TOKEN (the lib reads ~/.afd-env for them), CARE_LIB (lib-care.sh; lib-care-mode.sh
# beside it), CARE_MODE_FILE. Tests: setup/tests/test-care-gpu.sh (fixtures only).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY3="${PYTHON3:-python3}"

# load_libs — afd-res-lib.sh (the repo's, else the deployed copy) and lib-care.sh with lib-care-mode.sh beside it
load_libs() {
    local lib="${AFD_RES_LIB:-}"
    [[ -z "$lib" && -f "$SCRIPT_DIR/../../afd/lib/afd-res-lib.sh" ]] && lib="$SCRIPT_DIR/../../afd/lib/afd-res-lib.sh"
    [[ -z "$lib" ]] && lib="$HOME/.local/lib/afd-res-lib.sh"
    source "$lib" 2>/dev/null || { echo "care-gpu: afd-res-lib.sh not found ($lib); nothing read" >&2; exit 4; }
    CARE_LIB="${CARE_LIB:-$HOME/.claude/hooks/lib-care.sh}"
    source "$CARE_LIB" 2>/dev/null && declare -F care_mode_read >/dev/null \
        || { echo "care-gpu: lib-care.sh + lib-care-mode.sh not loaded from $(dirname "$CARE_LIB") (redeploy: sync.sh deploy); nothing read" >&2; exit 4; }
}

# this_machine — HERE = this machine's name, by the order the header gives
this_machine() {
    local m="${CARE_PEER_MACHINES:-$HOME/.config/afos/machines.json}"
    HERE="${CARE_GPU_THIS:-${AFD_RES_MACHINE:-}}"
    [[ -n "$HERE" ]] && return 0
    [[ -f "$m" ]] && HERE=$("$PY3" -I -c 'import json, sys
t = json.load(open(sys.argv[1])).get("this"); print(t if isinstance(t, str) else "")' "$m" 2>/dev/null)
    [[ -n "$HERE" ]] || HERE=$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)
}

# resources — BODY = the resource list (CARE_GPU_JSON's file, else the live call); exits 20/30/40 with the UNREACHABLE line
resources() {
    local rc=0 why="did not answer"
    if [[ -n "${CARE_GPU_JSON:-}" ]]; then
        BODY=$(cat "$CARE_GPU_JSON" 2>/dev/null) || BODY=""
        return 0
    fi
    _afd_res_call GET /api/resources
    _afd_res_rc || rc=$?
    (( rc == 0 )) && { BODY="$AFD_RES_BODY"; return 0; }
    case "$rc" in 30) why="refused the token (auth)" ;; 40) why="has no resource registry (not deployed?)" ;; esac
    echo "CARE_GPU_UNREACHABLE: AFD $why — lease state unknown; nothing probed, nothing started"
    exit "$rc"
}

# gpu_recipe <burn|save> <warm|cold> — the GPU half of the mode's recipe (session-care.md §Work modes)
gpu_recipe() {
    local ask="a free card is work for the session that owns its queue, ask it to fill the queue (session-care.md §Work modes); never start a GPU job yourself"
    case "$1+$2" in
        burn+warm) echo "WARM: GPU queues kept full; $ask" ;;
        save+warm) echo "WARM: GPU batch jobs (renders, training) kept running; $ask" ;;
        burn+cold) echo "COLD: no GPU jobs started; what runs, runs on" ;;
        save+cold) echo "COLD: nothing started; what runs, runs on" ;;
    esac
}

# probes — PROBES = "<id>=<used> <total>" (or "<id>=" when the probe failed) per GPU of this machine, from the list's "id|card" lines
probes() {
    local l id idx probe
    PROBES=""
    while IFS='|' read -r id idx; do
        [[ -n "$id" ]] || continue
        probe=$(afd_res_gpu_card $idx 2>/dev/null) || probe=""
        PROBES+="$id=$probe"$'\n'
    done <<< "$1"
}

# local_list — "<id>|<card index or empty>" per GPU resource of this machine (or of no machine), from BODY; exit 1 + stderr
# when the list is not a JSON array
local_list() {
    "$PY3" -I - "$BODY" "$HERE" <<'PY'
import json, sys
try:
    data = json.loads(sys.argv[1])
except ValueError:
    data = None
if not isinstance(data, list):
    print("care-gpu: the resource list is not a JSON array (AFD's GET /api/resources, or CARE_GPU_JSON)", file=sys.stderr); sys.exit(1)
for r in data:
    if r.get("kind") != "gpu" or (r.get("machine") and r.get("machine") != sys.argv[2]):
        continue
    idx = (r.get("meta") or {}).get("card")
    print(f"{r['id']}|{idx if isinstance(idx, int) and not isinstance(idx, bool) else ''}")
PY
}

# report — the CARE_GPU lines and CARE_GPU_SUMMARY from BODY, PROBES, HERE and the mode
report() {
    local mode_tag mode_src
    care_mode_read && mode_src=file || mode_src=default
    mode_tag="$CARE_MODE_T+$CARE_MODE_C"
    "$PY3" -I - "$BODY" "$PROBES" "$HERE" "$mode_tag" "$mode_src" "$(gpu_recipe "$CARE_MODE_T" "$CARE_MODE_C")" <<'PY'
import json, sys
data, here, tag, src, recipe = json.loads(sys.argv[1]), sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6]
probes = dict(l.split("=", 1) for l in sys.argv[2].splitlines() if "=" in l)
mode = f"{tag} (default)" if src == "default" else tag
gpus = [r for r in data if r.get("kind") == "gpu"]
if not gpus:
    print(f"CARE_GPU_SUMMARY 0 GPUs registered; mode {mode} — nothing to fill: register the cards with afd res register first"); sys.exit(0)
n = {"busy": 0, "partly leased": 0, "free": 0}
for r in gpus:
    unit, cap, used = r.get("unit") or "MiB", int(r["capacity"]), int(r.get("used") or 0)
    active, queue = r.get("active") or [], r.get("queue") or []
    if used == 0 and not queue: state = "free"
    elif (cap - used) * 4 < cap or queue: state = "busy"
    else: state = "partly leased"
    n[state] += 1
    idx = (r.get("meta") or {}).get("card")
    idx = idx if isinstance(idx, int) and not isinstance(idx, bool) else None
    where = f"{r.get('machine') or '?'}" + (f", card {idx}" if idx is not None else "")
    holders = ", ".join(f"{l.get('project') or '?'}/{l.get('job') or '?'} {l['amount']} {unit}" for l in active)
    leased = f"{used}/{cap} {unit} leased" + (f" to {holders}" if holders else ", nobody leases it")
    waiting = ", ".join(f"{l.get('project') or '?'}/{l.get('job') or '?'} {l['amount']} {unit}" for l in queue)
    q = f"queue {len(queue)}" + (f" ({waiting})" if waiting else "")
    if r["id"] in probes:
        p = probes[r["id"]].split()
        if len(p) == 2:
            cu, ct = int(p[0]), int(p[1])
            held = cu - max(0, ct - cap) - used
            card = f"card {cu}/{ct} MiB used" + (f", ~{held / 1024:.1f} GiB held without a lease" if held > 2048 else "")
        else:
            card = "card probe failed (nvidia-smi)"
    else:
        card = f"card not probed (on {r.get('machine') or '?'}, this is {here})"
    print(f"CARE_GPU {r['id']} ({where}): {state} — {leased}; {q}; {card}")
print(f"CARE_GPU_SUMMARY {len(gpus)} GPUs: {n['busy']} busy, {n['partly leased']} partly leased, {n['free']} free; mode {mode} — {recipe}")
PY
}

main() {
    local local_cards
    load_libs
    this_machine
    resources
    local_cards=$(local_list) || exit 1
    probes "$local_cards"
    report
}

main "$@"
