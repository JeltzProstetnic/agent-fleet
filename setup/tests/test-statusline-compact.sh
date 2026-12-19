#!/usr/bin/env bash
# Tests for the opt-in compact statusline layout (setup/config/statusline_compact.py).
# Switched on by ~/.claude/.statusline-layout containing "compact"; STATUSLINE_LAYOUT (env) wins
# over the file. Without either, the classic layout is rendered unchanged.
#   ONE line (Claude Code draws its own mode line below, so the footer stays two rows):
#   <project> [<model>] <ctx bar> <used/total k> (<pct>) <persona> … right: ↻ HH:MM 5h bar pct  7d bar pct
# Bars use U+1FB86 (UPPER 7/8 block, 87.5% cell height, top-anchored) for filled and empty cells.
# Narrowing drops, in order: cost/claude-swap/GPI, bars, 5h reset time, token count, model name
# (→ O5.5), persona (→ G), project (→ initials).
source "$(dirname "$0")/test-helpers.sh"

suite_header "statusline compact layout"

SCRIPT_PATH="$REPO_ROOT/setup/config/statusline-command.sh"
# Keep the running shell's or session's statusline settings out of the suite (the fleet directory comes
# from CONFIG_REPO; the others change layout, glyph, width, margin, cost and model display).
unset CONFIG_REPO STATUSLINE_LAYOUT STATUSLINE_BAR_GLYPH STATUSLINE_WIDTH STATUSLINE_RIGHT_MARGIN \
      STATUSLINE_SHOW_COST AFLEET_LOCAL_MODEL AFLEET_LOCAL_CTX

AMBER='48;5;214'
BADGE='1;38;2;255;255;255;48;5;214'   # bold white on amber; the background is fixed, so light/dark mode does not change it
FILLED=$'\U0001FB86'; RESET_SYM=$'↻'   # U+1FB86: filled AND empty cells (empty ones dim gray)

# <project_dir> <model> [five_pct] [seven_pct] [cost]
_json() {
    local proj="$1" model="$2" five="${3:-}" seven="${4:-}" cost="${5:-0}" rl=""
    local reset=$(( $(date +%s) + 3600 ))
    if [ -n "$five" ] || [ -n "$seven" ]; then
        rl=',"rate_limits":{'
        [ -n "$five" ] && rl+="\"five_hour\":{\"used_percentage\":$five,\"resets_at\":$reset}"
        [ -n "$five" ] && [ -n "$seven" ] && rl+=','
        [ -n "$seven" ] && rl+="\"seven_day\":{\"used_percentage\":$seven,\"resets_at\":$((reset + 86400))}"
        rl+='}'
    fi
    printf '{"model":{"display_name":"%s"},"workspace":{"project_dir":"%s"},"cost":{"total_cost_usd":%s},"context_window":{"used_percentage":25,"context_window_size":1000000,"current_usage":{"input_tokens":250000}}%s}' \
        "$model" "$proj" "$cost" "$rl"
}
_compact_on() { mkdir -p "$HOME/.claude"; echo compact > "$HOME/.claude/.statusline-layout"; echo Gears > "$HOME/.claude/.active-persona"; }
# <columns> <json> → OUT (raw), PLAIN (ANSI stripped)
_render() {
    OUT=$(printf '%s' "$2" | COLUMNS="$1" bash "$SCRIPT_PATH")
    PLAIN=$(printf '%s' "$OUT" | sed -E $'s/\x1b\\[[0-9;]*m//g')
}
_line() { printf '%s\n' "$PLAIN" | sed -n "${1}p"; }
_col_of() {   # <needle> <line> → 0-based visible column of the first occurrence, -1 when absent
    python3 -c 'import sys; print(sys.argv[2].find(sys.argv[1]))' "$1" "$2"
}
_vlen() { python3 -c 'import sys; print(len(sys.argv[1]))' "$1"; }

