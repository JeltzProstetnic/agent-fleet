#!/usr/bin/env bash
# cc-configdir-claudemd.sh — keep ~/.claude/CLAUDE.md loading when CLAUDE_CONFIG_DIR is set (CFG-1545).
#
# Claude Code >= 2.1.347 stops reading ~/.claude/CLAUDE.md and ~/.claude/rules when CLAUDE_CONFIG_DIR points
# anywhere else — the fleet sets it on every machine whose config dir is not ~/.claude itself, so every global rule
# would silently vanish at the next start. Measured fix (CFG-1542 S1, 2026-12-16, on 2.1.280 AND 2.1.348, projects
# outside $HOME): $CLAUDE_CONFIG_DIR/CLAUDE.md holding the one line `@~/.claude/CLAUDE.md` loads the global exactly
# once (the binary then never loads ~/.claude/CLAUDE.md on its own), with no imports dialog; $CLAUDE_CONFIG_DIR/rules
# as a symlink to ~/.claude/rules keeps the rules. UNMEASURED: whether 2.1.280 double-loads the global for a project
# UNDER $HOME when that file exists — so `ensure` refuses to write anything below 2.1.347. Write it only as part of
# the update to >= 2.1.347 (cc-update.sh Phase 8.5), never on an older version — and on a rollback below 2.1.347
# `retract` moves the file ensure wrote (recognised by its exact content, nothing else) to a dated backup.
#
# Usage: cc-configdir-claudemd.sh ensure <config-dir> <cc-version>
#            config dir resolves (symlinks followed) to ~/.claude, or version < 2.1.347 → NOT_NEEDED, nothing touched.
#            Else: writes <config-dir>/CLAUDE.md = one HTML-comment header line + `@~/.claude/CLAUDE.md` (WRITTEN),
#            leaves a file that already imports the global alone (UNCHANGED), moves any other existing file (or
#            symlink) to CLAUDE.md.bak-<YYYYMMDD-HHMMSS> first (BACKUP), and links <config-dir>/rules → ~/.claude/rules
#            when that directory exists (RULES). Idempotent. Exit 0; 1 when a write failed; 2 on usage.
#        cc-configdir-claudemd.sh check <config-dir> <cc-version>
#            OK (exit 0; the line also says where the rules link stands), MISSING (exit 1: version >= 2.1.347 and the
#            file is absent or does not import ~/.claude/CLAUDE.md — the fix command is in the line), NOT_NEEDED
#            (exit 0). Reads only.
#        cc-configdir-claudemd.sh retract <config-dir> <cc-version>
#            The rollback: a version BELOW 2.1.347 is being installed (cc-update.sh Phase 8.5, version-switched) and
#            the file ensure wrote would sit on a version where its effect is unmeasured. Moves <config-dir>/CLAUDE.md
#            to CLAUDE.md.bak-<YYYYMMDD-HHMMSS> ONLY when its content is exactly what ensure writes (RETRACTED), and
#            removes <config-dir>/rules only when it is the symlink ensure made (RULES). NOT_NEEDED (exit 0, nothing
#            touched) for a version >= 2.1.347, a config dir that resolves to ~/.claude, an absent file, and a file
#            with any other content — that last one adds a WARNING line naming the file. Exit 1 when the move failed.
#        cc-configdir-claudemd.sh installed-version <mirror-dir>
#            The installed Claude Code version the way cc-install-invariants.sh reads it: npm package.json → the
#            binary's --version (variant.json binaryPath, else native/claude) → an x.y.z in variant.json. Exit 1 and
#            no output when none of them answers.
# Env: CC_CONFIGDIR_GLOBAL_DIR — the directory the import points at (default $HOME/.claude); used for the
#      "config dir IS the global dir" comparison and for the rules link. The import line itself always reads
#      `@~/.claude/CLAUDE.md` — Claude Code expands ~ to $HOME at load time.
# Tests: setup/tests/test-cc-configdir-claudemd.sh (incl. a live run of the real binary through tui_probe.py).
set -uo pipefail

