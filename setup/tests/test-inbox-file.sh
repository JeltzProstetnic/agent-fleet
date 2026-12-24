#!/usr/bin/env bash
# Tests for CFG-541: inbox filing helper + type-tag convention.
#
# The tag makes the queue drainable: a receiving session dispatches [fact] without
# deliberating instead of meeting N items of unknown and unequal cost. The helper
# exists so the tag is MECHANICAL rather than remembered — a convention nobody can
# forget is the only kind that survives (design-inbox-routing.md).
#
# The load-bearing tests are 5 and 6: the new format must remain readable by the
# EXISTING consumers in 03-inbox-services.sh, or filing breaks delivery fleet-wide.

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0
FAIL_DETAILS=""

pass() { ((TESTS_PASSED++)) || true; ((TESTS_RUN++)) || true; echo "  PASS: $1"; }
fail() { ((TESTS_FAILED++)) || true; ((TESTS_RUN++)) || true; FAIL_DETAILS="${FAIL_DETAILS}\n  FAIL: $1"; echo "  FAIL: $1"; }

SCRIPT_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
REPO_ROOT="$(dirname "$(dirname "$SCRIPT_DIR")")"
HELPER="$REPO_ROOT/setup/scripts/inbox-file.sh"

_tmp="$(mktemp -d)"
trap 'rm -rf "$_tmp"' EXIT

# Minimal registry the helper validates against
cat > "$_tmp/registry.md" <<'EOF'
## Projects

| Project | Type | Parent |
|---------|------|--------|
| cfg-agent-fleet | infra | - |
| Alpha | research | - |
| muse | code | - |

## Machines
EOF

INBOX="$_tmp/inbox.md"
: > "$INBOX"

run_helper() { bash "$HELPER" --inbox "$INBOX" --registry "$_tmp/registry.md" "$@" 2>&1; }

echo "=== CFG-541 inbox filing helper ==="

if [ ! -f "$HELPER" ]; then
    fail "helper $HELPER does not exist"
    echo; echo "── Summary ──"; echo "  Total: 1"; echo "  Failed: 1"; exit 1
fi

# ── Test 1: rejects an invalid type ─────────────────────────────────────────
if run_helper --project Alpha --type nonsense --body "x" >/dev/null 2>&1; then
    fail "invalid type was accepted"
else
    pass "invalid type is rejected"
fi

# ── Test 2: rejects a project absent from the registry ──────────────────────
# 3.2b already warns about undeliverable tags AFTER filing; catching it at filing
# time is strictly better, because the filer is the one who knows what they meant.
if run_helper --project notaproject --type fact --body "x" >/dev/null 2>&1; then
    fail "unknown project was accepted"
else
    pass "project absent from registry.md is rejected at filing time"
fi

# ── Test 3: accepts each of the four valid types ────────────────────────────
_ok=1
for t in fact rule work fyi; do
    run_helper --project muse --type "$t" --body "body for $t" >/dev/null 2>&1 || _ok=0
done
if [ "$_ok" -eq 1 ]; then pass "all four types (fact/rule/work/fyi) accepted"
else fail "at least one valid type was rejected"; fi

# ── Test 4: the tag lands AFTER the project name, in the decided format ─────
: > "$INBOX"
run_helper --project Alpha --type fact --priority P1 --source "muse WSL 2026-08-26" \
           --body "record the thing" >/dev/null 2>&1
_line="$(head -1 "$INBOX")"
if printf '%s' "$_line" | grep -q '^- \[ \] \*\*Alpha\*\* \[fact\] (P1'; then
    pass "tag is placed after the project name in the decided format"
else
    fail "unexpected line format: $_line"
fi

# ── Test 5 (load-bearing): existing project-delivery regex still matches ────
# This is the exact expression 03-inbox-services.sh Check 3.2 uses.
PROJECT_NAME=Alpha
if grep -qi -- "\- \[ \].*\*\*[[:space:]]*$PROJECT_NAME[[:space:]]*\*\*" "$INBOX"; then
    pass "Check 3.2 delivery regex still matches a tagged item"
else
    fail "tagged item is INVISIBLE to the existing delivery regex — would break routing fleet-wide"
fi

# ── Test 6 (load-bearing): 3.2b tag extraction must not ingest the type ─────
# If "[fact]" leaked into the extracted project name, every tagged item would be
# reported as an unknown tag and the warning would become permanent noise.
_extracted=$(grep -o '^\- \[ \] \*\*[^*]*\*\*' "$INBOX" \
    | sed -e 's/^\- \[ \] \*\*//' -e 's/\*\*$//' -e 's/ *(.*//' \
    | tr '[:upper:]' '[:lower:]' | sort -u)
if [ "$_extracted" = "alpha" ]; then
    pass "3.2b extracts the project name cleanly, type tag does not leak in"
else
    fail "3.2b extracted '$_extracted' instead of 'alpha'"
fi

# ── Test 7: body is preserved verbatim ──────────────────────────────────────
if grep -qF 'record the thing' "$INBOX"; then
    pass "body text is preserved verbatim"
else
    fail "body text was mangled"
fi

# ── Test 8: appends rather than truncating ──────────────────────────────────
run_helper --project muse --type work --body "second item" >/dev/null 2>&1
if [ "$(grep -c '^- \[ \]' "$INBOX")" -eq 2 ]; then
    pass "filing appends, does not truncate"
else
    fail "expected 2 items after second filing, got $(grep -c '^- \[ \]' "$INBOX")"
fi