AF="/home/u/agent-fleet"; FULL=$(_json "$AF" "Opus 5.5 (1M context)" 12 3)

# ── switching ────────────────────────────────────────────────────────────────
test_default_is_classic() {
    _render 200 "$FULL"; local def="$OUT"
    STATUSLINE_LAYOUT=classic _render 200 "$FULL"
    assert_eq "$OUT" "$def" "without a switch file the classic layout is rendered unchanged" || return 1
    assert_not_contains "$def" "$AMBER" "no badge in the classic layout"
}
run_test "switch: no switch file → classic layout, byte-identical" test_default_is_classic

test_file_switches_on_env_wins() {
    _compact_on
    _render 200 "$FULL"
    assert_contains "$OUT" "$AMBER" "switch file 'compact' → amber agent-fleet badge" || return 1
    STATUSLINE_LAYOUT=classic _render 200 "$FULL"
    assert_not_contains "$OUT" "$AMBER" "STATUSLINE_LAYOUT=classic overrides the file"
}
run_test "switch: file turns compact on; STATUSLINE_LAYOUT env overrides it" test_file_switches_on_env_wins

test_missing_module_falls_back() {
    _compact_on
    local d="$TEST_TMPDIR/lone"; mkdir -p "$d"; cp "$SCRIPT_PATH" "$d/statusline-command.sh"
    OUT=$(printf '%s' "$FULL" | COLUMNS=200 bash "$d/statusline-command.sh")
    assert_contains "$OUT" "[Opus 5.5" "a missing compact module renders the classic line" || return 1
    assert_not_contains "$OUT" "$AMBER" "…without the badge"
}
run_test "switch: compact module missing → classic line, never an error" test_missing_module_falls_back

# ── wide layout ──────────────────────────────────────────────────────────────
test_wide_one_line() {
    _compact_on; _render 200 "$FULL"
    local l1; l1=$(_line 1)
    echo "    measured: l1=[$l1]"
    assert_eq "" "$(_line 2)" "ONE line: Claude Code's own mode line is the second row" || return 1
    assert_contains "$l1" " agent-fleet " "badge carries the full project name" || return 1
    assert_contains "$l1" "[Opus 5.5]" "model name without the ' (1M context)' suffix" || return 1
    assert_not_contains "$l1" "1M context" "the suffix is dropped" || return 1
    assert_contains "$l1" "250k/1000k (25%)" "token count and percentage" || return 1
    assert_contains "$l1" "Gears" "full persona" || return 1
    assert_contains "$l1" "5h $FILLED" "5h: bar right after the label" || return 1
    assert_contains "$l1" "$FILLED 12%" "5h: percentage last" || return 1
    assert_contains "$l1" "$RESET_SYM " "5h: reset icon and time present" || return 1
    [ "$(_col_of "$RESET_SYM" "$l1")" -lt "$(_col_of "5h $FILLED" "$l1")" ] || { assert_eq "reset first" "not" "5h order: reset icon and time, label, bar, percentage"; return 1; }
    # 3% rounds to 0 of 10 cells, so the whole 7d bar is empty cells — the same glyph, dim gray.
    assert_contains "$l1" "7d $FILLED$FILLED$FILLED$FILLED$FILLED$FILLED$FILLED$FILLED$FILLED$FILLED" "7d bar (10 cells)" || return 1
    [ "$(_col_of '7d ' "$l1")" -gt "$(_col_of "$RESET_SYM" "$l1")" ] || { assert_eq "7d right of 5h" "not" "7d follows the 5h block"; return 1; }
    assert_not_contains "$PLAIN" $'▓' "no full-height shade blocks in the compact layout" || return 1
    assert_not_contains "$PLAIN" $'░' "no full-height light-shade blocks either" || return 1
    assert_contains "$OUT" "$BADGE" "agent-fleet: bold white text on the amber badge" || return 1
    assert_not_contains "$OUT" "1;30;" "no bold ANSI black (renders gray in Windows Terminal)"
}
run_test "wide: one line; 5h and 7d side by side at the right; 7/8-height bars; white badge text" test_wide_one_line

