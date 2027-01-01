#!/usr/bin/env bash
# lib-afd-late-fixtures.sh — server-row fixtures for the late-answer suites (CFG-1784). `lib-*`, so run.sh never runs
# it; a suite sources it after test-helpers.sh and after it set the sandbox HOME.
#
# The fixtures are the rows the AFD server holds, one `<id>.json` per row in $AFD_MOCK_ROWS (default $HOME/notifs), which
# lib-afd-mock-questions.py serves to the hooks as `afd message --id` and `afd questions`. A suite's mock afd adds
#     message|questions) exec python3 "$AFD_MOCK_PY" "$@" ;;
# (afd_fx_mock_afd writes such a mock). Rows are written exactly as the server writes them: a question row is the text
# afd-ask.sh sends (afd_ask_telegram_text over afd_ask_render — header line, question, numbered options), tagged with
# its project, type permission, created_at the server's UTC clock; an inbound row has the shape telegram.js gives the
# user's message (source telegram, type message, machine/channel all, never sent, tg_date = when HE sent it).
#   afd_fx_utc <epoch>                                     'YYYY-MM-DD HH:MM:SS' UTC, the server's form
#   afd_fx_question <id> <project> <created epoch> <tool_input json> [session id] [extra json]
#                                                          a question row + (unless AFD_FX_NOSAVE=1) the hook's saved input
#                                                          in the sandbox consent dir, through the real afd_late_save_input
#   afd_fx_inbound <id> <text> <sent epoch> [extra json]  the user's Telegram row (extra: {"reply_to": N, …})
#   afd_fx_reask <id> <project> <q> <created epoch>       the "[P] Re-ask of #q …" info row lib-afd-asked.sh sends
#   afd_fx_info <id> <project> <text> <created epoch>     any other "[P] …" info row a session sent
#   afd_fx_line <id>                                       the `afd messages` line of inbound row <id> (reply_to_project added
#                                                          from the replied-to row's tag, as the server's consume does)
#   afd_fx_mock_afd                                        $HOME/.local/bin/afd: messages serves $HOME/pending.jsonl once,
#                                                          notify numbers from #9000 and logs to $HOME/afd-calls.log,
#                                                          message/questions through the python mock; AFD_MOCK_PY exported

AFD_FX_HOOKS="${AFD_FX_HOOKS:-$REPO_ROOT/global/hooks}"
export AFD_MOCK_PY="${AFD_MOCK_PY:-$REPO_ROOT/setup/tests/lib-afd-mock-questions.py}"

afd_fx_dir() { echo "${AFD_MOCK_ROWS:-$HOME/notifs}"; }
afd_fx_utc() { python3 -I -c 'import datetime,sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc).strftime("%Y-%m-%d %H:%M:%S"))' "$1"; }

_afd_fx_write() {   # _afd_fx_write <id> <json>
    mkdir -p "$(afd_fx_dir)"
    printf '%s\n' "$2" > "$(afd_fx_dir)/$1.json"
}

afd_fx_question() {
    local id="$1" project="$2" at="$3" input="$4" sid="${5:-sid-$1}" extra="${6:-{\}}" text msg
    # shellcheck source=/dev/null
    source "$AFD_FX_HOOKS/lib-afd-late-bind.sh"
    text=$(afd_ask_render "{\"tool_input\":$input}")
    msg=$(afd_ask_telegram_text "$project" "$text" "reply to this message, or start with @${project:0:3} or #<its number>, while more than one question is open" "45 min")   # the HOW of afd-ask.sh (CFG-1782)
    _afd_fx_write "$id" "$(python3 -I -c 'import json,sys
d = {"id": int(sys.argv[1]), "machine": "all", "message": sys.argv[2], "priority": "high", "channel": "telegram", "type": "permission",
     "status": "delivered", "response": None, "source": "wsl", "reference_id": None, "persona": None, "tg_message_id": 500 + int(sys.argv[1]),
     "reply_to": None, "tg_date": None, "created_at": sys.argv[3], "updated_at": sys.argv[3], "delivered_at": sys.argv[3], "acknowledged_at": None}
d.update(json.loads(sys.argv[4])); print(json.dumps(d))' "$id" "$msg" "$(afd_fx_utc "$at")" "$extra")"
    [[ "${AFD_FX_NOSAVE:-}" == 1 ]] || afd_late_save_input "$id" "{\"session_id\":\"$sid\",\"tool_input\":$input}"
}

