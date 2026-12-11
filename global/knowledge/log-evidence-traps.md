<!-- consumed-by: global/knowledge/vault-ops.md (live-log redaction), global/knowledge/live-issue-capture.md (evidence quality) -->

# Log & Evidence Traps

Load when a log, a diff or a grep is about to be used as **evidence** — to conclude a job finished, a
line is absent, a scrub is clean, or a bug is fixed. Every entry below produced a wrong conclusion in
a real fleet session. They share one shape: **the check reports success because it never looked at
what it claimed to look at.** Same family as `CFG-611`.

---

## 1. A completion sentinel can match the line that ANNOUNCES it

`tmux-launch.sh` used to write `Command: <the full command>` into the same log the job appends its
sentinel to. Since the command *contains* the literal text `RSYNC DONE`, `grep -c 'RSYNC DONE' <log>`
returned **1 from the first second** — the completion check reported success while the copy was still
running. A session hit exactly this on a large disk-to-NAS mirror: grep said done, the file count
said **516 of 1162**, and rsync was still live.

**Fixed at the mechanism** (`CFG-659`, 2026-09-21): the command now goes to a `<log>.meta` sidecar and
the log only points at it, so the sentinel cannot pre-appear.

Still worth doing at the call site:
- **Anchor the match**: `grep -cx 'RSYNC DONE'` — a whole-line match cannot be satisfied by a line that
  merely quotes the sentinel.
- **Or ask the process, not the log**: `pgrep -a rsync`, `tmux has-session -t=<name>`.
- ⚠ `rsync --info=stats2` prints only at the end, so **an empty log means running, not failed.**

Same defect class: the `CFG-597` `pgrep -f <pattern>` self-match (the loop matches its own command
line) and the `CFG-616` `tmux -t` prefix match (`-t job` resolves to a live `job2`). Always `-t=`.

## 2. `grep -c` prints `0` and THEN exits 1

`n=$(grep -c PATTERN file || echo 0)` yields **`"0\n0"`** on no-match, because grep already printed its
zero before the `||` fired. Any comparison against `"0"` then fails, and the test looks like the code
is broken when the test is. Use `|| true`, or `grep -c … ; true`.

**Prefer explicit default over `|| echo 0` entirely:** `n=$(grep -c PAT file); n=${n:-0}` — this never
produces the two-line string, and it also covers the case where grep errors out with no stdout at all
(file missing). **Measured cost of the `|| echo 0` form in a watch loop:** a Monitor built on
it compared `"0\n0"` against a threshold every cycle, silently reported nothing, and missed a real
arm-exit event for ~90 min. (measured on WSL 2026-11-05/06, MG-approved lrn finding)

## 3. `grep <pattern> <log> | tail -N` hides the line you are looking for

On a log carrying a high-frequency recurring line — an APScheduler job logging every 15 s — the tail
window is entirely noise and the one real line is silently cut off. **This produced a wrong root-cause
diagnosis on 2026-09-20**: a fleet-wide deadlock was filed against a service that did not have one, and
the proof it did not was a single line the tail had dropped.

Use `grep -c` first to learn how many matches exist, or grep for the specific message. Never read an
empty tail as an absent line.

**Same class:** a `journalctl` query returning 0 because retention has rotated the window away. Check
the **oldest available entry** before reading a 0 as evidence of absence.

## 4. `color.diff = always` makes every diff-parsing check match nothing

Set in both `cfg-agent-fleet` and `agent-fleet`. The ANSI escape precedes the `+`/`-` marker, so any
script grepping `^+` or `^-` matches **nothing** and reports "no changes". Cost a wrong reading on
2026-08-21; a security audit hit the same wall independently the same day.

Always pass `--no-color` (prefer `git --no-pager diff --no-color`). ⚠ **`-c color.ui=never` does NOT
override it** — `color.diff=always` wins (measured 2026-09-18). If you cannot pass the flag, strip:
`re.sub(r'\x1b\[[0-9;]*m', '', s)`.

## 5. `sed -i` on a log another process holds open SILENTLY KILLS THE WRITER

Every fleet machine runs conversation logging as
`script -q -f -e -c mclaude <project>/docs/terminal-logs/session-<stamp>.log`, so **the current
session's log is an open write fd on a specific inode.**

`sed -i` — and any editor that writes-then-renames — creates a **new** file at that path and unlinks
the old one. The running `script` keeps writing to the now-unlinked inode: the redaction appears to
succeed, the file stops growing, and **the rest of the session's transcript is lost** when the fd
closes. Confirmed live 2026-09-21: a `script` process held that session's own log open while a
redaction of it was being planned.

