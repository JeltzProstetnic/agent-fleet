#!/usr/bin/env bash
# lib-winpath.sh — the Windows USER PATH (HKCU\Environment\Path) for the native-Windows port (CFG-1169; MG
# Q-AFX-WINPATH (a), 2026-12-01). Sourced by setup/lib.sh (the installer lists %USERPROFILE%\.local\bin there) and
# by setup/scripts/afx.sh (its afx.cmd note reads whether <bin> is listed). Native Windows only: every caller gates
# on _is_native_windows, so nothing here runs on Linux, macOS or WSL. Pure function definitions, no side effects.
#
# How the value travels, and why:
#   - Windows PowerShell 5.1 (powershell.exe, ships with Windows) does the registry I/O through .NET: GetValue with
#     DoNotExpandEnvironmentNames returns the RAW REG_EXPAND_SZ string, SetValue(..., ExpandString) writes it back
#     as REG_EXPAND_SZ — %SystemRoot%, %JAVA_HOME% and friends survive byte for byte. Not used, on purpose:
#     [Environment]::SetEnvironmentVariable('Path', …, 'User') (writes REG_SZ, i.e. flattens), setx (truncates at
#     1024 chars) and reg.exe (prints in the console's OEM code page, which would mangle non-ASCII entries on the
#     way back through bash).
#   - The value crosses the bash/PowerShell boundary as base64 of UTF-8 in BOTH directions, so neither Windows
#     command-line quoting, MSYS path conversion nor a console code page can touch it. Deciding (spelling-blind
#     membership) and appending happen in bash and are tested for real; PowerShell runs two fixed one-line scripts.
#   - Running Explorer and new shells learn of the change through WM_SETTINGCHANGE, which the .NET Framework
#     broadcasts after every [Environment]::SetEnvironmentVariable(…, 'User') — so the write script calls it with a
#     dummy name and $null: deleting a value that never existed changes nothing, Path itself never goes through it.
#   - $ErrorActionPreference='Stop' in both scripts: a failing step ends the script before its answer line, so a
#     missing NONE/B64: (read) or WRITTEN (write) is the one failure signal callers need — nothing is written blind.
# Tests: setup/tests/test-lib-winpath.sh (stub powershell.exe); the installer path in test-ensure-local-bin-path.sh,
# the afx note in test-afx.sh. Never run against a real Windows from a test.

# _winpath_ps <script> — <script> in a profile-less, prompt-less Windows PowerShell, CRs stripped; 127 when there
# is no powershell.exe. MSYS path conversion is off for the call (base64 can contain '/'). Under _timeout when
# lib-portable.sh is loaded.
_winpath_ps() {
    command -v powershell.exe >/dev/null 2>&1 || return 127
    local -a to=()
    if declare -F _timeout >/dev/null; then to=(_timeout 30); fi
    MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' ${to[@]+"${to[@]}"} powershell.exe -NoProfile -NonInteractive -Command "$1" 2>/dev/null </dev/null | tr -d '\r'
}

# One line: NONE when HKCU\Environment has no Path value, else B64:<base64 of the UTF-8 raw value>.
_winpath_ps_read_script() {
    tr '\n' ' ' <<'EOF'
$ErrorActionPreference='Stop';
$k=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment');
$v=$null;
if ($k) { $v=$k.GetValue('Path', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames); $k.Close() };
if ($null -eq $v) { 'NONE' } else { 'B64:' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]$v)) }
EOF
}

# _winpath_ps_write_script <base64> — one line: the decoded value becomes the user Path (REG_EXPAND_SZ), the
# change is broadcast, WRITTEN is printed.
_winpath_ps_write_script() {
    local s
    s=$(tr '\n' ' ' <<'EOF'
$ErrorActionPreference='Stop';
$v=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__B64__'));
$k=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment');
$k.SetValue('Path', $v, [Microsoft.Win32.RegistryValueKind]::ExpandString);
$k.Close();
[Environment]::SetEnvironmentVariable('AGENT_FLEET_PATH_REFRESH', $null, 'User');
'WRITTEN'
EOF
)
    printf '%s\n' "${s//__B64__/$1}"
}

# _winpath_norm <entry> — one spelling for a PATH entry: lower-cased, quotes dropped, / → \, surrounding blanks
# and trailing backslashes gone, %USERPROFILE% and %HOMEDRIVE%%HOMEPATH% expanded from this shell's Windows
# variables (Git Bash inherits them). Two entries name the same folder when they normalise alike.
_winpath_norm() {
    local e="${1//\//\\}" up hd
    e="${e//\"/}"
    e="${e,,}"
    e="${e#"${e%%[![:space:]]*}"}"
    e="${e%"${e##*[![:space:]]}"}"
    up="${USERPROFILE:-}"; up="${up//\//\\}"; up="${up,,}"
    hd="${HOMEDRIVE:-}${HOMEPATH:-}"; hd="${hd//\//\\}"; hd="${hd,,}"
    if [ -n "$up" ]; then e="${e//%userprofile%/$up}"; fi
    if [ -n "$hd" ]; then e="${e//%homedrive%%homepath%/$hd}"; fi
    while [ "${e%\\}" != "$e" ]; do e="${e%\\}"; done
    printf '%s\n' "$e"
}

# _winpath_contains <raw-value> <entry> — 0 when a ';'-separated entry of <raw-value> names <entry>'s folder.
_winpath_contains() {
    local want p parts=()
    want=$(_winpath_norm "$2")
    IFS=';' read -r -a parts <<< "$1"
    for p in ${parts[@]+"${parts[@]}"}; do
        [ -n "$p" ] || continue
        if [ "$(_winpath_norm "$p")" = "$want" ]; then return 0; fi
    done
    return 1
}

# _winpath_append <raw-value> <entry> — <raw-value> byte for byte, then <entry> after exactly one ';' (none when
# the value is empty; a trailing ';' is reused, never doubled).
_winpath_append() {
    case "$1" in
        '') printf '%s' "$2" ;;
        *';') printf '%s%s' "$1" "$2" ;;
        *) printf '%s;%s' "$1" "$2" ;;
    esac
}

# _winpath_read — prints the raw user Path value, unexpanded (empty when there is none). 1 when PowerShell gave no
# answer — not installed, failed, or printed something else — so callers warn instead of writing blind.
_winpath_read() {
    local out
    out=$(_winpath_ps "$(_winpath_ps_read_script)" | tail -n 1) || true
    case "$out" in
        NONE) return 0 ;;
        B64:*) printf '%s' "${out#B64:}" | base64 -d 2>/dev/null ;;
        *) return 1 ;;
    esac
}

# _winpath_write <value> — <value> becomes the user Path (REG_EXPAND_SZ) and the change is broadcast. 0 only when
# PowerShell confirmed the write.
_winpath_write() {
    local b64 out
    b64=$(printf '%s' "$1" | base64 | tr -d '\n')
    out=$(_winpath_ps "$(_winpath_ps_write_script "$b64")" | tail -n 1) || true
    [ "$out" = "WRITTEN" ]
}

# _winpath_user_has <folder> — 0 when the user PATH lists <folder> in any spelling, 1 when not, 2 when unknown
# (PowerShell gave no answer). Read-only.
_winpath_user_has() {
    local raw
    raw=$(_winpath_read) || return 2
    _winpath_contains "$raw" "$1"
}
