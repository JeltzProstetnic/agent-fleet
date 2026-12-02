#!/usr/bin/env bash
# Tests for setup/scripts/afleet-ide-autostart.sh — `af ide autostart on|off [vscode|jetbrains]` (CFG-1120):
# open the project in the IDE → the fleet session starts in its terminal (MG Q-991-AUTOSTART, Q-1120-SWITCH).
#
# VS Code: a folder-open task "Agent Fleet session" in the project's .vscode/tasks.json — the exact shape proven live
# 2026-11-29 (docs/research/cfg1120-vscode-live-2026-11-29.md); a NEW file is listed in .git/info/exclude so it is never
# committed, a tracked one gets the task and is named as tracked (MG Q-1120-GIT). A tasks.json that is not plain JSON
# (comments, trailing commas) is never rewritten: the snippet is printed instead. JetBrains: the plugin's Claude command
# is shown to set (its settings file is not written here — live test owed, Q-1120-JB). Hermetic: temp dirs and git only.
source "$(dirname "$0")/test-helpers.sh"

LIB="$REPO_ROOT/setup/scripts/afleet-ide-autostart.sh"
CLI="$REPO_ROOT/setup/scripts/afleet-ide.sh"
LABEL="Agent Fleet session"

suite_header "afleet-ide-autostart.sh (af ide autostart, CFG-1120)"

# auto <args> — the CLI as `af ide autostart <args>` runs it, from $PWD. Hermetic (CFG-1155): the VS Code CLIs `on`
# may run come only from the test's own PATH dir, Windows users dir and app dir — never the machine's `code` — and it
# is not WSL unless a test says so (HOME is the sandbox already, so ~/.vscode-server is the test's own).
auto() {
    NO_COLOR=1 AFLEET_AUTOSTART_PATH="${AFLEET_AUTOSTART_PATH-$TEST_TMPDIR/bin}" AFLEET_IDE_WSL="${AFLEET_IDE_WSL:-0}" \
        AFLEET_IDE_WIN_USERS="${AFLEET_IDE_WIN_USERS:-$TEST_TMPDIR/winusers}" AFLEET_IDE_MAC_APPS="${AFLEET_IDE_MAC_APPS:-$TEST_TMPDIR/apps}" \
        bash "$CLI" autostart "$@" 2>&1
}
# mkproj <dir> — a fleet project as af detects one: .claude/ + CLAUDE.md
mkproj() { mkdir -p "$1/.claude"; printf '# test project\n' > "$1/CLAUDE.md"; }
# tasks <dir> — label|runOn|command|cwd of every task in <dir>/.vscode/tasks.json
tasks() { jq -r '.tasks[] | "\(.label)|\(.runOptions.runOn // "")|\(.command)|\(.options.cwd // "")"' "$1/.vscode/tasks.json"; }
git_init() { git -C "$1" init -q && git -C "$1" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init; }

t_on_creates_task() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"
    local out rc; out=$(cd "$p" && auto on vscode); rc=$?
    assert_eq 0 "$rc" "on: $out" || return 1
    assert_eq "$LABEL|folderOpen|bash -lic af|\${workspaceFolder}" "$(tasks "$p")" "one folder-open task running af in the folder" || return 1
    assert_eq "1" "$(jq -r '.tasks[0].runOptions.instanceLimit' "$p/.vscode/tasks.json")" "never a second instance" || return 1
    assert_contains "$out" "Trust" "says the folder must be trusted (Restricted Mode runs no automatic task)"
}
run_test "on vscode: writes the folder-open 'Agent Fleet session' task (the live-proven shape)" t_on_creates_task

t_on_idempotent() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"
    (cd "$p" && auto on vscode) >/dev/null
    local out; out=$(cd "$p" && auto on vscode)
    assert_eq "1" "$(jq '.tasks | length' "$p/.vscode/tasks.json")" "still one task" || return 1
    assert_contains "$out" "already on" "says so"
}
run_test "on twice: one task, 'already on'" t_on_idempotent

