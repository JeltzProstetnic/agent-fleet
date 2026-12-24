#!/usr/bin/env bash
# CFG-541 — file a cross-project inbox item with a mandatory type tag.
#
# Why this script exists at all: the inbox is four queues sharing one file
# (fact / rule / work / fyi), written as identical lines, so a receiving session
# meets N items of unknown and wildly unequal cost and correctly starts none of
# them. The cheap items were never hard — they were unrecognisable. The tag is
# what makes the queue drainable, and a convention that has to be REMEMBERED is
# the kind that stops happening, so filing goes through here.
# Full reasoning: docs/design-inbox-routing.md
#
# Dispatch contract for the RECEIVING session:
#   fact → write the target file now, delete the item. No backlog entry, ever.
#   rule → Meta-Rules consent queue; only these legitimately wait on the owner.
#   work → promote to backlog.md.
#   fyi  → read, delete.
#   An item that names attachments: move each file to its permanent home (or delete it)
#   when the item is dispatched; the attachments dir is a mailbox, not an archive.
#
# Usage:
#   inbox-file.sh --project <name> --type <fact|rule|work|fyi> --body "<text>"
#                 [--priority P0|P1|P2|P3] [--summary "<short>"] [--source "<proj machine date>"]
#                 [--attach <file>]... [--repo <config-repo>] [--inbox <path>] [--registry <path>]
#   --attach copies a file (repeatable) into <repo>/cross-project/attachments/<project>/<date>-<name>
#   and names it in the item — for private material that must not wait in a swept tmp/ (CFG-1112).
#   --repo points the per-project files and the default registry at another repo
#   (a writer running from a different checkout, or a test sandbox) — CFG-1091.
set -uo pipefail

_repo_root() { cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../.." && pwd; }
REPO_ROOT="$(_repo_root)"

PROJECT=""; TYPE=""; BODY=""; PRIORITY="P2"; SUMMARY=""; SOURCE=""; FORCE=0
INBOX=""
REGISTRY=""
ATTACH=()
_PRIORITY_EXPLICIT=0

die() { echo "inbox-file: $*" >&2; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --project)  PROJECT="${2:-}"; shift 2 ;;
        --type)     TYPE="${2:-}"; shift 2 ;;
        --body)     BODY="${2:-}"; shift 2 ;;
        --priority) PRIORITY="${2:-}"; _PRIORITY_EXPLICIT=1; shift 2 ;;
        --summary)  SUMMARY="${2:-}"; shift 2 ;;
        --source)   SOURCE="${2:-}"; shift 2 ;;
        --repo)     REPO_ROOT="${2:-}"; shift 2 ;;
        --inbox)    INBOX="${2:-}"; INBOX_EXPLICIT=1; shift 2 ;;
        --force)    FORCE=1; shift ;;
        --registry) REGISTRY="${2:-}"; shift 2 ;;
        --attach)   [ -n "${2:-}" ] || die "--attach needs a file"; ATTACH+=("$2"); shift 2 ;;
        -h|--help)  sed -n '2,28p' "$0"; exit 0 ;;
        *)          die "unknown argument: $1" ;;
    esac
done

[ -d "$REPO_ROOT" ] || die "--repo '$REPO_ROOT' is not a directory"
[ -n "$INBOX" ]    || INBOX="$REPO_ROOT/cross-project/inbox.md"
[ -n "$REGISTRY" ] || REGISTRY="$REPO_ROOT/registry.md"

# The library lives next to this script, so a --repo without setup/scripts (a sandbox,
# another checkout) still resolves it; INBOX_REPO / INBOX_REGISTRY tell it where the
# corpus and the registry are.
_lib="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/inbox-lib.sh"
[ -f "$_lib" ] || _lib="$REPO_ROOT/setup/scripts/inbox-lib.sh"
if [ -f "$_lib" ]; then
    INBOX_REPO="$REPO_ROOT"
    INBOX_REGISTRY="$REGISTRY"
    # shellcheck disable=SC1090
    . "$_lib"
fi

[ -n "$PROJECT" ] || die "--project is required"
[ -n "$TYPE" ]    || die "--type is required (fact|rule|work|fyi)"
[ -n "$BODY" ]    || die "--body is required"

case "$TYPE" in
    fact|rule|work|fyi) : ;;
    *) die "invalid --type '$TYPE' (expected fact, rule, work or fyi)" ;;
