#!/usr/bin/env bash
# cfg-boundary-guard.sh — PreToolUse hook: the cross-project write boundary, and the write
# locks on the consent record (CFG-1770) and the box registry (CFG-1786).
#
# ONE policy, five tools. ~/.claude/* and <config-repo>/global/* are owned by the
# config repo. A session whose project is not the config repo may not write there,
# except the runtime allowlist below. Write, Edit, NotebookEdit and MultiEdit are judged
# by their path. Bash is judged by a HEURISTIC (CFG-674): the command text is parsed for
# write-ish constructs (lib-shell-scan.sh + lib-shell-write-cmds.sh), each target is
# resolved, and a target inside the owned area blocks. Before CFG-674 the hook returned on
# anything but Write/Edit, so `sed -i`, a heredoc, `tee`, `cp` or `git apply` wrote
# unguarded what the identical Edit call was refused.
#
# Detecting every write in arbitrary shell is undecidable. This raises the cost of an
# ACCIDENTAL breach; it does not close the class. Under-blocking is the designed
# failure mode: the Bash arm fires on every Bash call fleet-wide and a false block is a
# work stoppage, so anything the hook cannot resolve without running the command is
# skipped, never guessed at.
#
# SEEN: >, >>, N>, &>, >| ; tee ; sed -i/--in-place ; cp/install/ln/rsync destination
# and -t DIR ; every mv operand ; mkdir, touch, truncate ; dd of= ; git apply / patch
# via their +++ lines (file or heredoc) ; git checkout/restore/rm/mv pathspecs ;
# python open(path,'w'|'a'|'x') and Path(path).write_text/bytes literals ; bash -c '…'
# one level deep. ~ $HOME ${HOME} are expanded, ../ normalised, `cd` tracked across
# && ; | newline with subshell scope. Heredoc bodies and quoted strings are data.
# NOT SEEN: paths in other variables ($D/foo), command substitution, what a script or
# binary does internally (bash foo.sh, gpi, afd), xargs / find -exec, eval, rm, chmod,
# interpreters beyond the python literal forms, and any relative target after a cd the
# hook could not resolve.
#
# CONSENT RECORD (CFG-1770; the gap was found by the CFG-1764 security review):
# ~/.local/state/fleet-consent/ holds the owner's recorded answers (answers.jsonl), which
# every MG-OK gate trusts (lib-agent-gate.sh). Its only legitimate writer is the consent
# recorder — consent-record.sh / afd-ask.sh calling lib-agent-gate.sh `record` — a hook
# PROCESS, never a tool call. So a tool-call path that resolves (realpath: ~, ../, symlinks)
# into that dir is refused from EVERY session, the config repo's own included; the Bash arm
# refuses the same write constructs onto it, plus any `ln` whose SOURCE lies in it (link
# the record elsewhere, then write the link), plus — the CFG-1764 risk review's F1/F2 —
# what a copy or move creates UNDER its destination (DEST/basename(SRC) per source; a
# recursive copy of names the hook cannot know — `dir/.`, a glob, `-T`, rsync's `dir/` —
# into the record's dir or any ancestor of it), and python's two-argument literals
# (os.symlink/rename/replace/link, shutil.copy/copy2/copyfile/move/copytree). The text
# filter names the dir and its parent (`.local/state`). Reading stays free. The dir named
# by FLEET_CONSENT_LOG, when set, is locked as well, beside the default. NOT SEEN: a Bash
# command that reaches the dir through a PRE-EXISTING symlink without naming it, a
# contents-copy into a higher ancestor (`~/.local/`, `~`) or an archive extraction
# (tar, unzip, git clone) into the parent — the text filter skips them; rm (a denial, not
# a forgery); without jq the fallback parsers are first-match only; and everything the
# heuristic above skips.
#
# BOX REGISTRY (CFG-1786): ~/.local/state/fleet-boxes/<name>.json records each subagent box's
# container, worktree and write paths; the subagent guards (lib-agent-gate.sh) read it. Its
# writer is setup/scripts/testbox.sh (afx testbox new/rm/gc), whose own `>` runs inside the
# script — invisible to the Bash arm, so no allowlist is needed. Locked exactly like the consent
# record (the same code, kind `registry`), with two differences: `mkdir` / `install -d` pass
# (an empty dir forges no entry; the dir is made by hand on a fresh machine), and the dir named
# by TESTBOX_STATE_DIR, when set and absolute, is locked beside the default. The basename
# `fleet-boxes` is also the box worktrees' parent (~/.cache/fleet-boxes/), so a command naming a
# worktree takes the full scan (tens of ms) and is then allowed. This lock is the TRIPWIRE: the
# guards verify every box against podman (lib-agent-gate.sh box_verify), so a forged entry that
# gets past the text heuristic still widens nothing.
#
# Exit 2 + stderr = block. Exit 0 = allow.

