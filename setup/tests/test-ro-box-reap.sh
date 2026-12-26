#!/usr/bin/env bash
# CFG-1777: a read-only subagent gets a box `ro-<agent_id>` (lib-agent-gate.sh agent_box) on its first Bash call, and
# nothing removed it: on the Z8 by 2026-12-26, 26 such containers ran (the oldest 3 days) holding 52 staged trees
# (671 MB in ~/.cache/fleet-testbox). ro-box-reap.sh (SubagentStop, through safe-run) removes the box of the agent that
# stopped; it never touches another box and always exits 0.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"
HOOK="$ROOT/global/hooks/ro-box-reap.sh"
PASS=0; FAIL=0
ok() { if [[ "$2" == 0 ]]; then echo "  PASS $1"; PASS=$((PASS+1)); else echo "  FAIL $1"; FAIL=$((FAIL+1)); fi; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
STATE="$T/boxes"; mkdir -p "$STATE"
FAKE="$T/testbox.sh"; LOG="$T/calls"
cat > "$FAKE" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$RB_LOG"
[[ "$1" == rm && -f "$TESTBOX_STATE_DIR/$2.json" ]] && rm -f "$TESTBOX_STATE_DIR/$2.json"
exit 0
EOF
chmod +x "$FAKE"
mkbox() { printf '{"name":"%s","container":"fleet-box-%s","worktree":"%s"}\n' "$1" "$1" "${2:-}" > "$STATE/$1.json"; }
SCR="$T/tmp"; mkdir -p "$SCR"
run() { printf '%s' "$1" | RB_LOG="$LOG" TESTBOX_STATE_DIR="$STATE" RO_REAP_TESTBOX="$FAKE" RO_REAP_SYNC=1 \
    RO_REAP_CC_VERSION="${CCV:-2.1.348}" bash "$HOOK"; }

echo "=== ro-box-reap.sh (SubagentStop) ==="
mkbox ro-a1b2c3 "$SCR/fleet-ro-a1b2c3"; mkbox ro-zzz9 "$SCR/fleet-ro-zzz9"; mkbox cfg1772 /home/x/box-cfg1772
mkdir -p "$SCR/fleet-ro-a1b2c3/sub" "$SCR/fleet-ro-zzz9"; touch "$SCR/fleet-ro-a1b2c3/sub/f"
: > "$LOG"; run '{"hook_event_name":"SubagentStop","agent_id":"a1b2c3","session_id":"s"}'; rc=$?
[[ "$rc" == 0 ]]; r=$?; ok "exits 0 (rc=$rc)" "$r"
grep -qx "rm ro-a1b2c3" "$LOG"; r=$?; ok "removes the stopped agent's ro- box (calls: $(tr '\n' ';' < "$LOG"))" "$r"
[[ ! -e "$SCR/fleet-ro-a1b2c3" ]]; r=$?; ok "removes that box's registered scratch worktree fleet-ro-<id> (make_ro_box made it)" "$r"
[[ -f "$STATE/ro-zzz9.json" && -f "$STATE/cfg1772.json" && -d "$SCR/fleet-ro-zzz9" ]]; r=$?
ok "leaves another agent's ro- box + scratch and a named build box alone" "$r"

: > "$LOG"; run '{"hook_event_name":"SubagentStop","agent_id":"nobox77","session_id":"s"}'; rc=$?
[[ "$rc" == 0 && ! -s "$LOG" ]]; r=$?; ok "an agent without a box: nothing called, exit 0 (rc=$rc, calls: $(wc -l < "$LOG"))" "$r"

: > "$LOG"; run '{"hook_event_name":"SubagentStop","session_id":"s"}'; rc=$?
[[ "$rc" == 0 && ! -s "$LOG" ]]; r=$?; ok "no agent_id: nothing called, exit 0" "$r"

: > "$LOG"; run '{"agent_id":"../cfg1772"}'; rc=$?
[[ "$rc" == 0 && ! -s "$LOG" && -f "$STATE/cfg1772.json" ]]; r=$?; ok "an agent_id that is not [A-Za-z0-9_-]+ is ignored (no path games)" "$r"

: > "$LOG"; run 'not json'; rc=$?
[[ "$rc" == 0 && ! -s "$LOG" ]]; r=$?; ok "garbage payload: exit 0, nothing called" "$r"

# risk review F1: before 2.1.311 SubagentStop fired ~twice a minute for every RUNNING subagent — never reap there
mkbox ro-old1 "$SCR/fleet-ro-old1"; mkdir -p "$SCR/fleet-ro-old1"
for v in 2.1.280 2.1.310 garbage; do
    : > "$LOG"; CCV=$v run '{"agent_id":"old1"}'; rc=$?
    [[ "$rc" == 0 && ! -s "$LOG" && -f "$STATE/ro-old1.json" && -d "$SCR/fleet-ro-old1" ]]; r=$?
    ok "Claude Code $v: nothing removed (SubagentStop may fire for a running agent), exit 0" "$r"
done
: > "$LOG"; CCV=2.1.311 run '{"agent_id":"old1"}'
grep -qx "rm ro-old1" "$LOG"; r=$?; ok "Claude Code 2.1.311 (the fix): reaped" "$r"
mkbox ro-wt1 "$SCR/elsewhere"; mkdir -p "$SCR/elsewhere"; : > "$LOG"; run '{"agent_id":"wt1"}'
[[ -d "$SCR/elsewhere" ]]; r=$?; ok "a registered worktree NOT named fleet-ro-<id> is never removed" "$r"

mkbox ro-b5; : > "$LOG"
printf '%s' '{"agent_id":"b5"}' | RB_LOG="$LOG" TESTBOX_STATE_DIR="$STATE" RO_REAP_TESTBOX="$FAKE" RO_REAP_CC_VERSION=2.1.348 bash "$HOOK"; rc=$?
for _ in $(seq 1 50); do [[ -s "$LOG" ]] && break; sleep 0.1; done
[[ "$rc" == 0 ]] && grep -qx "rm ro-b5" "$LOG"; r=$?; ok "default mode removes in the background and returns at once (rc=$rc)" "$r"

echo "=== registration ==="
jq -e '.hooks.SubagentStop[].hooks[] | select(.command | test("safe-run.sh ro-box-reap.sh"))' "$ROOT/setup/config/settings.json" >/dev/null; r=$?
ok "settings.json registers ro-box-reap.sh under SubagentStop through safe-run.sh" "$r"

echo; echo "  Total:   $((PASS+FAIL))"; echo "  Passed:  $PASS"; echo "  Failed:  $FAIL"
[[ "$FAIL" == 0 ]]
