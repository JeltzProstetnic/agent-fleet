#!/usr/bin/env bash
# Tests for global/hooks/afk-deactivate.sh — UserPromptSubmit: end AFK only on a
# typed "afk off", and inject Telegram messages meant for this project (CFG-770).
# Measured 2026-10-18: task notifications and cross-session messages also fire
# UserPromptSubmit, and each one deleted the AFK flag with no human present.
source "$(dirname "$0")/test-helpers.sh"

HOOK="$REPO_ROOT/global/hooks/afk-deactivate.sh"

suite_header "afk-deactivate.sh (UserPromptSubmit AFK end + message injection)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    export AFD_MSG_DIR="$HOME/.afd-msgs"
    unset AFD_PROJECT_ROOTS   # the live settings env must not leak into the sandbox
    mkdir -p "$HOME/.local/bin" "$HOME/.claude/logs" "$HOME/OtherProj/.git"   # a project is a git repo (CFG-1103)
    PROJ="$TEST_TMPDIR/cfg-agent-fleet"
    mkdir -p "$PROJ" && git -C "$PROJ" init -q
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
if [[ "$1" == "messages" && -f "$HOME/pending.jsonl" ]]; then
    cat "$HOME/pending.jsonl"; rm -f "$HOME/pending.jsonl"
fi
exit 0
EOF
    chmod +x "$HOME/.local/bin/afd"
}

# run_prompt <prompt text> — feeds CC's UserPromptSubmit JSON to the hook.
run_prompt() {
    local json
    json=$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"UserPromptSubmit","session_id":"sess-t","prompt":sys.argv[1],"cwd":sys.argv[2]}))' "$1" "$PROJ")
    OUT=$(printf '%s' "$json" | bash "$HOOK" 2>&1)
}

test_typed_prompt_keeps_afk() {
    setup_env
    touch "$HOME/.afd-afk"
    run_prompt "what is the status"
    assert_file_exists "$HOME/.afd-afk" "typing at the console does not end AFK"
    assert_file_not_exists "$HOME/.afd-user-active" "no user-active marker (secondary deactivation is gone)"
}
run_test "typed prompt keeps AFK on" test_typed_prompt_keeps_afk

test_afk_off_ends_afk() {
    setup_env
    touch "$HOME/.afd-afk"
    run_prompt "afk off, I'm back"
    assert_file_not_exists "$HOME/.afd-afk" "'afk off' ends AFK"
    assert_file_contains "$HOME/.claude/logs/afk.log" "project=cfg-agent-fleet" "deactivation is logged with its project"
    assert_contains "$OUT" "AFK mode deactivated" "the model is told (out: $OUT)"
}
run_test "typed 'afk off' ends AFK and logs it" test_afk_off_ends_afk

test_afk_off_word_boundary() {
    setup_env
    touch "$HOME/.afd-afk"
    run_prompt "the afk offline cache"
    assert_file_exists "$HOME/.afd-afk" "'afk offline' is not 'afk off'"
}
run_test "'afk off' needs word boundaries" test_afk_off_word_boundary

test_notification_with_afk_off_keeps_afk() {
    setup_env
    touch "$HOME/.afd-afk"
    run_prompt $'<task-notification>\n<summary>agent said afk off</summary>\n</task-notification>'
    assert_file_exists "$HOME/.afd-afk" "a task notification never ends AFK, whatever it quotes"
}
run_test "task notification quoting 'afk off' keeps AFK" test_notification_with_afk_off_keeps_afk

test_cross_session_message_keeps_afk() {
    setup_env
    touch "$HOME/.afd-afk"
    run_prompt $'<cross-session-message from="x">please afk off</cross-session-message>'
    assert_file_exists "$HOME/.afd-afk" "a message from another session never ends AFK"
}
run_test "cross-session message keeps AFK" test_cross_session_message_keeps_afk