INPUT=$(cat)

# Classify on the payload BEFORE "tool_input" first, so a Bash command whose TEXT
# contains '"tool_name":"Write"' is still handled as Bash; fall back to the whole
# payload so an unexpected key order can never switch the guard off.
_classify() {
    case "$1" in
        *'"tool_name":"Write"'*|*'"tool_name": "Write"'*)               TOOL=Write ;;
        *'"tool_name":"Edit"'*|*'"tool_name": "Edit"'*)                 TOOL=Edit ;;
        *'"tool_name":"MultiEdit"'*|*'"tool_name": "MultiEdit"'*)       TOOL=MultiEdit ;;
        *'"tool_name":"NotebookEdit"'*|*'"tool_name": "NotebookEdit"'*) TOOL=NotebookEdit ;;
        *'"tool_name":"Bash"'*|*'"tool_name": "Bash"'*)                 TOOL=Bash ;;
    esac
}
TOOL=""
_classify "${INPUT%%\"tool_input\"*}"
[[ -n "$TOOL" ]] || _classify "$INPUT"
[[ -n "$TOOL" ]] || exit 0

# ── The locked dirs: consent record (CFG-1770), box registry (CFG-1786) ──────

# _LOCKED_DIRS[i] is locked as kind _LOCKED_KINDS[i]: `consent` — the owner's recorded answers,
# written by the consent recorder only; `registry` — the fleet-testbox registry, written by
# testbox.sh only. Order matters for the message when one path is a parent of both (the
# consent dir, first, names it).
_LOCKED_DIRS=() _LOCKED_KINDS=()
_lock() { _LOCKED_DIRS+=("$1"); _LOCKED_KINDS+=("$2"); }
_lock "$HOME/.local/state/fleet-consent" consent
[[ -n "${FLEET_CONSENT_LOG:-}" && "$FLEET_CONSENT_LOG" == */* ]] && _lock "${FLEET_CONSENT_LOG%/*}" consent
_lock "$HOME/.local/state/fleet-boxes" registry
[[ "${TESTBOX_STATE_DIR:-}" == /?* ]] && _lock "${TESTBOX_STATE_DIR%/}" registry
# `podman` — the user's podman configuration (CFG-1786 round 4 A3): a mounts.conf there would add a mount to EVERY box,
# a storage.conf move its root; the gate admits only the mounts it has measured, so a change here is a tripwire too
_lock "$HOME/.config/containers" podman

# _locked_named TEXT → 0 when TEXT names a locked dir, or its parent (a copy INTO the parent can
# create the dir — F1), at all: the Bash text filter.
_locked_named() {
    local d p
    for d in "${_LOCKED_DIRS[@]}"; do
        [[ "$1" == *"${d##*/}"* ]] && return 0
        p="${d%/*}"
        [[ "$p" == */*/* && "$1" == *"${p#"${p%/*/*}"/}"* ]] && return 0
    done
    return 1
}

# Bash fast path, before any subprocess or repo detection: the owned area cannot be
# named without ".claude" or "global" in the text, a locked dir not without its name,
# and a target the hook could not resolve is skipped anyway. The two exceptions are git
# apply / patch, whose targets live inside the patch. Checked on the tool_input part of
# the payload only — transcript_path lives under ~/.claude on vanilla installs and would
# defeat it.
_NAMES_LOCKED=0
if [[ "$TOOL" == Bash ]]; then
    _TI="${INPUT#*\"tool_input\"}"
    _locked_named "$_TI" && _NAMES_LOCKED=1
    if [[ $_NAMES_LOCKED -eq 0 && "$_TI" != *".claude"* && "$_TI" != *global* \
          && "$_TI" != *apply* && "$_TI" != *patch* ]]; then
        exit 0
    fi
fi

# ── Who is asking, what is owned ─────────────────────────────────────────────

# Detect config repo dynamically (supports both agent-fleet and cfg-agent-fleet)
source "$(dirname "${BASH_SOURCE[0]}")/lib-detect-repo.sh" 2>/dev/null || true
CONFIG_REPO="${CONFIG_REPO:-$(_detect_config_repo 2>/dev/null || echo "$HOME/agent-fleet")}"
CONFIG_REPO_NAME="$(basename "$CONFIG_REPO")"

CLAUDE_DIR="$HOME/.claude/"
CFG_GLOBAL="$CONFIG_REPO/global/"