CCD_MIN_VERSION="2.1.347"
CCD_IMPORT_LINE='@~/.claude/CLAUDE.md'
CCD_HEADER='<!-- Fleet (CFG-1545): Claude Code >= 2.1.347 no longer reads ~/.claude/CLAUDE.md when CLAUDE_CONFIG_DIR is set; the import below restores it. Written by cc-configdir-claudemd.sh. -->'

_ccd_ver_lt() { [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" == "$1" ]]; }
_ccd_semver() { grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true; }
_ccd_field() { [[ -f "$1" ]] || return 0; grep -o "\"$2\": *\"[^\"]*\"" "$1" 2>/dev/null | head -1 | sed 's/.*: *"\([^"]*\)".*/\1/' || true; }
_ccd_canon() {  # canonical path, symlinks followed (a missing last component is kept)
    readlink -f "$1" 2>/dev/null && return 0
    local d; d=$(cd "$(dirname "$1")" 2>/dev/null && pwd -P) || { printf '%s\n' "$1"; return 0; }
    printf '%s/%s\n' "$d" "$(basename "$1")"
}
_ccd_probe() {  # _ccd_probe <binary> → x.y.z from --version, bounded, empty on any failure
    [[ -n "$1" && -x "$1" ]] || return 0
    if command -v timeout >/dev/null 2>&1; then timeout 5 "$1" --version 2>/dev/null </dev/null | _ccd_semver || true
    else "$1" --version 2>/dev/null </dev/null | _ccd_semver || true; fi
}

# _ccd_imports <file> — true when a line of <file> is `@~/.claude/CLAUDE.md` or `@<global dir>/CLAUDE.md`
_ccd_imports() {
    local line abs="@$CCD_GLOBAL/CLAUDE.md"
    [[ -f "$1" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line#"${line%%[![:space:]]*}"}"; line="${line%"${line##*[![:space:]]}"}"
        [[ "$line" == "$CCD_IMPORT_LINE" || "$line" == "$abs" ]] && return 0
    done < "$1"
    return 1
}

# _ccd_rules_state <config-dir> → linked | none | not-linked | real-dir
_ccd_rules_state() {
    local link="$1/rules"
    [[ -d "$CCD_GLOBAL/rules" ]] || { printf 'none'; return 0; }
    if [[ -L "$link" ]]; then
        [[ "$(_ccd_canon "$link")" == "$(_ccd_canon "$CCD_GLOBAL/rules")" ]] && printf 'linked' || printf 'not-linked'
    elif [[ -e "$link" ]]; then printf 'real-dir'
    else printf 'not-linked'; fi
}

# _ccd_is_global <config-dir> → prints the NOT_NEEDED line and returns 0 when the config dir IS the global dir (office)
_ccd_is_global() {
    [[ "$(_ccd_canon "$1")" == "$(_ccd_canon "$CCD_GLOBAL")" ]] || return 1
    printf 'NOT_NEEDED: %s is %s itself (resolved: %s) — Claude Code reads it directly\n' "$1" "$CCD_GLOBAL" "$(_ccd_canon "$1")"
}

# _ccd_is_ours <file> → true when <file> is a regular file holding exactly what ensure writes (header + import line)
_ccd_is_ours() {
    [[ -f "$1" && ! -L "$1" ]] && cmp -s "$1" <(printf '%s\n%s\n' "$CCD_HEADER" "$CCD_IMPORT_LINE")
}

# _ccd_not_needed <config-dir> <version> → prints the NOT_NEEDED line and returns 0 when ensure/check have nothing to do
_ccd_not_needed() {
    local cfg="$1" ver="$2"
    _ccd_is_global "$cfg" && return 0
    if _ccd_ver_lt "$ver" "$CCD_MIN_VERSION"; then
        printf 'NOT_NEEDED: Claude Code %s is below %s and reads ~/.claude/CLAUDE.md itself — nothing written (a config-dir CLAUDE.md on an older version is unmeasured for projects under $HOME; CFG-1545)\n' "$ver" "$CCD_MIN_VERSION"
        return 0
    fi
    return 1
}

_ccd_link_rules() {  # <config-dir> — prints one RULES line; returns 1 when a link could not be made
    local cfg="$1" state; state=$(_ccd_rules_state "$cfg")
    case "$state" in
        none)     printf 'RULES: none — %s/rules does not exist, nothing to link\n' "$CCD_GLOBAL" ;;
        linked)   printf 'RULES: %s/rules → %s/rules (already linked)\n' "$cfg" "$CCD_GLOBAL" ;;
        real-dir) printf 'RULES: %s/rules exists and is not a symlink — left alone (move it aside to link %s/rules)\n' "$cfg" "$CCD_GLOBAL" ;;
        *)  if ln -sfn "$CCD_GLOBAL/rules" "$cfg/rules" 2>/dev/null; then printf 'RULES: linked %s/rules → %s/rules\n' "$cfg" "$CCD_GLOBAL"
            else printf 'RULES: FAILED to link %s/rules → %s/rules\n' "$cfg" "$CCD_GLOBAL"; return 1; fi ;;
    esac
}