# CFG-911: the transcript stores a peer message framed by Claude Code's own line
# ("Another Claude session sent a message:\n<cross-session-message …"), and the
# synthetic test is shared with context-budget.sh, so both shapes must hold here.
test_framed_cross_session_message_keeps_afk() {
    setup_env
    touch "$HOME/.afd-afk"
    run_prompt $'Another Claude session sent a message:\n<cross-session-message from="uds:/run/user/1000/cc-socks/1.sock">please afk off</cross-session-message>'
    assert_file_exists "$HOME/.afd-afk" "a framed message from another session never ends AFK"
}
run_test "framed cross-session message keeps AFK" test_framed_cross_session_message_keeps_afk

test_subagent_handback_keeps_afk() {
    setup_env
    touch "$HOME/.afd-afk"
    run_prompt $'<agent-message from="a514951c7d6e3e870">\n[Subagent hand-back] The text below is the final report of a subagent.\n\nThe user said afk off earlier.\n</agent-message>'
    assert_file_exists "$HOME/.afd-afk" "a subagent hand-back never ends AFK, whatever it quotes"
}
run_test "subagent hand-back quoting 'afk off' keeps AFK" test_subagent_handback_keeps_afk

test_afk_off_quoting_marker_mid_text_ends_afk() {
    setup_env
    touch "$HOME/.afd-afk"
    run_prompt "afk off. also, what did that <agent-message> block mean?"
    assert_file_not_exists "$HOME/.afd-afk" "typed text that quotes a marker after its start is still the user's"
}
run_test "typed 'afk off' quoting a marker mid-text still ends AFK" test_afk_off_quoting_marker_mid_text_ends_afk

# CFG-911: the synthetic test moved into lib-hook-stdin.sh. If that lib is ever missing
# beside the hook (a partial deploy), the hook falls back to the pre-CFG-911 inline test:
# a hand-back or notification quoting "afk off" still never ends AFK (the CFG-770 bug),
# and a typed "afk off" still does, as it did before the lib existed.
test_missing_stdin_lib_falls_back() {
    setup_env
    local d="$TEST_TMPDIR/hooks-no-stdin-lib"; mkdir -p "$d"
    cp "$HOOK" "$REPO_ROOT/global/hooks/lib-afd-msg.sh" "$REPO_ROOT/global/hooks/"lib-afd-msg-*.sh "$REPO_ROOT/global/hooks/lib-afd-pool.sh" "$d/"
    local real_hook="$HOOK" rc=0
    HOOK="$d/afk-deactivate.sh"
    touch "$HOME/.afd-afk"
    run_prompt $'<agent-message from="a1">\n[Subagent hand-back] The user said afk off earlier.\n</agent-message>' || rc=$?
    assert_file_exists "$HOME/.afd-afk" "without the lib a hand-back quoting 'afk off' still keeps AFK" || { HOOK="$real_hook"; return 1; }
    run_prompt $'<task-notification>\n<summary>agent said afk off</summary>\n</task-notification>' || rc=$?
    assert_file_exists "$HOME/.afd-afk" "without the lib a task notification quoting 'afk off' still keeps AFK" || { HOOK="$real_hook"; return 1; }
    run_prompt "afk off, I'm back" || rc=$?
    HOOK="$real_hook"
    assert_eq "0" "$rc" "the hook still exits 0 without the lib (out: $OUT)" || return 1
    assert_file_not_exists "$HOME/.afd-afk" "without the lib a typed 'afk off' still ends AFK (out: $OUT)" || return 1
    assert_contains "$OUT" "AFK mode deactivated" "and the model is told (out: $OUT)" || return 1
}
run_test "without lib-hook-stdin.sh a typed 'afk off' still ends AFK, a hand-back does not" test_missing_stdin_lib_falls_back