**The safe edit — available because we control the replacement:** open the file `r+b`, find every
offset of the secret, and write a **same-length** replacement over those bytes in place. Inode, fd,
offsets and file size are all preserved, `script` keeps appending, and no byte outside the secret
moves. **Same-length is not a nicety** — a shorter or longer replacement forces a rewrite and puts you
back on the unlink path.

Applies to any in-place edit of a file another process holds open: logs, journals, tmux capture files.

## 6. An exact-string scrub of a terminal log returns a confident false clean

The TUI splits a rendered value with SGR/cursor escapes, so a literal `grep` for the secret misses
copies that are visibly present. A working scrub needs an **escape-tolerant match** plus a
stripped-index → raw-index mapping. Verification that greps for the raw string will say "clean".

⚠ And the terminal emitted an **OSC 52 clipboard-write** carrying `base64(credential)` — so printing
a secret also put it on the Windows clipboard, where `Win+V` history may still hold it.

⇒ **The cheap fix is upstream: never print a credential in output. Name where it is stored instead.**
A reference scrubber and an escape-blind verification exist in the fleet; grep for the
stripped-index mapping if you need the tested version.

---

## 7. A global substring replacement also rewrites words that merely contain the target

Require either a word-boundary-anchored pattern or a reviewed match list before any repo-wide replacement, whether by sed/perl or by Edit with `replace_all: true`. Example: `preensão → garra` also turned `compreensão` into `comgarra`. (CFG-638, 2026-09-29)

## 8. In Claude Code's Bash, `grep` silently skips any file with a NUL byte

`grep` there is a shell **function** running the bundled ugrep with `-I` (skip binary files). A
source file with even one raw NUL byte is classified binary, and `grep` returns **nothing, exit 1,
no "Binary file matches" line** — indistinguishable from "pattern absent". Measured pdp WSL
2026-09-30: `risk-showcase/server/src/deliverables/tasks.ts` had 3 raw NULs in a template-literal
key separator; `grep -n` found nothing, python found the function at line 498, `file(1)` said `data`.
⇒ A grep miss on a file you know exists is not evidence of absence until you rerun with `grep -a`
(or `command grep`), or check `file(1)`. pdp fixed the source by writing the separator as `\u0000`.

## 9. A copy to a case-insensitive target exits 0 and still loses files

A bundle holding both `P1.html` and `p1.html` lost 12 files on the NAS (SMB) and the Shield (NTFS) while `rsync` exited 0 — the second name overwrote the first. Only `md5sum -c` against the source manifest caught it (life 2026-10-08). An exit code is not a copy verification on nas/shield/dropbox; a checksum is. See `knowledge/fms-ops.md` § Backup Tiers.

## 10. A "names no identifier" test that builds its needle by concatenation publishes the identifier

To prove a public file carries no personal literal, a test that writes `"alice""example"` or `"my-config-repo""/secrets"` beats `grep`, but any human or AI reader still sees the identifier: it is the same disclosure in two pieces. Measured CFG-869 (2026-10-30): the hardening build added three such needles to public tests (owner name, hostnames, IP prefixes, employer, private vault path), and an older one from 2026-09-28 had been public for a month. Every grep sweep reported clean, because the split defeats exactly the check that was meant to find it. ⇒ In a public file, check for identifier SHAPES (a concrete `<dir>/secrets/` prefix, a named `<word>-vault.json`), or read the literals at run time from a private or gitignored list and skip when it is absent. When reviewing, also search for the split form: `'"[A-Za-z0-9./@_-]{2,}""[A-Za-z0-9./@_-]{2,}"'`. And squash unpushed commits before a public push if an intermediate commit carried the needle; a rewrite after the push is the expensive version.

## 11. A sandboxed error message describes the sandbox, not the machine

Claude Code's Bash sandbox produces environment errors that are false for the machine. The same probe, sandbox on vs off (measured on a corporate WSL2 pilot, 2026-10-26, a downstream deployment's issue #6 item 4):

| Probe | Sandboxed | Unsandboxed |
|---|---|---|
| `stat` on a file that does not exist | `character special file`, owner `nobody` | `No such file or directory` |
| `grep … /proc/sys/fs/binfmt_misc/WSLInterop` (what `wslview` checks) | `No such file or directory` → `wslview`: "WSL Interoperability is disabled" | `enabled` |
| `npm view @anthropic-ai/claude-code version` | `npm error code EROFS` (it writes `~/.npm/_cacache` first) | the version |

