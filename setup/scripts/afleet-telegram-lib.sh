#!/usr/bin/env bash
# afleet-telegram-lib.sh — afleet's Telegram-to-inbox functions (CFG-238 / CFG-1091), moved out of afleet-lib.sh unchanged at
# its 600-line split (CFG-171, 2026-12-28). Sourced by afleet-lib.sh; every caller of afleet-lib.sh gets them as before.
# Tests: setup/tests/test-telegram-inbox.sh, test-afleet-cfg-held.sh.

# ── Telegram-to-inbox (CFG-238) ─────────────────────────────────────────────
# File one Telegram message for a project (CFG-1091): through inbox-file.sh into the
# per-project file, typed — the 11-03 items arrived untagged, which is what makes a
# queue undrainable (CFG-541). A leading "[fact]"/"[rule]"/"[work]"/"[fyi]" picks the
# type; default work. On any failure the legacy spillover keeps the message: every
# session still reads it, and a message that was never filed is gone.
_telegram_file_item() {
    local target="$1" msg="$2" today="$3" legacy="$4" itype="work" helper inbox_repo
    if [[ "$msg" =~ ^\[(fact|rule|work|fyi)\][[:space:]]*(.*)$ ]]; then
        itype="${BASH_REMATCH[1]}"; msg="${BASH_REMATCH[2]}"
    fi
    helper="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/inbox-file.sh"
    [[ -f "$helper" ]] || helper="$CONFIG_REPO/setup/scripts/inbox-file.sh"
    inbox_repo="$(dirname "$(dirname "$legacy")")"
    if ! { [[ -f "$helper" ]] && bash "$helper" --repo "$inbox_repo" --registry "$REGISTRY" \
            --project "$target" --type "$itype" --body "$msg" --source "Telegram $today" >/dev/null 2>&1; }; then
        echo "- [ ] **${target}** [${itype}] (P2; from Telegram ${today}): ${msg}" >> "$legacy"
    fi
}

# Check AFD for unprocessed Telegram messages and create inbox entries.
# Called pre-launch (0 LLM tokens). Messages with @project-name tags are
# routed to the named project; untagged or unknown tags go to cfg-agent-fleet.
# Testable: uses PATH for afd discovery, CONFIG_REPO for registry/inbox.
telegram_inbox_check() {
    command -v afd >/dev/null 2>&1 || return 0

    local raw_messages _afd_err _afd_rc=0
    _afd_err=$(mktemp 2>/dev/null || echo /dev/null)
    raw_messages=$(afd messages 2>"$_afd_err") || _afd_rc=$?
    if (( _afd_rc != 0 )); then
        # CFG-1664 (review H3): exit 2 = the client refused to poll because this machine has no fleet id (AFD_MACHINE in
        # ~/.afd-env) — say so once here instead of swallowing it; any other failure stays silent as before
        (( _afd_rc == 2 )) && echo "  Warning: $(head -n 1 "$_afd_err" 2>/dev/null)" >&2
        [[ "$_afd_err" != /dev/null ]] && rm -f "$_afd_err"
        return 0
    fi
    [[ "$_afd_err" != /dev/null ]] && rm -f "$_afd_err"
    [[ -z "$raw_messages" ]] && return 0

    # Build project name list from registry (lowercase for matching)
    local -A project_names=()
    while IFS='|' read -r name _path; do
        [[ -z "$name" ]] && continue
        local lower
        lower=$(echo "$name" | tr '[:upper:]' '[:lower:]')
        project_names["$lower"]="$name"
    done < <(parse_registry)

    local inbox_file="$INBOX_FILE"
    local count=0
    local -A routed_projects=()
    local today
    today=$(date +%Y-%m-%d)

    while IFS= read -r line; do
        [[ -z "$line" ]] && continue

        # Parse JSON — extract message field (lightweight, no jq dependency)
        local msg
        msg=$(echo "$line" | sed -n 's/.*"message":"\([^"]*\)".*/\1/p')
        [[ -z "$msg" ]] && continue

        # Extract @tag (first occurrence)
        local tag="" target="" clean_msg="$msg"
        if [[ "$msg" =~ @([a-zA-Z0-9_-]+) ]]; then
            tag="${BASH_REMATCH[1]}"
            local tag_lower
            tag_lower=$(echo "$tag" | tr '[:upper:]' '[:lower:]')
            if [[ -n "${project_names[$tag_lower]:-}" ]]; then
                target="${project_names[$tag_lower]}"
                # Remove @tag from message for cleaner inbox entry
                clean_msg=$(echo "$msg" | sed "s/@${tag}[[:space:]]*//" | sed 's/^[[:space:]]*//')
            fi
        fi

        # Fallback: no tag or unknown tag → cfg-agent-fleet
        if [[ -z "$target" ]]; then
            target="cfg-agent-fleet"
            clean_msg="$msg"
        fi

        _telegram_file_item "$target" "$clean_msg" "$today" "$inbox_file"
        ((count++)) || true
        routed_projects["$target"]=1
    done <<< "$raw_messages"

    if [[ $count -gt 0 ]]; then
        local project_list
        project_list=$(printf '%s\n' "${!routed_projects[@]}" | sort | paste -sd', ')
        printf '  📨 %d Telegram message(s) → inbox (%s)\n' "$count" "$project_list"
    fi
}