t_on_from_subdir_finds_project() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; mkdir -p "$p/src/deep"
    (cd "$p/src/deep" && auto on vscode) >/dev/null
    assert_eq "$LABEL" "$(jq -r '.tasks[0].label' "$p/.vscode/tasks.json" 2>/dev/null)" "written at the project root" || return 1
    assert_eq "no" "$([[ -e "$p/src/deep/.vscode" ]] && echo yes || echo no)" "not in the subdirectory"
}
run_test "on from a subdirectory: the task goes to the project root (.claude/ + CLAUDE.md)" t_on_from_subdir_finds_project

t_on_new_file_excluded() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; git_init "$p"
    local out; out=$(cd "$p" && auto on vscode)
    assert_contains "$(cat "$p/.git/info/exclude")" "/.vscode/tasks.json" "listed in .git/info/exclude" || return 1
    assert_eq "" "$(git -C "$p" status --porcelain -- .vscode)" "git status shows nothing for .vscode" || return 1
    assert_contains "$out" "info/exclude" "says where it is excluded"
}
run_test "on in a git repo, new file: listed in .git/info/exclude, invisible to git status (Q-1120-GIT)" t_on_new_file_excluded

t_on_subproject_exclude_path() {
    local r="$TEST_TMPDIR/repo"; mkdir -p "$r"; git_init "$r"; mkproj "$r/sub"
    (cd "$r/sub" && auto on vscode) >/dev/null
    assert_contains "$(cat "$r/.git/info/exclude")" "/sub/.vscode/tasks.json" "the pattern is anchored at the repo root" || return 1
    assert_eq "" "$(git -C "$r" status --porcelain -- sub/.vscode)" "git status shows nothing"
}
run_test "on in a project below the repo root: the exclude pattern names its path" t_on_subproject_exclude_path

t_on_tracked_file_kept() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; git_init "$p"; mkdir -p "$p/.vscode"
    printf '{"version":"2.0.0","tasks":[{"label":"build","type":"shell","command":"make"}]}\n' > "$p/.vscode/tasks.json"
    git -C "$p" add .vscode/tasks.json && git -C "$p" -c user.email=t@t -c user.name=t commit -q -m tasks
    local out rc; out=$(cd "$p" && auto on vscode); rc=$?
    assert_eq 0 "$rc" "on: $out" || return 1
    assert_eq "build|$LABEL" "$(jq -r '[.tasks[].label] | join("|")' "$p/.vscode/tasks.json")" "the user's task kept, ours added" || return 1
    assert_not_contains "$(cat "$p/.git/info/exclude" 2>/dev/null)" "tasks.json" "a tracked file is never excluded" || return 1
    assert_contains "$out" "tracked" "and af says it is tracked"
}
run_test "on with a tracked tasks.json: the task added beside the user's, af names it tracked" t_on_tracked_file_kept

t_on_jsonc_refused() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; mkdir -p "$p/.vscode"
    printf '{\n  // my tasks\n  "version": "2.0.0",\n  "tasks": [],\n}\n' > "$p/.vscode/tasks.json"
    local before out rc; before=$(md5sum < "$p/.vscode/tasks.json")
    out=$(cd "$p" && auto on vscode); rc=$?
    assert_eq 3 "$rc" "a tasks.json with comments is refused: $out" || return 1
    assert_eq "$before" "$(md5sum < "$p/.vscode/tasks.json")" "byte for byte unchanged" || return 1
    assert_contains "$out" '"runOn": "folderOpen"' "the task is printed to paste by hand"
}
run_test "on with a commented tasks.json: refused (exit 3), file untouched, snippet printed" t_on_jsonc_refused

t_off_removes_what_on_made() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; git_init "$p"
    (cd "$p" && auto on vscode) >/dev/null
    local out rc; out=$(cd "$p" && auto off vscode); rc=$?
    assert_eq 0 "$rc" "off: $out" || return 1
    assert_eq "no" "$([[ -e "$p/.vscode/tasks.json" ]] && echo yes || echo no)" "the file af created is gone" || return 1
    assert_eq "no" "$([[ -d "$p/.vscode" ]] && echo yes || echo no)" "and the empty .vscode dir" || return 1
    assert_not_contains "$(cat "$p/.git/info/exclude")" "tasks.json" "its exclude line is gone" || return 1
    assert_not_contains "$(cat "$p/.git/info/exclude")" "af ide autostart" "and the marker"
}
run_test "off after on: the file, the empty .vscode dir and the exclude lines are removed" t_off_removes_what_on_made