test_week_only_and_none() {
    _compact_on
    _render 200 "$(_json "$AF" "Opus 5.5" "" 3)"
    assert_contains "$(_line 1)" "7d " "only seven_day → 7d on line 1" || return 1
    assert_eq "" "$(_line 2)" "…and no second line" || return 1
    _render 200 "$(_json "$AF" "Opus 5.5")"
    assert_not_contains "$PLAIN" "5h" "no rate_limits → no usage block" || return 1
    assert_eq "" "$(_line 2)" "…and one line"
}
run_test "wide: only seven_day → one line; no rate_limits → no usage block" test_week_only_and_none

# ── the shortening ladder ───────────────────────────────────────────────────
# Feature present at a width? Each must vanish at a SMALLER-or-equal width than the one before it
# vanishes at — i.e. the drop order is: cost, bars, reset, tokens, model name, persona, project.
test_ladder_order_and_fit() {
    _compact_on
    local j; j=$(_json "$AF" "Opus 5.5 (1M context)" 12 3 4.56)
    local -A gone=()
    local w l1 f
    for (( w = 160; w >= 20; w-- )); do
        STATUSLINE_SHOW_COST=1 _render "$w" "$j"; l1=$(_line 1)
        if [ "$w" -ge 40 ] && [ "$(_vlen "$l1")" -gt $(( w - 4 )) ]; then
            echo "    measured: width $w → line 1 is $(_vlen "$l1") wide: [$l1]"; assert_eq "fits" "overflow" "line 1 fits width-4 at $w"; return 1
        fi
        [[ "$l1" == *'$4.56'* ]]        || : "${gone[cost]:=$w}"
        [[ "$l1" == *"$FILLED"* ]]      || : "${gone[bars]:=$w}"
        [[ "$l1" == *"$RESET_SYM"* ]]   || : "${gone[reset]:=$w}"
        [[ "$l1" == *"k/1000k"* ]]      || : "${gone[tokens]:=$w}"
        [[ "$l1" == *"[Opus 5.5"* ]]    || : "${gone[model]:=$w}"
        [[ "$l1" == *"Gears"* ]]        || : "${gone[persona]:=$w}"
        [[ "$l1" == *"agent-fleet"* ]]  || : "${gone[project]:=$w}"
    done
    echo "    measured: vanishes below width — cost ${gone[cost]:-never} bars ${gone[bars]:-never} reset ${gone[reset]:-never} tokens ${gone[tokens]:-never} model ${gone[model]:-never} persona ${gone[persona]:-never} project ${gone[project]:-never}"
    local prev=999
    for f in cost bars reset tokens model persona project; do
        [ -n "${gone[$f]:-}" ] || { assert_eq "drops" "never" "$f must drop somewhere between 160 and 20"; return 1; }
        [ "${gone[$f]}" -le "$prev" ] || { assert_eq "<= $prev" "${gone[$f]}" "$f drops after the step before it"; return 1; }
        prev=${gone[$f]}
    done
    _render 20 "$j"; l1=$(_line 1)
    echo "    measured: narrowest line 1 = [$l1]"
    assert_contains "$l1" " af " "narrowest: project initials" || return 1
    assert_contains "$l1" "O5.5" "narrowest: model initial + version" || return 1
    assert_contains "$l1" " G" "narrowest: persona initial" || return 1
    assert_contains "$l1" "25%" "narrowest: context percentage stays"
}
run_test "ladder: drops cost, bars, reset, tokens, model, persona, project in that order; line fits" test_ladder_order_and_fit

