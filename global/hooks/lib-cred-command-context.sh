#!/usr/bin/env bash
# lib-cred-command-context.sh — what the CONTEXT of a Bash command line changes about what it reads (CFG-1141).
# Sourced by vault-read-guard.sh after lib-cred-command-scan.sh:
#   cred_cmd_strip_data_heredocs <cmd>  the command with the BODY of every DATA heredoc removed, for the recursive-search
#                                       check ONLY (a credential path spelled in a body is still judged in full). The
#                                       heredocs are found the way bash finds them: quote- and comment-aware, the
#                                       delimiter the WHOLE word after `<<` with its quotes removed (`<<'EOF'X` ends at
#                                       EOFX). A body is data when its heredoc is fed to cat/tee on an unpiped line and
#                                       is quoted (or holds no `$`, backtick or backslash), AND every command word
#                                       outside the bodies (each segment's head, an env's or `find -exec`'s target) is
#                                       a bare name from CRED_CTX_SAFE, a list of commands that run nothing. Anything
#                                       the parser is unsure of strips NOTHING: a quote open at a line's end, a line
#                                       continuation, an unterminated heredoc, a `$`/backtick in a delimiter, or a
#                                       command or process substitution outside the data bodies. No python3: unchanged.
#   cred_cmd_env_dirs <unq>             the directories `env -C <dir>` / `env --chdir[=]<dir>` / `env -C<dir>` set (env
#                                       by basename: `/usr/bin/env` too), one per line: a search after it runs there.
# Why (Fable red-teams 2026-11-28, docs/research/cfg1141-fable-review-2026-11-28.md): an interpreter DENYlist missed
# `/usr/bin/python3 s.py`, `node22`, `./s.sh` running a heredoc-written script; a regex delimiter missed `<<'EOF'X` and
# `<<"E"OF`, which end the heredoc earlier in bash and RUN the lines the regex took for body.
# Reproduced 2026-11-27: a lone `/` in a `cat >> doc.md <<'EOF'` body was read as a recursive find over the root, and
# `env --chdir=$HOME grep -r x .` passed (the search over HOME was judged in the session's cwd).
# Residual (documented): a data body written to a file that a LATER command or shell runs is not this command's read.
# Residual (Fable 4th review, pre-existing, unchanged by CFG-1141): `env -S'<args>'` is not split, so a `-C <dir>` packed
# inside it is not seen as the cwd of a search after it.

[[ "${_LIB_CRED_COMMAND_CONTEXT_LOADED:-}" == "true" ]] && return 0
_LIB_CRED_COMMAND_CONTEXT_LOADED="true"

