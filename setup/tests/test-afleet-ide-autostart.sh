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

# auto <args> — the CLI as `af ide autostart <args>` runs it, from $PWD
auto() { NO_COLOR=1 bash "$CLI" autostart "$@" 2>&1; }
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

suite_summary