cmd_ensure() {  # <config-dir> <version>
    local cfg="$1" ver="$2" file="$1/CLAUDE.md" bak
    _ccd_not_needed "$cfg" "$ver" && return 0
    mkdir -p "$cfg" 2>/dev/null || { printf 'ERROR: cannot create %s\n' "$cfg"; return 1; }
    if _ccd_imports "$file"; then
        printf 'UNCHANGED: %s already imports ~/.claude/CLAUDE.md\n' "$file"
    else
        if [[ -e "$file" || -L "$file" ]]; then
            bak="$file.bak-$(date +%Y%m%d-%H%M%S)"
            mv "$file" "$bak" 2>/dev/null || { printf 'ERROR: cannot move %s aside\n' "$file"; return 1; }
            printf 'BACKUP: %s (the previous %s did not import the global)\n' "$bak" "$file"
        fi
        printf '%s\n%s\n' "$CCD_HEADER" "$CCD_IMPORT_LINE" > "$file" 2>/dev/null \
            || { printf 'ERROR: cannot write %s\n' "$file"; return 1; }
        printf 'WRITTEN: %s imports ~/.claude/CLAUDE.md (Claude Code %s; CFG-1545)\n' "$file" "$ver"
    fi
    _ccd_link_rules "$cfg"
}

_ccd_unlink_rules() {  # <config-dir> — removes <config-dir>/rules only when it is the symlink ensure makes
    local link="$1/rules" target
    [[ -L "$link" ]] || return 0
    target=$(readlink "$link" 2>/dev/null || true)
    if [[ "$target" == "$CCD_GLOBAL/rules" || "$(_ccd_canon "$link")" == "$(_ccd_canon "$CCD_GLOBAL/rules")" ]]; then
        if rm -f "$link" 2>/dev/null; then printf 'RULES: removed the symlink %s → %s/rules\n' "$link" "$CCD_GLOBAL"
        else printf 'RULES: FAILED to remove the symlink %s\n' "$link"; return 1; fi
    else
        printf 'RULES: %s is a symlink ensure did not make (→ %s) — left alone\n' "$link" "$target"
    fi
}

