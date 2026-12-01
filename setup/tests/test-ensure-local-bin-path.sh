#!/usr/bin/env bash
# Tests for ensure_local_bin_path (setup/lib.sh) — CFG-336, CFG-1087 slice 1
# agent-fleet GH#3: `afleet: command not found` after a Git Bash install, because ~/.local/bin is
# not on the MINGW64 PATH and nothing put it there. configure-claude.sh carried the fix inline
# and untested; it is now one function, used by the installer and verified on a fresh shell.
source "$(dirname "$0")/test-helpers.sh"

LIB_SH="$REPO_ROOT/setup/lib.sh"
CONFIGURE_SH="$REPO_ROOT/setup/configure-claude.sh"
MARKER="# agent-fleet: local bin path"

suite_header "ensure_local_bin_path (CFG-336: ~/.local/bin on PATH for new shells)"

# _run <rc-file> <PATH value for the call> [DRY_RUN] — runs the function in a clean subshell
_run() {
    (
        export NO_COLOR=true DRY_RUN="${3:-false}"
        # shellcheck disable=SC1090
        source "$LIB_SH"
        BACKUP_ROOT="$TEST_TMPDIR/bak"
        PATH="$2"
        ensure_local_bin_path "$1"
    )
}

# _on_path_in_fresh_shell <rc-file> — "on-path" when a shell that sources <rc-file> has ~/.local/bin on PATH
_on_path_in_fresh_shell() {
    PATH=/usr/bin:/bin bash -c "source '$1'; case \":\$PATH:\" in *\":$HOME/.local/bin:\"*) echo on-path ;; *) echo missing ;; esac"
}

test_function_exists() {
    local t
    t=$(bash -c "NO_COLOR=true; source '$LIB_SH'; type -t ensure_local_bin_path" 2>/dev/null || true)
    assert_eq "function" "$t" "ensure_local_bin_path is defined by setup/lib.sh"
}
run_test "ensure_local_bin_path is defined in setup/lib.sh" test_function_exists

test_appends_block_and_fresh_shell_sees_it() {
    local rc="$TEST_TMPDIR/.bashrc"
    echo '# empty' > "$rc"
    _run "$rc" "/usr/bin:/bin" > "$TEST_TMPDIR/out.log" 2>&1 || { cat "$TEST_TMPDIR/out.log"; return 1; }
    assert_file_contains "$rc" "$MARKER" "marker line written" || return 1
    assert_file_contains "$rc" 'export PATH="$HOME/.local/bin:$PATH"' "PATH export written" || return 1
    assert_eq "on-path" "$(_on_path_in_fresh_shell "$rc")" "a fresh shell sourcing the rc file has ~/.local/bin on PATH" || return 1
    assert_file_contains "$TEST_TMPDIR/out.log" "Added" "the installer says what it did"
}
run_test "adds the PATH block when ~/.local/bin is missing — and a fresh shell sees it" test_appends_block_and_fresh_shell_sees_it

test_idempotent() {
    local rc="$TEST_TMPDIR/.bashrc"
    echo '# empty' > "$rc"
    _run "$rc" "/usr/bin:/bin" >/dev/null 2>&1 || return 1
    _run "$rc" "/usr/bin:/bin" >/dev/null 2>&1 || return 1
    assert_grep_count "$rc" "local bin path" 1 "second call adds nothing"
}
run_test "a second call adds nothing (marker present)" test_idempotent

test_skips_when_already_on_path() {
    local rc="$TEST_TMPDIR/.bashrc"
    echo '# empty' > "$rc"
    _run "$rc" "$HOME/.local/bin:/usr/bin:/bin" >/dev/null 2>&1 || return 1
    assert_file_not_contains "$rc" "local bin path" "rc untouched when the directory is already on PATH" || return 1
    assert_eq "# empty" "$(cat "$rc")" "rc content unchanged"
}
run_test "skips when ~/.local/bin is already on this shell's PATH (Linux default)" test_skips_when_already_on_path

test_creates_missing_rc_file() {
    local rc="$TEST_TMPDIR/.bashrc"
    [ -f "$rc" ] && rm -f "$rc"
    _run "$rc" "/usr/bin:/bin" >/dev/null 2>&1 || return 1
    assert_file_exists "$rc" "rc file created when absent" || return 1
    assert_eq "on-path" "$(_on_path_in_fresh_shell "$rc")"
}
run_test "creates the rc file when it does not exist yet" test_creates_missing_rc_file

test_dry_run_writes_nothing() {
    local rc="$TEST_TMPDIR/.bashrc"
    echo '# empty' > "$rc"
    _run "$rc" "/usr/bin:/bin" true > "$TEST_TMPDIR/out.log" 2>&1 || { cat "$TEST_TMPDIR/out.log"; return 1; }
    assert_eq "# empty" "$(cat "$rc")" "dry run leaves the rc file alone" || return 1
    assert_file_contains "$TEST_TMPDIR/out.log" "DRY RUN" "dry run says what it would do"
}
run_test "dry run writes nothing and says so" test_dry_run_writes_nothing