# The config repo's own sessions may write anywhere in the owned area — the consent lock
# below still applies to them.
# For CONFIG_REPO/* paths: CONFIG_REPO is the authoritative project identity.
# For ~/.claude/* paths: PROJECT_DIR/PWD (symlinks resolve to cfg, defeating git-based detection).
_PROJECT="${PROJECT_DIR:-$PWD}"
_CFG_SESSION=0
if [[ "$_PROJECT" == "$CONFIG_REPO" || "$_PROJECT" == "$CONFIG_REPO/"* ]]; then
    _CFG_SESSION=1
fi

# Allowlist: runtime state files that any project may write
CROSS_PROJECT_ALLOWLIST=(
    "$CLAUDE_DIR.active-persona"
    "$CLAUDE_DIR.last-audit-date"   # lrn step 7 marker, written from every project (CFG-796)
)

# _owned PATH [HOW] → 0 when PATH (absolute, ~ already expanded) is cfg-owned and not
# allowlisted. The owned dirs themselves count (cp INTO ~/.claude is a write there).
# The allowlist covers plain-file writes only: a symlink or directory at the path, or an
# `ln`/`mkdir` creating one, stays blocked — a planted symlink carried every later
# "marker" write into CLAUDE.md (Fable review 2026-10-21).
_owned() {
    local p="$1" how="${2:-}" a
    [[ "$p" == "$CLAUDE_DIR"* || "$p" == "${CLAUDE_DIR%/}" \
    || "$p" == "$CFG_GLOBAL"* || "$p" == "${CFG_GLOBAL%/}" ]] || return 1
    [[ -L "$p" || -d "$p" || "$how" == ln* || "$how" == mkdir* || "$how" == "install -d" ]] && return 0
    for a in "${CROSS_PROJECT_ALLOWLIST[@]}"; do
        [[ "$p" == "$a" ]] && return 1
    done
    return 0
}

# _block PATH [HOW] — HOW names the Bash construct; empty for the file tools.
_block() {
    if [[ -n "${2:-}" ]]; then
        echo "BLOCKED: $1 is owned by ${CONFIG_REPO_NAME} — this Bash command would write it via $2. Create a cross-project inbox item instead of editing directly. Rule: ~/.claude/* and ~/${CONFIG_REPO_NAME}/global/* are cfg-exclusive; Write, Edit, NotebookEdit and MultiEdit are refused there too, so a shell write is not a bypass." >&2
    else
        echo "BLOCKED: $1 is owned by ${CONFIG_REPO_NAME}. Create a cross-project inbox item instead of editing directly. Rule: ~/.claude/* and ~/${CONFIG_REPO_NAME}/global/* are cfg-exclusive." >&2
    fi
    exit 2
}

# ── Locked-dir check (CFG-1770 / CFG-1786) ───────────────────────────────────