# Commands that run nothing: no interpreter, no shell, no program-running option (sort --compress-program, rg --pre,
# tar -I, git hooks/aliases/pagers, sed e, awk system() are why those are absent). Bare names only — a path-spelled
# program is never trusted.
CRED_CTX_SAFE="cat tee echo printf ls mkdir rmdir touch rm mv cp wc head tail grep egrep fgrep find md5sum sha1sum
sha256sum sha512sum b2sum cksum stat date sleep true false test [ cd pwd exit chmod"

cred_cmd_strip_data_heredocs() {   # <cmd> → the command with data heredoc bodies removed; unchanged without python3
    command -v python3 >/dev/null 2>&1 || { printf '%s' "$1"; return 0; }
    local out
    out=$(printf '%s' "$1" | CRED_CTX_SAFE="$CRED_CTX_SAFE" python3 -I -c '
import os, re, sys
s = sys.stdin.read()
SAFE = set(os.environ["CRED_CTX_SAFE"].split())
META = set(" \t;&|<>()")


def tokens(line):
    """(kind, text) tokens of one line: w = a word (quotes kept), o = an operator; None when unsure."""
    out, p, n = [], 0, len(line)
    while p < n:
        c = line[p]
        if c in " \t":
            p += 1; continue
        if c == "#" and (p == 0 or line[p - 1] in META):
            break                                       # a comment ends the line
        if c in ";&|()<>":
            for op in ("<<-", "<<<", "&&", "||", ";;", "|&", ">>", "<<", ">&", "<&", "&>", ">|"):
                if line.startswith(op, p):
                    out.append(("o", op)); p += len(op); break
            else:
                out.append(("o", c)); p += 1
            continue
        q, w = None, ""
        while p < n:
            c = line[p]
            if q is None and c in META:
                break
            if c == "\\" and q != "\x27":
                if p + 1 >= n:
                    return None                         # a line continuation: unsure
                w += line[p:p + 2]; p += 2; continue
            if c in "\x27\"":
                q = None if q == c else (c if q is None else q)
            w += c; p += 1
        if q is not None:
            return None                                 # a quote open at the end of the line (multi-line string): unsure
        out.append(("w", w))
    return out


def unquote(w):
    return re.sub(r"\\(.)", r"\1", w.replace("\x27", "").replace("\"", ""))


def delim_of(w):
    """bash quote removal for a heredoc delimiter word: (delimiter, quoted); None when unsure (a backslash anywhere,
    an unterminated quote) — single quotes keep everything literal, double quotes keep all but the closing quote."""
    if "\\" in w:
        return None
    out, i, quoted = "", 0, False
    while i < len(w):
        c = w[i]
        if c == "\\":
            return None
        if c in "\x27\"":
            j = w.find(c, i + 1)
            if j < 0 or (c == "\"" and "\\" in w[i + 1:j]):
                return None
            out += w[i + 1:j]; quoted = True; i = j + 1; continue
        out += c; i += 1
    return (out, quoted) if out else None


def heads_safe(segs):
    for t in segs:
        i, want = 0, True
        while i < len(t):
            k, w = t[i]
            if not want:
                if k == "w" and w in ("-exec", "-execdir", "-ok", "-okdir"):
                    want = True
                i += 1; continue
            if k == "o":                                # a redirection operator and its target word
                i += 2; continue
            if w in ("{", "}", "!") or re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", w):
                i += 1; continue
            if unquote(w).rsplit("/", 1)[-1] == "env":
                i += 1
                while i < len(t) and t[i][0] == "w" and (t[i][1].startswith("-") or "=" in t[i][1]):
                    if t[i][1].startswith("-S") or t[i][1] == "--split-string":
                        return False
                    i += 2 if t[i][1] in ("-C", "--chdir", "-u", "--unset") else 1
                continue
            if w != unquote(w) or "/" in w or w not in SAFE:
                return False
            want = False; i += 1
    return True


lines = s.split("\n")
SUBST = re.compile(r"\$\(|`|<\(|>\(")                      # a substitution: something may run
segs, cur, drop, data_any, i, outside = [], [], set(), False, 0, []
while i < len(lines):
    t = tokens(lines[i]); outside.append(lines[i])
    if t is None:
        sys.stdout.write(s); sys.exit(0)
    pend = []                                           # the heredocs of this line, bodies in order after it
    for x, (k, w) in enumerate(t):
        if k == "o" and w in (";", "&", "&&", "||", "|", "|&", "(", ")", ";;"):
            segs.append(cur); cur = []; continue
        cur.append((k, w))
        if k == "o" and w in ("<<", "<<-"):
            dq = delim_of(t[x + 1][1]) if x + 1 < len(t) and t[x + 1][0] == "w" else None
            if dq is None or re.search(r"[$`]", t[x + 1][1]):
                sys.stdout.write(s); sys.exit(0)           # Fable 2026-11-28 (third): a backslash in it is unsure
            head, y = "", 0
            while y < len(cur):                         # the consumer: past redirections, `{`, `!`, assignments
                kk, v = cur[y]
                if kk == "o":
                    y += 2; continue
                if v in ("{", "!") or re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", v):
                    y += 1; continue
                head = v; break
            piped = any(v in ("|", "|&") for kk, v in t if kk == "o")
            pend.append((w == "<<-", dq[0], dq[1], head in ("cat", "tee") and not piped))
    segs.append(cur); cur = []
    j = i + 1
    for dash, delim, quoted, ok in pend:
        k = j
        while k < len(lines) and (lines[k].lstrip("\t") if dash else lines[k]) != delim:
            k += 1
        if k >= len(lines):
            sys.stdout.write(s); sys.exit(0)            # unterminated: unsure
        body = "\n".join(lines[j:k])
        if ok and (quoted or not re.search(r"[$`\\]", body)):
            drop.update(range(j, k)); data_any = True
        else:
            outside.append(body)                        # a body that is not data is judged with the command
        j = k + 1                                       # the terminator is neither body nor command
    i = j
if not data_any or SUBST.search("\n".join(outside)) or not heads_safe([g for g in segs if g]):
    sys.stdout.write(s); sys.exit(0)
sys.stdout.write("\n".join(l for k, l in enumerate(lines) if k not in drop))
' 2>/dev/null) && { printf '%s' "$out"; return 0; }
    printf '%s' "$1"
}

cred_cmd_env_dirs() {   # <unq> → the dirs `env -C <dir>` / `env --chdir[=]<dir>` / `env -C<dir>` set, one per line
    local -a w; local i k a x
    read -ra w <<<"${1//$'\n'/ }"
    for (( i = 0; i < ${#w[@]}; i++ )); do
        x="${w[i]##*[;&|(]}"; [[ "${x##*/}" == env ]] || continue   # by basename: /usr/bin/env too (Fable MAJOR)
        for (( k = i + 1; k < ${#w[@]}; k++ )); do
            a="${w[k]}"
            case "$a" in
                -C|--chdir) (( k + 1 < ${#w[@]} )) && printf '%s\n' "${w[k+1]%%[;&|)]*}"; k=$(( k + 1 )) ;;
                --chdir=*)  printf '%s\n' "${a#--chdir=}" ;;
                -C?*)       printf '%s\n' "${a#-C}" ;;
                -u|--unset|-S|--split-string) k=$(( k + 1 )) ;;
                -*|*=*)     ;;
                *)          break ;;
            esac
        done
    done
}
