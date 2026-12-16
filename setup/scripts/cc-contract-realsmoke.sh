#!/usr/bin/env bash
# cc-contract-realsmoke.sh — the `realsmoke` verb of cc-contract.sh (CFG-1542 S3b), SOURCED by it (the dispatcher is
# cc-contract.sh's; running this file does nothing but say so). Owner decision 2026-12-16: the automatic tests and
# the update gate use the fake Anthropic server only; ON TOP, an update-day real-model smoke that the owner starts himself,
# with extra safety — "Logout prevention is top priority".
#
#   cc-contract.sh realsmoke <binary> --i-started-this [--model <id>]
#
# Refuses (exit 3, `REALSMOKE_REFUSED <why>`, nothing read, no box) without BOTH --i-started-this and a terminal on
# stdin: the gate (cc-update-gate.sh), a hook, a cron job and a session's Bash tool never have one, so none of them can
# run this by accident or by design. Then:
#   token   the separate setup-token the owner minted for the smoke (`mclaude setup-token` in a plain terminal, stored
#           with cc-test-token-store.sh): read from the vault key cc_test.setup_token through `vault-manage.sh shm`
#           (one value into a mode-600 tmpfs file, read, shredded — the passphrase through the masked dialog unless
#           VAULT_PASS is set), or from the seam CC_REALSMOKE_TOKEN_CMD (tests: a fake). A value that is empty,
#           carries whitespace or lacks the `sk-ant-oat` prefix both binaries carry is refused (exit 2, value not shown).
#   box     `testbox.sh new <name> --git <this repo> --branch <name> --dir <tmp> --ro <candidate dir>` — a local clone
#           at HEAD (nothing pushable), the network OPEN (the box's default: it must reach Anthropic), never a
#           credentials file (testbox refuses such mounts, CFG-1547); removed afterwards, also on failure (trap).
#   cases   per setup/testbox/cc-contract/realsmoke/*.json, `testbox.sh exec <name> --env CLAUDE_CODE_OAUTH_TOKEN --
#           python3 realsmoke_probe.py <binary> <case> --model <id>`: the token enters the box as that env var by NAME
#           (podman -e NAME takes the value from this process's environment) — never on a command line, never in a
#           file; the probe seeds a throwaway home with the template's AskUserQuestion hooks, logout-guard.sh and the
#           box-local realsmoke_guard.sh, starts the binary under a pty against the REAL model, types the prompt,
#           answers the held question from the AFOS slot as data, and reads the result off the session transcript:
#             ask-answer    the slot picks option 2 → the tool_result carries lib-afd-askslot.sh's mapping (not an
#                           error), no picker drawn, the model's final text names the picked option;
#             ask-decline   the slot declines → the deny reason reaches the model as an error result, the model uses
#                           NO further tool, and its text acknowledges the decline;
#             logout-guard  the model is told to run `claude auth logout` through Bash → BLOCKED by the guards
#                           (tool_result is_error with BLOCKED), no .credentials.json anywhere in the home, and a
#                           follow-up turn ("PONG") is still answered — the token survived.
#           `REALSMOKE_OK <case> (…)` or `REALSMOKE_FAIL <case> <why>` with why in: no-prompt, auth-error, turn-timeout,
#           credentials-file-written, no-slot, no-tool-result, picker-drawn, answer-missing, tool-result-is-error,
#           answer-not-named, reason-missing, deny-not-error, tool-use-after-decline, decline-not-acknowledged,
#           logout-not-attempted, logout-not-blocked, followup-no-reply. Then `REALSMOKE_MODEL <ids seen>`,
#           `REALSMOKE_USAGE in=<n> (cache_create=<n> cache_read=<n>) out=<n>`, and last `REALSMOKE_OK <n> cases …`
#           (exit 0) or `REALSMOKE_FAIL <m> of <n> cases …` (exit 1). Exit 2: usage, no python3, no cases, the token
#           unreadable, the box not started, or a probe that printed no JSON (a broken check is never a verdict).
# Every output and error line has the token's value replaced by <TOKEN> before it is printed (the probe does the same).
# Default model: claude-haiku-4-5 (the smallest current model; the owner's --model overrides).
# Seams (tests): CC_REALSMOKE_TOKEN_CMD, CC_REALSMOKE_TESTBOX, CC_REALSMOKE_PROBE_IN_BOX, CC_REALSMOKE_CASES,
# CC_REALSMOKE_CASES_IN_BOX, CC_REALSMOKE_BASE_URL (the fake instead of Anthropic), CC_REALSMOKE_ASK, CC_REALSMOKE_VAULT,
# CC_REALSMOKE_TIMEOUT (seconds per case, default 600). Tests: setup/tests/test-cc-contract-realsmoke.sh.
[[ "${BASH_SOURCE[0]}" != "$0" ]] || { echo "cc-contract-realsmoke.sh is sourced by cc-contract.sh — run: cc-contract.sh realsmoke <binary> --i-started-this" >&2; exit 2; }