t_off_keeps_other_tasks() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; mkdir -p "$p/.vscode"
    printf '{"version":"2.0.0","tasks":[{"label":"build","type":"shell","command":"make"}]}\n' > "$p/.vscode/tasks.json"
    (cd "$p" && auto on vscode) >/dev/null
    (cd "$p" && auto off vscode) >/dev/null
    assert_eq "build" "$(jq -r '[.tasks[].label] | join("|")' "$p/.vscode/tasks.json")" "only ours removed"
}
run_test "off with other tasks: only the fleet task is removed" t_off_keeps_other_tasks

t_status() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"
    assert_contains "$(cd "$p" && auto)" "vscode: off" "off before" || return 1
    (cd "$p" && auto on vscode) >/dev/null
    assert_contains "$(cd "$p" && auto)" "vscode: on" "on after"
}
run_test "no argument: the current state for the project" t_status

t_jetbrains_shows_setting() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"
    local out rc; out=$(cd "$p" && auto on jetbrains); rc=$?
    assert_eq 0 "$rc" "jetbrains: $out" || return 1
    assert_contains "$out" "Claude command" "names the plugin setting" || return 1
    assert_contains "$out" "af" "with af as its value" || return 1
    assert_eq "no" "$([[ -e "$p/.vscode" || -e "$p/.idea" ]] && echo yes || echo no)" "writes nothing"
}
run_test "on jetbrains: shows the plugin's Claude command to set to af, writes nothing" t_jetbrains_shows_setting

t_usage() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; local a rc
    for a in "maybe" "on emacs" "off vscode extra"; do
        (cd "$p" && auto $a) >/dev/null; rc=$?
        assert_eq 2 "$rc" "'autostart $a' is a usage error" || return 1
    done
}
run_test "usage errors exit 2" t_usage

# ── Slice 2: setup offers once (MG Q-1120-SWITCH) and a yes covers every registered project (MG Q-1120-ALL) ──
# offer_env — a hermetic offer: no IDE of the host machine is seen (own PATH dir, own Windows users dir, not WSL),
# the registry and the remembered answer live in the test dir. offer <stdin> [VAR=val …] runs `af ide autostart offer`
# as setup does, at a terminal (AFLEET_AUTOSTART_INTERACTIVE=1) unless the extra env says otherwise.
offer() {
    local input="$1"; shift
    mkdir -p "$TEST_TMPDIR/bin" "$TEST_TMPDIR/winusers"
    printf '%s\n' "$input" | env NO_COLOR=1 AFLEET_AUTOSTART_INTERACTIVE=1 AFLEET_AUTOSTART_PATH="$TEST_TMPDIR/bin" \
        AFLEET_IDE_WSL=0 AFLEET_IDE_WIN_USERS="$TEST_TMPDIR/winusers" AFLEET_AUTOSTART_REGISTRY="$TEST_TMPDIR/registry.md" \
        AFLEET_AUTOSTART_STATE="$TEST_TMPDIR/state/ide-autostart" "$@" bash "$CLI" autostart offer 2>&1
}
# mkreg <name>:<path> … — a registry.md with these projects (paths as written, ~ allowed)
mkreg() {
    local r="$TEST_TMPDIR/registry.md" e
    printf '| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n' > "$r"
    for e in "$@"; do printf '| %s | P2 | — | `%s` | x | wsl | code | active | n |\n' "${e%%:*}" "${e#*:}" >> "$r"; done
}
has_task() { jq -e --arg l "$LABEL" 'any(.tasks[]?; .label == $l)' "$1/.vscode/tasks.json" >/dev/null 2>&1 && echo yes || echo no; }
state() { cat "$TEST_TMPDIR/state/ide-autostart" 2>/dev/null; }