# ── CFG-553: the inflow cap ────────────────────────────────────────────────
# Measured: ~12 items/day in, against a drain that happens maybe monthly (301 items
# on 2026-08-19 → 163 on 08-24 → 187 on 08-26). Routing and splitting bound what a
# session PAYS; neither bounds what it RECEIVES, so the queue regrows regardless.
# The asymmetry is the whole problem: filing is free and draining is expensive, so
# the cost belongs on the filer, who still has the context to consolidate.
echo "=== CFG-553 per-project inflow cap ==="

_cap_inbox="$_tmp/cap.md"
: > "$_cap_inbox"
for i in $(seq 1 5); do
    echo "- [ ] **muse** [work] (P2 — filler $i): item $i" >> "$_cap_inbox"
done

# ── CFG-559: the cap warns, it never refuses ────────────────────────────────
# The owner, 2026-09-10: "sessions have stopped reporting issues to other projects because
# they do not force without my say so." That is the whole defect in one sentence.
# CFG-553 put the cost on the FILER to make it consolidate; CFG-554 already had to
# reopen fact/fyi for the same reason. The remaining work/rule wall kept failing the
# same way, because the filer is a DIFFERENT project's session and the only escape
# hatch (--force) needs the owner's authority, which a session correctly will not self-grant.
# So the report is simply lost, and the fleet looks quiet because reporting broke.
#
# Measured corruption, not theory: an item in cfg's own inbox reads "[rule] filings to
# this project are currently refused over the ceiling, so they arrive as a [fact]" —
# a session mislabelled a rule to get past the wall, which destroys the type tag that
# CFG-541 exists to make the dispatch mechanical.
#
# New contract: every filing lands. Backpressure moves to the RECEIVER, which is the
# only party that can actually drain, and the warning says so.

# ── Test 9: a [work] filing at the ceiling is accepted ──────────────────────
if INBOX_PROJECT_CEILING=5 bash "$HELPER" --inbox "$_cap_inbox" --registry "$_tmp/registry.md" \
        --project muse --type work --body "one too many" >/dev/null 2>&1; then
    pass "a [work] filing at the ceiling is accepted — reporting never breaks"
else
    fail "a [work] filing was refused at the ceiling — the report is lost"
fi

# ── Test 10: the accepted filing was actually written ───────────────────────
if grep -q 'one too many' "$_cap_inbox"; then
    pass "the over-ceiling filing landed in the inbox"
else
    fail "over-ceiling filing was accepted but never appended"
fi

# ── Test 11: acceptance is loud, and aimed at the receiver ──────────────────
# A cap that says nothing is no cap at all. The warning must survive, it just must
# not eat the item — and it must name draining, which only the receiver can do.
_msg=$(INBOX_PROJECT_CEILING=5 bash "$HELPER" --inbox "$_cap_inbox" --registry "$_tmp/registry.md" \
        --project muse --type work --body "still over" 2>&1 || true)
if printf '%s' "$_msg" | grep -qi 'drain\|over its ceiling\|over ceiling'; then
    pass "an over-ceiling filing still warns loudly"
else
    fail "over-ceiling filing was silent: $_msg"
fi

# ── Test 12: --force always works, so a real finding is never lost ──────────
# The cap must be a speed bump, not a wall — a session at shutdown with a genuine
# finding has to be able to record it.
if INBOX_PROJECT_CEILING=5 bash "$HELPER" --inbox "$_cap_inbox" --registry "$_tmp/registry.md" \
        --project muse --type work --force --body "genuinely urgent" >/dev/null 2>&1 \
   && grep -q 'genuinely urgent' "$_cap_inbox"; then
    pass "--force overrides the cap, so nothing is ever truly blocked"
else
    fail "--force did not override the cap"
fi

# ── Test 13: the ceiling is per PROJECT, not per file ───────────────────────
# Another project must not be penalised for muse's hoard. Deliberately typed `work`,
# not `fact` — under CFG-554 a `fact` filing is exempt from the ceiling entirely, so
# a fact-typed probe here would pass without ever exercising per-project scoping.
if INBOX_PROJECT_CEILING=5 bash "$HELPER" --inbox "$_cap_inbox" --registry "$_tmp/registry.md" \
        --project Alpha --type work --body "unrelated project" >/dev/null 2>&1; then
    pass "the ceiling is scoped per project, not per file"
else
    fail "an unrelated project was blocked by muse's item count"
fi

# ── CFG-554: the ceiling must not close the correction lane ────────────────
# The owner, 2026-08-27: "report to cfg that this mechanism is unacceptable. where else
# should other projects write???" The cross-project boundary is a HARD rule — a
# project may write only inside its own directory and everything else goes through
# the inbox. A blocking ceiling on that one channel leaves a project holding a
# correction to a canonical file with no legal path at all.
#
# The asymmetry the fix rests on: `fact` and `fyi` are execute-and-delete and
# read-and-delete. Neither can accumulate unless the RECEIVER ignores it, so
# capping them punishes the writer for the reader's backlog. `work` and `rule`
# genuinely queue, so they keep the backpressure.
echo "=== CFG-554 the correction lane is never closed ==="

_lane_inbox="$_tmp/lane.md"
: > "$_lane_inbox"
for i in $(seq 1 5); do
    echo "- [ ] **muse** [work] (P2 — filler $i): item $i" >> "$_lane_inbox"
done

# ── Test 14: a `fact` is accepted at the ceiling ────────────────────────────
# The live case that surfaced this: contacts.md #29 held a wrong Zenodo concept DOI
# that had already been emailed to an external researcher. One digit, unambiguous,
# data-integrity — and the mechanism refused it.
if INBOX_PROJECT_CEILING=5 bash "$HELPER" --inbox "$_lane_inbox" --registry "$_tmp/registry.md" \
        --project muse --type fact --body "canonical file holds a wrong value" >/dev/null 2>&1 \
   && grep -q 'wrong value' "$_lane_inbox"; then
    pass "a [fact] is filed at the ceiling — the correction lane stays open"