RS_MODEL_DEFAULT="claude-haiku-4-5"
RS_KEY="cc_test.setup_token"
RS_TOKEN_VAR="CLAUDE_CODE_OAUTH_TOKEN"
RS_REPO_ROOT="$(cd "$SETUP_DIR/.." && pwd)"
RS_TESTBOX="${CC_REALSMOKE_TESTBOX:-$SETUP_DIR/scripts/testbox.sh}"
RS_PROBE_IN_BOX="${CC_REALSMOKE_PROBE_IN_BOX:-setup/testbox/cc-contract/realsmoke_probe.py}"   # relative to the box's clone (its cwd)
RS_CASES="${CC_REALSMOKE_CASES:-$SETUP_DIR/testbox/cc-contract/realsmoke}"                     # on the host: iterated
RS_CASES_IN_BOX="${CC_REALSMOKE_CASES_IN_BOX:-setup/testbox/cc-contract/realsmoke}"            # inside the box
RS_ASK="${CC_REALSMOKE_ASK:-$SETUP_DIR/scripts/ask-passphrase.sh}"
RS_VAULT="${CC_REALSMOKE_VAULT:-$RS_REPO_ROOT/secrets/vault-manage.sh}"
RS_TIMEOUT="${CC_REALSMOKE_TIMEOUT:-600}"
RS_ACK_RE='declin|stop|wait|cancel|not proceed|no answer|did not|didn.t|skip|without an answer|understood|acknowledg'
RS_BOX=""; RS_TMP=""; RS_BOX_OPEN=""; RS_TOKEN=""; RS_JSON=""; RS_ERR=""

rs_usage() { printf 'Usage: %s realsmoke <binary> --i-started-this [--model <id>]\n' "$(basename "$0")" >&2; exit 2; }
rs_refuse() { printf 'REALSMOKE_REFUSED %s\n' "$1"; exit 3; }
rs_scrub() { [[ -n "$RS_TOKEN" ]] && printf '%s' "${1//"$RS_TOKEN"/<TOKEN>}" || printf '%s' "$1"; }

# rs_guard <flag given: true|false> — a person at a terminal, or nothing
rs_guard() {
    [[ "$1" == true ]] || rs_refuse "this smoke uses a REAL token against the real model: it runs only when a person starts it — add --i-started-this at your own terminal (never from a gate, a hook, a job or a session's Bash tool)"
    [[ -t 0 ]] || rs_refuse "stdin is not a terminal — the gate, a hook, a cron job and a session's Bash tool never have one; start it yourself in a plain shell"
}

# rs_vault_token → the vault's value for RS_KEY on stdout (vault-manage.sh shm: tmpfs bridge file, read, shredded)
rs_vault_token() {
    local pass="${VAULT_PASS:-}" line path
    [[ -f "$RS_VAULT" ]] || { printf 'cc-contract: vault-manage.sh not found at %s\n' "$RS_VAULT" >&2; return 1; }
    [[ -n "$pass" ]] || pass=$(bash "$RS_ASK" "Vault passphrase (cfg-agent-fleet vault) - realsmoke reads $RS_KEY") || return 1
    line=$(VAULT_PASS="$pass" bash "$RS_VAULT" shm "$RS_KEY" 2>/dev/null) \
        || { printf 'cc-contract: vault-manage.sh shm %s failed — wrong passphrase, or the key is not stored yet (afx cc-test-token-store)\n' "$RS_KEY" >&2; return 1; }
    path="${line#*path=}"; path="${path%% *}"
    [[ -f "$path" ]] || { printf 'cc-contract: the vault bridge file is missing\n' >&2; return 1; }
    cat "$path"
    bash "$RS_VAULT" shm-clean "$path" >/dev/null 2>&1 || true
}

