#!/usr/bin/env bash
# afleet-ide-autostart.sh — `af ide autostart [on|off] [vscode|jetbrains]` (CFG-1120, MG Q-991-AUTOSTART, Q-1120-SWITCH):
# open the project in the IDE → the fleet session starts in its terminal, as plain Claude Code or Copilot would.
#
# VS Code: a folder-open task "Agent Fleet session" in the project's .vscode/tasks.json — the shape proven live on
# 2026-11-29 (docs/research/cfg1120-vscode-live-2026-11-29.md): `bash -lic af` in ${workspaceFolder}, runOn folderOpen,
# one instance. VS Code runs it only in a TRUSTED folder (Restricted Mode starts nothing and asks nothing). A NEW
# tasks.json is listed in the repo's .git/info/exclude so it is never committed; a tracked one gets the task and the user
# is told it is tracked (MG Q-1120-GIT). A tasks.json that is not plain JSON (comments, trailing commas) is never
# rewritten — the task is printed to paste instead (exit 3). `off` removes the task, and the file and its exclude lines
# when af made them. JetBrains: the Claude Code plugin's "Claude command" setting runs the terminal session; it is shown
# to set to `af` (writing the plugin's settings file is owed a live test on a machine with a JetBrains IDE, Q-1120-JB).
# Sourced by afleet-ide.sh for `autostart`; needs jq and git.

AFLEET_AUTOSTART_LABEL="Agent Fleet session"
AFLEET_AUTOSTART_MARK="# af ide autostart (CFG-1120)"

# The task, as JSON (one object)
_afleet_autostart_task() {
    jq -n --arg l "$AFLEET_AUTOSTART_LABEL" '{label: $l, type: "shell", command: "bash -lic af",
        options: {cwd: "${workspaceFolder}"}, runOptions: {runOn: "folderOpen", instanceLimit: 1},
        presentation: {panel: "dedicated", reveal: "always", focus: true, clear: false},
        isBackground: true, problemMatcher: [], detail: "Starts the Agent Fleet session (af ide autostart)"}'
}

# _afleet_autostart_root <dir> — the project root af would launch in: the nearest ancestor holding .claude/ and
# CLAUDE.md, else <dir> itself
_afleet_autostart_root() {
    local d; d="$(cd "$1" 2>/dev/null && pwd -P)" || return 1
    local c="$d"
    while [[ "$c" != "/" ]]; do
        [[ -d "$c/.claude" && -f "$c/CLAUDE.md" ]] && { printf '%s\n' "$c"; return 0; }
        c="$(dirname "$c")"
    done
    printf '%s\n' "$d"
}

# _afleet_autostart_on <root> — 0 written or already there, 3 not plain JSON (untouched), 1 write failed
_afleet_autostart_on() {
    local root="$1" f="$1/.vscode/tasks.json" task tmp new=0 tracked=0
    task="$(_afleet_autostart_task)" || return 1
    if [[ -f "$f" ]]; then
        if ! jq -e . "$f" >/dev/null 2>&1; then
            echo "af ide autostart: $f is not plain JSON (comments or trailing commas?) — left untouched. Add this task to its \"tasks\" list by hand:"
            printf '%s\n' "$task" | jq .
            return 3
        fi
        if jq -e --argjson t "$task" --arg l "$AFLEET_AUTOSTART_LABEL" '[.tasks[]? | select(.label == $l)] == [$t]' "$f" >/dev/null 2>&1; then
            echo "af ide autostart: vscode already on — $f"; return 0
        fi
    else
        mkdir -p "$root/.vscode" && printf '{"version": "2.0.0", "tasks": []}\n' > "$f" || return 1
        new=1
    fi
    tmp="$(mktemp "$root/.vscode/.tasks.XXXXXX")" || return 1
    jq --argjson t "$task" --arg l "$AFLEET_AUTOSTART_LABEL" \
        '.version //= "2.0.0" | .tasks = ([.tasks[]? | select(.label != $l)] + [$t])' "$f" > "$tmp" \
        && mv "$tmp" "$f" || { rm -f "$tmp"; echo "af ide autostart: could not write $f" >&2; return 1; }
    echo "af ide autostart: vscode on — the task \"$AFLEET_AUTOSTART_LABEL\" in $f"
    if git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        git -C "$root" ls-files --error-unmatch -- .vscode/tasks.json >/dev/null 2>&1 && tracked=1
        if (( tracked )); then
            echo "  .vscode/tasks.json is tracked by git: the change shows in git status — commit or revert it as you like."
        elif (( new )) && ! git -C "$root" check-ignore -q -- .vscode/tasks.json 2>/dev/null; then
            _afleet_autostart_exclude add "$root"
        fi
    fi
    echo "  Open the folder in VS Code and trust it: a 'Restricted Mode' label in the status bar → Trust (an untrusted folder"
    echo "  runs no automatic task and asks nothing); if VS Code asks to allow automatic tasks, allow them."
    echo "  Off again: af ide autostart off vscode"
}