# ── shortening rules and colours ─────────────────────────────────────────────
test_initials_model_and_colours() {
    _compact_on
    _render 20 "$(_json /x/data-tools "Fable 5.2" 12 3)"
    assert_eq "dt" "$(_line 1 | cut -d' ' -f1)" "data-tools → dt (first word: no badge padding)" || return 1
    assert_contains "$(_line 1)" "F5.2" "Fable 5.2 → F5.2" || return 1
    assert_not_contains "$OUT" "$AMBER" "only the fleet's own project is amber" || return 1
    assert_not_contains "$OUT" "48;5;" "other projects carry no badge (no background colour)" || return 1
    local c1; c1=$(printf '%s' "$OUT" | grep -oE '1;38;5;[0-9]+m(data-tools|dt)' | head -1)
    [ -n "$c1" ] || { assert_eq "coloured name" "none" "the project name itself is coloured (bold 256-colour foreground)"; return 1; }
    _render 20 "$(_json /x/data-tools "Fable 5.2" 12 3)"   # a second process: the colour must not depend on hash() seeding
    assert_eq "$c1" "$(printf '%s' "$OUT" | grep -oE '1;38;5;[0-9]+m(data-tools|dt)' | head -1)" "a project's colour is stable across processes" || return 1
    _render 20 "$(_json /x/notebook "Sonnet 5.5" 12 3)"
    assert_eq "not" "$(_line 1 | cut -d' ' -f1)" "single-word project → first three letters" || return 1
    _render 20 "$(_json /x/myProject "Opus 5.5" 12 3)"
    assert_eq "mp" "$(_line 1 | cut -d' ' -f1)" "camelCase → initials" || return 1
    AFLEET_LOCAL_MODEL=qwen _render 20 "$(_json /x/notebook "x" 12 3)"
    assert_contains "$(_line 1)" "LOCAL qwen" "an unparsable model name is kept whole"
}
run_test "rules: initials (hyphen, single word, camelCase), model short form, per-project colour" \
    test_initials_model_and_colours

test_unparsed_model_never_wider() {
    _compact_on
    local j w l1; j=$(_json /x/sp "Claude Opus 4 (1M context)" 40)
    for w in 60 50 42 39 38 36; do   # 39 and below: the steps that shorten the model name
        _render "$w" "$j"; l1=$(_line 1)
        echo "    measured: cols=$w l1=[$l1] ($(_vlen "$l1") wide)"
        assert_not_contains "$l1" "1M context" "cols $w: a model name the short form cannot parse loses its suffix in every step" || return 1
        [ "$(_vlen "$l1")" -le $(( w - 4 )) ] || { assert_eq "<= $(( w - 4 ))" "$(_vlen "$l1")" "cols $w: line fits"; return 1; }
    done
}
run_test "rules: an unparsable model name is never made wider by the shortening steps" test_unparsed_model_never_wider

test_bad_week_value_keeps_compact() {
    _compact_on
    _render 200 '{"model":{"display_name":"Opus 5.5"},"workspace":{"project_dir":"/home/u/agent-fleet"},"context_window":{"used_percentage":25,"context_window_size":1000000,"current_usage":{"input_tokens":250000}},"rate_limits":{"five_hour":{"used_percentage":12,"resets_at":1893000000},"seven_day":{"used_percentage":"n/a"}}}'
    echo "    measured: l1=[$(_line 1)]"
    assert_contains "$OUT" "$AMBER" "a non-numeric seven_day value keeps the compact layout" || return 1
    assert_contains "$(_line 1)" "12%" "…with the 5h segment" || return 1
    assert_not_contains "$(_line 1)" "7d " "…and no 7d segment"
}
run_test "robustness: a non-numeric seven_day value drops only the 7d segment" test_bad_week_value_keeps_compact

