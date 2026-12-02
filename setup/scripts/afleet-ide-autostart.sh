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
# `on vscode` and a yes to the offer also install the Claude Code VS Code extension where the session needs it
# (CFG-1155, the section below). Sourced by afleet-ide.sh for `autostart`; needs jq and git.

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

# ── CFG-1155: the Claude Code extension, installed where the session needs it (MG: "it asks users to install stuff
# when instead agent fleet could do it for them") ──
# `on vscode` and a yes to the offer run _afleet_autostart_extension once. On WSL the Windows VS Code (`code` on PATH
# when it lies under the Windows mount, else <users>/*/AppData/Local/Programs/Microsoft VS Code/bin/code) gets
# anthropic.claude-code AND the WSL extension, and the newest VS Code server in ~/.vscode-server gets anthropic.claude-code
# through its code-server — the extension must run on the WSL side for the session to connect (both CLIs proven by hand,
# docs/research/cfg1120-vscode-live-2026-11-29.md). Elsewhere `code` on PATH (macOS: the app bundle's) gets
# anthropic.claude-code. --list-extensions first, only what is missing is installed, every outcome is said in one line
# per side, and nothing here ever fails the task write.
AFLEET_AUTOSTART_EXT="anthropic.claude-code"
AFLEET_AUTOSTART_EXT_WSL="ms-vscode-remote.remote-wsl"

# the first `code` on PATH (AFLEET_AUTOSTART_PATH in tests), else the macOS app bundle's; nothing when there is none
_afleet_autostart_code_cli() {
    local -a dirs; local d
    IFS=: read -r -a dirs <<< "${AFLEET_AUTOSTART_PATH-$PATH}"
    for d in "${dirs[@]}"; do [[ -n "$d" && -x "$d/code" ]] && { printf '%s\n' "$d/code"; return 0; }; done
    d="${AFLEET_IDE_MAC_APPS:-/Applications}/Visual Studio Code.app/Contents/Resources/app/bin/code"
    [[ -x "$d" ]] && printf '%s\n' "$d"
    return 0
}

# on WSL: the Windows VS Code's CLI — `code` on PATH when it lies under the Windows mount, else the per-user install
_afleet_autostart_win_code_cli() {
    local c; c="$(_afleet_autostart_code_cli)"
    if [[ -n "$c" ]] && _afleet_ide_dir_is_windows "$c"; then printf '%s\n' "$c"; return 0; fi
    for c in "${AFLEET_IDE_WIN_USERS:-/mnt/c/Users}"/*/AppData/Local/Programs/Microsoft\ VS\ Code/bin/code; do
        [[ -x "$c" ]] && { printf '%s\n' "$c"; return 0; }
    done
    return 0
}

# the newest VS Code server in ~/.vscode-server (one per VS Code build, both layouts; they share one extensions dir)
_afleet_autostart_code_server() {
    local f newest=""
    for f in "$HOME/.vscode-server"/bin/*/bin/code-server "$HOME/.vscode-server"/cli/servers/*/server/bin/code-server; do
        [[ -x "$f" ]] || continue
        [[ -z "$newest" || "$f" -nt "$newest" ]] && newest="$f"
    done
    [[ -n "$newest" ]] && printf '%s\n' "$newest"
    return 0
}

# _afleet_autostart_code_run <cli> <args…> — bounded: a VS Code CLI that hangs must not hang setup
_afleet_autostart_code_run() {
    if command -v timeout >/dev/null 2>&1; then timeout "${AFLEET_AUTOSTART_CODE_TIMEOUT:-180}" "$@"; else "$@"; fi
}

# _afleet_autostart_ext_side <label> <cli> <id>… — one line: installed …; already there: …; could not install … (why)
_afleet_autostart_ext_side() {
    local label="$1" cli="$2" have out rc id done="" there="" failed="" byhand="" line=""; shift 2
    if ! have="$(_afleet_autostart_code_run "$cli" --list-extensions 2>&1)"; then
        rc=$?; echo "  $label: could not list its extensions ($(printf '%s\n' "$have" | grep -v '^$' | head -1 | grep . || echo "exit $rc")) — by hand: $(printf '%q' "$cli")$(printf ' --install-extension %s' "$@")"
        return 0
    fi
    have="${have//$'\r'/}"
    for id in "$@"; do
        if grep -qixF "$id" <<< "$have"; then there+="${there:+, }$id"; continue; fi
        if out="$(_afleet_autostart_code_run "$cli" --install-extension "$id" 2>&1)"; then done+="${done:+, }$id"
        else rc=$?; failed+="${failed:+; }could not install $id ($(printf '%s\n' "$out" | grep -v '^$' | head -1 | grep . || echo "exit $rc"))"; byhand+=" --install-extension $id"; fi
    done
    [[ -n "$done" ]] && line+="installed $done"
    [[ -n "$there" ]] && line+="${line:+; }already there: $there"
    if [[ -n "$failed" ]]; then line+="${line:+; }$failed — by hand: $(printf '%q' "$cli")$byhand"; else line+=" — $cli"; fi
    echo "  $label: $line"
}

# _afleet_autostart_extension — the extension on every side this machine has; reports, never fails (always 0)
_afleet_autostart_extension() {
    local cli srv
    echo "af ide autostart: Claude Code extension ($AFLEET_AUTOSTART_EXT) — the session connects to VS Code through it:"
    if afleet_ide_is_wsl; then
        cli="$(_afleet_autostart_win_code_cli)"
        if [[ -n "$cli" ]]; then _afleet_autostart_ext_side "Windows VS Code" "$cli" "$AFLEET_AUTOSTART_EXT" "$AFLEET_AUTOSTART_EXT_WSL"
        else echo "  Windows VS Code: no \`code\` CLI found (PATH, ${AFLEET_IDE_WIN_USERS:-/mnt/c/Users}/*/AppData/Local/Programs/Microsoft VS Code/bin) — in VS Code on Windows, Extensions view: install \"WSL\" ($AFLEET_AUTOSTART_EXT_WSL) and \"Claude Code\" ($AFLEET_AUTOSTART_EXT)"; fi
        srv="$(_afleet_autostart_code_server)"
        if [[ -n "$srv" ]]; then _afleet_autostart_ext_side "WSL VS Code server" "$srv" "$AFLEET_AUTOSTART_EXT"
        else
            echo "  WSL VS Code server: none yet in ~/.vscode-server (VS Code has not opened a WSL folder on this machine). Open a project from WSL"
            echo "    once — \`code .\` or \"Reopen Folder in WSL\" — then run \`af ide autostart on vscode\` again, or by hand:"
            echo "    ~/.vscode-server/bin/<commit>/bin/code-server --install-extension $AFLEET_AUTOSTART_EXT"
        fi
    else
        cli="$(_afleet_autostart_code_cli)"
        if [[ -n "$cli" ]]; then _afleet_autostart_ext_side "VS Code" "$cli" "$AFLEET_AUTOSTART_EXT"
        else echo "  VS Code: no \`code\` CLI found on PATH — in VS Code, Extensions view: install \"Claude Code\" ($AFLEET_AUTOSTART_EXT); or, once \`code\` is on PATH: code --install-extension $AFLEET_AUTOSTART_EXT"; fi
    fi
    echo "  Only the folder-trust click in VS Code stays manual."
    return 0
}