t_offer_no_ide_asks_nothing() {
    mkproj "$HOME/a"; mkreg "a:~/a"
    local out rc; out=$(offer y); rc=$?
    assert_eq 0 "$rc" "offer without an IDE: $out" || return 1
    assert_not_contains "$out" "[y/N]" "no question when no IDE is found" || return 1
    assert_eq "no" "$(has_task "$HOME/a")" "nothing written" || return 1
    assert_eq "" "$(state)" "and no answer remembered (an IDE installed later is still offered)"
}
run_test "offer, no IDE on the machine: asks nothing, writes nothing, remembers nothing" t_offer_no_ide_asks_nothing

t_offer_yes_all_projects() {
    mkdir -p "$HOME/.vscode-server"
    mkproj "$HOME/a"; mkproj "$HOME/b"; git_init "$HOME/b"
    mkreg "a:~/a" "b:$HOME/b" "gone:~/not-on-this-machine"
    local out rc; out=$(offer y); rc=$?
    assert_eq 0 "$rc" "offer yes: $out" || return 1
    assert_contains "$out" "VS Code" "the question names the IDE it found" || return 1
    assert_contains "$out" "[y/N]" "asked, default no (Q-1120-SWITCH: off by default)" || return 1
    assert_eq "yes|yes" "$(has_task "$HOME/a")|$(has_task "$HOME/b")" "a yes writes the task into every registered project (Q-1120-ALL)" || return 1
    assert_eq "" "$(git -C "$HOME/b" status --porcelain -- .vscode)" "kept out of git in a repo" || return 1
    assert_eq "no" "$([[ -e "$HOME/not-on-this-machine" ]] && echo yes || echo no)" "a project not on this machine is skipped, not created" || return 1
    assert_contains "$out" "2 project" "says how many projects got it" || return 1
    assert_contains "$out" "Trust" "and that VS Code must trust the folder" || return 1
    assert_contains "$(state)" "vscode=yes" "the answer is remembered"
}
run_test "offer, VS Code found, yes: the task in every registered project on this machine, answer remembered" t_offer_yes_all_projects

t_offer_no_or_enter() {
    mkdir -p "$HOME/.vscode-server"; mkproj "$HOME/a"; mkreg "a:~/a"
    local out; out=$(offer "")
    assert_eq "no" "$(has_task "$HOME/a")" "Enter alone = the default no: nothing written" || return 1
    assert_contains "$(state)" "vscode=no" "the no is remembered" || return 1
    assert_contains "$out" "af ide autostart on vscode" "says how to turn it on later"
}
run_test "offer, Enter (default no): nothing written, the no remembered, the command named" t_offer_no_or_enter

t_offer_asks_once() {
    mkdir -p "$HOME/.vscode-server"; mkproj "$HOME/a"; mkreg "a:~/a"
    offer n >/dev/null
    local out; out=$(offer y)
    assert_not_contains "$out" "[y/N]" "asked once only" || return 1
    assert_eq "no" "$(has_task "$HOME/a")" "a later 'y' on stdin changes nothing" || return 1
    assert_contains "$out" "asked before" "says the question was answered before"
}
run_test "offer again after an answer: no second question, nothing changes" t_offer_asks_once

t_offer_not_at_a_terminal() {
    mkdir -p "$HOME/.vscode-server"; mkproj "$HOME/a"; mkreg "a:~/a"
    local out rc; out=$(offer y AFLEET_AUTOSTART_INTERACTIVE=0); rc=$?
    assert_eq 0 "$rc" "never fails setup: $out" || return 1
    assert_not_contains "$out" "[y/N]" "no question without a terminal" || return 1
    assert_eq "no" "$(has_task "$HOME/a")" "nothing written" || return 1
    assert_eq "" "$(state)" "nothing remembered, so the next setup at a terminal asks" || return 1
    assert_contains "$out" "af ide autostart on vscode" "names the command instead"
}
run_test "offer without a terminal: no question, nothing written or remembered, the command named" t_offer_not_at_a_terminal