test_module_never_loaded_from_cwd() {
    _compact_on
    local d="$TEST_TMPDIR/project"; mkdir -p "$d"
    printf 'def render(s, cols, margin=4):\n    return "PLANTED"\n' > "$d/statusline_compact.py"
    # The script text without a script path ($0 is "bash"): the module location is unknown.
    OUT=$(cd "$d" && printf '%s' "$FULL" | COLUMNS=200 bash -c "$(cat "$SCRIPT_PATH")")
    echo "    measured: out=[$(printf '%s' "$OUT" | sed -E $'s/\x1b\\[[0-9;]*m//g')]"
    assert_not_contains "$OUT" "PLANTED" "a statusline_compact.py in the working directory is never loaded" || return 1
    assert_contains "$OUT" "[Opus 5.5" "…the classic line is rendered instead"
}
run_test "safety: the compact module is never loaded from the working directory" test_module_never_loaded_from_cwd

test_no_bytecode_beside_module() {
    _compact_on
    local d="$TEST_TMPDIR/deployed"; mkdir -p "$d"
    cp "$SCRIPT_PATH" "$d/statusline-command.sh"; cp "$REPO_ROOT/setup/config/statusline_compact.py" "$d/"
    OUT=$(printf '%s' "$FULL" | COLUMNS=200 bash "$d/statusline-command.sh")
    # Without the module loading, a missing cache would prove nothing.
    assert_contains "$OUT" "$AMBER" "the module was loaded (compact badge rendered)" || return 1
    # assert_file_not_exists tests -f only, so it cannot see a directory.
    local found; found=$(ls -A "$d/__pycache__" 2>/dev/null)
    echo "    measured: __pycache__ $([ -e "$d/__pycache__" ] && echo "present: [$found]" || echo absent)"
    [ ! -e "$d/__pycache__" ] || { assert_eq "absent" "present" "loading the module leaves no __pycache__ beside it"; return 1; }
}
run_test "hygiene: loading the compact module writes no bytecode cache" test_no_bytecode_beside_module

test_installer_copies_module() {
    local fn; fn=$(sed -n '/^deploy_helper_scripts()/,/^}/p' "$REPO_ROOT/setup/configure-claude.sh")
    [ -n "$fn" ] || { assert_eq "deploy_helper_scripts() present" "absent" "configure-claude.sh defines deploy_helper_scripts"; return 1; }
    local out
    out=$( log_step() { :; }; log_info() { :; }; log_success() { :; }; log_warn() { :; }; backup_file() { :; }
           require_file() { :; }; run_cmd() { "$@"; }
           files_identical() { [ -f "$2" ] && cmp -s "$1" "$2"; }
           eval "$fn"; SCRIPT_DIR="$REPO_ROOT/setup" SCRIPTS_DIR="$HOME/.claude/scripts" TOTAL_STEPS=1 deploy_helper_scripts 2>&1 )
    assert_file_exists "$HOME/.claude/statusline-command.sh" "installer deploys the script (out: $out)" || return 1
    assert_file_exists "$HOME/.claude/statusline_compact.py" "installer deploys the compact module beside it"
}
run_test "install: configure-claude.sh deploys statusline_compact.py beside the script" test_installer_copies_module