cmd_retract() {  # <config-dir> <version> — undo ensure on a rollback below 2.1.347; never touch a file that is not ours
    local cfg="$1" ver="$2" file="$1/CLAUDE.md" bak
    _ccd_is_global "$cfg" && return 0
    if ! _ccd_ver_lt "$ver" "$CCD_MIN_VERSION"; then
        printf 'NOT_NEEDED: Claude Code %s is at or above %s and needs the import file — nothing to retract (CFG-1545)\n' "$ver" "$CCD_MIN_VERSION"
        return 0
    fi
    if [[ ! -e "$file" && ! -L "$file" ]]; then
        printf 'NOT_NEEDED: %s is absent — nothing to retract\n' "$file"
        return 0
    fi
    if ! _ccd_is_ours "$file"; then
        printf 'NOT_NEEDED: %s is not the file ensure writes — left alone\n' "$file"
        printf 'WARNING: a config-dir CLAUDE.md on Claude Code %s (below %s) is unmeasured for projects under $HOME (CFG-1545) — review %s by hand\n' \
            "$ver" "$CCD_MIN_VERSION" "$file"
        return 0
    fi
    bak="$file.bak-$(date +%Y%m%d-%H%M%S)"
    mv "$file" "$bak" 2>/dev/null || { printf 'ERROR: cannot move %s aside\n' "$file"; return 1; }
    printf 'RETRACTED: %s → %s (Claude Code %s is below %s; a config-dir CLAUDE.md there is unmeasured for projects under $HOME; CFG-1545)\n' \
        "$file" "$bak" "$ver" "$CCD_MIN_VERSION"
    _ccd_unlink_rules "$cfg"
}

cmd_check() {  # <config-dir> <version>
    local cfg="$1" ver="$2" file="$1/CLAUDE.md" why state
    _ccd_not_needed "$cfg" "$ver" && return 0
    if _ccd_imports "$file"; then
        state=$(_ccd_rules_state "$cfg")
        case "$state" in
            none) state="no $CCD_GLOBAL/rules to link" ;; linked) state="rules linked" ;;
            *) state="rules not linked ($state) — run: afx cc-configdir-claudemd ensure $cfg $ver" ;;
        esac
        printf 'OK: %s imports ~/.claude/CLAUDE.md; %s\n' "$file" "$state"
        return 0
    fi
    if [[ -e "$file" || -L "$file" ]]; then why="exists but does not import ~/.claude/CLAUDE.md"; else why="is absent"; fi
    printf 'MISSING: %s %s — Claude Code %s loads NO ~/.claude/CLAUDE.md and NO ~/.claude/rules while CLAUDE_CONFIG_DIR is set (CFG-1545). Fix: afx cc-configdir-claudemd ensure %s %s\n' \
        "$file" "$why" "$ver" "$cfg" "$ver"
    return 1
}

cmd_installed_version() {  # <mirror-dir> — the chain cc-install-invariants.sh §1 uses
    local mirror="$1" pkg="$1/npm/node_modules/@anthropic-ai/claude-code/package.json" variant="$1/variant.json" v bin k
    v=$(_ccd_field "$pkg" version | _ccd_semver)
    if [[ -z "$v" ]]; then
        bin=$(_ccd_field "$variant" binaryPath)
        [[ -n "$bin" && -x "$bin" ]] || bin="$mirror/native/claude"
        v=$(_ccd_probe "$bin")
    fi
    if [[ -z "$v" ]]; then
        for k in nativeVersion claudeOrig npmVersion; do v=$(_ccd_field "$variant" "$k" | _ccd_semver); [[ -n "$v" ]] && break; done
    fi
    [[ -n "$v" ]] || return 1
    printf '%s\n' "$v"
}

usage() { sed -n '14,38p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2; exit 2; }

cc_configdir_claudemd_main() {
    CCD_GLOBAL="${CC_CONFIGDIR_GLOBAL_DIR:-$HOME/.claude}"
    local verb="${1:-}"
    case "$verb" in
        ensure|check|retract)
            [[ $# -eq 3 && -n "$2" ]] || usage
            [[ "$3" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { printf 'ERROR: version must be x.y.z, got %s\n' "${3:-<none>}" >&2; usage; }
            "cmd_$verb" "${2%/}" "$3" ;;
        installed-version) [[ $# -eq 2 && -n "$2" ]] || usage; cmd_installed_version "${2%/}" ;;
        *) usage ;;
    esac
}

cc_configdir_claudemd_main "$@"