t_offer_detects_vscode_variants() {
    mkproj "$HOME/a"; mkreg "a:~/a"
    mkdir -p "$TEST_TMPDIR/bin"; printf '#!/bin/sh\n' > "$TEST_TMPDIR/bin/code"; chmod +x "$TEST_TMPDIR/bin/code"
    assert_contains "$(offer n)" "VS Code" "\`code\` on PATH is VS Code" || return 1
    rm -rf "$TEST_TMPDIR/state" "$TEST_TMPDIR/bin/code"
    mkdir -p "$TEST_TMPDIR/winusers/acme/AppData/Local/Programs/Microsoft VS Code"
    touch "$TEST_TMPDIR/winusers/acme/AppData/Local/Programs/Microsoft VS Code/Code.exe"
    assert_contains "$(offer n AFLEET_IDE_WSL=1)" "VS Code" "on WSL, VS Code installed on Windows counts" || return 1
    rm -rf "$TEST_TMPDIR/state"
    assert_not_contains "$(offer n AFLEET_IDE_WSL=0)" "[y/N]" "the Windows install is not looked for outside WSL"
}
run_test "offer finds VS Code by \`code\` on PATH and, on WSL, by its Windows install" t_offer_detects_vscode_variants

t_offer_jetbrains() {
    mkdir -p "$HOME/.config/JetBrains"; mkproj "$HOME/a"; mkreg "a:~/a"
    local out; out=$(offer y)
    assert_contains "$out" "JetBrains" "the question names JetBrains" || return 1
    assert_contains "$out" "Claude command" "a yes shows the plugin setting to set to af" || return 1
    assert_eq "no" "$([[ -e "$HOME/a/.vscode" ]] && echo yes || echo no)" "no VS Code task without VS Code" || return 1
    assert_contains "$(state)" "jetbrains=yes" "the answer is remembered"
}
run_test "offer, only a JetBrains IDE found, yes: the plugin setting shown, no VS Code file written" t_offer_jetbrains

t_offer_commented_project_named() {
    mkdir -p "$HOME/.vscode-server"; mkproj "$HOME/a"; mkproj "$HOME/c"; mkdir -p "$HOME/c/.vscode"
    printf '{\n  // mine\n  "version": "2.0.0",\n  "tasks": []\n}\n' > "$HOME/c/.vscode/tasks.json"
    mkreg "a:~/a" "c:~/c"
    local before out rc; before=$(md5sum < "$HOME/c/.vscode/tasks.json")
    out=$(offer y); rc=$?
    assert_eq 0 "$rc" "one refused project does not fail setup: $out" || return 1
    assert_eq "yes" "$(has_task "$HOME/a")" "the other project got it" || return 1
    assert_eq "$before" "$(md5sum < "$HOME/c/.vscode/tasks.json")" "the commented file untouched" || return 1
    assert_contains "$out" "$HOME/c" "and the refused project is named, to add by hand"
}
run_test "offer yes with one commented tasks.json: the others written, that one untouched and named" t_offer_commented_project_named

t_offer_fresh_install() {
    mkdir -p "$HOME/.vscode-server"   # fresh install: no registry.md yet (first run creates it)
    local out; out=$(offer y)
    assert_not_contains "$out" "0 registered project" "no '0 projects' wording on a fresh install" || return 1
    assert_contains "$out" "new project" "says new projects get it" || return 1
    assert_contains "$(state)" "vscode=yes" "the yes is remembered for them"
}
run_test "offer on a fresh install (no registry yet), yes: remembered for new projects, no '0 projects' wording" t_offer_fresh_install

t_offer_default_state_path() {
    mkdir -p "$HOME/.vscode-server"; mkproj "$HOME/a"; mkreg "a:~/a"
    offer n AFLEET_AUTOSTART_STATE= XDG_STATE_HOME= >/dev/null
    assert_contains "$(cat "$HOME/.local/state/agent-fleet/ide-autostart" 2>/dev/null)" "vscode=no" \
        "remembered per machine in ~/.local/state/agent-fleet/ide-autostart"
}
run_test "the answer lives per machine in ~/.local/state/agent-fleet/ide-autostart" t_offer_default_state_path

