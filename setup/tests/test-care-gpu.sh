#!/usr/bin/env bash
# Tests for setup/scripts/care-gpu.sh — `afx care gpu` (CFG-1761): a READ-ONLY summary of the fleet's GPU resources for the
# caretaker, so the WARM recipe ("GPU queues kept full") has a one-command view: every `kind: gpu` resource the AFD
# registry lists (a server's two cards, a desktop's one — whatever is registered), its leases and queue, and the card's own
# memory from nvidia-smi for THIS machine's cards only; then one summary line with the mode and its recipe's GPU half.
# It never claims, renews or releases a lease and never starts a job. Fixtures only: the resource list comes from
# CARE_GPU_JSON (a file; the live call is GET /api/resources through afd-res-lib.sh), nvidia-smi is a stand-in
# (AFD_RES_NVSMI), this machine's name is CARE_GPU_THIS; the "AFD unreachable" case points AFD_URL at a closed local port.
source "$(dirname "$0")/test-helpers.sh"

GPU="$REPO_ROOT/setup/scripts/care-gpu.sh"
CMD="$REPO_ROOT/setup/scripts/care.sh"

suite_header "care-gpu.sh — afx care gpu, the read-only GPU summary (CFG-1761)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME" "$TEST_TMPDIR/state"
    export CARE_FILE="$TEST_TMPDIR/state/care" CARE_STATE_DIR="$TEST_TMPDIR/state/care.d" CARE_LOG="$TEST_TMPDIR/state/afk.log"
    export CARE_MODE_FILE="$TEST_TMPDIR/state/care.mode" CARE_LIB="$REPO_ROOT/global/hooks/lib-care.sh"
    export AFD_URL="http://127.0.0.1:1" AFD_TOKEN="test-token"   # never reached when CARE_GPU_JSON is set; a closed port otherwise
    export CARE_GPU_JSON="$TEST_TMPDIR/resources.json" CARE_GPU_THIS=z8
    unset AFD_RES_MACHINE CARE_PEER_THIS
    # a fake nvidia-smi: card 0 29400/32623, card 1 30500/32623, "the first card" (no -i) 1200/24564
    cat > "$TEST_TMPDIR/nvsmi" << 'EOF'
#!/usr/bin/env bash
echo "nvsmi $*" >> "${NVSMI_LOG:-/dev/null}"
case "$*" in
    *"-i 0") echo "29400, 32623" ;;
    *"-i 1") echo "30500, 32623" ;;
    *) echo "1200, 24564" ;;
esac
EOF
    chmod +x "$TEST_TMPDIR/nvsmi"
    export AFD_RES_NVSMI="$TEST_TMPDIR/nvsmi" NVSMI_LOG="$TEST_TMPDIR/nvsmi.log"
    cat > "$CARE_GPU_JSON" << 'EOF'
[
 {"id":"gpu:z8-0","kind":"gpu","machine":"z8","capacity":31700,"unit":"MiB","meta":{"card":0},"used":11000,"free":20700,
  "active":[{"project":"voice","job":"speech-worker","amount":11000,"granted_at":1797000000000,"expected_end":null}],"queue":[]},
 {"id":"gpu:z8-1","kind":"gpu","machine":"z8","capacity":31700,"unit":"MiB","meta":{"card":1},"used":28000,"free":3700,
  "active":[{"project":"infrastructure","job":"z8-llm","amount":28000,"granted_at":1797000000000,"expected_end":null}],
  "queue":[{"position":1,"project":"studio","job":"comfy-render","amount":21500,"created_at":1797003600000}]},
 {"id":"gpu:wsl-4090","kind":"gpu","machine":"pc","capacity":22000,"unit":"MiB","meta":{},"used":0,"free":22000,"active":[],"queue":[]},
 {"id":"slot:render","kind":"slot","machine":"z8","capacity":2,"unit":"slot","meta":{},"used":1,"free":1,"active":[],"queue":[]}
]
EOF
}
run_gpu() { RC=0; OUT=$(bash "$GPU" "$@" 2> "$TEST_TMPDIR/err") || RC=$?; ERR=$(cat "$TEST_TMPDIR/err"); }
line_of() { grep -- "$1" <<< "$OUT" | head -n 1; }