# ── Setup's one-time offer (slice 2, MG Q-1120-SWITCH) — a yes covers every registered project (MG Q-1120-ALL) ──
# The answer is kept per machine, because which IDEs are installed is per machine: lines vscode=yes|no,
# jetbrains=yes|no in ~/.local/state/agent-fleet/ide-autostart. new-project.sh reads it, so a yes reaches new projects.

_afleet_autostart_state_file() {
    if [[ -n "${AFLEET_AUTOSTART_STATE:-}" ]]; then printf '%s\n' "$AFLEET_AUTOSTART_STATE"; return; fi
    printf '%s\n' "${XDG_STATE_HOME:-$HOME/.local/state}/agent-fleet/ide-autostart"
}

# afleet_ide_autostart_answer <vscode|jetbrains> → yes | no | nothing when never asked
afleet_ide_autostart_answer() { sed -n "s/^$1=//p" "$(_afleet_autostart_state_file)" 2>/dev/null | tail -1; }

_afleet_autostart_remember() {   # <ide> <yes|no>
    local f; f="$(_afleet_autostart_state_file)"
    mkdir -p "$(dirname "$f")" || return 1
    { grep -v "^$1=" "$f" 2>/dev/null; printf '%s=%s\n' "$1" "$2"; } > "$f.tmp" && mv "$f.tmp" "$f"
}

# The IDEs installed on this machine, one per line (vscode, jetbrains): `code` on PATH or VS Code's user/server dir;
# JetBrains' config dir; on WSL also an install on the Windows side
afleet_ide_installed() {
    local win="${AFLEET_IDE_WIN_USERS:-/mnt/c/Users}" d code=0 IFS=:
    for d in ${AFLEET_AUTOSTART_PATH-$PATH}; do [[ -n "$d" && -x "$d/code" ]] && code=1; done
    unset IFS
    if (( code )) || [[ -d "$HOME/.vscode-server" || -d "$HOME/.vscode" || -d "${AFLEET_IDE_MAC_APPS:-/Applications}/Visual Studio Code.app" ]] \
        || { afleet_ide_is_wsl && compgen -G "$win/*/AppData/Local/Programs/Microsoft VS Code/Code.exe" >/dev/null; }; then
        echo vscode
    fi
    if [[ -d "$HOME/.config/JetBrains" || -d "$HOME/.local/share/JetBrains" || -d "$HOME/Library/Application Support/JetBrains" ]] \
        || { afleet_ide_is_wsl && compgen -G "$win/*/AppData/Roaming/JetBrains" >/dev/null; }; then
        echo jetbrains
    fi
    return 0
}