# ── CFG-1155: `on vscode` and a yes to the offer install the Claude Code extension on the right side (MG: "it asks
# users to install stuff when instead agent fleet could do it for them") ──
# mkcode <path> — a fake VS Code CLI (`code` or `code-server`): records its argv in <path>.log, --list-extensions
# prints <path>.installed, --install-extension appends to it — or fails when <path>.fail exists (<path>.fail-list
# fails the listing). Nothing here ever runs a real `code`.
mkcode() {
    mkdir -p "$(dirname "$1")"
    cat > "$1" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$0.log"
case "$1" in
    --list-extensions) [[ -e "$0.fail-list" ]] && { echo "Unable to connect to VS Code server"; exit 1; }
        cat "$0.installed" 2>/dev/null || : ;;   # no extensions yet = empty list, exit 0, as the real CLI
    --install-extension) [[ -e "$0.fail" ]] && { echo "Failed Installing Extensions: $2"; exit 1; }
        echo "$2" >> "$0.installed"; echo "Extension '$2' was successfully installed." ;;
esac
EOF
    chmod +x "$1"
}
calls() { paste -sd';' "$1.log" 2>/dev/null; }   # the fake's argv lines, ;-joined ("" = never run)
EXT="anthropic.claude-code"; EXT_WSL="ms-vscode-remote.remote-wsl"
WINCODE="winusers/acme/AppData/Local/Programs/Microsoft VS Code/bin/code"

t_ext_plain_installs_missing() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; mkcode "$TEST_TMPDIR/bin/code"
    local out rc; out=$(cd "$p" && auto on vscode); rc=$?
    assert_eq 0 "$rc" "on: $out" || return 1
    assert_eq "--list-extensions;--install-extension $EXT" "$(calls "$TEST_TMPDIR/bin/code")" "checks first, installs the missing one, nothing else" || return 1
    assert_contains "$out" "installed $EXT" "says it was installed" || return 1
    assert_not_contains "$out" "remote-wsl" "the WSL extension has no place outside WSL" || return 1
    assert_eq "yes" "$(has_task "$p")" "and the task is written" || return 1
    assert_contains "$out" "folder-trust" "names the one manual step left"
}
run_test "on vscode (Linux/macOS, \`code\` on PATH): the missing extension is installed, said so, the task written" t_ext_plain_installs_missing

t_ext_present_skipped() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; mkcode "$TEST_TMPDIR/bin/code"
    printf 'Anthropic.Claude-Code\r\n' > "$TEST_TMPDIR/bin/code.installed"   # publisher case + CRLF, as a Windows CLI may print
    local out; out=$(cd "$p" && auto on vscode)
    assert_eq "--list-extensions" "$(calls "$TEST_TMPDIR/bin/code")" "no install call for a present extension" || return 1
    assert_contains "$out" "already there: $EXT" "says it is already there"
}
run_test "on vscode with the extension present: listed, not installed again, said so" t_ext_present_skipped

t_ext_wsl_both_sides() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"
    local win="$TEST_TMPDIR/$WINCODE" srv="$HOME/.vscode-server/bin/0123abcd/bin/code-server"
    mkcode "$win"; mkcode "$srv"
    local out rc; out=$(cd "$p" && AFLEET_IDE_WSL=1 auto on vscode); rc=$?
    assert_eq 0 "$rc" "on: $out" || return 1
    assert_eq "--list-extensions;--install-extension $EXT;--install-extension $EXT_WSL" "$(calls "$win")" \
        "Windows side (found under the users dir, not on PATH): Claude Code AND the WSL extension" || return 1
    assert_eq "--list-extensions;--install-extension $EXT" "$(calls "$srv")" "WSL server: Claude Code only, through its code-server" || return 1
    assert_contains "$out" "Windows VS Code: installed $EXT, $EXT_WSL" "the Windows side is reported" || return 1
    assert_contains "$out" "WSL VS Code server: installed $EXT" "the server side is reported" || return 1
    assert_contains "$out" "$srv" "naming the code-server it used"
}
run_test "on vscode on WSL: Windows code gets Claude Code + WSL extension, the ~/.vscode-server code-server gets Claude Code" t_ext_wsl_both_sides