# _afleet_autostart_exclude <add|remove> <root> — the marker line + the anchored pattern in .git/info/exclude
_afleet_autostart_exclude() {
    local root="$2" ex prefix pat
    ex="$(git -C "$root" rev-parse --git-path info/exclude 2>/dev/null)" || return 0
    [[ "$ex" == /* ]] || ex="$root/$ex"
    prefix="$(git -C "$root" rev-parse --show-prefix 2>/dev/null)"
    pat="/${prefix}.vscode/tasks.json"
    if [[ "$1" == add ]]; then
        mkdir -p "$(dirname "$ex")" && printf '%s\n%s\n' "$AFLEET_AUTOSTART_MARK" "$pat" >> "$ex" \
            && echo "  New file, kept out of git: listed in $(git -C "$root" rev-parse --git-path info/exclude)."
    elif [[ -f "$ex" ]]; then
        awk -v m="$AFLEET_AUTOSTART_MARK" -v p="$pat" '$0 == m { skip = 1; next } skip && $0 == p { skip = 0; next } { skip = 0; print }' \
            "$ex" > "$ex.afleet.tmp" && mv "$ex.afleet.tmp" "$ex"
    fi
}

# _afleet_autostart_off <root>
_afleet_autostart_off() {
    local root="$1" f="$1/.vscode/tasks.json" tmp
    [[ -f "$f" ]] || { echo "af ide autostart: vscode already off — no $f"; return 0; }
    jq -e . "$f" >/dev/null 2>&1 || { echo "af ide autostart: $f is not plain JSON — left untouched; remove the \"$AFLEET_AUTOSTART_LABEL\" task by hand"; return 3; }
    if ! jq -e --arg l "$AFLEET_AUTOSTART_LABEL" 'any(.tasks[]?; .label == $l)' "$f" >/dev/null 2>&1; then
        echo "af ide autostart: vscode already off — no \"$AFLEET_AUTOSTART_LABEL\" task in $f"; return 0
    fi
    if jq -e --arg l "$AFLEET_AUTOSTART_LABEL" '([.tasks[]? | select(.label != $l)] | length) == 0 and ((keys - ["version", "tasks"]) | length) == 0' "$f" >/dev/null 2>&1 \
        && ! git -C "$root" ls-files --error-unmatch -- .vscode/tasks.json >/dev/null 2>&1; then
        rm -f "$f"; rmdir "$root/.vscode" 2>/dev/null || true
        git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 && _afleet_autostart_exclude remove "$root"
        echo "af ide autostart: vscode off — removed $f (it held only the fleet task)"; return 0
    fi
    tmp="$(mktemp "$root/.vscode/.tasks.XXXXXX")" || return 1
    jq --arg l "$AFLEET_AUTOSTART_LABEL" '.tasks = [.tasks[]? | select(.label != $l)]' "$f" > "$tmp" && mv "$tmp" "$f" \
        || { rm -f "$tmp"; echo "af ide autostart: could not write $f" >&2; return 1; }
    echo "af ide autostart: vscode off — the task removed from $f, the other tasks kept"
}

_afleet_autostart_jetbrains() {
    echo "af ide autostart: JetBrains — set it once in the IDE: Settings → Tools → Claude Code [Beta] → Claude command: af"
    echo "  (IDE on Windows, fleet in WSL: wsl -d <distro> -- bash -lic \"af\"). The plugin's terminal button then starts the"
    echo "  fleet session. Nothing was written: the plugin's settings file is not set from here yet (CFG-1120, Q-1120-JB)."
}

# afleet_ide_autostart [on|off] [vscode|jetbrains] — 0 done, 2 usage, 3 refused (file left untouched), 1 failed
afleet_ide_autostart() {
    local usage="usage: af ide autostart [on|off] [vscode|jetbrains]" root f state
    command -v jq >/dev/null 2>&1 || { echo "af ide autostart: jq is required" >&2; return 1; }
    root="$(_afleet_autostart_root "${AFLEET_AUTOSTART_DIR:-$PWD}")" || { echo "$usage" >&2; return 2; }
    if (( $# == 0 )); then
        f="$root/.vscode/tasks.json"; state=off
        jq -e --arg l "$AFLEET_AUTOSTART_LABEL" 'any(.tasks[]?; .label == $l)' "$f" >/dev/null 2>&1 && state=on
        echo "af ide autostart for $root:"
        echo "  vscode: $state ($f)"
        echo "  jetbrains: set in the IDE — af ide autostart on jetbrains shows how"
        return 0
    fi
    [[ "$1" == on || "$1" == off ]] && (( $# <= 2 )) || { echo "$usage" >&2; return 2; }
    case "${2:-vscode}" in
        vscode)    if [[ "$1" == on ]]; then _afleet_autostart_on "$root"; else _afleet_autostart_off "$root"; fi ;;
        jetbrains) if [[ "$1" == on ]]; then _afleet_autostart_jetbrains
                   else echo "af ide autostart: JetBrains — clear the plugin's Claude command (Settings → Tools → Claude Code [Beta])"; fi ;;
        *)         echo "$usage" >&2; return 2 ;;
    esac
}
