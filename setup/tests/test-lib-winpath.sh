#!/usr/bin/env bash
# Tests for setup/lib-winpath.sh — the Windows user PATH (HKCU\Environment\Path) helpers of the native-Windows
# port (CFG-1169, MG Q-AFX-WINPATH (a) 2026-12-01). PowerShell is a stub here: it records what it was asked to run
# and answers from a fixture, so nothing reaches a real Windows. What IS tested for real is the bash that decides
# (spelling-insensitive membership), appends and encodes — and the exact script a real PowerShell would receive.
source "$(dirname "$0")/test-helpers.sh"

suite_header "lib-winpath.sh (CFG-1169: ~/.local/bin on the Windows user PATH)"

LIB="$REPO_ROOT/setup/lib-winpath.sh"
TARGET='%USERPROFILE%\.local\bin'

# _win_stubs <dir> — fake powershell.exe: every call is appended to $WINPATH_STUB_CALLS; a registry read (GetValue)
# is answered with the content of $WINPATH_STUB_READ; a write (SetValue) is appended to $WINPATH_STUB_WRITES and
# confirmed. reg.exe, cmd.exe, setx and setx.exe only record themselves and fail — none may ever be called.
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

# _env — what a native-Windows installer sees: stubs first on PATH, a Windows profile, fresh fixture files
_env() {
    export WINPATH_STUB_CALLS="$TEST_TMPDIR/calls.log" WINPATH_STUB_READ="$TEST_TMPDIR/read.txt" WINPATH_STUB_WRITES="$TEST_TMPDIR/writes.log"
    export USERPROFILE='C:\Users\Test' HOMEDRIVE='C:' HOMEPATH='\Users\Test'
    _win_stubs "$TEST_TMPDIR/stub"
    : > "$WINPATH_STUB_CALLS"; rm -f "$WINPATH_STUB_WRITES"
}
# _wp <fn> [args…] — one helper under the installer's own shell options (lib.sh runs set -euo pipefail)
_wp() { ( set -euo pipefail; PATH="$TEST_TMPDIR/stub:/usr/bin:/bin"; source "$LIB"; "$@" ); }
# _fixture_read <raw> — the stub answers the next read the way a real PowerShell would: base64 of the UTF-8 value
_fixture_read() { printf 'B64:%s\n' "$(printf '%s' "$1" | base64 | tr -d '\n')" > "$WINPATH_STUB_READ"; }
# _written_value — the value the stub's write received, decoded
_written_value() { sed -n "s|.*FromBase64String('\([A-Za-z0-9+/=]*\)').*|\1|p" "$WINPATH_STUB_WRITES" | base64 -d; }

test_norm_spellings() {
    _env
    local want s
    want=$(_wp _winpath_norm 'C:\Users\Test\.local\bin')
    [ -n "$want" ] || { echo "    _winpath_norm printed nothing"; return 1; }
    for s in '%USERPROFILE%\.local\bin' '%UserProfile%\.local\bin\' 'c:\users\test\.LOCAL\BIN\\' '  %USERPROFILE%\.local\bin  ' \
             '"C:\Users\Test\.local\bin"' 'C:/Users/Test/.local/bin' '%HOMEDRIVE%%HOMEPATH%\.local\bin'; do
        assert_eq "$want" "$(_wp _winpath_norm "$s")" "spelling [$s] normalises to the literal folder"
    done
    assert_neq "$want" "$(_wp _winpath_norm '%USERPROFILE%\.local\binx')" "a longer name is not the folder"
    assert_neq "$want" "$(_wp _winpath_norm '%USERPROFILE%\.local')" "the parent is not the folder"
}
run_test "every spelling of the folder normalises to one form; neighbours do not" test_norm_spellings

test_contains() {
    _env
    local raw rc
    for raw in 'C:\Windows;%USERPROFILE%\.local\bin;%SystemRoot%\x' '%UserProfile%\.local\bin\' 'C:\a;c:\users\test\.LOCAL\BIN' 'C:\a;;C:/Users/Test/.local/bin;'; do
        rc=0; _wp _winpath_contains "$raw" "$TARGET" || rc=$?
        assert_eq "0" "$rc" "[$raw] lists the folder"
    done
    for raw in '' 'C:\Windows' 'C:\Windows;%USERPROFILE%\.local\binx;C:\Users\Test\.local' 'C:\Users\Test\.local\bin\tools'; do
        rc=0; _wp _winpath_contains "$raw" "$TARGET" || rc=$?
        assert_eq "1" "$rc" "[$raw] does not list the folder"
    done
}
run_test "_winpath_contains: literal, %USERPROFILE%, case and trailing-backslash spellings count; neighbours do not" test_contains

test_append() {
    _env
    assert_eq "$TARGET" "$(_wp _winpath_append '' "$TARGET")" "no value → the entry alone"
    assert_eq "C:\a;$TARGET" "$(_wp _winpath_append 'C:\a' "$TARGET")" "joined with one semicolon"
    assert_eq "C:\a;%X%;$TARGET" "$(_wp _winpath_append 'C:\a;%X%;' "$TARGET")" "a trailing semicolon is reused, never doubled"
}
run_test "_winpath_append keeps the old value byte for byte and adds one entry" test_append