t_ext_wsl_path_code() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; local mnt="$TEST_TMPDIR/mnt" bin="$TEST_TMPDIR/mnt/c/Users/acme/AppData/Local/Programs/Microsoft VS Code/bin"
    mkcode "$bin/code"; mkcode "$TEST_TMPDIR/bin/code"   # the Windows code on PATH (the usual WSL interop) + a Linux code
    (cd "$p" && AFLEET_IDE_WSL=1 AFLEET_IDE_WIN_MNT="$mnt" AFLEET_IDE_WIN_USERS="$mnt/c/Users" AFLEET_AUTOSTART_PATH="$bin" auto on vscode) >/dev/null
    assert_eq "--list-extensions;--install-extension $EXT;--install-extension $EXT_WSL" "$(calls "$bin/code")" "a PATH \`code\` under the Windows mount is the Windows side" || return 1
    (cd "$p" && AFLEET_IDE_WSL=1 AFLEET_IDE_WIN_MNT="$mnt" AFLEET_IDE_WIN_USERS="$mnt/c/Users" AFLEET_AUTOSTART_PATH="$TEST_TMPDIR/bin" auto on vscode) >/dev/null
    assert_not_contains "$(calls "$TEST_TMPDIR/bin/code")" "remote-wsl" "a Linux \`code\` on WSL's PATH never gets the WSL extension" || return 1
    assert_eq "--list-extensions;--install-extension $EXT;--install-extension $EXT_WSL;--list-extensions" "$(calls "$bin/code")" "the Windows one is still found under the users dir"
}
run_test "on vscode on WSL: \`code\` on PATH counts as Windows only under the Windows mount" t_ext_wsl_path_code

t_ext_wsl_server_absent() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; local win="$TEST_TMPDIR/$WINCODE"; mkcode "$win"
    local out rc; out=$(cd "$p" && AFLEET_IDE_WSL=1 auto on vscode); rc=$?
    assert_eq 0 "$rc" "on: $out" || return 1
    assert_eq "yes" "$(has_task "$p")" "the task is written" || return 1
    assert_eq "--list-extensions;--install-extension $EXT;--install-extension $EXT_WSL" "$(calls "$win")" "the Windows side is still done" || return 1
    assert_contains "$out" "WSL VS Code server: none yet" "says there is no server yet" || return 1
    assert_contains "$out" "Reopen Folder in WSL" "names the step that creates one" || return 1
    assert_contains "$out" "code-server --install-extension $EXT" "and the exact command for later"
}
run_test "on vscode on WSL without ~/.vscode-server: Windows side done, the server step named for later" t_ext_wsl_server_absent

t_ext_newest_server() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"
    local old="$HOME/.vscode-server/bin/old0000/bin/code-server" new="$HOME/.vscode-server/cli/servers/Stable-new1111/server/bin/code-server"
    mkcode "$old"; mkcode "$new"; touch -d '2020-01-01' "$old"
    (cd "$p" && AFLEET_IDE_WSL=1 auto on vscode) >/dev/null
    assert_eq "" "$(calls "$old")" "the older server is left alone" || return 1
    assert_eq "--list-extensions;--install-extension $EXT" "$(calls "$new")" "the newest server (either layout) is used"
}
run_test "on vscode on WSL with several servers: the newest code-server is used (bin/ or cli/servers/ layout)" t_ext_newest_server