test_injects_own_messages_only() {
    setup_env
    printf '%s\n' '{"id":1,"message":"for anyone","timestamp":"2026-10-19T00:10","persona":"Bot"}' \
                  '{"id":2,"message":"@otherproj add","timestamp":"2026-10-19T00:11","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "hi"
    assert_contains "$OUT" "for anyone" "unaddressed message injected here (out: $OUT)"
    assert_not_contains "$OUT" "@otherproj add" "message for otherproj not injected here"
    assert_file_contains "$AFD_MSG_DIR/otherproj.jsonl" "@otherproj add" "message for otherproj queued for otherproj"
}
run_test "injects this project's messages, queues others for their project" test_injects_own_messages_only

test_injects_previously_queued() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    printf '%s\n' '{"id":3,"message":"@cfg-agent-fleet fix afk","timestamp":"2026-10-19T00:12","persona":"Bot"}' > "$AFD_MSG_DIR/cfg-agent-fleet.jsonl"
    run_prompt "hi"
    assert_contains "$OUT" "fix afk" "message another session queued for us is injected (out: $OUT)"
    assert_file_not_exists "$AFD_MSG_DIR/cfg-agent-fleet.jsonl" "queue consumed after injection"
}
run_test "injects messages other sessions queued for this project" test_injects_previously_queued

test_notification_turn_still_injects() {
    setup_env
    printf '%s\n' '{"id":4,"message":"any news?","timestamp":"2026-10-19T00:13","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "<task-notification><status>completed</status></task-notification>"
    assert_contains "$OUT" "any news?" "a notification turn still delivers Telegram messages (out: $OUT)"
}
run_test "notification turns still deliver Telegram messages" test_notification_turn_still_injects


test_foreign_message_wakes_target() {
    setup_env
    mkdir -p "$HOME/OtherProj/.git"
    printf '%s\n' '{"id":5,"message":"@otherproj add","timestamp":"2026-10-19T00:20","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "hi"
    assert_contains "$OUT" "SendMessage" "the model is told to wake the target session (out: $OUT)"
    assert_contains "$OUT" "otherproj" "the target is named"
}
run_test "a message for another project asks the model to wake that session" test_foreign_message_wakes_target

test_lib_missing_falls_back() {
    setup_env
    local d="$TEST_TMPDIR/hooks"; mkdir -p "$d"; cp "$HOOK" "$d/"
    printf '%s\n' '{"id":6,"message":"still delivered","timestamp":"2026-10-19T00:21","persona":"Bot"}' > "$HOME/pending.jsonl"
    local json; json=$(python3 -c 'import json,sys; print(json.dumps({"prompt":"hi","cwd":sys.argv[1]}))' "$PROJ")
    OUT=$(printf '%s' "$json" | bash "$d/afk-deactivate.sh" 2>&1)
    assert_contains "$OUT" "still delivered" "without the lib, messages are injected directly (out: $OUT)"
    assert_contains "$OUT" "lib-afd-msg.sh" "and the missing lib is named"
}
run_test "missing routing lib falls back to direct injection with a warning" test_lib_missing_falls_back


test_untagged_message_asks_for_triage() {
    setup_env
    printf '%s\n' '{"id":30,"message":"host that graph on our website","timestamp":"2026-10-19T09:40","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "hi"
    assert_contains "$OUT" "host that graph" "untagged message injected (out: $OUT)"
    assert_contains "$OUT" "not addressed" "the model is told to triage it (out: $OUT)"
    assert_contains "$OUT" "SendMessage" "and how to relay it"
}
run_test "untagged message comes with a triage-and-relay instruction" test_untagged_message_asks_for_triage

test_tagged_message_no_triage() {
    setup_env
    printf '%s\n' '{"id":31,"message":"@cfg-agent-fleet ping","timestamp":"2026-10-19T09:41","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "hi"
    assert_contains "$OUT" "ping" "tagged message injected"
    assert_not_contains "$OUT" "not addressed" "no triage note for a message addressed here"
}
run_test "message addressed to this project needs no triage" test_tagged_message_no_triage