else
    fail "a [fact] was refused at the ceiling; a correction has no legal channel"
fi

# ── Test 15: a `fyi` is accepted at the ceiling ─────────────────────────────
if INBOX_PROJECT_CEILING=5 bash "$HELPER" --inbox "$_lane_inbox" --registry "$_tmp/registry.md" \
        --project muse --type fyi --body "read and delete" >/dev/null 2>&1 \
   && grep -q 'read and delete' "$_lane_inbox"; then
    pass "a [fyi] is filed at the ceiling — read-and-delete cannot accumulate"
else
    fail "a [fyi] was refused at the ceiling"
fi

# ── Test 16: `work` and `rule` are accepted at the ceiling too ──────────────
# The inversion of the old assertion. A queued type is still the receiver's problem,
# but losing the report is strictly worse than carrying it: an item in the queue can
# be drained later, an item that was never filed is gone with the session that held it.
_all_land=1
for _t in work rule; do
    if ! INBOX_PROJECT_CEILING=5 bash "$HELPER" --inbox "$_lane_inbox" --registry "$_tmp/registry.md" \
            --project muse --type "$_t" --body "queued type $_t over ceiling" >/dev/null 2>&1; then
        _all_land=0
        fail "a [$_t] was refused at the ceiling — the report is lost"
    fi
done
[ "$_all_land" -eq 1 ] && pass "[work] and [rule] land at the ceiling — no report is ever dropped"

# ── Test 17: the warning names who must act, not how to bypass ──────────────
# The owner's question in CFG-554 was "where else should other projects write?" The answer is
# now "here, always" — so the message must stop advertising --force as the way through
# and must instead put the obligation on the receiving project, which can act on it.
_msg2=$(INBOX_PROJECT_CEILING=5 bash "$HELPER" --inbox "$_lane_inbox" --registry "$_tmp/registry.md" \
        --project muse --type work --body "warned not refused" 2>&1 || true)
if printf '%s' "$_msg2" | grep -qi 'drain' && printf '%s' "$_msg2" | grep -qi 'muse'; then
    pass "the warning names the receiving project and the drain obligation"
else
    fail "warning does not put the obligation on the receiver: $_msg2"
fi

# ── Test 19: nothing is refused at any depth ────────────────────────────────
# The anti-regression that encodes the owner's requirement directly. At 10x the ceiling every
# type must still exit 0. If this ever goes red, cross-project reporting is broken again
# and the fleet will look quiet for the wrong reason.
_deep="$_tmp/deep.md"
: > "$_deep"
for i in $(seq 1 50); do
    echo "- [ ] **muse** [work] (P2 — filler $i): item $i" >> "$_deep"
done
_never_refused=1
for _t in fact fyi work rule; do
    if ! INBOX_PROJECT_CEILING=5 bash "$HELPER" --inbox "$_deep" --registry "$_tmp/registry.md" \
            --project muse --type "$_t" --body "deep queue $_t" >/dev/null 2>&1; then
        _never_refused=0
        fail "a [$_t] was refused at 10x the ceiling"
    fi
done
if [ "$_never_refused" -eq 1 ] && [ "$(grep -c 'deep queue' "$_deep")" -eq 4 ]; then
    pass "no type is refused at any depth — reporting cannot break"
else
    fail "a filing was lost at 10x the ceiling"
fi

# ── Test 18: the exemption is reported, not silent ──────────────────────────
# An over-ceiling project must not look healthy just because facts flow through it.
_msg3=$(INBOX_PROJECT_CEILING=5 bash "$HELPER" --inbox "$_lane_inbox" --registry "$_tmp/registry.md" \
        --project muse --type fact --body "another correction" 2>&1)
if printf '%s' "$_msg3" | grep -qi 'ceiling\|over'; then
    pass "an exempt filing still reports that the project is over its ceiling"
else
    fail "exempt filing was silent about the backlog: $_msg3"
fi

# ── Summary ────────────────────────────────────────────────────────────────
echo
echo "── Summary ──"
echo "  Total:   $TESTS_RUN"
echo "  Passed:  $TESTS_PASSED"
# ══════════════════════════════════════════════════════════════════════════════
# FIX 1 (lrn 2026-09-23, owner-approved): inbox-file.sh must verify what it wrote
# ══════════════════════════════════════════════════════════════════════════════
# An item filed 2026-09-23 read "⇒ ** ist tracked und jetzt modified.**" — the filename
# had vanished, because backticks in the --body argument were run as COMMAND SUBSTITUTION
# by the caller's shell before inbox-file.sh ever saw them. Empty string, error to stderr,
# item filed anyway, caller none the wiser. Backtick identifiers are house style in inbox
# bodies; four such items were created in that one session. (It is not a rare shape: the
# same substitution ate two phrases out of a git commit message in this session.)

echo ""
echo "=== FIX 1: the filed body is verified against the passed body ==="

# A REGISTERED project name is required — the script refuses an unknown one before it ever
# appends — but --inbox redirects the write, so nothing real is touched.
_fx_dir="$(mktemp -d)"
: > "$_fx_dir/scratch-inbox.md"

_file_body() {  # <body> → stderr+stdout of a filing run against a scratch inbox
    : > "$_fx_dir/scratch-inbox.md"
    bash "$HELPER" --project cfg-agent-fleet --type fact --body "$1" \
        --inbox "$_fx_dir/scratch-inbox.md" 2>&1
}

_out=$(_file_body 'a clean one-line body with no surprises')
if printf '%s' "$_out" | grep -qi 'differ\|WARNING'; then
    fail "FIX 1: an intact body must file without a warning"
else
    pass "FIX 1: an intact body files without a warning"