⇒ **Re-run unsandboxed before reporting a machine fault.** An `EROFS`, a `nobody` owner, a missing `/proc` entry or "interop disabled" is first a hypothesis about the sandbox. Whether `~/.npm/_cacache` belongs on the sandbox write allowlist is a permission-gate decision for the owner, not a fix to make in passing.

## 12. `pytest … | tail -1 && git commit …` commits when the tests FAIL

A pipeline's exit status is its LAST command's, so `tail` (always 0) is what `&&` sees, and pytest's failure never reaches the gate. Happened twice in one research-code session (2026-11-08): two commits landed with a red docs test, each fixed by a follow-up commit. ⇒ Put `set -o pipefail;` before the pipeline, or gate on the test runner itself and tail its saved output separately (`pytest … > /tmp/t.log; rc=$?; tail -1 /tmp/t.log; [ $rc -eq 0 ] && git commit …`).

## 13. `openssl verify -CAfile X` trusts more than X

With `-CAfile` given, OpenSSL still loads its default certificate DIRECTORY and (OpenSSL 3) its default CAstore. Measured 2026-11-08 on OpenSSL 3.0.13: a real `api.anthropic.com` chain verified `OK` against a CAfile holding one unrelated root, until `-no-CApath -no-CAstore` were added. So "this chain verifies against bundle X" is not evidence about X, and a decoy CAfile can "verify" because the real root sits in the default store. ⇒ Pass `-no-CApath -no-CAstore` (OpenSSL 3), or an empty `-CApath <dir>` where those flags do not exist (LibreSSL), whenever the question is what ONE bundle trusts. Reference: `setup/scripts/corporate-ca.sh` `verify_with`.

## 14. A pytest run that overlaps source edits produces false failures that look real

Measured on WSL 2026-11-09: a source-pin test failed mid-run and passed on the final code — the test was never wrong, the run overlapped an edit.
Two distinct mechanisms, both indistinguishable from a real regression:
- **(a) ImportError from a stale cached module** — module A was imported before an edit and its
  importer B after; B now imports a name A's already-cached copy lacks.
- **(b) `inspect.getsource()` re-reads the file from DISK** using the loaded code object's line
  numbers — an edit that shifts lines makes a source-pin test read the neighbouring function.

⇒ Never edit code while a full suite runs. Take the regression baseline from a clean, isolated
copy — `git worktree add --detach HEAD` (imports resolve to the worktree; symlink `node_modules`
for vitest) — so edits in the working tree cannot leak into a run already in flight.

## 15. `python3 - <<'EOF' </dev/null` runs an EMPTY program and exits 0

The LAST stdin redirection wins, so `</dev/null` replaces the heredoc: the interpreter reads an empty script and exits 0. A fleet project's GPU job driver "succeeded" (rc 0) while doing nothing for 6 work items (2026-11-18). ⇒ Never combine a heredoc-fed interpreter with `</dev/null`; grep drivers for `<<'EOF' </dev/null` (any heredoc tag) before trusting their exit code.

## 16. A trailing `EXIT_CODE: 2` with syntax errors after every arm passed: the script was edited mid-run

bash reads a script lazily, by byte offset. A `tmux-launch` job running `bash script.sh` ended with exit 2 and
`syntax error near unexpected token 'done'` / `command not found` AFTER all its arms had finished rc 0, because a
commit changed `script.sh` while it ran: after the final `wait`, bash resumed at its old offset in the new file
(a fleet project, WSL, 2026-11-28). The arms were fine — all launched before the edit. ⇒ Read a trailing exit 2 with syntax
errors in a job whose script changed during the run as this, not as a failed job; launch long jobs from a frozen
copy (`cp script.sh "$scratch/x.run.sh"; bash "$scratch/x.run.sh"`) or do not edit a script while it runs. Same
family as entry 14.

## The one-line test

Before trusting a check: **what would this command print if it had looked at nothing?** If that output
is indistinguishable from success, the check is not evidence. Make it report what it examined, so
"inspected nothing" is visibly distinct from "found nothing".

## A value's presence AFTER an incident is not evidence the incident caused it

**Measured 2026-09-23 (WSL), and I got this wrong in a report to the user before catching it.**

After `cc-mirror update` wrecked the install, `variant.json` read `teamModeEnabled: true` and two
unfamiliar skills were on disk. I reported *"it silently enabled team mode — nobody asked for this."*