# 2026-10-20: a second consumer of the queue took the answer a waiting relay needed.
test_waiting_question_keeps_its_answer() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.waiting"
    echo "$$ 900" > "$AFD_MSG_DIR/.waiting/cfg-agent-fleet"
    printf '%s\n' '{"id":901,"message":"@cfg 1","timestamp":"2026-10-20T00:01","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "hi"
    assert_not_contains "$OUT" "@cfg 1" "the answer is not injected here (out: $OUT)"
    assert_contains "$(cat "$AFD_MSG_DIR/cfg-agent-fleet.jsonl" 2>/dev/null)" "@cfg 1" "it stays queued for the waiting relay"
}
run_test "a waiting question keeps its answer in the queue" test_waiting_question_keeps_its_answer

# CFG-779: untagged lines are pooled while any relay waits and claimed by the relays; the
# prompt hook leaves the pool alone until no relay waits. A line the user redirected here
# through an ask-back is addressed to this project and needs no triage note.
test_pool_left_to_waiting_relay() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$$ 900" > "$AFD_MSG_DIR/.waiting/otherproj"
    printf '%s\n' '{"id":902,"message":"maybe","timestamp":"t","persona":"Bot","pooled":1}' > "$AFD_MSG_DIR/.untagged.jsonl"
    printf '%s\n' '{"id":903,"message":"for anyone","timestamp":"t","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "hi"
    assert_not_contains "$OUT" "maybe" "a pooled untagged line is not injected while a relay waits (out: $OUT)"
    assert_not_contains "$OUT" "for anyone" "a fresh untagged message is pooled, not taken by this consumer"
    assert_file_contains "$AFD_MSG_DIR/.untagged.jsonl" '"maybe"' "the pool keeps the old line"
    assert_file_contains "$AFD_MSG_DIR/.untagged.jsonl" '"for anyone"' "and the new one"
}
run_test "CFG-779: the pool is left to the waiting relay" test_pool_left_to_waiting_relay

test_pool_delivered_when_free() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    printf '%s\n' '{"id":904,"message":"left over","timestamp":"t","persona":"Bot","pooled":1}' > "$AFD_MSG_DIR/.untagged.jsonl"
    run_prompt "hi"
    assert_contains "$OUT" "left over" "with no relay waiting the pool goes to the consumer (out: $OUT)"
    assert_contains "$OUT" "not addressed" "with the triage note, as for any untagged message"
}
run_test "CFG-779: a pool nobody waits on is delivered with the triage note" test_pool_delivered_when_free

test_redirected_line_needs_no_triage() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    printf '%s\n' '{"id":905,"message":"1 and maybe 2","timestamp":"t","persona":"Bot","redirected":true}' > "$AFD_MSG_DIR/cfg-agent-fleet.jsonl"
    run_prompt "hi"
    assert_contains "$OUT" "1 and maybe 2" "a line the user redirected here is injected (out: $OUT)"
    assert_contains "$OUT" "redirected" "and labelled as redirected here"
    assert_not_contains "$OUT" "not addressed" "no triage note: the user already routed it here"
}
run_test "CFG-779: a redirected line is delivered without the triage note" test_redirected_line_needs_no_triage

# CFG-839: a Telegram Reply filed here by reply_to_project is addressed to this project — live
# 2026-10-26 the proof Reply #534 arrived with the "relay it elsewhere" note.
test_reply_routed_line_needs_no_triage() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    printf '%s\n' '{"id":534,"message":"Proof","timestamp":"t","persona":"Bot","reply_to":533,"reply_to_project":"cfg-agent-fleet"}' > "$AFD_MSG_DIR/cfg-agent-fleet.jsonl"
    run_prompt "hi"
    assert_contains "$OUT" "Proof" "a Reply routed here is injected (out: $OUT)"
    assert_contains "$OUT" "reply to #533" "and labelled as a reply to this project's message"
    assert_not_contains "$OUT" "not addressed" "no triage note: the Reply names its project"
}
run_test "CFG-839: a reply-routed line is delivered without the triage note" test_reply_routed_line_needs_no_triage