test_read_roundtrip() {
    _env
    local raw='C:\Windows\system32;%SystemRoot%;%JAVA_HOME%\bin;C:\Users\Jürgen\Tools;'
    _fixture_read "$raw"
    assert_eq "$raw" "$(_wp _winpath_read)" "the raw value comes back byte for byte — %VARS% unexpanded, UTF-8 intact"
    local calls; calls=$(cat "$WINPATH_STUB_CALLS")
    assert_contains "$calls" "DoNotExpandEnvironmentNames" "read with the names unexpanded"
    assert_contains "$calls" "GetValue('Path'" "the user Path value"
    assert_contains "$calls" "-NoProfile -NonInteractive -Command" "profile-less, prompt-less PowerShell"
    assert_contains "$calls" "ErrorActionPreference='Stop'" "a failing step never passes as an answer"
    assert_eq "1" "$(grep -c . "$WINPATH_STUB_CALLS")" "exactly one Windows command for a read"
}
run_test "_winpath_read returns the raw REG_EXPAND_SZ value unexpanded and byte for byte" test_read_roundtrip

test_read_absent_and_silent() {
    _env
    local out rc
    echo NONE > "$WINPATH_STUB_READ"
    rc=0; out=$(_wp _winpath_read) || rc=$?
    assert_eq "0:" "$rc:$out" "no Path value reads as empty — and counts as an answer"
    : > "$WINPATH_STUB_READ"
    rc=0; out=$(_wp _winpath_read) || rc=$?
    assert_eq "1" "$rc" "a PowerShell that prints nothing is no answer"
    rc=0; out=$(PATH=/usr/bin:/bin bash -c "set -euo pipefail; source '$LIB'; _winpath_read") || rc=$?
    assert_eq "1" "$rc" "no powershell.exe on PATH is no answer"
}
run_test "_winpath_read: absent value → empty answer; silence or no powershell.exe → rc 1" test_read_absent_and_silent

test_write_expand_sz_preserving_vars() {
    _env
    local old='C:\Windows\system32;%SystemRoot%;%JAVA_HOME%\bin;C:\Users\Jürgen\Tools' new rc writes
    new="$old;$TARGET"
    rc=0; _wp _winpath_write "$new" || rc=$?
    assert_eq "0" "$rc" "the write is confirmed"
    assert_eq "$new" "$(_written_value)" "PowerShell receives the old value byte for byte plus the one entry"
    writes=$(cat "$WINPATH_STUB_WRITES")
    assert_contains "$writes" "SetValue('Path'" "the user Path value"
    assert_contains "$writes" "RegistryValueKind]::ExpandString" "written as REG_EXPAND_SZ"
    assert_contains "$writes" "ErrorActionPreference='Stop'" "a failing step never reports WRITTEN"
    assert_contains "$writes" "SetEnvironmentVariable('AGENT_FLEET_PATH_REFRESH', \$null, 'User')" "WM_SETTINGCHANGE through a dummy name"
    assert_not_contains "$writes" "SetEnvironmentVariable('Path'" "Path never goes through .NET SetEnvironmentVariable (REG_SZ — flattens %VARS%)"
    assert_not_contains "$(cat "$WINPATH_STUB_CALLS")" "setx" "setx is never used (truncates at 1024 chars)"
    assert_not_contains "$(cat "$WINPATH_STUB_CALLS")" "reg.exe" "no reg.exe round trip (OEM code page would mangle non-ASCII entries)"
    assert_not_contains "$(cat "$WINPATH_STUB_CALLS")" "cmd.exe" "no cmd.exe"
}
run_test "_winpath_write hands PowerShell the whole value as REG_EXPAND_SZ, broadcasts via a dummy, never setx" test_write_expand_sz_preserving_vars

test_write_unconfirmed() {
    _env
    printf '#!/usr/bin/env bash\necho "powershell.exe $*" >> "${WINPATH_STUB_CALLS:?}"\nexit 1\n' > "$TEST_TMPDIR/stub/powershell.exe"
    local rc=0; _wp _winpath_write "$TARGET" || rc=$?
    assert_eq "1" "$rc" "no WRITTEN → the write is not claimed"
}
run_test "_winpath_write without PowerShell's confirmation is a failure" test_write_unconfirmed

test_user_has() {
    _env
    local rc
    _fixture_read 'C:\a;%USERPROFILE%\.local\bin'
    rc=0; _wp _winpath_user_has 'C:\Users\Test\.local\bin' || rc=$?
    assert_eq "0" "$rc" "listed (literal form asked, %USERPROFILE% form stored)"
    _fixture_read 'C:\a'
    rc=0; _wp _winpath_user_has 'C:\Users\Test\.local\bin' || rc=$?
    assert_eq "1" "$rc" "not listed"
    : > "$WINPATH_STUB_READ"
    rc=0; _wp _winpath_user_has 'C:\Users\Test\.local\bin' || rc=$?
    assert_eq "2" "$rc" "unknown when PowerShell does not answer"
}
run_test "_winpath_user_has: 0 listed, 1 not, 2 unknown" test_user_has

suite_summary
