#!/usr/bin/env bash
# test-afleet-integrity.sh — Smoke tests for launcher chain integrity
# Catches: syntax errors, missing functions, set -e, broken sourcing
# Run: bash setup/tests/test-afleet-integrity.sh

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PASS=0; FAIL=0; TESTS=0
pass() { ((PASS++)); ((TESTS++)); echo "  PASS: $1"; }
fail() { ((FAIL++)); ((TESTS++)); echo "  FAIL: $1"; }

AFLEET="$REPO_ROOT/setup/scripts/afleet.sh"
AFLEET_LIB="$REPO_ROOT/setup/scripts/afleet-lib.sh"
# afleet.sh was split at the 600-line line (CFG-171, CFG-1799): the launcher body lives in three files.
AFLEET_PRE="$REPO_ROOT/setup/scripts/afleet-pre.sh"
AFLEET_LAUNCH="$REPO_ROOT/setup/scripts/afleet-launch.sh"
LAUNCHER_FILES=("$AFLEET" "$AFLEET_PRE" "$AFLEET_LAUNCH")

echo "=== afleet launcher integrity tests ==="

# ── T1: Syntax check all launcher scripts ────────────────────────
echo ""
echo "T1: Syntax check"
for f in "${LAUNCHER_FILES[@]}" "$AFLEET_LIB"; do
    if [[ -f "$f" ]]; then
        if bash -n "$f" 2>/dev/null; then
            pass "syntax OK: $(basename "$f")"
        else
            fail "syntax ERROR: $(basename "$f")"
        fi
    else
        fail "file missing: $(basename "$f")"
    fi
done

# ── T2: afleet.sh must NOT contain 'set -e' ─────────────────────
echo ""
echo "T2: No set -e in launcher"
if grep -qE '^set\s+-[a-z]*e[a-z]*\b' "${LAUNCHER_FILES[@]}" 2>/dev/null; then
    fail "afleet.sh uses set -e — launcher must NEVER use errexit"
else
    pass "no set -e found"
fi

# ── T3: _fallback_launch function exists ─────────────────────────
echo ""
echo "T3: Fallback launch mechanism"
if grep -q '_fallback_launch' "$AFLEET" 2>/dev/null; then
    pass "_fallback_launch defined in afleet.sh"
else
    fail "_fallback_launch not found — launcher has no degraded mode"
fi

# ── T4: source afleet-lib.sh is guarded ──────────────────────────
echo ""
echo "T4: Library sourcing is guarded"
if grep -qE 'bash -n.*afleet-lib\.sh' "$AFLEET" 2>/dev/null; then
    pass "afleet-lib.sh sourcing includes syntax check"
else
    fail "afleet-lib.sh sourcing has no syntax guard"
fi
for part in afleet-pre.sh afleet-launch.sh; do
    if grep -qE "bash -n.*${part//./\\.}" "$AFLEET" 2>/dev/null \
       && grep -qE "source .*${part//./\\.}.*_fallback_launch" "$AFLEET" 2>/dev/null; then
        pass "$part sourcing has a syntax guard and falls back"
    else
        fail "$part sourcing has no syntax guard or no fallback"
    fi
done

# ── T5: Required functions resolve after sourcing lib ────────────
echo ""
echo "T5: Function resolution"

# Definitions in both files
all_defs=$(grep -ohE '^[[:space:]]*(function[[:space:]]+)?[a-zA-Z_][a-zA-Z0-9_]*[[:space:]]*\(\)' \
    "${LAUNCHER_FILES[@]}" "$AFLEET_LIB" 2>/dev/null \
    | sed 's/^[[:space:]]*//;s/function //;s/[[:space:]]*()$//' | sort -u)

required=(
    parse_registry
    parse_dashboard_cache
    start_spinner
    stop_spinner
    steamos_preflight
    pre_pull_all_repos
)

for func in "${required[@]}"; do
    if echo "$all_defs" | grep -qxF "$func"; then
        pass "resolved: $func"
    else
        fail "MISSING: $func — called but not defined"
    fi
done