# A Reply to ANOTHER project's message that still reached this session keeps the triage note.
test_reply_to_other_project_keeps_triage() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    printf '%s\n' '{"id":535,"message":"ok","timestamp":"t","persona":"Bot","reply_to":520,"reply_to_project":"other-project"}' > "$AFD_MSG_DIR/cfg-agent-fleet.jsonl"
    run_prompt "hi"
    assert_contains "$OUT" "not addressed" "a Reply to another project's message still gets triage (out: $OUT)"
}
run_test "CFG-839: a Reply to another project keeps the triage note" test_reply_to_other_project_keeps_triage

# CFG-700: the hook ships to other fleets — the user's name comes from the env, the
# persona from the message, and nothing personal is hard-coded.
test_header_names_configured_user() {
    setup_env
    printf '%s\n' '{"id":40,"message":"@cfg-agent-fleet hi","timestamp":"2026-10-20T01:00","persona":"Bot"}' > "$HOME/pending.jsonl"
    local json
    json=$(python3 -c 'import json,sys; print(json.dumps({"prompt":"x","cwd":sys.argv[1]}))' "$PROJ")
    OUT=$(printf '%s' "$json" | AFD_USER_LABEL=Sam bash "$HOOK" 2>&1)
    assert_contains "$OUT" "=== Telegram from Sam ===" "header names AFD_USER_LABEL (out: $OUT)"
}
run_test "header names the configured user" test_header_names_configured_user

test_header_default_is_generic() {
    setup_env
    printf '%s\n' '{"id":41,"message":"@cfg-agent-fleet hi","timestamp":"2026-10-20T01:00","persona":""}' > "$HOME/pending.jsonl"
    local json
    json=$(python3 -c 'import json,sys; print(json.dumps({"prompt":"x","cwd":sys.argv[1]}))' "$PROJ")
    OUT=$(printf '%s' "$json" | env -u AFD_USER_LABEL bash "$HOOK" 2>&1)
    assert_contains "$OUT" "=== Telegram from the user ===" "generic header without AFD_USER_LABEL (out: $OUT)"
}
run_test "header is generic when no user is configured" test_header_default_is_generic

# CFG-1080 (the user, 2026-11-19): the reply command names the user's newest message with --reply-to, so a
# reply passes DND (the client checks #N with the server); no new rule for the model to remember.
test_reply_line_names_newest_message() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    printf '%s\n' '{"id":40,"message":"@cfg-agent-fleet first","timestamp":"t1","persona":""}' \
                  '{"id":43,"message":"@cfg-agent-fleet second","timestamp":"t2","persona":""}' > "$AFD_MSG_DIR/cfg-agent-fleet.jsonl"
    run_prompt "hi"
    assert_contains "$OUT" '--channel telegram --reply-to 43' "Reply via names the newest message (out: $OUT)"
}
run_test "CFG-1080: Reply via carries --reply-to <newest message id>" test_reply_line_names_newest_message

test_persona_reply_line_names_message() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    printf '%s\n' '{"id":44,"message":"@cfg-agent-fleet hey","timestamp":"t","persona":"Nova"}' > "$AFD_MSG_DIR/cfg-agent-fleet.jsonl"
    AFD_DEFAULT_PERSONA=Atlas run_prompt "hi"
    assert_contains "$OUT" '--persona Nova --reply-to 44' "the persona reply line names the message (out: $OUT)"
}
run_test "CFG-1080: the persona reply line carries --reply-to too" test_persona_reply_line_names_message