# The registered projects on this machine, one dir per line — af's own resolver (parse_registry), dirs that exist
_afleet_autostart_projects() {
    local here repo reg; here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; repo="$(cd "$here/../.." && pwd)"
    reg="${AFLEET_AUTOSTART_REGISTRY:-$repo/registry.md}"
    [[ -f "$reg" && -f "$here/afleet-lib.sh" ]] || return 0
    REGISTRY="$reg" CONFIG_REPO="$repo" bash -c 'source "$1"; parse_registry' _ "$here/afleet-lib.sh" 2>/dev/null \
        | while IFS='|' read -r _ d; do [[ -d "$d" ]] && (cd "$d" && pwd -P); done | awk '!seen[$0]++'
}

# A yes for VS Code: the extension once for the machine, then the task into every registered project on this
# machine, one summary instead of N reports
_afleet_autostart_all() {
    local d out rc n=0 tracked="" refused=""
    _afleet_autostart_extension
    while IFS= read -r d; do
        out="$(_afleet_autostart_on "$d" 2>&1)"; rc=$?
        if (( rc == 0 )); then n=$((n + 1)); [[ "$out" == *"is tracked by git"* ]] && tracked+="    $d"$'\n'
        else refused+="    $d"$'\n'; fi
    done < <(_afleet_autostart_projects)
    echo "af ide autostart: vscode on in $n project(s) — opening one in VS Code starts the fleet session."
    [[ -n "$tracked" ]] && printf '  .vscode/tasks.json is tracked by git in (commit or revert as you like):\n%s' "$tracked"
    [[ -n "$refused" ]] && printf '  not written (a tasks.json with comments, or not writable) — run af ide autostart on vscode there to see the task to paste:\n%s' "$refused"
    echo "  VS Code runs it only in a trusted folder: 'Restricted Mode' in the status bar → Trust; allow automatic tasks if asked."
    echo "  New projects get it too. Off for one project: af ide autostart off vscode"
}

_afleet_autostart_tty() {
    case "${AFLEET_AUTOSTART_INTERACTIVE:-}" in 1) return 0 ;; 0) return 1 ;; esac
    [[ -t 0 && "${NON_INTERACTIVE:-false}" != true ]]
}

# afleet_ide_autostart_offer — asks once per IDE found on this machine; always 0, it never fails a setup
afleet_ide_autostart_offer() {
    local i new="" names="" ans n asked=""
    command -v jq >/dev/null 2>&1 || return 0
    for i in $(afleet_ide_installed); do
        if [[ -n "$(afleet_ide_autostart_answer "$i")" ]]; then asked+="$i=$(afleet_ide_autostart_answer "$i") "
        else new+="$i "; names+="${names:+ and }$([[ $i == vscode ]] && echo "VS Code" || echo "a JetBrains IDE")"; fi
    done
    if [[ -z "$new" ]]; then
        [[ -n "$asked" ]] && echo "af ide autostart: asked before (${asked% } in $(_afleet_autostart_state_file)) — per project: af ide autostart on|off"
        return 0
    fi
    if ! _afleet_autostart_tty; then
        for i in $new; do echo "af ide autostart: $names found — to start the fleet session whenever a project opens in it: af ide autostart on $i (not asked: no terminal)"; done
        return 0
    fi
    n="$(_afleet_autostart_projects | wc -l | tr -d ' ')"
    printf '%s found on this machine. Start the Agent Fleet session by itself whenever you open a project in it?\n' "$names"
    if [[ " $new " == *" vscode "* ]]; then
        if (( n > 0 )); then printf '  (writes the folder-open task into your %s registered project(s) and every new project, kept out of git)\n' "$n"
        else printf '  (every new project gets the folder-open task, kept out of git)\n'; fi
    fi
    printf '[y/N]: '; read -r ans || ans=""; echo
    if [[ "$ans" =~ ^[Yy] ]]; then
        for i in $new; do
            _afleet_autostart_remember "$i" yes
            if [[ $i == vscode ]]; then _afleet_autostart_all; else _afleet_autostart_jetbrains; fi
        done
    else
        for i in $new; do _afleet_autostart_remember "$i" no; echo "af ide autostart: off — later, per project: af ide autostart on $i"; done
    fi
    return 0
}

# afleet_ide_autostart [on|off] [vscode|jetbrains] | offer — 0 done, 2 usage, 3 refused (file left untouched), 1 failed
afleet_ide_autostart() {
    local usage="usage: af ide autostart [on|off] [vscode|jetbrains] | af ide autostart offer" root f state
    if [[ "${1:-}" == offer ]]; then (( $# == 1 )) || { echo "$usage" >&2; return 2; }; afleet_ide_autostart_offer; return 0; fi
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
        vscode)    if [[ "$1" == on ]]; then _afleet_autostart_extension; _afleet_autostart_on "$root"; else _afleet_autostart_off "$root"; fi ;;
        jetbrains) if [[ "$1" == on ]]; then _afleet_autostart_jetbrains
                   else echo "af ide autostart: JetBrains — clear the plugin's Claude command (Settings → Tools → Claude Code [Beta])"; fi ;;
        *)         echo "$usage" >&2; return 2 ;;
    esac
}