esac

case "$PRIORITY" in
    P0|P1|P2|P3) : ;;
    *) die "invalid --priority '$PRIORITY' (expected P0..P3)" ;;
esac

# CFG-1701 F2: warn when body names P0/P1 but --priority was not given.
if [ "$_PRIORITY_EXPLICIT" -eq 0 ]; then
    case " $BODY " in
        *" P0 "*|*" P0)"*|*"(P0"*|*" P1 "*|*" P1)"*|*"(P1"*)
            echo "inbox-file: WARNING — body mentions P0 or P1 but item goes out at default priority $PRIORITY. Pass --priority P0 or P1 to override." >&2 ;;
    esac
fi

# CFG-1112: check every attachment BEFORE anything is filed — an item pointing at a file
# that never arrived is worse than a refusal the filer can fix on the spot.
for _f in ${ATTACH[@]+"${ATTACH[@]}"}; do
    [ -f "$_f" ] && [ -r "$_f" ] || die "attachment is not a readable file: $_f"
done

# Validate the target against registry.md. Check 3.2b already warns about
# undeliverable tags AFTER filing; refusing at filing time is strictly better,
# because the filer is the only one who still knows what they meant.
# `new-project` is the reserved placeholder and stays legal (CFG-483).
if [ -f "$REGISTRY" ] && [ "$PROJECT" != "new-project" ]; then
    # CFG-1091 D3: a target registered as deleted (or listed under Removed Projects) has
    # no session left to read its inbox — oldnotes took mail for nine days after its
    # deletion because only the NAME was checked, never the status. Refuse and name the
    # successor: the filer is the one who still knows what the item is for.
    if command -v inbox_registry_dead >/dev/null 2>&1 && _dead=$(inbox_registry_dead "$PROJECT"); then
        _succ="${_dead#*|}"
        if [ -n "$_succ" ]; then
            die "project '$PROJECT' is registered as ${_dead%%|*} — nothing will ever read its inbox. Its successor is '$_succ': file there with --project $_succ."
        fi
        die "project '$PROJECT' is registered as ${_dead%%|*} — nothing will ever read its inbox, and $(basename "$REGISTRY") names no successor. Ask the owner where its work went."
    fi
    if command -v inbox_registry_all_names >/dev/null 2>&1; then
        _known=$(inbox_registry_all_names)
    else
        _known=$(sed -n '/^## Projects/,/^## [^P]/p' "$REGISTRY" \
            | sed -n 's/^| *\([A-Za-z0-9._/-]\+\) *|.*/\1/p' \
            | grep -vxE '\-+|Project' \
            | tr '[:upper:]' '[:lower:]' | sort -u)
    fi
    _want=$(printf '%s' "$PROJECT" | tr '[:upper:]' '[:lower:]')
    if [ -n "$_known" ] \
       && ! printf '%s\n' "$_known" | grep -qxF "$_want" \
       && ! printf '%s\n' "$_known" | grep -qxF "${_want##*/}"; then
        die "project '$PROJECT' matches nothing in $(basename "$REGISTRY") — it would never be delivered. Fix the name or register the project."
    fi
fi

# CFG-542: new filings go to the per-project file. This is the half that kills the
# shared-file clobber — `git add cross-project/inbox.md` used to sweep up whatever
# other sessions had left uncommitted there (one commit carried 53 deletions it never
# made). Separate files make that structurally impossible. An explicit --inbox still
# wins, so callers that must target a specific file (tests, legacy tooling) can.
if [ -z "${INBOX_EXPLICIT:-}" ] && command -v inbox_project_file >/dev/null 2>&1; then
    _target="$(inbox_project_file "$PROJECT")"
    mkdir -p "$(dirname "$_target")" 2>/dev/null || die "cannot create $(dirname "$_target")"
    [ -f "$_target" ] || printf '# Inbox — %s\n\n' "$PROJECT" > "$_target"
    INBOX="$_target"
fi

[ -f "$INBOX" ] || die "inbox file not found: $INBOX"