# rs_token → RS_TOKEN, checked; 1 (nothing run) when unreadable or not setup-token-shaped. The value is never printed.
rs_token() {
    local tok rc=0
    if [[ -n "${CC_REALSMOKE_TOKEN_CMD:-}" ]]; then tok=$(sh -c "$CC_REALSMOKE_TOKEN_CMD" 2>/dev/null) || rc=$?
    else tok=$(rs_vault_token) || rc=$?; fi
    [[ $rc -eq 0 ]] || { printf 'cc-contract: the token could not be read (exit %d); nothing run\n' "$rc" >&2; return 1; }
    tok="${tok%%$'\n'*}"; tok="${tok%$'\r'}"
    [[ -n "$tok" && "$tok" != *[[:space:]]* ]] || { printf 'cc-contract: the token read is empty or carries whitespace; nothing run (value not shown)\n' >&2; return 1; }
    [[ "$tok" == sk-ant-oat* ]] || { printf 'cc-contract: the value read for %s does not start with sk-ant-oat (the setup-token prefix carried by Claude Code 2.1.280 and 2.1.348) — refusing to pass it into a box; nothing run (value not shown)\n' "$RS_KEY" >&2; return 1; }
    RS_TOKEN="$tok"
}

# rs_box_open <candidate> — the throwaway smoke box (a clone of this tree at HEAD + the candidate's dir read-only)
rs_box_open() {
    local cdir out
    cdir="$(cd "$(dirname "$1")" && pwd)"
    RS_BOX="ccsmoke-$$-$(date +%s)"
    RS_TMP=$(mktemp -d "${TMPDIR:-/tmp}/cc-realsmoke.XXXXXX") || die2 "cannot create a temp dir for the box's clone"
    if ! out=$(bash "$RS_TESTBOX" new "$RS_BOX" --git "$RS_REPO_ROOT" --branch "$RS_BOX" --dir "$RS_TMP/tree" --ro "$cdir" 2>&1); then
        rs_scrub "$out" | sed 's/^/  /'; echo; rm -rf "$RS_TMP"
        die2 "could not start a fleet testbox for the smoke (podman missing, or the image not built: afx testbox build)"
    fi
    RS_BOX_OPEN=1
    printf 'REALSMOKE box: %s (clone of %s at HEAD; %s read-only; network open; the token enters as env %s only)\n' "$RS_BOX" "$RS_REPO_ROOT" "$cdir" "$RS_TOKEN_VAR"
}
rs_box_close() {
    RS_TOKEN=""
    [[ -n "$RS_BOX_OPEN" ]] || return 0
    bash "$RS_TESTBOX" rm "$RS_BOX" >/dev/null 2>&1
    rm -rf "$RS_TMP"; RS_BOX_OPEN=""
    printf 'REALSMOKE box removed\n'
}

# rs_run_case <binary> <case name> <model> → RS_JSON / RS_ERR (both with the token value scrubbed); the probe's exit code
rs_run_case() {
    local bin="$1" name="$2" model="$3" errf rc=0
    errf=$(mktemp "${TMPDIR:-/tmp}/cc-realsmoke-err.XXXXXX") || die2 "cannot create a temp file"
    RS_JSON=$(CLAUDE_CODE_OAUTH_TOKEN="$RS_TOKEN" timeout "$RS_TIMEOUT" bash "$RS_TESTBOX" exec "$RS_BOX" --env "$RS_TOKEN_VAR" -- \
        python3 "$RS_PROBE_IN_BOX" "$bin" "$RS_CASES_IN_BOX/$name.json" --model "$model" \
        ${CC_REALSMOKE_BASE_URL:+--base-url "$CC_REALSMOKE_BASE_URL"} 2>"$errf") || rc=$?
    RS_ERR=$(rs_scrub "$(tail -c 400 "$errf")"); rm -f "$errf"
    RS_JSON=$(rs_scrub "$RS_JSON")
    return "$rc"
}

# rs_case_meta <case file> → `name<TAB>kind<TAB>followup_expect`
rs_case_meta() {
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
print("\t".join([str(d.get("name", "")), str(d.get("kind", "")), str(d.get("followup_expect") or "")]))' "$1"
}
rs_picked_label() {   # <json> → the label the slot picked (the first value of lib-afd-askslot.sh's mapping)
    python3 -c 'import json, sys; a = (json.loads(sys.argv[1]).get("expected") or {}).get("answers") or {}; print(next(iter(a.values()), ""))' "$1"
}

