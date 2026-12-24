"""aos/mailbox.py (CFG-1705 S3): the outbox — the server's half of the mail path whose other half is global/hooks/afos-lines.sh.
A line is a file in the session's outbox ($AFD_MSG_DIR/.lines/<sid>/<seq>.<id>.json, 0700 dir / 0600 file, like the ask slot);
the hook's rename to .delivered is the ack (its mtime the delivery time); `sync` reads the directory back into the ledger (one
source of truth: a line the files say was delivered is never listed as queued), `messages` renders the delivered lines as his
user rows for the chat and console views, `merge` puts them among the transcript's rows by time."""
import json
import os
import stat
import time

from aos import mailbox


def _box(tmp_path, now=None):
    clock = {"t": 1_798_027_445.0}   # 2026-12-23T12:04:05Z
    return mailbox.Mailbox(str(tmp_path / "state" / "sends.json"), str(tmp_path / ".afd-msgs" / ".lines"), who="Anna",
                           now=now or (lambda: clock["t"])), clock


def test_put_writes_an_owner_only_outbox_file_in_seq_order_and_the_record(tmp_path):
    box, _ = _box(tmp_path)
    rec = box.put("pg-1", "waity", "sid-w", "do this next", wait="busy")
    d = tmp_path / ".afd-msgs" / ".lines" / "sid-w"
    assert stat.S_IMODE(os.stat(d).st_mode) == 0o700, "the outbox dir is his alone"
    files = sorted(os.listdir(d))
    assert files == [f"{rec['seq']:08d}.pg-1.json"] and stat.S_IMODE(os.stat(d / files[0]).st_mode) == 0o600, files
    body = json.loads((d / files[0]).read_text(encoding="utf-8"))
    assert body == {"id": "pg-1", "seq": rec["seq"], "project": "waity", "line": "do this next", "at": body["at"], "from": "Anna"}, body
    assert rec["state"] == "queued" and rec["sid"] == "sid-w" and rec["wait"] == "busy" and rec["file"] == str(d / files[0]), rec
    rec2 = box.put("pg-2", "waity", "sid-w", "and then this")
    assert rec2["seq"] > rec["seq"] and sorted(os.listdir(d))[-1].endswith(".pg-2.json")
    assert [r["id"] for r in box.pending("waity")] == ["pg-1", "pg-2"], "pending: queued, in seq order"
    assert box.pending("other") == []


def test_put_makes_the_lines_root_his_alone_too_and_heals_a_wider_one(tmp_path):
    """The hook (lib-afos-lines.sh, hardening 2026-12-24) reads an outbox only when `.lines` AND `.lines/<sid>` are real 0700
    directories of the uid and each line a real 0600 file: the writer must make exactly those — os.makedirs' mode reaches the
    leaf only, so `.lines` came out 0755 (measured) and every line would have been refused."""
    box, _ = _box(tmp_path)
    root = tmp_path / ".afd-msgs" / ".lines"
    rec = box.put("pg-1", "waity", "sid-w", "x")
    assert stat.S_IMODE(os.stat(root).st_mode) == 0o700, "the .lines root is his alone"
    assert stat.S_IMODE(os.stat(root / "sid-w").st_mode) == 0o700 and stat.S_IMODE(os.stat(rec["file"]).st_mode) == 0o600
    assert not os.path.islink(root) and not os.path.islink(root / "sid-w") and not os.path.islink(rec["file"])
    os.chmod(root, 0o755)
    os.chmod(root / "sid-w", 0o755)   # a root and a session dir an older writer left wide
    box.put("pg-2", "waity", "sid-w", "y")
    assert stat.S_IMODE(os.stat(root).st_mode) == 0o700 and stat.S_IMODE(os.stat(root / "sid-w").st_mode) == 0o700, "healed at the next put"


def test_seq_continues_past_files_already_in_the_outbox_when_the_ledger_was_lost(tmp_path):
    box, _ = _box(tmp_path)
    box.put("pg-9", "waity", "sid-w", "older")
    fresh = mailbox.Mailbox(str(tmp_path / "state2" / "sends.json"), str(tmp_path / ".afd-msgs" / ".lines"))   # an empty ledger, the same outbox
    rec = fresh.put("pg-10", "waity", "sid-w", "newer")
    names = sorted(os.listdir(tmp_path / ".afd-msgs" / ".lines" / "sid-w"))
    assert names[-1].endswith(".pg-10.json") and rec["seq"] > int(names[0].split(".")[0]), f"the new line sorts AFTER the old one: {names}"


def _ack(rec, at=None):
    """The hook's half: rename .json → .delivered and touch it (lib-afos-lines.sh)."""
    new = rec["file"][:-5] + ".delivered"
    os.replace(rec["file"], new)
    if at is not None:
        os.utime(new, (at, at))
    else:
        os.utime(new, None)
    return new