t_ext_install_fails_task_written() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; mkcode "$TEST_TMPDIR/bin/code"; touch "$TEST_TMPDIR/bin/code.fail"
    local out rc; out=$(cd "$p" && auto on vscode); rc=$?
    assert_eq 0 "$rc" "a failed install never fails the autostart write: $out" || return 1
    assert_eq "yes" "$(has_task "$p")" "the task is written" || return 1
    assert_contains "$out" "could not install $EXT" "says what failed" || return 1
    assert_contains "$out" "Failed Installing Extensions" "with the CLI's own reason" || return 1
    assert_contains "$out" "code --install-extension $EXT" "and the command to run by hand"
}
run_test "on vscode, the install fails: reported with the reason and the by-hand command, task still written, exit 0" t_ext_install_fails_task_written

t_ext_list_fails() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; mkcode "$TEST_TMPDIR/bin/code"; touch "$TEST_TMPDIR/bin/code.fail-list"
    local out rc; out=$(cd "$p" && auto on vscode); rc=$?
    assert_eq 0 "$rc" "exit 0: $out" || return 1
    assert_eq "--list-extensions" "$(calls "$TEST_TMPDIR/bin/code")" "no blind install when the listing fails" || return 1
    assert_contains "$out" "Unable to connect" "the CLI's reason is shown" || return 1
    assert_contains "$out" "code --install-extension $EXT" "and the by-hand command"
}
run_test "on vscode, --list-extensions fails: no blind install, reason and by-hand command shown" t_ext_list_fails

t_ext_no_cli() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"
    local out rc; out=$(cd "$p" && auto on vscode); rc=$?
    assert_eq 0 "$rc" "on: $out" || return 1
    assert_contains "$out" "no \`code\` CLI" "says no VS Code CLI was found" || return 1
    assert_contains "$out" "$EXT" "and names the extension to install in VS Code"
}
run_test "on vscode without any VS Code CLI: says so and names the extension to install by hand" t_ext_no_cli

t_ext_mac_app() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; local mac="$TEST_TMPDIR/apps/Visual Studio Code.app/Contents/Resources/app/bin/code"
    mkcode "$mac"
    (cd "$p" && auto on vscode) >/dev/null
    assert_eq "--list-extensions;--install-extension $EXT" "$(calls "$mac")" "no \`code\` on PATH: the app bundle's CLI is used"
}
run_test "on vscode on macOS without \`code\` on PATH: the app bundle's CLI is used" t_ext_mac_app

t_ext_off_and_status_never_run_code() {
    local p="$TEST_TMPDIR/proj"; mkproj "$p"; mkcode "$TEST_TMPDIR/bin/code"
    (cd "$p" && auto on vscode) >/dev/null; rm -f "$TEST_TMPDIR/bin/code.log"
    (cd "$p" && auto off vscode) >/dev/null; (cd "$p" && auto) >/dev/null; (cd "$p" && auto on jetbrains) >/dev/null
    assert_eq "" "$(calls "$TEST_TMPDIR/bin/code")" "off, status and jetbrains never run the VS Code CLI"
}
run_test "off, status and on jetbrains never run the VS Code CLI" t_ext_off_and_status_never_run_code

t_ext_offer_yes_once() {
    mkproj "$HOME/a"; mkproj "$HOME/b"; mkreg "a:~/a" "b:~/b"; mkcode "$TEST_TMPDIR/bin/code"
    local out; out=$(offer y)
    assert_eq "yes|yes" "$(has_task "$HOME/a")|$(has_task "$HOME/b")" "both projects got the task" || return 1
    assert_eq "--list-extensions;--install-extension $EXT" "$(calls "$TEST_TMPDIR/bin/code")" "the extension is checked and installed once, not per project" || return 1
    assert_contains "$out" "installed $EXT" "and the install is reported"
}
run_test "offer yes: the extension is installed once for the machine, not once per project" t_ext_offer_yes_once

t_ext_offer_no_installs_nothing() {
    mkproj "$HOME/a"; mkreg "a:~/a"; mkcode "$TEST_TMPDIR/bin/code"
    offer "" >/dev/null
    assert_eq "" "$(calls "$TEST_TMPDIR/bin/code")" "a no (Enter) runs no VS Code CLI"
}
run_test "offer no: no VS Code CLI is run" t_ext_offer_no_installs_nothing

suite_summary