# _real PATH → _RP: PATH with ~ expanded and canonicalised (symlinks followed, missing
# components allowed). Without realpath: the literal path, / noise collapsed — the direct
# spelling is still caught, symlink resolution is lost.
_real() {
    local p="${1/#\~/$HOME}"
    if _RP=$(realpath -m -- "$p" 2>/dev/null) && [[ -n "$_RP" ]]; then return 0; fi
    while [[ "$p" == *//* ]]; do p="${p//\/\//\/}"; done
    while [[ "$p" == *"/./"* ]]; do p="${p//\/.\//\/}"; done
    p="${p%/.}"; p="${p%/}"
    _RP="${p:-/}"
}

# _locked_init — the literal and the canonical form of every locked dir, each with its kind, computed once.
_LOCKED_PATS=() _LOCKED_PAT_KINDS=()
_locked_init() {
    local i
    [[ ${#_LOCKED_PATS[@]} -eq 0 ]] || return 0
    for i in "${!_LOCKED_DIRS[@]}"; do
        _LOCKED_PATS+=("${_LOCKED_DIRS[$i]%/}"); _LOCKED_PAT_KINDS+=("${_LOCKED_KINDS[$i]}")
        _real "${_LOCKED_DIRS[$i]}"; _LOCKED_PATS+=("${_RP%/}"); _LOCKED_PAT_KINDS+=("${_LOCKED_KINDS[$i]}")
    done
}

# _in_locked PATH → 0 when PATH resolves to a locked dir or anything below it; the dir hit is in _LOCK_HIT, its kind in _LOCK_KIND.
_in_locked() {
    local i
    _locked_init
    _real "$1"
    for i in "${!_LOCKED_PATS[@]}"; do
        if [[ "$_RP" == "${_LOCKED_PATS[$i]}" || "$_RP" == "${_LOCKED_PATS[$i]}/"* ]]; then
            _LOCK_HIT="${_LOCKED_PATS[$i]}"; _LOCK_KIND="${_LOCKED_PAT_KINDS[$i]}"; return 0
        fi
    done
    return 1
}

# _lock_block PATH [HOW] — the refusal for the locked dir hit (_LOCK_HIT / _LOCK_KIND); HOW names the Bash
# construct, empty for the file tools. The registry lets a bare `mkdir` / `install -d` through (CFG-1786).
_lock_block() {
    local via="" what="is"
    [[ "$_LOCK_KIND" == registry && ( "${2:-}" == mkdir || "${2:-}" == "install -d" ) ]] && return 0
    [[ -n "${2:-}" ]] && via=" — this Bash command would write it via $2"
    _real "$1"; [[ "$_LOCK_HIT" == "$_RP/"* ]] && what="is a parent of"
    if [[ "$_LOCK_KIND" == registry ]]; then
        echo "BLOCKED: $1 $what the fleet-testbox registry (${_LOCK_HIT}/)${via}. It records each subagent box's container, worktree and write paths, which the subagent guards (lib-agent-gate.sh) read; a tool call writing there would forge a box's grant. Only testbox.sh (afx testbox new/rm/gc), from inside the script, writes it. Reading it is allowed." >&2
    elif [[ "$_LOCK_KIND" == podman ]]; then
        echo "BLOCKED: $1 $what the user's podman configuration (${_LOCK_HIT}/)${via}. A mounts.conf or containers.conf there changes what every fleet-testbox box mounts, a storage.conf where podman keeps them; the subagent gate (lib-agent-gate.sh) admits a box only with the mounts it has measured, so this dir is locked like the box registry (CFG-1786). MG edits it by hand if podman needs it. Reading it is allowed." >&2
    else
        echo "BLOCKED: $1 $what the fleet consent record (${_LOCK_HIT}/)${via}. It holds the owner's recorded answers, which the MG-OK gates trust; only the consent recorder — the AskUserQuestion hook consent-record.sh (lib-agent-gate.sh record), a hook process — may write it, and a tool call writing there would forge an answer. Reading it is allowed." >&2
    fi
    exit 2
}

# ── File-tool arm (Write / Edit / NotebookEdit / MultiEdit) ──────────────────

if [[ "$TOOL" != Bash ]]; then
    FILE_PATH=""
    if command -v jq &>/dev/null; then
        FILE_PATH=$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null)
    else
        FILE_PATH=$(printf '%s' "$INPUT" | grep -oE '"(file_path|notebook_path)"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
    fi
    [ -z "$FILE_PATH" ] && exit 0
    _in_locked "$FILE_PATH" && _lock_block "$FILE_PATH"
    [[ $_CFG_SESSION -eq 1 ]] && exit 0
    RESOLVED_PATH="${FILE_PATH/#\~/$HOME}"
    _owned "$RESOLVED_PATH" && _block "$FILE_PATH"
    exit 0
fi

# ── Bash arm (CFG-674) ───────────────────────────────────────────────────────

CMD=""
if command -v jq &>/dev/null; then
    CMD=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)
else
    CMD=$(printf '%s' "$INPUT" | grep -oE '"command"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 \
          | sed 's/.*"command"[^"]*"\([^"]*\)"/\1/')
fi
[ -z "$CMD" ] && exit 0
# The config repo may write its own area; for its sessions only the locked dirs are left to judge.
[[ $_CFG_SESSION -eq 1 && $_NAMES_LOCKED -eq 0 ]] && exit 0

source "$(dirname "${BASH_SOURCE[0]}")/lib-shell-scan.sh"
if ! type _scan_text &>/dev/null; then
    echo "cfg-boundary-guard: lib-shell-scan.sh not deployed — Bash arm inactive, file-tool arm unaffected"
    exit 0
fi

# The scanner's callbacks: one call per resolved write target; one per `ln` source operand; one per
# recursive copy of unknown names under DEST (F1) — refused when DEST is a locked dir, inside one,
# or an ancestor of one, since the copy could carry the dir in.
_on_write_target() {
    _in_locked "$1" && _lock_block "$1" "$2"
    [[ $_CFG_SESSION -eq 0 ]] && _owned "$1" "$2" && _block "$1" "$2"
    return 0
}
_on_link_source() { _in_locked "$1" && _lock_block "$1" "$2"; return 0; }
_on_write_tree() {
    local i c
    _locked_init; _real "$1"
    for i in "${!_LOCKED_PATS[@]}"; do
        c="${_LOCKED_PATS[$i]}"
        if [[ "$_RP" == "$c" || "$_RP" == "$c/"* || ( "$_RP" != / && "$c" == "$_RP/"* ) ]]; then
            _LOCK_HIT="$c"; _LOCK_KIND="${_LOCKED_PAT_KINDS[$i]}"; _lock_block "$1" "$2 (a recursive copy of unknown names)"
        fi
    done
    return 0
}

_CWD="$_PROJECT"
_scan_text "$CMD"
_scan_interpreter_literals "$CMD"
exit 0