def test_sync_reads_the_ack_from_the_directory_with_its_time_and_marks_bad_and_lost_files(tmp_path):
    box, clock = _box(tmp_path)
    a = box.put("pg-a", "waity", "sid-w", "a", wait="busy")
    b = box.put("pg-b", "waity", "sid-w", "b")
    c = box.put("pg-c", "waity", "sid-w", "c")
    assert box.sync("sid-w") == [], "nothing acked yet"
    _ack(a, at=clock["t"] + 1.25)
    with open(b["file"], "w") as fh:   # the hook could not read it and set it aside
        fh.write("garbage")
    os.replace(b["file"], b["file"][:-5] + ".bad")
    os.remove(c["file"])   # vanished (nobody renamed it)
    got = box.sync("sid-w")
    assert [(r["id"], r["state"]) for r in got] == [("pg-a", "delivered")], got
    assert got[0]["ack_ms"] == 1250 and abs(got[0]["delivered_at"] - (clock["t"] + 1.25)) < 0.01, got[0]
    byid = {r["id"]: r for r in (box.known(i) for i in ("pg-a", "pg-b", "pg-c"))}
    assert byid["pg-b"]["state"] == "refused" and byid["pg-b"]["why"] == "unreadable", byid["pg-b"]
    assert byid["pg-c"]["state"] == "refused" and byid["pg-c"]["why"] == "lost", byid["pg-c"]
    assert box.sync("sid-w") == [], "a second sync reports nothing new"
    assert box.pending("waity") == []


def test_messages_are_the_delivered_lines_in_order_with_an_iso_time_and_merge_by_time(tmp_path):
    box, clock = _box(tmp_path)
    a = box.put("pg-a", "waity", "sid-w", "first")
    b = box.put("pg-b", "waity", "sid-w", "second")
    _ack(a, at=1_798_027_500.5)
    _ack(b, at=1_798_027_560.0)
    box.sync("sid-w")
    ms = box.messages("sid-w")
    assert ms == [{"id": "afos:pg-a", "text": "first", "ts": "2026-12-23T12:05:00.500Z", "at": 1_798_027_500.5},
                  {"id": "afos:pg-b", "text": "second", "ts": "2026-12-23T12:06:00.000Z", "at": 1_798_027_560.0}], ms
    assert mailbox.iso(0) == "1970-01-01T00:00:00.000Z"
    chat = [{"role": "user", "text": "typed", "ts": "2026-12-23T12:04:00.000Z", "id": "u1"},
            {"role": "assistant", "text": "reply", "ts": None, "id": "a1"},   # no ts: it follows the row before it
            {"role": "assistant", "text": "later", "ts": "2026-12-23T12:05:30.000Z", "id": "a2"}]
    merged = mailbox.merge(chat, ms, "role")
    assert [m["text"] for m in merged] == ["typed", "reply", "first", "later", "second"], [m["text"] for m in merged]
    assert merged[2] == {"role": "user", "text": "first", "ts": "2026-12-23T12:05:00.500Z", "id": "afos:pg-a", "afos": True}, merged[2]
    con = mailbox.merge([{"kind": "assistant", "text": "x", "ts": "2026-12-23T12:07:00.000Z", "id": "c1"}], ms, "kind")
    assert [m.get("kind") for m in con] == ["user", "user", "assistant"] and con[0]["id"] == "afos:pg-a", con
    assert mailbox.merge([], [], "role") == [] and mailbox.merge(chat, [], "role") == chat


def test_prune_removes_delivered_and_bad_files_older_than_keep_and_the_dirs_they_leave_empty(tmp_path):
    box, clock = _box(tmp_path)
    old = box.put("pg-old", "waity", "sid-old", "old")
    _ack(old, at=clock["t"] - mailbox.KEEP - 10)
    bad = box.put("pg-bad", "waity", "sid-old", "bad")
    os.replace(bad["file"], bad["file"][:-5] + ".bad")
    os.utime(bad["file"][:-5] + ".bad", (clock["t"] - mailbox.KEEP - 10,) * 2)
    fresh = box.put("pg-new", "waity", "sid-new", "new")
    _ack(fresh, at=clock["t"] - 60)
    waiting = box.put("pg-wait", "waity", "sid-new", "still waiting")
    os.utime(waiting["file"], (clock["t"] - mailbox.KEEP - 10,) * 2)   # an undelivered line is never pruned, however old
    n = box.prune()
    assert n == 2, n
    assert not os.path.isdir(tmp_path / ".afd-msgs" / ".lines" / "sid-old"), "an emptied outbox dir goes too"
    left = sorted(os.listdir(tmp_path / ".afd-msgs" / ".lines" / "sid-new"))
    assert len(left) == 2 and left[0].endswith(".pg-new.delivered") and left[1].endswith(".pg-wait.json"), left
    assert box.prune() == 0


def test_refuse_removes_an_undelivered_file_and_known_dedupes_the_outbox_lines_too(tmp_path):
    box, _ = _box(tmp_path)
    a = box.put("pg-a", "waity", "sid-w", "a")
    assert box.refuse("pg-a", "not-running", "the session ended")["state"] == "refused"
    assert not os.path.exists(a["file"]) and box.pending("waity") == []
    assert box.known("pg-a")["why"] == "not-running"
    assert box.refuse("pg-none", "x", "y") is None