test_configure_claude_uses_the_function() {
    local calls inline
    calls=$(grep -c 'ensure_local_bin_path' "$CONFIGURE_SH" || true)
    inline=$(grep -c "$MARKER" "$CONFIGURE_SH" || true)
    [[ "$calls" -ge 1 ]] || { echo "    configure-claude.sh does not call ensure_local_bin_path"; return 1; }
    assert_eq "0" "$inline" "configure-claude.sh no longer carries the inline block (found $inline)"
}
run_test "configure-claude.sh calls ensure_local_bin_path instead of an inline block" test_configure_claude_uses_the_function

# ── native Windows: the folder also goes on the Windows user PATH (CFG-1169, MG Q-AFX-WINPATH (a) 2026-12-01) ──
# PowerShell and cmd never read a shell rc, so on Git Bash the installer must also list %USERPROFILE%\.local\bin
# in HKCU\Environment\Path. PowerShell is a stub: it records every call, answers a registry read from a fixture
# and logs a write — nothing reaches a real Windows. The helpers themselves are tested in test-lib-winpath.sh.

# _win_stubs <dir> — fake powershell.exe (+ reg.exe, cmd.exe, setx that only record and fail)
_win_stubs() {
    local d="$1" x
    mkdir -p "$d"
    cat > "$d/powershell.exe" <<'EOF'
#!/usr/bin/env bash
echo "powershell.exe $*" >> "${WINPATH_STUB_CALLS:?}"
case "$*" in
    *GetValue*) [ -f "${WINPATH_STUB_READ:-}" ] && cat "$WINPATH_STUB_READ" ;;
    *SetValue*) echo "$*" >> "${WINPATH_STUB_WRITES:?}"; echo WRITTEN ;;