# ── 5h/7d width: a one-digit percentage gets one extra blank after the bar ──────────────────────
# Two digits are the common case, so the block keeps that width for 0-9 % and is one column wider only
# at 100 %: the usage block does not shift as the percentage crosses 10 %.
_five_width() {  # <five_pct> → visible width of the 5h block (from "5h " to the line end), wide terminal, no 7d
    _render 200 "$(_json "$AF" "Opus 5.5" "$1")"
    python3 -c 'import sys; l=sys.argv[1].rstrip(); i=l.find("5h "); print(len(l)-i if i>=0 else -1)' "$(_line 1)"
}
test_five_hour_width_stable() {
    _compact_on
    local w5 w37 w100
    w5=$(_five_width 5); w37=$(_five_width 37); w100=$(_five_width 100)
    echo "    measured: 5%=$w5 37%=$w37 100%=$w100"
    assert_eq "$w37" "$w5" "a one-digit 5h is as wide as a two-digit one" || return 1
    assert_eq "$((w37 + 1))" "$w100" "only 100 % is one column wider" || return 1
    _render 200 "$(_json "$AF" "Opus 5.5" 5 3)"
    assert_contains "$(_line 1)" "  5%" "the extra blank sits between the bar and the number" || return 1
    local narrow
    for narrow in 120 90 60; do   # bars dropped, then the reset time: the extra blank stays
        _render "$narrow" "$(_json "$AF" "Opus 5.5" 5 3)"
        echo "    measured: cols=$narrow l1=[$(_line 1)]"
        assert_contains "$(_line 1)" "  5%" "cols $narrow: the one-digit 5h keeps its extra blank in every form" || return 1
    done
    _render 120 "$(_json "$AF" "Opus 5.5" 37 3)"
    assert_not_contains "$(_line 1)" "5h  37%" "two digits: no extra blank" || return 1
    _render 200 "$(_json "$AF" "Opus 5.5" 37 4)"
    assert_contains "$(_line 1)" "  4%" "a one-digit 7d gets the same blank" || return 1
    _render 200 "$(_json "$AF" "Opus 5.5" 37 24)"
    assert_not_contains "$(_line 1)" "  24%" "two-digit 7d: no extra blank"
}
run_test "5h/7d width: one-digit percentage padded to two-digit width in every form; 100 % one wider" \
    test_five_hour_width_stable

# ── project colours: registry order over a 6-colour palette ─────────────────────────────────
# Registered projects take palette colours in registry order (the fleet's own project stays amber and
# takes no slot); unregistered ones hash into the same palette; ~/.claude/.statusline-colors wins.
# registry.md is read from the fleet directory, $CONFIG_REPO, falling back to ~/agent-fleet.
PALETTE="33 44 78 141 176 153"
_colour_of() {   # <project> → the 256-colour index its name is drawn in
    _render 200 "$(_json "/x/$1" "Opus 5.5" 12 3)"
    printf '%s' "$OUT" | grep -oE "1;38;5;[0-9]+m$1" | head -1 | sed -E 's/1;38;5;([0-9]+)m.*/\1/'
}
_registry() {    # <dir> <names…> → <dir>/registry.md with those projects, in order
    local d="$1"; shift; mkdir -p "$d"
    { echo '# Project Registry'; echo; echo '| Project | Priority | Path |'; echo '|---------|----------|------|'
      for n in "$@"; do echo "| $n | P1 | \`~/$n\` |"; done
      echo; echo '| Short Name | Hostname |'; echo '|---|---|'; echo '| laptop | host-1 |'; } > "$d/registry.md"
}
test_project_colours_registry_order() {
    [[ $HOME == "$TEST_TMPDIR" ]] || return 1   # writes and deletes under $HOME/agent-fleet
    _compact_on
    _registry "$HOME/agent-fleet" agent-fleet web-app docs data-tools
    assert_eq "$(_colour_of web-app)" "33" "first registered (after agent-fleet) → 33 blue" || return 1
    assert_eq "$(_colour_of docs)" "44" "second → 44 cyan" || return 1
    assert_eq "$(_colour_of data-tools)" "78" "third → 78 green" || return 1
    _registry "$HOME/agent-fleet" agent-fleet web-app docs data-tools p4 p5 p6 p7
    assert_eq "$(_colour_of p7)" "33" "the 7th registered project wraps to the first colour" || return 1
    assert_eq "$(_colour_of docs)" "44" "appending projects keeps existing colours" || return 1
    local u; u=$(_colour_of unregistered-thing)
    case " $PALETTE " in *" $u "*) : ;; *) assert_eq "$u" "one of $PALETTE" "an unregistered project hashes into the palette"; return 1 ;; esac
    echo 'docs=99' > "$HOME/.claude/.statusline-colors"
    assert_eq "$(_colour_of docs)" "99" "the overrides file wins over the registry" || return 1
    rm -f "$HOME/.claude/.statusline-colors" "$HOME/agent-fleet/registry.md"
    u=$(_colour_of docs)
    case " $PALETTE " in *" $u "*) : ;; *) assert_eq "$u" "one of $PALETTE" "without a registry, hash into the palette"; return 1 ;; esac
}
run_test "colours: registry order over a 6-colour palette; wraps; hash fallback; overrides win" \
    test_project_colours_registry_order