# ── CFG-1112: --attach ──────────────────────────────────────────────────────
# tmp-sweep deleted a project's private notes on 2026-11-19 while they waited in tmp/ for a hand-off
# that only an inbox line pointed at. The copy goes into the config repo itself, next to the inbox,
# under the same safe name the project's inbox file uses; never overwritten, verified byte for byte.
_attach_safe() { printf '%s' "$1" | sed -e 's#[^A-Za-z0-9._-]#_#g' -e 's#^[._-]*##'; }
_attached=()
if [ "${#ATTACH[@]}" -gt 0 ]; then
    if command -v inbox_project_file >/dev/null 2>&1; then
        _adir_name="$(basename "$(inbox_project_file "$PROJECT")" .md)"
    else
        _adir_name="$(_attach_safe "$(printf '%s' "$PROJECT" | tr '[:upper:]/' '[:lower:]-')")"
    fi
    _adir="$REPO_ROOT/cross-project/attachments/${_adir_name:-unrouted}"
    mkdir -p "$_adir" || die "cannot create $_adir"
    _today="$(date +%Y-%m-%d)"
    for _f in "${ATTACH[@]}"; do
        _name="$(_attach_safe "$(basename "$_f")")"; _name="${_name:-attachment}"
        _stem="$_name"; _ext=""
        case "$_name" in ?*.*) _stem="${_name%.*}"; _ext=".${_name##*.}" ;; esac
        _dest="$_adir/$_today-$_name"; _n=2
        while [ -e "$_dest" ] && ! cmp -s "$_dest" "$_f"; do
            _dest="$_adir/$_today-$_stem-$_n$_ext"; _n=$((_n + 1))
        done
        [ -e "$_dest" ] || cp -- "$_f" "$_dest" || die "could not copy $_f to $_dest"
        cmp -s "$_dest" "$_f" || die "copy of $_f at $_dest does not match the source"
        _attached+=("cross-project/attachments/${_adir_name:-unrouted}/$(basename "$_dest")")
    done
    _list=""
    for _a in "${_attached[@]}"; do _list="${_list:+$_list, }\`$_a\`"; done
    BODY="$BODY — attachments: $_list"
fi

# Assemble the item. Format is deliberately a superset of the pre-CFG-541 line so
# every existing consumer keeps working: the tag sits AFTER the closing `**`, which
# is where Check 3.2's delivery regex and 3.2b's tag extraction both stop reading.
_head="- [ ] **$PROJECT** [$TYPE] ($PRIORITY"
[ -n "$SUMMARY" ] && _head="$_head — $SUMMARY"
[ -n "$SOURCE" ]  && _head="$_head; from $SOURCE"
_head="$_head)"

# ── CFG-553: per-project inflow cap ─────────────────────────────────────────
# Type tags bound what a receiving session must THINK about; per-project files bound
# what it PAYS. Neither bounds what it RECEIVES. Measured inflow is ~12 items/day
# against a drain that happens perhaps monthly (301 → 163 → 187 over one week), so
# without a cap the queue regrows and every earlier fix is temporary.
#
# The cap is a speed bump, never a wall: `--force` always succeeds, because a session
# holding a real finding at shutdown must be able to record it. What the friction buys
# is that the cost of an over-full queue lands on the FILER, who still has the context
# to consolidate, instead of on a future receiver who does not.
#
# ── CFG-554: the cap binds the queueing types only ──────────────────────────
# The owner, 2026-08-27: "report to cfg that this mechanism is unacceptable. where else
# should other projects write???" That is right, and the fault is structural rather
# than a tuning problem. The cross-project boundary is a HARD rule — write inside
# your own directory, everything else through the inbox — so a blocking ceiling on
# that one channel leaves a project holding a correction to a canonical file with no
# legal path: --force is the behaviour the design calls the disease, its own backlog
# is where the owner never sees it, and a direct edit breaches the boundary.
#
# The fix rests on an asymmetry already in the dispatch contract at the top of this
# file. `fact` is execute-now-and-delete and `fyi` is read-and-delete: neither can
# accumulate unless the RECEIVER ignores it, so capping them puts the cost of the
# reader's backlog onto the writer, which is backwards. `work` and `rule` genuinely
# queue — work waits on a backlog slot, rule waits on the owner — so those keep the cap.
#
# The concrete case that surfaced it: contacts.md #29 carried a wrong Zenodo concept
# DOI that had already gone to an external researcher. One digit, unambiguous,
# data-integrity. The mechanism refused it.
_ceiling="${INBOX_PROJECT_CEILING:-25}"
_open=0
if [ "$_ceiling" -gt 0 ] 2>/dev/null; then
    _open=$(grep -ci -- "^- \[ \] \*\*[[:space:]]*$PROJECT[[:space:]]*\*\*" "$INBOX" 2>/dev/null | head -1)
    [ -n "$_open" ] || _open=0