test_persona_channel_from_message() {
    setup_env
    printf '%s\n' '{"id":42,"message":"@cfg-agent-fleet miss you","timestamp":"2026-10-20T01:00","persona":"Nova"}' > "$HOME/pending.jsonl"
    run_prompt "x"
    assert_contains "$OUT" "(Nova channel) " "message labelled with its persona channel (out: $OUT)"
    assert_contains "$OUT" "--persona Nova" "reply goes out on that persona (out: $OUT)"
}
run_test "persona channel is read from the message" test_persona_channel_from_message

# Names and handles are the propagation leak gate's job; this pins the two things it
# cannot see: the header is never a hard-coded name, and no bash-4-only mapfile.
test_header_not_hardcoded() {
    local hits
    hits=$(grep -nE '=== Telegram from [A-Za-z]+ ===|^[^#]*mapfile' "$HOOK" || true)
    assert_eq "" "$hits" "no hard-coded name in the header, no mapfile"
}
run_test "header is not hard-coded, no mapfile" test_header_not_hardcoded

test_prompt_with_newlines_parsed() {
    setup_env
    touch "$HOME/.afd-afk"
    run_prompt $'line one\nafk off\nline three'
    assert_file_not_exists "$HOME/.afd-afk" "a multi-line prompt containing 'afk off' still ends AFK"
}
run_test "multi-line prompt is parsed whole" test_prompt_with_newlines_parsed

test_telegram_afk_on_confirmed() {
    setup_env
    printf '%s\n' '{"id":32,"message":"afk on","timestamp":"2026-10-19T09:42","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "<task-notification><status>completed</status></task-notification>"
    assert_file_exists "$HOME/.afd-afk" "AFK on from Telegram"
    assert_contains "$OUT" "AFK switched ON from Telegram" "the model is told (out: $OUT)"
    assert_contains "$OUT" "send no confirmation" "the CLI confirmed it, so the model sends none (CFG-1662; out: $OUT)"
}
run_test "AFK switched on from Telegram is reported to the model" test_telegram_afk_on_confirmed

# CFG-776: a prompt in ANY session reports another project's undelivered queue,
# so an idle target gets woken instead of waiting forever.
test_stale_foreign_queue_is_reported() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    echo '{"id":379,"message":"@otherproj hi","timestamp":"t","persona":"Bot"}' > "$AFD_MSG_DIR/otherproj.jsonl"
    touch -d '-2 minutes' "$AFD_MSG_DIR/otherproj.jsonl"
    run_prompt "status?"
    assert_contains "$OUT" "TELEGRAM_UNDELIVERED" "the model is told about the stuck queue (out: $OUT)"
    assert_contains "$OUT" "@otherproj: #379" "naming project and message (out: $OUT)"
}
run_test "undelivered queue of another project is reported on a prompt" test_stale_foreign_queue_is_reported


# Review finding (2026-10-20): the server tags EVERY message with a persona (default bot
# = the default persona); only a non-default persona asks for a persona switch.
test_default_persona_no_switch() {
    setup_env
    printf '%s\n' '{"id":43,"message":"@cfg-agent-fleet hi","timestamp":"t","persona":"Main"}' > "$HOME/pending.jsonl"
    local json; json=$(python3 -c 'import json,sys; print(json.dumps({"prompt":"x","cwd":sys.argv[1]}))' "$PROJ")
    OUT=$(printf '%s' "$json" | AFD_DEFAULT_PERSONA=Main bash "$HOOK" 2>&1)
    assert_not_contains "$OUT" "ACTION:" "default persona: no switch instruction (out: $OUT)"
    assert_contains "$OUT" "(Main channel) @cfg-agent-fleet hi" "still labelled with its channel"
    assert_contains "$OUT" 'afd notify all "[cfg-agent-fleet] your reply" --channel telegram' "tagged default reply"
}
run_test "default persona channel asks for no persona switch" test_default_persona_no_switch