test_registry_from_config_repo() {
    [[ $HOME == "$TEST_TMPDIR" ]] || return 1   # rm -rf "$HOME/agent-fleet" below
    _compact_on
    local fleet="$TEST_TMPDIR/elsewhere/my-fleet"
    _registry "$fleet" my-fleet docs web-app
    _registry "$HOME/agent-fleet" agent-fleet web-app docs
    assert_eq "$(CONFIG_REPO="$fleet" _colour_of docs)" "33" "CONFIG_REPO set → its registry.md decides the order" || return 1
    assert_eq "$(_colour_of docs)" "44" "CONFIG_REPO unset → ~/agent-fleet/registry.md" || return 1
    CONFIG_REPO="$fleet" _render 200 "$(_json "$fleet" "Opus 5.5" 12 3)"
    assert_contains "$OUT" "$AMBER" "the project in CONFIG_REPO gets the amber badge, whatever its name" || return 1
    CONFIG_REPO="$fleet" _render 200 "$FULL"
    assert_not_contains "$OUT" "$AMBER" "…and a project merely named agent-fleet does not, when CONFIG_REPO points elsewhere"
    rm -rf "$fleet" "$HOME/agent-fleet"
}
run_test "colours: registry.md and the amber badge follow CONFIG_REPO; ~/agent-fleet when unset" \
    test_registry_from_config_repo

# ── glyph fallback for terminals/fonts without U+1FB86 ────────────────────────
test_bar_glyph_fallback() {
    _compact_on
    STATUSLINE_BAR_GLYPH=$'▇' _render 200 "$FULL"
    assert_contains "$(_line 1)" "▇▇▇▇▇▇▇▇▇▇ 12%" "STATUSLINE_BAR_GLYPH=▇ → bars drawn with it" || return 1
    assert_not_contains "$OUT" "$FILLED" "fallback set → no U+1FB86 left" || return 1
    STATUSLINE_BAR_GLYPH="ab" _render 200 "$FULL"
    assert_contains "$(_line 1)" "$FILLED 12%" "a value that is not one character → default glyph" || return 1
    STATUSLINE_BAR_GLYPH="" _render 200 "$FULL"
    assert_contains "$(_line 1)" "$FILLED 12%" "empty value → default glyph"
}
run_test "glyph: STATUSLINE_BAR_GLYPH overrides the bar glyph; invalid or empty keeps U+1FB86" \
    test_bar_glyph_fallback

test_context_bar_capped() {   # 250k of a pinned 100k local window = 250 %
    _compact_on
    AFLEET_LOCAL_MODEL=m AFLEET_LOCAL_CTX=100000 _render 200 "$(_json "$AF" "m")"
    assert_contains "$(_line 1)" "(250%)" "context over 100 % is shown as such" || return 1
    assert_eq "10" "$(python3 -c 'import sys; print(sys.argv[1].count(sys.argv[2]))' "$(_line 1)" "$FILLED")" \
        "bar has 10 cells over 100 %"
}
run_test "bar: a context over 100 % fills the bar, never wider than 10 cells" test_context_bar_capped