fi

# A body containing a newline silently becomes SEVERAL inbox lines: the continuation lines
# carry no `- [ ]` prefix, so every sweep that counts open items misses them. This is the
# read-back check earning its keep.
_out=$(_file_body 'first line
second line that loses its item prefix')
if printf '%s' "$_out" | grep -qi 'differ\|WARNING\|verif'; then
    pass "FIX 1: a body that cannot round-trip as one line warns loudly"
else
    fail "FIX 1: a body that cannot round-trip as one line warns loudly"
fi

# The command-substitution signature: backticks were evaluated away, leaving an empty
# emphasis or code span where an identifier used to be.
_out=$(_file_body 'the file ** ist tracked und jetzt modified.**')
if printf '%s' "$_out" | grep -qi 'backtick\|substitut'; then
    pass "FIX 1: the command-substitution damage signature is named"
else
    fail "FIX 1: the command-substitution damage signature is named"
fi

rm -rf "$_fx_dir"

# ══════════════════════════════════════════════════════════════════════════════
# CFG-798 (home 2026-10-21): a target with no trailing newline swallowed the new item
# ══════════════════════════════════════════════════════════════════════════════
echo ""
echo "=== CFG-798: appending to a file that lacks a trailing newline ==="
_nl_dir="$(mktemp -d)"
printf '# Inbox — cfg-agent-fleet\n- [ ] older item\n<!-- trailing comment, no newline -->' > "$_nl_dir/inbox.md"
bash "$HELPER" --project cfg-agent-fleet --type fact --body "newline guard probe" \
    --inbox "$_nl_dir/inbox.md" >/dev/null 2>&1
_last=$(tail -1 "$_nl_dir/inbox.md")
if [[ "$_last" == "- [ ] "*"newline guard probe" ]] && grep -qx '<!-- trailing comment, no newline -->' "$_nl_dir/inbox.md"; then
    pass "CFG-798: the new item starts its own line; the comment line is left intact"
else
    fail "CFG-798: item glued onto the previous line (last line: $_last)"
fi
rm -rf "$_nl_dir"

# ══════════════════════════════════════════════════════════════════════════════
# CFG-1091 D3: a deleted registry target is refused and its successor named; --repo
# ══════════════════════════════════════════════════════════════════════════════
# oldnotes was deleted 2026-11-04 and an item was filed for it on 11-13 — the check read
# the registry name, never its status. Nothing will ever read a dead project's inbox.
echo ""
echo "=== CFG-1091: deleted targets are refused, --repo routes a sandbox ==="
_d3="$(mktemp -d)"
mkdir -p "$_d3/repo/cross-project"
cat > "$_d3/repo/registry.md" <<'EOF'
## Projects

| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|--------------|----------|------|-------|-------|
| home | P2 | — | `~/home` | — | test | personal | active | |
| oldnotes | — | home | `~/oldnotes` | — | test | business | deleted 2026-11-04 | **Merged into `~/home/garden/`** |
| alpha | P2 | — | `~/alpha` | — | test | code | active | |

### Removed Projects

| Project | Previous Path | Status | Notes |
|---------|--------------|--------|-------|
| claude-demo | `~/demo` | Deleted from filesystem + GitHub | nothing took it over |

## Machines
EOF

_rc=0; _out=$(bash "$HELPER" --repo "$_d3/repo" --project oldnotes --type work --body "mail for a dead project" 2>&1) || _rc=$?
if [ "$_rc" -ne 0 ] && printf '%s' "$_out" | grep -q 'deleted' && printf '%s' "$_out" | grep -q -- '--project home'; then
    pass "D3: a deleted project is refused and the successor 'home' is named"
else
    fail "D3: deleted project not refused with successor (rc=$_rc): $_out"
fi
if [ -e "$_d3/repo/cross-project/inbox/oldnotes.md" ]; then
    fail "D3: a refused filing still created oldnotes.md"
else
    pass "D3: a refused filing writes nothing"
fi
_rc=0; _out=$(bash "$HELPER" --repo "$_d3/repo" --project claude-demo --type fyi --body "x" 2>&1) || _rc=$?
if [ "$_rc" -ne 0 ] && printf '%s' "$_out" | grep -qi 'no successor'; then
    pass "D3: a project in the Removed table is refused and the missing successor is said"
else
    fail "D3: removed project not refused (rc=$_rc): $_out"
fi

# --repo: the per-project file and the default registry live under THAT repo, and the
# library is found next to the helper — so a writer in another repo (or a test sandbox)
# never touches the real inbox.
_rc=0; _out=$(bash "$HELPER" --repo "$_d3/repo" --project alpha --type work --body "routed by --repo" 2>&1) || _rc=$?
if [ "$_rc" -eq 0 ] && grep -q 'routed by --repo' "$_d3/repo/cross-project/inbox/alpha.md" 2>/dev/null; then
    pass "--repo files into <repo>/cross-project/inbox/alpha.md"
else
    fail "--repo did not route (rc=$_rc): $_out"
fi
if [ -f "$REPO_ROOT/cross-project/inbox/alpha.md" ] && grep -q 'routed by --repo' "$REPO_ROOT/cross-project/inbox/alpha.md" 2>/dev/null; then
    fail "--repo leaked a test item into the real repo"
else
    pass "--repo writes nothing into the real repo"
fi
rm -rf "$_d3"

# ══════════════════════════════════════════════════════════════════════════════
# CFG-1112 (b): --attach <file> — private material leaves the filing session as an attachment
# ══════════════════════════════════════════════════════════════════════════════
# tmp-sweep deleted a project's private notes on 2026-11-19 because they waited in tmp/ for a
# hand-off. The owner's decision (2026-11-25): file them as an inbox attachment instead.
echo ""
echo "=== CFG-1112: --attach copies files into cross-project/attachments/<project>/ ==="
_at="$(mktemp -d)"
mkdir -p "$_at/repo/cross-project" "$_at/src/sub"
cat > "$_at/repo/registry.md" <<'EOF'
## Projects

| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|--------------|----------|------|-------|-------|
| cfg-agent-fleet | P1 | — | `~/cfg` | — | test | infra | active | |
| acme/widget | P2 | acme | `~/acme/widget` | — | test | code | active | |

## Machines
EOF
printf 'private note line 1\nline 2 with `code` and ümlaut\n' > "$_at/src/note one.md"
printf 'second file\n' > "$_at/src/sub/review.md"
_today="$(date +%Y-%m-%d)"
_adir="$_at/repo/cross-project/attachments/cfg-agent-fleet"

# A1: one attachment — byte-identical copy at <date>-<safe name>, source left in place
_rc=0; _out=$(bash "$HELPER" --repo "$_at/repo" --project cfg-agent-fleet --type work \
    --body "store this privately" --attach "$_at/src/note one.md" 2>&1) || _rc=$?
_copy="$_adir/$_today-note_one.md"
if [ "$_rc" -eq 0 ] && [ -f "$_copy" ] && cmp -s "$_copy" "$_at/src/note one.md"; then
    pass "A1: --attach copies the file byte-identically to attachments/<project>/<date>-<safe name>"
else
    fail "A1: no byte-identical copy at $_copy (rc=$_rc): $_out"
fi
[ -f "$_at/src/note one.md" ] && pass "A1: the source file is left in place" || fail "A1: source file was removed"

# A2: the item names the attachment by its repo-relative path, on ONE line
_item=$(grep -F 'store this privately' "$_at/repo/cross-project/inbox/cfg-agent-fleet.md" 2>/dev/null)
if printf '%s' "$_item" | grep -qF "cross-project/attachments/cfg-agent-fleet/$_today-note_one.md" \
   && [ "$(grep -c 'store this privately' "$_at/repo/cross-project/inbox/cfg-agent-fleet.md")" -eq 1 ]; then
    pass "A2: the item line names the attachment's repo-relative path"
else
    fail "A2: item does not name the attachment: $_item"
fi
printf '%s' "$_out" | grep -qF "$_today-note_one.md" \
    && pass "A2: the helper prints where the attachment landed" \
    || fail "A2: output does not name the attachment: $_out"

# A3: repeatable — two files, both copied, both named
_rc=0; _out=$(bash "$HELPER" --repo "$_at/repo" --project cfg-agent-fleet --type fact \
    --body "two files" --attach "$_at/src/sub/review.md" --attach "$_at/src/note one.md" 2>&1) || _rc=$?
_item=$(grep -F 'two files' "$_at/repo/cross-project/inbox/cfg-agent-fleet.md" 2>/dev/null)
if [ "$_rc" -eq 0 ] && [ -f "$_adir/$_today-review.md" ] \
   && printf '%s' "$_item" | grep -qF "$_today-review.md"; then
    pass "A3: --attach is repeatable"
else
    fail "A3: second attachment missing (rc=$_rc): $_out"
fi

# A4: a same-named DIFFERENT file never overwrites an earlier attachment
printf 'a different note\n' > "$_at/src/sub/note one.md"
_rc=0; bash "$HELPER" --repo "$_at/repo" --project cfg-agent-fleet --type fyi \
    --body "collision" --attach "$_at/src/sub/note one.md" >/dev/null 2>&1 || _rc=$?
if cmp -s "$_adir/$_today-note_one.md" "$_at/src/note one.md" \
   && [ -f "$_adir/$_today-note_one-2.md" ] && cmp -s "$_adir/$_today-note_one-2.md" "$_at/src/sub/note one.md"; then
    pass "A4: a name collision with different content gets a -2 suffix, the first copy is untouched"
else
    fail "A4: collision handling wrong (rc=$_rc): $(ls "$_adir" | tr '\n' ' ')"
fi

# A5: a missing attachment refuses BEFORE anything is filed or copied
_before=$(wc -l < "$_at/repo/cross-project/inbox/cfg-agent-fleet.md")
_rc=0; _out=$(bash "$HELPER" --repo "$_at/repo" --project cfg-agent-fleet --type work \
    --body "points at nothing" --attach "$_at/src/note one.md" --attach "$_at/src/missing.md" 2>&1) || _rc=$?
_after=$(wc -l < "$_at/repo/cross-project/inbox/cfg-agent-fleet.md")
if [ "$_rc" -ne 0 ] && [ "$_before" -eq "$_after" ] && printf '%s' "$_out" | grep -qF 'missing.md'; then
    pass "A5: a missing attachment is refused, nothing filed, the file is named"
else
    fail "A5: missing attachment not refused cleanly (rc=$_rc, lines $_before→$_after): $_out"
fi

# A6: a directory is refused (attach files, not trees)
_rc=0; bash "$HELPER" --repo "$_at/repo" --project cfg-agent-fleet --type work \
    --body "a tree" --attach "$_at/src/sub" >/dev/null 2>&1 || _rc=$?
[ "$_rc" -ne 0 ] && pass "A6: a directory is refused" || fail "A6: a directory was accepted"

# A7: a nested project maps to the same safe name its inbox file uses
_rc=0; _out=$(bash "$HELPER" --repo "$_at/repo" --project acme/widget --type fyi \
    --body "nested" --attach "$_at/src/sub/review.md" 2>&1) || _rc=$?
if [ "$_rc" -eq 0 ] && [ -f "$_at/repo/cross-project/attachments/acme-widget/$_today-review.md" ]; then
    pass "A7: a nested project's attachments go to attachments/<its inbox file's safe name>/"
else
    fail "A7: nested project attachment misplaced (rc=$_rc): $_out"
fi

# A8: --attach with no value is an argument error
_rc=0; bash "$HELPER" --repo "$_at/repo" --project cfg-agent-fleet --type work --body "x" --attach >/dev/null 2>&1 || _rc=$?
[ "$_rc" -eq 2 ] && pass "A8: --attach without a file exits 2" || fail "A8: --attach without a file gave rc=$_rc"

# A9: nothing lands in the real repo
if [ -d "$REPO_ROOT/cross-project/attachments/cfg-agent-fleet" ] \
   && ls "$REPO_ROOT/cross-project/attachments/cfg-agent-fleet" 2>/dev/null | grep -q 'note_one'; then
    fail "A9: a test attachment leaked into the real repo"
else
    pass "A9: --attach with --repo writes nothing into the real repo"
fi
rm -rf "$_at"

# ══════════════════════════════════════════════════════════════════════════════
# CFG-1701: inbox-file.sh delivers via a private worktree (F1/F3)
# ══════════════════════════════════════════════════════════════════════════════
# Delivery must never touch the caller's tree, index or local branch — shared
# checkouts where several sessions work caused rebase conflicts and leaked
# unpushed commits. The fix: a temporary worktree detached from origin/<branch>,
# the item is written there, committed there, pushed from there.
echo ""
echo "=== CFG-1701 F1/F3: worktree-based commit and push ==="

# ── Helper: set up a temp git repo with a bare "origin" ───────────────────────
_mk_git_sandbox() {
    local _sb="$_tmp/sb_$1"
    local _bare="$_tmp/bare_$1"
    mkdir -p "$_bare" "$_sb"
    git -C "$_bare" init --bare -q 2>/dev/null
    git -C "$_sb" init -q 2>/dev/null
    git -C "$_sb" config user.email "test@test" 2>/dev/null
    git -C "$_sb" config user.name "Test" 2>/dev/null
    mkdir -p "$_sb/cross-project/inbox"
    cat > "$_sb/registry.md" <<'REGEOF'
## Projects

| Project | Type | Parent |
|---------|------|--------|
| cfg-agent-fleet | infra | - |
| Alpha | research | - |
| muse | code | - |

## Machines
REGEOF
    printf '# Inbox — Alpha\n\n' > "$_sb/cross-project/inbox/alpha.md"
    git -C "$_sb" add -A 2>/dev/null
    git -C "$_sb" commit -q -m "init" 2>/dev/null
    git -C "$_sb" remote add origin "$_bare" 2>/dev/null
    git -C "$_sb" push -u origin "$(git -C "$_sb" branch --show-current)" -q 2>/dev/null
    printf '%s|%s' "$_sb" "$_bare"
}

# ── Test D1: filing delivers the item to the bare origin ───────────────────
_pair=$(_mk_git_sandbox d1)
_d1_repo="${_pair%%|*}"; _d1_bare="${_pair##*|}"
_rc=0; _out=$(bash "$HELPER" --repo "$_d1_repo" --project Alpha --type work --body "deliver me" 2>&1) || _rc=$?
_pushed=$(git -C "$_d1_bare" log --oneline -1 2>/dev/null)
if [ "$_rc" -eq 0 ] \
   && printf '%s' "$_out" | grep -qi 'filed and pushed:' \
   && printf '%s' "$_out" | grep -qi 'reads it at its next prompt' \
   && printf '%s' "$_out" | grep -qi 'Alpha' \
   && printf '%s' "$_pushed" | grep -qi 'inbox alpha'; then
    pass "D1: filing delivers the item to the bare origin via worktree"
else
    fail "D1: filing did not deliver (rc=$_rc, bare log: $_pushed): $_out"
fi

# ── Test D2: the commit message includes the trailer ───────────────────────
_cmsg=$(git -C "$_d1_bare" log --format='%B' -1 2>/dev/null)
if printf '%s' "$_cmsg" | grep -qi 'Co-Authored-By'; then
    pass "D2: commit message carries the Co-Authored-By trailer"
else
    fail "D2: no Co-Authored-By trailer in commit: $_cmsg"
fi

# ── Test D3: caller's staged files, modified files and local commits are untouched ──
_pair=$(_mk_git_sandbox d3)
_d3_repo="${_pair%%|*}"; _d3_bare="${_pair##*|}"
# Make a local-only commit that must NOT be pushed
printf 'local only\n' > "$_d3_repo/local-only.txt"
git -C "$_d3_repo" add local-only.txt 2>/dev/null
git -C "$_d3_repo" commit -q -m "local-only commit" -- local-only.txt 2>/dev/null
_local_hash=$(git -C "$_d3_repo" rev-parse HEAD 2>/dev/null)
# Now stage an unrelated file and dirty a tracked file
printf 'staged but unrelated\n' > "$_d3_repo/unrelated.txt"
git -C "$_d3_repo" add unrelated.txt 2>/dev/null
printf 'modified tracked file\n' >> "$_d3_repo/registry.md"
_rc=0; bash "$HELPER" --repo "$_d3_repo" --project Alpha --type fact --body "worktree isolation" >/dev/null 2>&1 || _rc=$?
# Staged file must still be staged
_staged=$(git -C "$_d3_repo" diff --cached --name-only 2>/dev/null)
# Modified file must still be modified
_dirty=$(git -C "$_d3_repo" diff --name-only 2>/dev/null)
# The local-only commit must NOT appear in the bare origin
_bare_has_local=$(git -C "$_d3_bare" log --oneline --all 2>/dev/null | grep -c 'local-only' || true)
_ok=1
printf '%s' "$_staged" | grep -qF 'unrelated.txt' || _ok=0
printf '%s' "$_dirty" | grep -qF 'registry.md' || _ok=0
[ "$_bare_has_local" -eq 0 ] || _ok=0
if [ "$_ok" -eq 1 ]; then
    pass "D3: caller's staged files, dirty files and unpushed commits are untouched"
else
    fail "D3: caller tree was disturbed (staged: $_staged, dirty: $_dirty, local in bare: $_bare_has_local)"
fi

# ── Test D4: a repo with no remote writes to tree and reports no upstream ──
_d4="$_tmp/sb_d4"
mkdir -p "$_d4/cross-project/inbox"
git -C "$_d4" init -q 2>/dev/null
git -C "$_d4" config user.email "test@test" 2>/dev/null
git -C "$_d4" config user.name "Test" 2>/dev/null
cat > "$_d4/registry.md" <<'REGEOF'
## Projects

| Project | Type | Parent |
|---------|------|--------|
| Alpha | research | - |

## Machines
REGEOF
printf '# Inbox — Alpha\n\n' > "$_d4/cross-project/inbox/alpha.md"
git -C "$_d4" add -A 2>/dev/null
git -C "$_d4" commit -q -m "init" 2>/dev/null
_rc=0; _out=$(bash "$HELPER" --repo "$_d4" --project Alpha --type fyi --body "no remote here" 2>&1) || _rc=$?
if [ "$_rc" -eq 0 ] \
   && printf '%s' "$_out" | grep -qi 'no upstream' \
   && grep -q 'no remote here' "$_d4/cross-project/inbox/alpha.md"; then
    pass "D4: no-remote repo writes to caller tree and reports no upstream"
else
    fail "D4: no-remote repo (rc=$_rc): $_out"
fi

# ── Test D5: INBOX_FILE_NO_DELIVER=1 writes to caller tree, no push ───────
_pair=$(_mk_git_sandbox d5)
_d5_repo="${_pair%%|*}"; _d5_bare="${_pair##*|}"
_before_hash=$(git -C "$_d5_bare" rev-parse HEAD 2>/dev/null)
_rc=0; _out=$(INBOX_FILE_NO_DELIVER=1 bash "$HELPER" --repo "$_d5_repo" --project Alpha --type work --body "no deliver" 2>&1) || _rc=$?
_after_hash=$(git -C "$_d5_bare" rev-parse HEAD 2>/dev/null)
if [ "$_rc" -eq 0 ] \
   && grep -q 'no deliver' "$_d5_repo/cross-project/inbox/alpha.md" \
   && [ "$_before_hash" = "$_after_hash" ]; then
    pass "D5: INBOX_FILE_NO_DELIVER=1 writes to caller tree, no commit or push"
else
    fail "D5: INBOX_FILE_NO_DELIVER=1 misbehaved (rc=$_rc, hashes: $_before_hash/$_after_hash): $_out"
fi

# ── Test D6: a rejected push retries with fetch+rebase in the worktree ────
_pair=$(_mk_git_sandbox d6)
_d6_repo="${_pair%%|*}"; _d6_bare="${_pair##*|}"
_d6_rival="$_tmp/sb_d6_rival"
git clone -q "$_d6_bare" "$_d6_rival" 2>/dev/null
git -C "$_d6_rival" config user.email "rival@test" 2>/dev/null
git -C "$_d6_rival" config user.name "Rival" 2>/dev/null
printf 'rival change\n' > "$_d6_rival/rival.txt"
git -C "$_d6_rival" add rival.txt 2>/dev/null
git -C "$_d6_rival" commit -q -m "rival commit" 2>/dev/null
git -C "$_d6_rival" push -q 2>/dev/null
_rc=0; _out=$(bash "$HELPER" --repo "$_d6_repo" --project Alpha --type work --body "rebase retry" 2>&1) || _rc=$?
_pushed=$(git -C "$_d6_bare" log --oneline -5 2>/dev/null)
if [ "$_rc" -eq 0 ] \
   && printf '%s' "$_out" | grep -qi 'filed and pushed:' \
   && printf '%s' "$_out" | grep -qi 'reads it at its next prompt' \
   && printf '%s' "$_pushed" | grep -qi 'inbox alpha'; then
    pass "D6: a rejected push rebases in the worktree and retries successfully"
else
    fail "D6: rejected push + rebase retry failed (rc=$_rc, bare: $_pushed): $_out"
fi

# ── Test D7: the worktree is cleaned up after a successful delivery ────────
_pair=$(_mk_git_sandbox d7)
_d7_repo="${_pair%%|*}"
_rc=0; bash "$HELPER" --repo "$_d7_repo" --project Alpha --type fyi --body "cleanup check" >/dev/null 2>&1 || _rc=$?
_dangling=$(git -C "$_d7_repo" worktree list 2>/dev/null | grep -c 'inbox-deliver' || true)
if [ "$_dangling" -eq 0 ]; then
    pass "D7: worktree is gone after successful delivery"
else
    fail "D7: worktree still exists after delivery ($_dangling found)"
fi

# ── Test D8: the worktree is cleaned up after a failed delivery ────────────
# Break the bare so push always fails (rename its refs)
_pair=$(_mk_git_sandbox d8)
_d8_repo="${_pair%%|*}"; _d8_bare="${_pair##*|}"
chmod 000 "$_d8_bare/refs" 2>/dev/null
_rc=0; _out=$(bash "$HELPER" --repo "$_d8_repo" --project Alpha --type work --body "fail cleanup" 2>&1) || _rc=$?
chmod 755 "$_d8_bare/refs" 2>/dev/null
_dangling=$(git -C "$_d8_repo" worktree list 2>/dev/null | grep -c 'inbox-deliver' || true)
if [ "$_dangling" -eq 0 ]; then
    pass "D8: worktree is gone after failed delivery"
else
    fail "D8: worktree persists after failure ($_dangling found)"
fi

# ── Test D9: a stale local main (behind origin) still delivers ─────────────
_pair=$(_mk_git_sandbox d9)
_d9_repo="${_pair%%|*}"; _d9_bare="${_pair##*|}"
_d9_rival="$_tmp/sb_d9_rival"
git clone -q "$_d9_bare" "$_d9_rival" 2>/dev/null
git -C "$_d9_rival" config user.email "rival@test" 2>/dev/null
git -C "$_d9_rival" config user.name "Rival" 2>/dev/null
printf 'rival ahead\n' > "$_d9_rival/ahead.txt"
git -C "$_d9_rival" add ahead.txt 2>/dev/null
git -C "$_d9_rival" commit -q -m "ahead of local" 2>/dev/null
git -C "$_d9_rival" push -q 2>/dev/null
# d9_repo is now behind origin — do NOT pull
_rc=0; _out=$(bash "$HELPER" --repo "$_d9_repo" --project Alpha --type work --body "stale local" 2>&1) || _rc=$?
_pushed=$(git -C "$_d9_bare" log --oneline -1 2>/dev/null)
if [ "$_rc" -eq 0 ] \
   && printf '%s' "$_out" | grep -qi 'filed and pushed:' \
   && printf '%s' "$_out" | grep -qi 'reads it at its next prompt' \
   && printf '%s' "$_pushed" | grep -qi 'inbox alpha'; then
    pass "D9: a stale local main still delivers via worktree (fetches origin)"
else
    fail "D9: stale local main (rc=$_rc, bare: $_pushed): $_out"
fi

# ── Test D10: deliver mode does NOT write into the caller's tree ───────────
_pair=$(_mk_git_sandbox d10)
_d10_repo="${_pair%%|*}"
_before=$(cat "$_d10_repo/cross-project/inbox/alpha.md" 2>/dev/null)
_rc=0; bash "$HELPER" --repo "$_d10_repo" --project Alpha --type work --body "invisible locally" >/dev/null 2>&1 || _rc=$?
_after=$(cat "$_d10_repo/cross-project/inbox/alpha.md" 2>/dev/null)
if [ "$_before" = "$_after" ]; then
    pass "D10: deliver mode does not write into the caller's tree"
else
    fail "D10: caller's inbox file was modified by delivery"
fi

# ══════════════════════════════════════════════════════════════════════════════
# CFG-1701 F2: priority warning when body names P0/P1 without --priority
# ══════════════════════════════════════════════════════════════════════════════
echo ""
echo "=== CFG-1701 F2: priority warning for body mentioning P0/P1 ==="

# ── Test P1: body says "P0" without --priority → warning on stderr ─────────
_pair=$(_mk_git_sandbox p1)
_p1_repo="${_pair%%|*}"
_rc=0; _out=$(bash "$HELPER" --repo "$_p1_repo" --project Alpha --type work --body "this is P0 urgent" 2>&1) || _rc=$?
if [ "$_rc" -eq 0 ] && printf '%s' "$_out" | grep -qi 'default priority\|priority.*P0'; then
    pass "P1: body mentioning P0 without --priority warns on stderr"
else
    fail "P1: no warning for body mentioning P0 (rc=$_rc): $_out"
fi

# ── Test P2: body says "(P1)" without --priority → warning on stderr ───────
_pair=$(_mk_git_sandbox p2)
_p2_repo="${_pair%%|*}"
_rc=0; _out=$(bash "$HELPER" --repo "$_p2_repo" --project Alpha --type fact --body "needs (P1) attention" 2>&1) || _rc=$?
if [ "$_rc" -eq 0 ] && printf '%s' "$_out" | grep -qi 'default priority\|priority.*P1'; then
    pass "P2: body mentioning (P1) without --priority warns on stderr"
else
    fail "P2: no warning for body mentioning (P1) (rc=$_rc): $_out"
fi

# ── Test P3: body says P0 WITH --priority → no warning ─────────────────────
_pair=$(_mk_git_sandbox p3)
_p3_repo="${_pair%%|*}"
_rc=0; _out=$(bash "$HELPER" --repo "$_p3_repo" --project Alpha --type work --priority P0 --body "this is P0 urgent" 2>&1) || _rc=$?
if [ "$_rc" -eq 0 ] && ! printf '%s' "$_out" | grep -qi 'default priority'; then
    pass "P3: body mentioning P0 with explicit --priority gives no warning"
else
    fail "P3: spurious warning when --priority is given (rc=$_rc): $_out"
fi

# ── Test P4: body says P2 or P3 without --priority → no warning ───────────
_pair=$(_mk_git_sandbox p4)
_p4_repo="${_pair%%|*}"
_rc=0; _out=$(bash "$HELPER" --repo "$_p4_repo" --project Alpha --type work --body "this is P2 normal" 2>&1) || _rc=$?
if [ "$_rc" -eq 0 ] && ! printf '%s' "$_out" | grep -qi 'default priority'; then
    pass "P4: body mentioning P2 without --priority gives no warning"
else
    fail "P4: false warning for P2 in body (rc=$_rc): $_out"
fi

# ── Summary ────────────────────────────────────────────────────────────────
echo
echo "── Summary ──"
echo "  Total:   $TESTS_RUN"
echo "  Passed:  $TESTS_PASSED"
if [ "$TESTS_FAILED" -gt 0 ]; then
    echo "  Failed:  $TESTS_FAILED"
    echo -e "$FAIL_DETAILS"
    exit 1
fi
exit 0