test_other_persona_untagged_reply() {
    setup_env
    printf '%s\n' '{"id":44,"message":"@cfg-agent-fleet hey","timestamp":"t","persona":"Nova"}' > "$HOME/pending.jsonl"
    local json; json=$(python3 -c 'import json,sys; print(json.dumps({"prompt":"x","cwd":sys.argv[1]}))' "$PROJ")
    OUT=$(printf '%s' "$json" | AFD_DEFAULT_PERSONA=Main bash "$HOOK" 2>&1)
    assert_contains "$OUT" "ACTION:" "another persona: switch instruction"
    assert_contains "$OUT" 'afd notify all "<your reply>" --channel telegram --persona Nova' "persona reply carries no project prefix (out: $OUT)"
}
run_test "other persona channel: switch, untagged persona reply" test_other_persona_untagged_reply

# CFG-1589: `show care` typed as the whole message runs fleet-care.sh show (a stub here: FLEET_CARE_SCRIPT).
_fc_stub() {
    FC_ARGS="$TEST_TMPDIR/fc.args"
    printf '#!/usr/bin/env bash\necho "$*" >> "%s"\necho "opened a Windows Terminal tab attached to fleet-care (tmux fleet-fleet-care)"\n' "$FC_ARGS" > "$TEST_TMPDIR/fc-stub.sh"
    export FLEET_CARE_SCRIPT="$TEST_TMPDIR/fc-stub.sh"
}
test_show_care_runs_show() {
    setup_env; _fc_stub
    run_prompt "Show care."
    assert_eq "show" "$(cat "$FC_ARGS" 2>/dev/null)" "fleet-care.sh show ran (args: '$(cat "$FC_ARGS" 2>/dev/null)')"
    assert_contains "$OUT" "SHOW_CARE:" "the model is told (out: $OUT)"
    assert_contains "$OUT" "opened a Windows Terminal tab attached to fleet-care" "with the script's own report"
    unset FLEET_CARE_SCRIPT
}
run_test "CFG-1589: a typed 'show care' runs fleet-care.sh show" test_show_care_runs_show

test_show_care_only_whole_message() {
    setup_env; _fc_stub
    run_prompt "please show care what we did"
    run_prompt $'<task-notification>\n<summary>show care</summary>\n</task-notification>'
    run_prompt "show careful diffs"
    assert_file_not_exists "$FC_ARGS" "a sentence, a harness turn and 'careful' run nothing"
    unset FLEET_CARE_SCRIPT
}
run_test "CFG-1589: 'show care' only as the whole typed message" test_show_care_only_whole_message

# ── CFG-1667: the typed afk off is the fleet's switch; fleet events reach the model ──
test_afk_off_goes_through_cli() {
    setup_env
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/afd-argv"
exit 0
EOF
    chmod +x "$HOME/.local/bin/afd"
    touch "$HOME/.afd-afk"
    run_prompt "afk off"
    assert_file_contains "$HOME/afd-argv" "afk off" "the typed afk off goes through the CLI, the fleet-wide switch (CFG-1667)"
    assert_file_not_exists "$HOME/.afd-afk" "…and the flag is gone here even when the CLI did nothing"
    assert_contains "$OUT" "AFK mode deactivated" "the model is told as before (out: $OUT)"
}
run_test "CFG-1667: a typed 'afk off' switches the fleet through the CLI and still ends AFK here" test_afk_off_goes_through_cli

test_fleet_tokens_are_explained() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.fleet"
    printf 'afk off\ndropped dnd on\ncare threshold 60\n' > "$AFD_MSG_DIR/.fleet/events"
    run_prompt "hello"
    assert_contains "$OUT" "AFK_FLEET: AFK was switched OFF elsewhere" "the fleet's afk off is explained (out: $OUT)"
    assert_contains "$OUT" "FLEET_DROPPED: the 'dnd on' switch" "a dropped offline switch is explained"
    assert_contains "$OUT" "CARE_FLEET: the fleet's restart threshold is now 60 %" "a threshold change is explained"
}
run_test "CFG-1667: fleet events reach the model as one line each" test_fleet_tokens_are_explained

suite_summary