test_summary_from_fixtures() {
    setup_env
    run_gpu
    assert_eq "0" "$RC" "care-gpu.sh exits 0 (out: $OUT; err: $ERR)"
    assert_eq "4" "$(wc -l <<< "$OUT")" "one line per GPU resource plus the summary; the slot resource is not a GPU (out: $OUT)"
    local l
    l=$(line_of "CARE_GPU gpu:z8-0")
    assert_contains "$l" "CARE_GPU gpu:z8-0 (z8, card 0): partly leased — 11000/31700 MiB leased to voice/speech-worker 11000 MiB; queue 0" "card 0: a third leased, nobody waiting = partly (line: $l)"
    assert_contains "$l" "; card 29400/32623 MiB used, ~17.1 GiB held without a lease" "and the local card probe: what is on the card beyond its leases (line: $l)"
    l=$(line_of "CARE_GPU gpu:z8-1")
    assert_contains "$l" "CARE_GPU gpu:z8-1 (z8, card 1): busy — 28000/31700 MiB leased to infrastructure/z8-llm 28000 MiB; queue 1 (studio/comfy-render 21500 MiB)" "card 1: nearly full and a job waiting = busy, the queue named (line: $l)"
    assert_contains "$l" "; card 30500/32623 MiB used" "probed too (line: $l)"
    assert_not_contains "$l" "held without a lease" "30500 - 923 reserve - 28000 leased = 1.5 GiB: within the margin, nothing unexplained (line: $l)"
    l=$(line_of "CARE_GPU gpu:wsl-4090")
    assert_eq "CARE_GPU gpu:wsl-4090 (pc): free — 0/22000 MiB leased, nobody leases it; queue 0; card not probed (on pc, this is z8)" "$l" "the 4090: free, and its card is not probed from here (line: $l)"
    assert_eq "2" "$(grep -c "^nvsmi" "$NVSMI_LOG")" "nvidia-smi ran twice, once per card of this machine (log: $(cat "$NVSMI_LOG"))"
    assert_eq "" "$(grep -v -- "-i [01]$" "$NVSMI_LOG")" "and never without -i for a card of another machine (log: $(cat "$NVSMI_LOG"))"
    l=$(line_of "CARE_GPU_SUMMARY")
    assert_eq "CARE_GPU_SUMMARY 3 GPUs: 1 busy, 1 partly leased, 1 free; mode save+warm (default) — WARM: GPU batch jobs (renders, training) kept running; a free card is work for the session that owns its queue, ask it to fill the queue (session-care.md §Work modes); never start a GPU job yourself" "$l" "the summary counts the cards and gives the mode's GPU recipe (line: $l)"
}
run_test "fixtures: one CARE_GPU line per GPU resource (busy / partly leased / free, leases, queue, this machine's cards probed), then CARE_GPU_SUMMARY with the mode" test_summary_from_fixtures

test_summary_follows_the_mode() {
    setup_env
    printf 'burn warm 1797000000 cmd\n' > "$CARE_MODE_FILE"
    run_gpu
    assert_contains "$(line_of CARE_GPU_SUMMARY)" "; mode burn+warm — WARM: GPU queues kept full; a free card is work for the session that owns its queue" "burn+warm: queues kept full (out: $OUT)"
    printf 'burn cold 1797000000 cmd\n' > "$CARE_MODE_FILE"
    run_gpu
    assert_contains "$(line_of CARE_GPU_SUMMARY)" "; mode burn+cold — COLD: no GPU jobs started; what runs, runs on" "burn+cold: nothing started (out: $OUT)"
    printf 'save cold 1797000000 cmd\n' > "$CARE_MODE_FILE"
    run_gpu
    assert_contains "$(line_of CARE_GPU_SUMMARY)" "; mode save+cold — COLD: nothing started" "save+cold: nothing started (out: $OUT)"
}
run_test "the summary's recipe half follows the mode: WARM asks for full queues, COLD starts nothing" test_summary_follows_the_mode