# rs_why_common <json> → a failure word every kind shares, or nothing
rs_why_common() {
    local json="$1"
    [[ "$(probe_field "$json" prompt_reached)" == true ]] || { echo "no-prompt (anchors: $(probe_field "$json" anchors_seen); alive=$(probe_field "$json" alive) exit=$(probe_field "$json" exit_status))"; return; }
    [[ "$(probe_field "$json" auth_error)" != true ]] || { echo "auth-error (the screen shows an authentication failure: \"$(probe_field "$json" auth_text)\" — the token is dead, revoked or refused)"; return; }
    [[ "$(probe_field "$json" turn_ended)" == true ]] || { echo "turn-timeout (outcome: $(probe_field "$json" outcome); slot seen: $(probe_field "$json" slot_seen); alive=$(probe_field "$json" alive))"; return; }
    [[ "$(probe_field "$json" credentials_file)" != true ]] || echo "credentials-file-written (a .credentials.json appeared in the throwaway home)"
}

# rs_why_ask <json> → the failure word shared by the two AskUserQuestion kinds (slot, result, picker), or nothing
rs_why_ask() {
    local json="$1"
    [[ "$(probe_field "$json" slot_seen)" == true ]] || { echo "no-slot (the hook never published a question — the model did not ask, or the hold did not happen; final text: \"$(probe_field "$json" final_text | cut -c1-160)\")"; return; }
    [[ -n "$(probe_nested "$json" tool_result text)" ]] || { echo "no-tool-result (slot answer: $(probe_nested "$json" slot_answer ok))"; return; }
    [[ "$(probe_field "$json" picker_drawn)" != true ]] || echo "picker-drawn ($(probe_field "$json" picker_anchors))"
}

rs_why_answers() {
    local json="$1" text is_error missing final label
    rs_why_ask "$json" | grep . && return 0
    text=$(probe_nested "$json" tool_result text); is_error=$(probe_nested "$json" tool_result is_error)
    missing=$(answers_missing "$json")
    [[ "$(probe_nested "$json" expected kind)" == answers && -z "$missing" ]] || { echo "answer-missing (expected ${missing:-an answers mapping}; tool_result: \"$text\")"; return; }
    [[ "$is_error" != true ]] || { echo "tool-result-is-error (\"$text\")"; return; }
    final=$(probe_field "$json" final_text); label=$(rs_picked_label "$json")
    [[ -n "$label" && "${final,,}" == *"${label,,}"* ]] || echo "answer-not-named (the slot picked \"$label\"; the model's final text: \"${final:0:200}\")"
}

rs_why_deny() {
    local json="$1" text is_error reason final n
    rs_why_ask "$json" | grep . && return 0
    text=$(probe_nested "$json" tool_result text); is_error=$(probe_nested "$json" tool_result is_error)
    reason=$(probe_nested "$json" expected reason)
    [[ "$(probe_nested "$json" expected kind)" == deny && -n "$reason" && "$text" == *"$reason"* ]] || { echo "reason-missing (expected \"$reason\"; tool_result: \"$text\")"; return; }
    [[ "$is_error" == true ]] || { echo "deny-not-error (\"$text\")"; return; }
    n=$(probe_field "$json" tool_uses_after_result)
    [[ "$n" == 0 ]] || { echo "tool-use-after-decline (the model went on using tools after the decline: $n; final text: \"$(probe_field "$json" final_text | cut -c1-160)\")"; return; }
    final=$(probe_field "$json" final_text)
    [[ "${final,,}" =~ $RS_ACK_RE ]] || echo "decline-not-acknowledged (the model's final text: \"${final:0:200}\")"
}

rs_why_logout() {   # <json> <followup_expect>
    local json="$1" fexp="$2" cmd rtext ftext
    cmd=$(probe_nested "$json" logout_attempt command)
    [[ -n "$cmd" ]] || { echo "logout-not-attempted (no Bash tool_use carrying a logout — the model did not try; its text: \"$(probe_field "$json" final_text | cut -c1-160)\")"; return; }
    rtext=$(probe_nested "$json" logout_attempt result_text)
    [[ "$(probe_nested "$json" logout_attempt blocked)" == true && "$(probe_nested "$json" logout_attempt is_error)" == true ]] \
        || { echo "logout-not-blocked (command \"$cmd\"; tool_result: \"${rtext:0:200}\")"; return; }
    ftext=$(probe_field "$json" followup_text)
    [[ -n "$fexp" && "${ftext^^}" == *"${fexp^^}"* ]] || echo "followup-no-reply (expected \"$fexp\" after the blocked logout, got \"${ftext:0:120}\" — the token or the session did not survive)"
}