fi

# ── CFG-559: the cap warns, it never refuses ────────────────────────────────
# The owner, 2026-09-10: "sessions have stopped reporting issues to other projects because
# they do not force without my say so."
#
# That is the design fault stated exactly. CFG-553 aimed the cost at the FILER so it
# would consolidate; CFG-554 already had to reopen fact/fyi when that misfired. The
# remaining work/rule wall kept failing the same way for a reason no amount of tuning
# reaches: the filer is a DIFFERENT project's session, and the only way through
# (--force) is an authority a session correctly refuses to grant itself. So the report
# was neither filed nor escalated — it died with the session, and the fleet looked
# quiet because reporting had broken rather than because nothing was wrong.
#
# It also corrupted the data it was meant to organise. A [rule] arrived in cfg's inbox
# carrying its own confession: "[rule] filings to this project are currently refused
# over the ceiling, so they arrive as a [fact]". Mislabelling to get past the wall
# destroys the type tag CFG-541 exists to make the dispatch mechanical.
#
# The asymmetry that settles it: a filed item can always be drained later, but an item
# that was never filed is gone. So the queue is the cheaper failure, every time.
# Backpressure stays — it just lands on the RECEIVER, the only party that can drain.
_over=0
if [ "$_ceiling" -gt 0 ] 2>/dev/null && [ "$_open" -ge "$_ceiling" ]; then
    _over=1
fi

# ── CFG-1701: determine delivery mode ─────────────────────────────────────
# Deliver mode: private worktree, never touches caller's tree/index/branch.
# Non-deliver (INBOX_FILE_NO_DELIVER=1, no git, no remote): writes caller tree.
_inbox_rel="${INBOX#"$REPO_ROOT"/}"
_deliver=0
if [ "${INBOX_FILE_NO_DELIVER:-0}" != "1" ] \
   && [ -z "${INBOX_EXPLICIT:-}" ] \
   && git -C "$REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    _remote_count=$(git -C "$REPO_ROOT" remote 2>/dev/null | wc -l)
    [ "$_remote_count" -gt 0 ] && _deliver=1
fi

# CFG-798 + append: ensure trailing newline, then write the item line
_inbox_append() {
    local _t="$1"
    if [ -s "$_t" ] && [ -n "$(tail -c 1 "$_t")" ]; then printf '\n' >> "$_t" || return 1; fi
    printf '%s: %s\n' "$_head" "$BODY" >> "$_t" || return 1
}

# lrn 2026-09-23: verify the write round-tripped, warn on command-substitution scars
_inbox_verify() {
    local _w; _w=$(tail -1 "$1")
    if [ "$_w" != "$_head: $BODY" ]; then
        echo "inbox-file: WARNING — written line does not match passed body (newline in body?). Re-file as a single line." >&2
        echo "  passed : $(printf '%s' "$BODY" | head -c 120)" >&2
        echo "  written: $(printf '%s' "$_w" | head -c 120)" >&2
    fi
    case "$BODY" in *'**  **'*|*'** **'*|*'****'*|*'``'*|*'** ist'*)
        echo "inbox-file: WARNING — body carries command-substitution damage (empty emphasis/code span). Check backtick quoting." >&2 ;;
    esac
}

_inbox_status() {
    echo "filed [$TYPE] $PRIORITY item for $PROJECT"
    for _a in ${_attached[@]+"${_attached[@]}"}; do echo "  attached: $_a"; done
    [ "$FORCE" -eq 1 ] && echo "  (--force is no longer needed: no filing is ever refused)"
    if [ "$_over" -eq 1 ]; then
        cat >&2 <<CEOF

inbox-file: WARNING — '$PROJECT' now holds $((_open + 1)) open item(s), over its ceiling of $_ceiling.
Draining is '$PROJECT''s job: dispatch [fact]/[fyi] (delete-on-read), promote [work] to backlog,
[rule] needs owner consent. Ceiling tunable with INBOX_PROJECT_CEILING.
CEOF
    fi
}