# ── T6: No unguarded source commands ─────────────────────────────
echo ""
echo "T6: All source commands are guarded"
# Find source lines that don't have || or if/then guards
# A source command is guarded if: it has || on the same line, references _fallback_launch,
# or is inside an if-block (check 3 lines above for 'if [' guard)
unguarded=""
for lf in "${LAUNCHER_FILES[@]}"; do
while IFS=: read -r lineno line; do
    [[ -z "$lineno" ]] && continue
    # Skip lines with inline guards
    if echo "$line" | grep -qE '\|\||_fallback_launch'; then
        continue
    fi
    # Check if guarded by an if-block within 3 lines above
    start=$((lineno - 3)); [[ $start -lt 1 ]] && start=1
    context=$(sed -n "${start},${lineno}p" "$lf")
    if echo "$context" | grep -qE 'if \['; then
        continue
    fi
    unguarded="${unguarded:+$unguarded\n}$(basename "$lf"):$lineno:    $line"
done < <(grep -n '^\s*source\s' "$lf" 2>/dev/null || true)
done
if [[ -z "$unguarded" ]]; then
    pass "all source commands have error guards"
else
    fail "unguarded source found: $unguarded"
fi

# ── T7: exec to nonexistent files is guarded ────────────────────
echo ""
echo "T7: exec commands are guarded"
# Check each exec bash line has a -f guard within 3 lines above it
t7_fail=0
for lf in "${LAUNCHER_FILES[@]}"; do
while IFS=: read -r lineno line; do
    [[ -z "$lineno" ]] && continue
    start=$((lineno - 3)); [[ $start -lt 1 ]] && start=1
    context=$(sed -n "${start},${lineno}p" "$lf")
    if echo "$context" | grep -qE '\-f\b|if \['; then
        pass "exec at $(basename "$lf"):$lineno is guarded"
    else
        fail "unguarded exec at $(basename "$lf"):$lineno: $line"
        t7_fail=1
    fi
done < <(grep -n 'exec bash' "$lf" 2>/dev/null || true)
done
[[ $t7_fail -eq 0 ]] || true

# ── T8: mclaude launch line exists ───────────────────────────────
echo ""
echo "T8: Launch line reachable"
if grep -qE '"\$MCLAUDE"' "${LAUNCHER_FILES[@]}" 2>/dev/null; then
    pass "mclaude launch line found"
else
    fail "mclaude launch line missing"
fi

# ── T9: no bare `timeout` (agent-fleet GH#5) ────────────────────
# macOS has no GNU `timeout`: `timeout N bash git-sync-check.sh … || true` exited 127,
# the `|| true` hid it, and the git sync silently never ran. The launcher chain must
# use the portable `_timeout` from lib-portable.sh instead.
echo ""
echo "T9: No bare timeout in the launcher chain"
AFLEET_RECOVER="$REPO_ROOT/setup/scripts/afleet-recover.sh"
for f in "${LAUNCHER_FILES[@]}" "$AFLEET_RECOVER"; do
    bare=$(grep -nE '(^|[^_a-zA-Z-])timeout[[:space:]]+["$0-9]' "$f" 2>/dev/null \
        | grep -vE '^[0-9]+:[[:space:]]*#' | grep -v '_timeout()' || true)
    if [[ -z "$bare" ]]; then
        pass "no bare timeout call in $(basename "$f")"
    else
        fail "bare timeout call in $(basename "$f"): $bare"
    fi
done
if grep -qE '_timeout\(\)' "$REPO_ROOT/global/hooks/lib-portable.sh" \
   && grep -q 'lib-portable\.sh' "$AFLEET"; then
    pass "afleet.sh loads lib-portable.sh (portable _timeout)"
else
    fail "afleet.sh does not load lib-portable.sh's _timeout"
fi
# With a portable wrapper, a missing `timeout` no longer degrades anything, so the
# preflight must stop calling it out as a degradation.
if grep -E 'for bin in .*\btimeout\b' "${LAUNCHER_FILES[@]}" >/dev/null 2>&1; then
    fail "preflight still lists timeout as a (degrading) optional binary"
else
    pass "preflight no longer lists timeout"
fi

# ── Summary ──────────────────────────────────────────────────────
echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