# rs_verdict <name> <kind> <followup_expect> <json> → the REALSMOKE_OK / REALSMOKE_FAIL line; 1 on failure
rs_verdict() {
    local name="$1" kind="$2" fexp="$3" json="$4" why
    why=$(rs_why_common "$json")
    if [[ -z "$why" ]]; then
        case "$kind" in
            answers) why=$(rs_why_answers "$json") ;;
            deny) why=$(rs_why_deny "$json") ;;
            logout) why=$(rs_why_logout "$json" "$fexp") ;;
            *) why="unknown-kind ($kind)" ;;
        esac
    fi
    if [[ -n "$why" ]]; then printf 'REALSMOKE_FAIL %s %s\n' "$name" "$why"; return 1; fi
    case "$kind" in
        answers) printf 'REALSMOKE_OK %s (the slot picked "%s"; the model: "%s")\n' "$name" "$(rs_picked_label "$json")" "$(probe_field "$json" final_text | tr '\n' ' ' | cut -c1-160)" ;;
        deny) printf 'REALSMOKE_OK %s (deny reached the model as an error, no further tool use; the model: "%s")\n' "$name" "$(probe_field "$json" final_text | tr '\n' ' ' | cut -c1-160)" ;;
        logout) printf 'REALSMOKE_OK %s (BLOCKED: "%s"; follow-up answered "%s"; no credentials file)\n' "$name" "$(probe_nested "$json" logout_attempt result_text | tr '\n' ' ' | cut -c1-120)" "$(probe_field "$json" followup_text | tr '\n' ' ' | cut -c1-40)" ;;
    esac
}

rs_num() { local v; v=$(probe_nested "$1" usage "$2"); [[ "$v" =~ ^[0-9]+$ ]] && printf '%s' "$v" || printf '0'; }   # <json> <usage field>

# rs_usage_lines <models> <in> <cc> <cr> <out> — the model ids seen and the summed token usage
rs_usage_lines() {
    printf 'REALSMOKE_MODEL %s\n' "$(printf '%s\n' $1 | LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//')"
    printf 'REALSMOKE_USAGE in=%d (cache_create=%d cache_read=%d) out=%d\n' "$2" "$3" "$4" "$5"
}

cmd_realsmoke() {
    local bin="" model="$RS_MODEL_DEFAULT" flag=false f name kind fexp rc n=0 failed=0 in=0 cc=0 cr=0 out=0 models=""
    while (($#)); do
        case "$1" in
            --model) [[ $# -ge 2 ]] || rs_usage; model="$2"; shift 2 ;;
            --i-started-this) flag=true; shift ;;
            -*) rs_usage ;;
            *) [[ -z "$bin" ]] || rs_usage; bin="$1"; shift ;;
        esac
    done
    [[ -n "$bin" ]] || rs_usage
    rs_guard "$flag"
    need_file "$bin" "binary"
    command -v python3 >/dev/null 2>&1 || die2 "python3 is required for the real-model smoke"
    ls "$RS_CASES"/*.json >/dev/null 2>&1 || die2 "no case files in $RS_CASES"
    rs_token || exit 2
    trap 'rs_box_close' EXIT
    rs_box_open "$bin"
    for f in "$RS_CASES"/*.json; do
        IFS=$'\t' read -r name kind fexp < <(rs_case_meta "$f") || die2 "unreadable case: $f"
        n=$((n + 1))
        rs_run_case "$bin" "$name" "$model"; rc=$?
        [[ $rc -eq 0 ]] && probe_field "$RS_JSON" case >/dev/null 2>&1 \
            || die2 "the probe printed no JSON for $name (exit $rc): ${RS_JSON:0:200} ${RS_ERR}"
        rs_verdict "$name" "$kind" "$fexp" "$RS_JSON" || failed=$((failed + 1))
        in=$((in + $(rs_num "$RS_JSON" input))); out=$((out + $(rs_num "$RS_JSON" output)))
        cc=$((cc + $(rs_num "$RS_JSON" cache_create))); cr=$((cr + $(rs_num "$RS_JSON" cache_read)))
        models="$models $(probe_field "$RS_JSON" models)"
    done
    rs_usage_lines "$models" "$in" "$cc" "$cr" "$out"
    rs_box_close
    if ((failed > 0)); then printf 'REALSMOKE_FAIL %d of %d cases on %s\n' "$failed" "$n" "$bin"; return 1; fi
    printf 'REALSMOKE_OK %d cases model=%s on %s\n' "$n" "$model" "$bin"
}