if [ "$_deliver" -eq 0 ]; then
    # ── Non-deliver mode: write the caller's tree ──────────────────────────
    _inbox_append "$INBOX" || die "could not append to $INBOX"
    _inbox_verify "$INBOX"
    _inbox_status

    # In a git repo with no remote, commit to the local tree
    if [ "${INBOX_FILE_NO_DELIVER:-0}" != "1" ] \
       && git -C "$REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
        _first_words=$(printf '%s' "$BODY" | head -c 50)
        git -C "$REPO_ROOT" add -- "$_inbox_rel" 2>/dev/null
        git -C "$REPO_ROOT" commit -q \
            -m "inbox $PROJECT: $_first_words" \
            -m "Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>" \
            -- "$_inbox_rel" 2>/dev/null
        echo "filed and committed, no upstream"
    fi
    exit 0
fi

# ── CFG-1701 F1/F3: deliver via a private worktree ────────────────────────
# Delivery must never touch the caller's tree, index or local branch. A shared
# checkout where several sessions work caused rebase conflicts and leaked
# unpushed commits. The worktree is detached from origin/<upstream>, the item
# is written there, committed there, pushed from there. The caller's tree gets
# the item through its own next pull.
_inbox_status

_upstream_ref=$(git -C "$REPO_ROOT" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null) || true
_remote="${_upstream_ref%%/*}"
_rbranch="${_upstream_ref#*/}"
[ -n "$_remote" ] || _remote="origin"
[ -n "$_rbranch" ] || _rbranch=$(git -C "$REPO_ROOT" branch --show-current 2>/dev/null)
[ -n "$_rbranch" ] || _rbranch="main"

_wt=$(mktemp -d)
_wt_cleanup() { git -C "$REPO_ROOT" worktree remove --force "$_wt" 2>/dev/null; rm -rf "$_wt"; }
trap _wt_cleanup EXIT

_deliver_msg=""
if git -C "$REPO_ROOT" fetch "$_remote" "$_rbranch" -q 2>/dev/null \
   && git -C "$REPO_ROOT" worktree add --detach "$_wt" "$_remote/$_rbranch" -q 2>/dev/null; then
    git -C "$_wt" config user.email "inbox-file@fleet" 2>/dev/null
    git -C "$_wt" config user.name "inbox-file" 2>/dev/null
    _wt_inbox="$_wt/$_inbox_rel"
    mkdir -p "$(dirname "$_wt_inbox")" 2>/dev/null
    [ -f "$_wt_inbox" ] || printf '# Inbox — %s\n\n' "$PROJECT" > "$_wt_inbox"
    _inbox_append "$_wt_inbox" || { _deliver_msg="could not write worktree"; }
    if [ -z "$_deliver_msg" ]; then
        _inbox_verify "$_wt_inbox"
        _first_words=$(printf '%s' "$BODY" | head -c 50)
        git -C "$_wt" add -- "$_inbox_rel" 2>/dev/null
        # Copy attachments into the worktree
        for _a in ${_attached[@]+"${_attached[@]}"}; do
            mkdir -p "$(dirname "$_wt/$_a")" 2>/dev/null
            cp -- "$REPO_ROOT/$_a" "$_wt/$_a" 2>/dev/null
            git -C "$_wt" add -- "$_a" 2>/dev/null
        done
        git -C "$_wt" commit -q \
            -m "inbox $PROJECT: $_first_words" \
            -m "Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>" 2>/dev/null
        if git -C "$_wt" push "$_remote" "HEAD:$_rbranch" -q 2>/dev/null; then
            echo "filed and pushed: $PROJECT reads it at its next prompt; if it is waiting on you, also send afx care ask or SendMessage"
            exit 0
        fi
        # One retry: fetch + rebase in the private worktree (clean, safe)
        if git -C "$REPO_ROOT" fetch "$_remote" "$_rbranch" -q 2>/dev/null \
           && git -C "$_wt" rebase "$_remote/$_rbranch" -q 2>/dev/null \
           && git -C "$_wt" push "$_remote" "HEAD:$_rbranch" -q 2>/dev/null; then
            echo "filed and pushed: $PROJECT reads it at its next prompt; if it is waiting on you, also send afx care ask or SendMessage"
            exit 0
        fi
        _deliver_msg="push rejected after rebase retry"
    fi
else
    _deliver_msg="could not create worktree from $_remote/$_rbranch"
fi

echo "filed locally, NOT delivered: ${_deliver_msg:-unknown}" >&2
exit 0