test_hash_colour_without_md5_for_security() {   # FIPS builds refuse md5 unless usedforsecurity=False
    local out; out=$(python3 -I - "$REPO_ROOT/setup/config" <<'PY'
import hashlib, sys
_md5 = hashlib.md5
def fips_md5(data=b'', **kw):
    if kw.get('usedforsecurity', True):
        raise ValueError('[digital envelope routines] unsupported')
    return _md5(data, **kw)
hashlib.md5 = fips_md5
sys.path.insert(0, sys.argv[1])
import statusline_compact as m
print(m.project_colour('unregistered-thing', '/nonexistent', '/nonexistent'))
PY
)
    case " $PALETTE " in *" $out "*) : ;; *) assert_eq "one of $PALETTE" "$out" "unregistered project gets a palette colour under FIPS md5"; return 1 ;; esac
}
run_test "colours: hash fallback works where md5 is refused for security use (FIPS)" \
    test_hash_colour_without_md5_for_security

test_colour_tests_refuse_real_home() {   # the colour tests write and rm -rf $HOME/agent-fleet
    local fake="$TEST_TMPDIR/not-the-test-home"; mkdir -p "$fake/agent-fleet"; touch "$fake/agent-fleet/keep"
    local rc1=0 rc2=0
    HOME="$fake" test_project_colours_registry_order >/dev/null 2>&1 || rc1=$?
    HOME="$fake" test_registry_from_config_repo >/dev/null 2>&1 || rc2=$?
    assert_file_exists "$fake/agent-fleet/keep" "a HOME that is not TEST_TMPDIR is left untouched" || return 1
    assert_file_not_exists "$fake/agent-fleet/registry.md" "no registry.md written there" || return 1
    assert_eq "1 1" "$rc1 $rc2" "both colour tests refuse to run"
}
run_test "safety: the colour tests refuse to touch \$HOME/agent-fleet unless HOME is the test dir" \
    test_colour_tests_refuse_real_home

# ── deploy ships the module beside the script ───────────────────────────────
test_deploy_copies_script_and_module() {
    local fn; fn=$(sed -n '/^deploy_statusline()/,/^}/p' "$REPO_ROOT/sync-lib/deploy.sh")
    [ -n "$fn" ] || { assert_eq "deploy_statusline() present" "absent" "sync-lib/deploy.sh defines deploy_statusline"; return 1; }
    local ch="$TEST_TMPDIR/claude-home"; mkdir -p "$ch"; touch "$ch/statusline.sh"
    ( log_info() { :; }; eval "$fn"; SCRIPT_DIR="$REPO_ROOT" CLAUDE_HOME="$ch" deploy_statusline )
    assert_file_exists "$ch/statusline-command.sh" "script deployed" || return 1
    assert_file_exists "$ch/statusline_compact.py" "compact module deployed beside it" || return 1
    assert_file_not_exists "$ch/statusline.sh" "legacy statusline.sh still removed" || return 1
    _compact_on
    OUT=$(printf '%s' "$FULL" | COLUMNS=200 bash "$ch/statusline-command.sh")
    assert_contains "$OUT" "$AMBER" "the DEPLOYED script finds its module and renders compact"
}
run_test "deploy: deploy_statusline copies script + module; the deployed copy renders compact" \
    test_deploy_copies_script_and_module

# ── CC 2.1.336 compaction marker ────────────────────────────────────────────
test_compact_layout_shows_compaction_marker() {
    # 160k tokens on 1M, CC pct 40 → compaction near 400k.
    local j; j=$(printf '{"model":{"display_name":"Opus 5.5"},"workspace":{"project_dir":"%s"},"context_window":{"used_percentage":40,"context_window_size":1000000,"current_usage":{"input_tokens":160000}}}' "$AF")
    STATUSLINE_LAYOUT=compact _render 200 "$j"
    assert_contains "$PLAIN" "160k/1000k (16%)" "compact layout: fill from tokens (plain: $PLAIN)" || return 1
    assert_contains "$PLAIN" "⇣400k" "compact layout: compaction point shown (plain: $PLAIN)"
}
run_test "2.1.336: compact layout shows fill from tokens and the ⇣ marker" test_compact_layout_shows_compaction_marker

suite_summary