**Wrong.** Four backups sat in the same directory:

```
variant.json-backup-2.1.111  teamModeEnabled= True   (2026-02-09)
variant.json-backup-2.1.168  teamModeEnabled= True   (2026-06-08)
variant.json-backup-2.1.170  teamModeEnabled= True   (2026-06-10)
variant.json-backup-2.1.220  teamModeEnabled= True   (2026-08-02)
```

Team mode had been **ours since February**, and `CLAUDE_CODE_TEAM_MODE=1` was in the fleet's own
settings template. The tool re-asserted a flag we set and forgot. The consequence of the error was
not cosmetic: acting on it, I set the flag to `false` — **a policy change made while believing it was
a restore.**

⇒ **Before attributing a changed value to an incident, read the same value in the nearest
pre-incident backup and quote both.** The post-incident state alone cannot distinguish *"the incident
set this"* from *"the incident re-asserted what was already there"*, and those call for opposite
repairs. Backups, `git log -S`, and the file's own siblings are usually one command away — the error
is not missing data, it is not looking.

## A background job you launched can change your own session's tools mid-turn

Same incident, separate lesson. The update ran detached via `tmux-launch.sh`. Its side effects —
a new skill listing, a `MANDATORY` skill description, a changed tool roster — **arrived in the
session before the job's log did**, and were briefly assessed as a possible external injection.

⇒ **Attribute a mid-session change in tools, skills or settings to your own in-flight work before
treating it as external.** Check what you launched and what it touches; the log is the slower signal.

## `kill -0` / `os.kill(pid, 0)` SUCCEEDS on a zombie — it is the wrong liveness probe for a child you spawned

**Measured on WSL 2026-09-22.** An un-reaped terminated child is a **zombie**, and signal 0
succeeds on a zombie, so the probe reports the process **alive after you killed it**. This produced a
false `FAIL` in a verification script and would have been read as *"the fix does not work"* — the
classic shape of this file: a check that cannot distinguish the state you care about from the state
you are trying to rule out.

⇒ **Reap with `proc.wait()` instead.** And if what you actually care about is a **GUI window or a
grandchild**, check that separately — *"the wrapper exited"* and *"the window closed"* are different
questions, and the answer to one is not evidence for the other.

**Companion fact from the same measurement, because it is what put the zombie there.**
`subprocess.Popen` **without** `start_new_session=True` leaves the child in the **parent's** process
group — measured `parent pid 4146408 pgid 4146408 / child pid 4146409 pgid 4146408`, versus
`start_new_session=True` giving `pid 4146410 pgid 4146410`. ⛔ **Consequence:** any cleanup helper
written as `os.killpg(os.getpgid(child_pid), SIG)` against such a child **signals your own process
group and kills the caller.** This shipped to production in a fleet project and was one pause-edge
away from taking down the Deck overlay; fixed as `PRN-1577` with two defences — **own session on
spawn**, plus **refusing to `killpg` when `getpgid(pid) == getpgid(0)`** and falling back to the pid
alone.

## An authenticated curl check that prints `%{redirect_url}` prints the password

`curl -w '%{redirect_url}'` (and `%{url_effective}`) prints the URL **with the basic-auth userinfo embedded**
(`http://user:password@host/...`) when the login came in via `-u` or a `-K` config `user = …` line. A smoke
test that echoed the redirect target as evidence put a demo site's password into the session transcript
(chemsafe WSL 2026-12-02). In authenticated curl checks print status codes only (`-w '%{http_code}'`), or
strip the userinfo (`sed -E 's#//[^/@]*@#//#'`) before anything reaches stdout or a log.

## Waiting for `EXIT_CODE:` in a tmux job's log fires on a test that prints that string
A Monitor `until grep -q "EXIT_CODE:" job.log` returned "done" 30 min early (cfg WSL 2026-12-04): one suite in
`setup/tests/run.sh` prints `… EXIT_CODE: 0` in its own output, so the grep matched mid-run and the suite was still
going. Waiting for the tmux session to end is no fix either: `tmux kill-session` drops the session at once while
the job runs on (measured on tmux 3.4).
**Use `afx await-jobs <name>… [--timeout <sec>]`, never a hand-written loop** (CFG-1437): it reads only the job's
exit file `<log>.exit`, which tmux-launch writes once the job really ended, never the log's text, and prints one
line per job (`OK`/`FAILED` + suite counts, `DIED`, `TIMEOUT`); exit 0/1/2/124.