test_this_machine_is_the_pc() {
    setup_env
    export CARE_GPU_THIS=pc
    run_gpu
    local l; l=$(line_of "CARE_GPU gpu:wsl-4090")
    assert_contains "$l" "CARE_GPU gpu:wsl-4090 (pc): free — 0/22000 MiB leased, nobody leases it; queue 0; card 1200/24564 MiB used" "on the PC the 4090 is probed as the machine's only card (no -i) (line: $l)"
    assert_contains "$(line_of "CARE_GPU gpu:z8-1")" "card not probed (on z8, this is pc)" "and the Z8's cards are not (out: $OUT)"
    assert_eq "1" "$(grep -c "^nvsmi" "$NVSMI_LOG")" "one probe (log: $(cat "$NVSMI_LOG"))"
    unset CARE_GPU_THIS
    AFD_RES_MACHINE=z8 run_gpu
    assert_eq "2" "$(grep -c -- "-i [01]$" "$NVSMI_LOG")" "AFD_RES_MACHINE names this machine when CARE_GPU_THIS does not (log: $(cat "$NVSMI_LOG"))"
}
run_test "this machine's cards only: CARE_GPU_THIS, else AFD_RES_MACHINE; a single-card machine is probed without -i" test_this_machine_is_the_pc

test_unreachable_and_empty() {
    setup_env
    unset CARE_GPU_JSON   # the live call, at a closed local port: unreachable
    run_gpu
    assert_eq "20" "$RC" "AFD unreachable: exit 20, the lib's code (out: $OUT; err: $ERR)"
    assert_contains "$OUT" "CARE_GPU_UNREACHABLE: AFD did not answer — lease state unknown; nothing probed, nothing started" "one line says so (out: $OUT)"
    assert_eq "" "$(cat "$NVSMI_LOG" 2>/dev/null)" "no card is probed without the registry (a card without its leases tells nothing)"
    export CARE_GPU_JSON="$TEST_TMPDIR/empty.json"; echo '[]' > "$CARE_GPU_JSON"
    run_gpu
    assert_eq "0" "$RC" "an empty registry: exit 0 (err: $ERR)"
    assert_eq "CARE_GPU_SUMMARY 0 GPUs registered; mode save+warm (default) — nothing to fill: register the cards with afd res register first" "$OUT" "and one summary line (out: $OUT)"
    echo '{"not":"a list"}' > "$CARE_GPU_JSON"
    run_gpu
    assert_eq "1" "$RC" "a malformed list: exit 1 (out: $OUT)"
    assert_contains "$ERR" "care-gpu: the resource list is not a JSON array" "named on stderr (err: $ERR)"
}
run_test "AFD unreachable → CARE_GPU_UNREACHABLE, exit 20, no probe; an empty registry → one summary line; malformed → exit 1" test_unreachable_and_empty

test_handed_through_care_sh() {
    setup_env
    RC=0; OUT2=$(bash "$CMD" gpu 2>"$TEST_TMPDIR/err2") || RC=$?
    run_gpu
    assert_eq "0" "$RC" "care.sh gpu exits 0 (err: $(cat "$TEST_TMPDIR/err2"))"
    assert_eq "$OUT" "$OUT2" "care.sh gpu prints what care-gpu.sh prints"
    RC=0; OUT2=$(bash "$CMD" gpu extra 2>"$TEST_TMPDIR/err2") || RC=$?
    assert_eq "2" "$RC" "care.sh gpu takes no words: exit 2 (out: $OUT2)"
}
run_test "care.sh gpu hands over to care-gpu.sh; extra words are usage" test_handed_through_care_sh

suite_summary