# afd_fx_many_questions <project> <first id> <count> <created epoch> — <count> question rows of <project> in one go (no saved
# inputs): the volume that makes a server view truncated (fleet.js QUESTIONS_MAX)
afd_fx_many_questions() {
    mkdir -p "$(afd_fx_dir)"
    python3 -I -c 'import json,sys
d, p, first, n, at = sys.argv[1:6]
for i in range(int(first), int(first) + int(n)):
    msg = "[%s] Question from Claude (AFK):\n\nQuestion ID: Q-BULK-%d\nBulk question %d?\n  1) yes\n  2) no\n\nReply with your answer as plain text. Reply d to decline.\nI wait 45 min, then go on with my own default; send re-ask to get the question back." % (p, i, i)
    json.dump({"id": i, "machine": "all", "message": msg, "priority": "high", "channel": "telegram", "type": "permission", "status": "delivered",
               "response": None, "source": "wsl", "reference_id": None, "persona": None, "tg_message_id": 500 + i, "reply_to": None, "tg_date": None,
               "created_at": at, "updated_at": at, "delivered_at": at, "acknowledged_at": None}, open("%s/%d.json" % (d, i), "w"))' \
        "$(afd_fx_dir)" "$1" "$2" "$3" "$(afd_fx_utc "$4")"
}

afd_fx_inbound() {
    local id="$1" text="$2" at="$3" extra="${4:-{\}}"
    _afd_fx_write "$id" "$(python3 -I -c 'import json,sys
d = {"id": int(sys.argv[1]), "machine": "all", "message": sys.argv[2], "priority": "normal", "channel": "all", "type": "message",
     "status": "acknowledged", "response": None, "source": "telegram", "reference_id": None, "persona": "Bot", "tg_message_id": None,
     "reply_to": None, "tg_date": sys.argv[3], "created_at": sys.argv[3], "updated_at": sys.argv[3], "delivered_at": None, "acknowledged_at": sys.argv[3]}
d.update(json.loads(sys.argv[4])); print(json.dumps(d))' "$id" "$text" "$(afd_fx_utc "$at")" "$extra")"
}

afd_fx_reask() {
    local id="$1" project="$2" q="$3" at="$4" qtext
    qtext=$(python3 -I -c 'import json,re,sys
m = json.load(open(sys.argv[1])).get("message", "")
m = m.split("Question from Claude (AFK):\n\n", 1)[-1]; print(m.split("\n\nReply with your answer", 1)[0])' "$(afd_fx_dir)/$q.json" 2>/dev/null)
    afd_fx_info "$id" "$project" "Re-ask of #$q (on testhost, asked 10:00, no answer within 45 min; $project went on with: a default):"$'\n\n'"$qtext"$'\n\n'"Reply to THIS message to answer; $project gets your answer as a Telegram message." "$at"
}

afd_fx_info() {
    local id="$1" project="$2" text="$3" at="$4"
    _afd_fx_write "$id" "$(python3 -I -c 'import json,sys
d = {"id": int(sys.argv[1]), "machine": "all", "message": "[%s] %s" % (sys.argv[2], sys.argv[3]), "priority": "normal", "channel": "telegram", "type": "info",
     "status": "delivered", "response": None, "source": "wsl", "reference_id": None, "persona": None, "tg_message_id": 500 + int(sys.argv[1]),
     "reply_to": None, "tg_date": None, "created_at": sys.argv[4], "updated_at": sys.argv[4], "delivered_at": sys.argv[4], "acknowledged_at": None}
print(json.dumps(d))' "$id" "$project" "$text" "$(afd_fx_utc "$at")")"
}

afd_fx_line() {
    python3 -I -c 'import json,os,re,sys
d = json.load(open(os.path.join(sys.argv[1], sys.argv[2] + ".json")))
line = {"id": d["id"], "message": d.get("message"), "timestamp": d.get("tg_date") or d.get("created_at"), "persona": d.get("persona"), "reply_to": d.get("reply_to")}
rt = d.get("reply_to")
if rt is not None:
    try:
        m = re.match(r"^\[([^\]\s]+)\]", json.load(open(os.path.join(sys.argv[1], str(rt) + ".json"))).get("message", ""))
        if m: line["reply_to_project"] = m.group(1).lower()
    except (OSError, ValueError): pass
print(json.dumps(line))' "$(afd_fx_dir)" "$1"
}

afd_fx_mock_afd() {
    mkdir -p "$HOME/.local/bin"
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
echo "$@" >> "$HOME/afd-calls.log"
case "$1" in
  messages) [[ -f "$HOME/pending.jsonl" ]] && { cat "$HOME/pending.jsonl"; rm -f "$HOME/pending.jsonl"; } ;;
  notify) n=$(( $(cat "$HOME/seq" 2>/dev/null || echo 8999) + 1 )); echo "$n" > "$HOME/seq"; echo "Notification #$n sent to all" ;;
  message|questions) exec python3 "$AFD_MOCK_PY" "$@" ;;
  poll) exit 1 ;;
esac
exit 0
EOF
    chmod +x "$HOME/.local/bin/afd"
}