esac
exit 0
EOF
    for x in reg.exe cmd.exe setx setx.exe; do
        printf '#!/usr/bin/env bash\necho "%s $*" >> "${WINPATH_STUB_CALLS:?}"\nexit 1\n' "$x" > "$d/$x"
    done
    chmod +x "$d"/*
}
_win_env() {
    export WINPATH_STUB_CALLS="$TEST_TMPDIR/calls.log" WINPATH_STUB_READ="$TEST_TMPDIR/read.txt" WINPATH_STUB_WRITES="$TEST_TMPDIR/writes.log"
    _win_stubs "$TEST_TMPDIR/stub"
    : > "$WINPATH_STUB_CALLS"; rm -f "$WINPATH_STUB_WRITES"
}
# _fixture_read <raw> — the stub answers the next read the way a real PowerShell would (base64 of the UTF-8 value)
_fixture_read() { printf 'B64:%s\n' "$(printf '%s' "$1" | base64 | tr -d '\n')" > "$WINPATH_STUB_READ"; }
# _written_value — the value the stub's write received, decoded
_written_value() { sed -n "s|.*FromBase64String('\([A-Za-z0-9+/=]*\)').*|\1|p" "$WINPATH_STUB_WRITES" | base64 -d; }
# _run_native <rc-file> <PATH> [DRY_RUN] — _run as a native-Windows installer sees it: PLATFORM=windows (what
# _is_native_windows reads), the stubs first on PATH, a Windows profile for the literal spelling
_run_native() { PLATFORM=windows USERPROFILE='C:\Users\Test' _run "$1" "$TEST_TMPDIR/stub:$2" "${3:-false}"; }

test_native_adds_windows_user_path() {
    local rc="$TEST_TMPDIR/.bashrc" out
    echo '# empty' > "$rc"
    _win_env; _fixture_read 'C:\Windows\system32;%SystemRoot%;%JAVA_HOME%\bin'
    _run_native "$rc" "/usr/bin:/bin" > "$TEST_TMPDIR/out.log" 2>&1 || { cat "$TEST_TMPDIR/out.log"; return 1; }
    out=$(cat "$TEST_TMPDIR/out.log")
    assert_eq 'C:\Windows\system32;%SystemRoot%;%JAVA_HOME%\bin;%USERPROFILE%\.local\bin' "$(_written_value)" "the entry is appended; the old value and its %VARS% are untouched"
    assert_contains "$(cat "$WINPATH_STUB_WRITES")" "RegistryValueKind]::ExpandString" "written back as REG_EXPAND_SZ"
    assert_eq "1" "$(grep -c 'Windows user PATH' "$TEST_TMPDIR/out.log")" "exactly one line says so"
    assert_contains "$out" 'Added %USERPROFILE%\.local\bin to your Windows user PATH' "the line names the entry as written (no echo -e mangling of \\b)"
    assert_contains "$out" "open a new PowerShell or cmd window to use afx" "and tells what to do next"
    assert_not_contains "$(cat "$WINPATH_STUB_CALLS")" "setx" "setx is never used"
    assert_file_contains "$rc" "$MARKER" "the Git Bash rc block is still written"
}
run_test "native Windows: appends %USERPROFILE%\\.local\\bin to the user PATH as REG_EXPAND_SZ and says so once" test_native_adds_windows_user_path

test_native_present_in_any_spelling_writes_nothing() {
    local rc="$TEST_TMPDIR/.bashrc" spelling
    for spelling in '%USERPROFILE%\.local\bin' 'C:\Users\Test\.local\bin\' 'c:\users\test\.LOCAL\BIN' '%UserProfile%/.local/bin'; do
        echo '# empty' > "$rc"
        _win_env; _fixture_read "C:\Windows;$spelling;%SystemRoot%"
        _run_native "$rc" "/usr/bin:/bin" > "$TEST_TMPDIR/out.log" 2>&1 || { cat "$TEST_TMPDIR/out.log"; return 1; }
        assert_file_not_exists "$WINPATH_STUB_WRITES" "[$spelling] → no write"
        assert_not_contains "$(cat "$TEST_TMPDIR/out.log")" "Windows user PATH" "[$spelling] → nothing extra said"
    done
}
run_test "native Windows: already listed in any spelling → no write, no extra output" test_native_present_in_any_spelling_writes_nothing

test_native_no_path_value_creates_it() {
    local rc="$TEST_TMPDIR/.bashrc"
    echo '# empty' > "$rc"
    _win_env; echo NONE > "$WINPATH_STUB_READ"
    _run_native "$rc" "/usr/bin:/bin" > "$TEST_TMPDIR/out.log" 2>&1 || { cat "$TEST_TMPDIR/out.log"; return 1; }
    assert_eq '%USERPROFILE%\.local\bin' "$(_written_value)" "a missing user Path is created with the entry alone"
    assert_contains "$(cat "$TEST_TMPDIR/out.log")" "Added" "and said"
}
run_test "native Windows: no user Path value yet → created" test_native_no_path_value_creates_it

test_native_runs_even_when_rc_is_done() {
    # an earlier install already handled the Git Bash rc (marker present, folder on this shell's PATH): the Windows
    # user PATH still gets its entry — the two are independent
    local rc="$TEST_TMPDIR/.bashrc"
    printf '# empty\n%s\n' "$MARKER" > "$rc"
    _win_env; _fixture_read 'C:\Windows'
    _run_native "$rc" "$HOME/.local/bin:/usr/bin:/bin" > "$TEST_TMPDIR/out.log" 2>&1 || { cat "$TEST_TMPDIR/out.log"; return 1; }
    assert_eq 'C:\Windows;%USERPROFILE%\.local\bin' "$(_written_value)" "written although the rc needed nothing"
}
run_test "native Windows: the user PATH step runs even when the rc file was done by an earlier install" test_native_runs_even_when_rc_is_done

test_native_dry_run() {
    local rc="$TEST_TMPDIR/.bashrc"
    echo '# empty' > "$rc"
    _win_env; _fixture_read 'C:\Windows'
    _run_native "$rc" "/usr/bin:/bin" true > "$TEST_TMPDIR/out.log" 2>&1 || { cat "$TEST_TMPDIR/out.log"; return 1; }
    assert_file_not_exists "$WINPATH_STUB_WRITES" "dry run writes nothing to the registry"
    assert_contains "$(cat "$TEST_TMPDIR/out.log")" 'Would add %USERPROFILE%\.local\bin to the Windows user PATH' "dry run says what it would do"
}
run_test "native Windows: dry run reads, writes nothing, says what it would do" test_native_dry_run

test_native_powershell_silent_warns_once() {
    local rc="$TEST_TMPDIR/.bashrc" out
    echo '# empty' > "$rc"
    _win_env; : > "$WINPATH_STUB_READ"
    _run_native "$rc" "/usr/bin:/bin" > "$TEST_TMPDIR/out.log" 2>&1 || { cat "$TEST_TMPDIR/out.log"; return 1; }
    out=$(cat "$TEST_TMPDIR/out.log")
    assert_file_not_exists "$WINPATH_STUB_WRITES" "no blind write when the current value is unknown"
    assert_contains "$out" "[WARN]" "a warning, not a failure"
    assert_contains "$out" "powershell.exe did not answer" "naming the cause"
    assert_eq "1" "$(grep -c 'Windows user PATH' "$TEST_TMPDIR/out.log")" "one line"
}
run_test "native Windows: PowerShell silent → one warning with the manual step, nothing written" test_native_powershell_silent_warns_once

test_off_windows_never_calls_windows() {
    local rc="$TEST_TMPDIR/.bashrc" p
    for p in linux wsl macos; do
        echo '# empty' > "$rc"
        _win_env; _fixture_read 'C:\Windows'
        PLATFORM="$p" USERPROFILE='C:\Users\Test' _run "$rc" "$TEST_TMPDIR/stub:/usr/bin:/bin" > "$TEST_TMPDIR/out.log" 2>&1 || { cat "$TEST_TMPDIR/out.log"; return 1; }
        assert_eq "0" "$(grep -c . "$WINPATH_STUB_CALLS")" "PLATFORM=$p: no Windows command invoked"
        assert_not_contains "$(cat "$TEST_TMPDIR/out.log")" "Windows user PATH" "PLATFORM=$p: nothing said about it"
    done
}
run_test "Linux / WSL / macOS: no powershell.exe, reg.exe, cmd.exe or setx is ever invoked" test_off_windows_never_calls_windows

suite_summary
