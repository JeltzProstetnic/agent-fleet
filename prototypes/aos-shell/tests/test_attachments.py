"""Chat attachments (CFG-1265, UN-116; the DEV Q-ATTACH-HOW 2026-12-04: "1 plus a widget type called drop area …"): a file
dropped, pasted or picked in the chat goes with the next message, and the session gets its PATH. Files AFOS listed itself
(a Documents item, a folder-tree file, a basket item) keep their real path; bytes from Explorer, the 📎 dialog or a paste
are saved under state/attachments/ — bounded, sanitized, unique, never outside that folder. A persona on an API brain gets
what that brain can take (text inline within a cap, pictures as image blocks where the brain takes them) and the chat says
what could not be passed. Fakes only: no live session, no LM Studio, no Azure."""
import base64
import json
import os
import re
import stat
import threading
import urllib.error
import urllib.parse
import urllib.request

import pytest

import server
from aos import attachments, brains, facets, lmstudio
from aos.recent import Recent
from aos.tree import Tree

PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")
UP_ID = re.compile(r"^\d{4}-\d{2}-\d{2}/[0-9a-f]{8}-[^/\\]+$")


# ---- names, ids, containment (the upload never leaves state/attachments) ----
@pytest.mark.parametrize("raw, want", [
    ("report.pdf", "report.pdf"),
    ("../../etc/passwd", "passwd"),
    ("C:\\Users\\user\\report final.pdf", "report_final.pdf"),
    (".bashrc", "bashrc"),
    ("..", "file"),
    ("", "file"),
    (None, "file"),
    ("a\x00b\x1f.txt", "a_b_.txt"),
    ("Über Größe.png", "Über_Größe.png"),
    ("<b>alert(1)<b>.html", "b_alert(1)_b_.html"),
    ("-rf  now.sh", "rf_now.sh"),                       # never an option-like name, one _ for a run
])
def test_an_upload_name_is_a_plain_safe_file_name(raw, want):
    assert attachments.safe_name(raw) == want


def test_a_long_name_keeps_its_extension_within_the_cap():
    n = attachments.safe_name("x" * 300 + ".pdf")
    assert len(n) <= attachments.NAME_MAX and n.endswith(".pdf") and n.startswith("xxx")


def test_an_upload_is_saved_once_under_its_own_unique_name_and_only_the_owner_reads_it(tmp_path):
    root = str(tmp_path / "attachments")
    a = attachments.save(root, "report.pdf", b"%PDF-1.4 one")
    b = attachments.save(root, "report.pdf", b"%PDF-1.4 two")
    assert UP_ID.match(a) and UP_ID.match(b) and a != b and a.endswith("-report.pdf")
    pa = attachments.resolve(root, a)
    assert pa == os.path.join(os.path.realpath(root), a) and open(pa, "rb").read() == b"%PDF-1.4 one"
    assert stat.S_IMODE(os.stat(pa).st_mode) == 0o600
    assert attachments.name_of(a) == "report.pdf"


def test_an_upload_over_the_cap_is_refused_and_nothing_is_written(tmp_path):
    root = str(tmp_path / "attachments")
    with pytest.raises(ValueError):
        attachments.save(root, "big.bin", b"x" * 11, cap=10)
    assert not os.path.exists(root) or not any(files for _, _, files in os.walk(root))


def test_only_an_id_inside_the_attachments_folder_resolves(tmp_path):
    root = tmp_path / "attachments"
    uid = attachments.save(str(root), "a.txt", b"hi")
    (tmp_path / "secret.txt").write_text("no")
    day = uid.split("/")[0]
    os.symlink(tmp_path / "secret.txt", root / day / "0123abcd-link.txt")   # a link pointing out of the folder
    for bad in ("../secret.txt", f"{day}/../../secret.txt", "/etc/passwd", f"{day}/0123abcd-link.txt", f"{day}/deadbeef-none.txt",
                "", None, 7, f"{day}\\..\\x", f"{day}/0123abcd-a/../b"):
        assert attachments.resolve(str(root), bad) is None, bad
    assert attachments.resolve(str(root), uid)


@pytest.mark.parametrize("target, want", [
    ("C:\\Users\\user\\Documents\\a b.docx", "/mnt/c/Users/user/Documents/a b.docx"),
    ("d:\\__FMS__\\x.pdf", "/mnt/d/__FMS__/x.pdf"),
    ("\\\\wsl.localhost\\Ubuntu\\home\\user\\x.md", "/home/user/x.md"),
    ("\\\\wsl$\\Ubuntu-24.04\\home\\j\\y", "/home/j/y"),
    ("\\\\NASBOX\\Public\\a.pdf", "\\\\NASBOX\\Public\\a.pdf"),   # no guess where a share is mounted
    ("/home/user/x", "/home/user/x"),
])
def test_a_windows_path_becomes_the_path_the_session_can_open(target, want):
    assert attachments.session_path(target) == want


def test_the_session_line_carries_every_path_in_a_compact_form():
    files = [{"path": "/a/b.pdf"}, {"path": "/c/d e.png"}, {"url": "https://x.org/y"}, {"path": "/odd/`tick`.txt"}]
    assert attachments.session_line("look at this", files) == \
        'look at this [attached: `/a/b.pdf`, `/c/d e.png`, https://x.org/y, "/odd/`tick`.txt"]'
    assert attachments.session_line("", [{"path": "/a"}]) == "[attached: `/a`]"
    assert attachments.session_line("hi", []) == "hi"


# ---- what a persona's API brain can take ----
def _files(tmp_path):
    (tmp_path / "notes.md").write_text("# Plan\nship it\n")
    (tmp_path / "pic.png").write_bytes(PNG)
    (tmp_path / "doc.pdf").write_bytes(b"%PDF-1.4\x00\x01binary")
    return [{"name": "notes.md", "path": str(tmp_path / "notes.md")}, {"name": "pic.png", "path": str(tmp_path / "pic.png")},
            {"name": "doc.pdf", "path": str(tmp_path / "doc.pdf")}, {"name": "x.org", "url": "https://x.org/y"},
            {"name": "gone.txt", "path": str(tmp_path / "gone.txt")}]


def test_azure_gets_text_inline_and_pictures_as_image_blocks_and_hears_what_could_not_go(tmp_path):
    p = attachments.for_brain(_files(tmp_path), "azure", 1000)
    assert "[file notes.md]\n# Plan\nship it\n" in p["text"] and "[link https://x.org/y]" in p["text"]
    assert p["images"] == [{"type": "image", "source": {"type": "base64", "media_type": "image/png",
                                                        "data": base64.b64encode(PNG).decode()}}]
    assert dict(p["skipped"]) == {"doc.pdf": "not a text file or a picture", "gone.txt": "cannot be read"}


def test_a_local_model_gets_text_only_and_a_long_file_is_cut_at_the_cap(tmp_path):
    (tmp_path / "long.txt").write_text("a" * 500)
    (tmp_path / "p.png").write_bytes(PNG)
    p = attachments.for_brain([{"name": "long.txt", "path": str(tmp_path / "long.txt")},
                               {"name": "pic.png", "path": str(tmp_path / "p.png")}], "openai", 100)
    assert p["images"] == [] and dict(p["skipped"]) == {"pic.png": "this brain takes text only"}
    assert "[file long.txt, cut at 100 characters]\n" + "a" * 100 in p["text"] and "a" * 101 not in p["text"]


def test_a_picture_over_the_image_cap_is_not_sent(tmp_path):
    (tmp_path / "pic.png").write_bytes(PNG[:16] + b"\x00" * (5 * 1024 * 1024))
    p = attachments.for_brain([{"name": "pic.png", "path": str(tmp_path / "pic.png")}], "azure", 100)
    assert p["images"] == [] and dict(p["skipped"]) == {"pic.png": "a picture over 5 MB"}


# ---- through the server: a stub fleet-session.sh, a fake Azure and a fake local model ----
STUB = """#!/usr/bin/env bash
case "$1" in
  list) printf 'cfg-agent-fleet: busy, pid 11, context 40 %%\\nalpha: busy, pid 12, context 10 %%\\n' ;;
  read) echo "a reply" ;;
  send) printf '%s\\x1f' "$@" >> "$STUB_SENT"; printf '\\n' >> "$STUB_SENT"; exit 0 ;;
  *) exit 2 ;;
esac
"""


class FakeModel:
    def __init__(self):
        self.seen = []

    def chat(self, messages, max_tokens=None):
        self.seen.append(messages)
        return "Here, on a local model."


@pytest.fixture
def shell(tmp_path, monkeypatch):
    script = tmp_path / "fs.sh"
    script.write_text(STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    sent = tmp_path / "sent.log"
    sent.write_text("")
    monkeypatch.setenv("STUB_SENT", str(sent))
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (tmp_path / "alpha").mkdir()
    work = facets.work_word()   # the work family's project: "work", or what the overlay in force calls it
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/cfg-agent-fleet` | x | w | code | active | n |\n"
        f"| {work} | P1 | — | `~/{work}` | x | w | corporate | active | n |\n"
        "| alpha | P1 | — | `~/alpha` | x | w | code | active | n |\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    allow = tmp_path / "allow.txt"
    allow.write_text(f"{brains.HERE}\n{tmp_path / 'cfg-agent-fleet'}\n{tmp_path / work}\n")
    monkeypatch.setenv("AZURE_AI_ALLOWLIST_FILE", str(allow))
    monkeypatch.setenv("AZURE_AI_API_KEY", "test-key-xyz")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(script), remote_session=str(script))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "busy", "sessionId": {11: "coord", 12: "alpha"}[pid]} if pid in (11, 12) else None   # CFG-1705: the lines are mail
    app.transcript_for = lambda pid: None
    app.spawn = lambda f: f()
    model, az = FakeModel(), []
    app.local = lmstudio.LocalModel(lms=lambda *a: (0, lmstudio.MODEL), lease=None, probe=lambda: True, spawn=lambda f: f(),
                                    sleep=lambda s: None)
    app.local.ensure = lambda: {"state": "ready", "detail": ""}
    app.local.touch = lambda: None
    app.openai = lambda url, name, key=None: model
    app.azure.caller = lambda endpoint, key, body: (az.append(body), {"content": [{"type": "text", "text": "The coder, on Azure."}]})[1]
    docs = tmp_path / "docs"
    docs.mkdir()
    (docs / "plan.md").write_text("the plan")
    app.recent = Recent(lister=lambda: [{"id": "doc:0000aaaa1111", "target": "C:\\Users\\M\\Documents\\plan b.docx", "name": "plan b.docx",
                                         "kind": "document", "app": "Writer", "when": ""}])
    app.tree = Tree([("Quick access", "Docs", str(docs))])
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{httpd.server_address[1]}"
    yield {"base": base, "app": app, "cfg": cfg, "sent": sent, "model": model, "azure": az, "tmp": tmp_path, "docs": docs}
    httpd.shutdown()


def _req(url, data=None, headers=None, method=None):
    req = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def _post(url, body):
    return _req(url, json.dumps(body).encode(), {"Content-Type": "application/json"})


def _upload(base, name, data, ctype="application/octet-stream", extra=None):
    h = {"Content-Type": ctype, **({"X-File-Name": urllib.parse.quote(name)} if name is not None else {}), **(extra or {})}
    return _req(base + "/api/attach", data, h, "POST")


def _sent(s):
    """The lines the sessions got: their outboxes (CFG-1705 — nothing is typed, the stub's `send` log stays empty)."""
    from test_mailbox_server import outbox_texts
    assert s["sent"].read_text() == "", "nothing is typed any more"
    return outbox_texts(s["tmp"])


def test_an_upload_is_saved_under_state_attachments_and_answers_a_ref(shell):
    code, r = _upload(shell["base"], "my report.pdf", b"%PDF-1.4 x")
    assert code == 200 and r["ok"] and r["name"] == "my_report.pdf" and r["size"] == 10 and r["kind"] == "pdf", r
    assert set(r["ref"]) == {"up"} and UP_ID.match(r["ref"]["up"]), r
    path = os.path.join(shell["cfg"].state_dir, "attachments", r["ref"]["up"])
    assert open(path, "rb").read() == b"%PDF-1.4 x"


def test_a_name_with_a_path_in_it_still_lands_inside_state_attachments(shell):
    code, r = _upload(shell["base"], "../../../../etc/cron.d/evil", b"x")
    root = os.path.realpath(os.path.join(shell["cfg"].state_dir, "attachments"))
    assert code == 200 and r["name"] == "evil"
    assert os.path.realpath(os.path.join(root, r["ref"]["up"])).startswith(root + os.sep)


@pytest.mark.parametrize("name, ctype, extra, code", [
    (None, "application/octet-stream", None, 400),                       # no X-File-Name: a plain form cannot send it
    ("a.txt", "text/plain", None, 415),                                  # a cross-site simple request's type
    ("a.txt", "application/octet-stream", {"Origin": "https://evil.example"}, 403),
])
def test_an_upload_a_foreign_page_could_send_is_refused(shell, name, ctype, extra, code):
    got, _ = _upload(shell["base"], name, b"x", ctype, extra)
    assert got == code
    assert not os.path.exists(os.path.join(shell["cfg"].state_dir, "attachments"))


def test_an_upload_over_the_size_cap_is_refused_before_it_is_read(shell, monkeypatch):
    monkeypatch.setattr(attachments, "UPLOAD_MAX", 8)
    code, r = _upload(shell["base"], "big.bin", b"123456789")
    assert code == 413 and "MB" in r["error"]
    assert not os.path.exists(os.path.join(shell["cfg"].state_dir, "attachments"))


def test_a_session_tab_gets_the_paths_in_its_line(shell):
    _, up = _upload(shell["base"], "shot.png", PNG)
    abs_up = os.path.join(os.path.realpath(os.path.join(shell["cfg"].state_dir, "attachments")), up["ref"]["up"])
    shell["app"].tree.roots()
    kid = shell["app"].tree.children(shell["app"].tree.roots()[0]["id"])["files"][0]
    code, r = _post(shell["base"] + "/api/session/alpha/send", {"text": "read these",
                    "files": [up["ref"], {"doc": "doc:0000aaaa1111"}, {"fs": kid["id"]}]})
    want = f"read these [attached: `{abs_up}`, `/mnt/c/Users/M/Documents/plan b.docx`, `{shell['docs'] / 'plan.md'}`]"
    assert code == 200 and r["why"] == "queued" and r["sent"] == want, r
    assert _sent(shell)[-1] == want


def test_attachments_alone_are_a_message(shell):
    _, up = _upload(shell["base"], "a.txt", b"hi")
    code, r = _post(shell["base"] + "/api/session/alpha/send", {"text": "", "files": [up["ref"]]})
    assert code == 200 and r["why"] == "queued" and r["sent"].startswith("[attached: `"), r


@pytest.mark.parametrize("ref", [{"path": "/etc/passwd"}, {"up": "../../etc/passwd"}, {"doc": "doc:ffffffffffff"},
                                 {"fs": "fs:0000000000000000"}, {"basket": "b-1", "item": "i-1"}, "x", {"up": 7}])
def test_a_path_the_page_made_up_is_refused_and_nothing_is_sent(shell, ref):
    code, r = _post(shell["base"] + "/api/session/alpha/send", {"text": "read", "files": [ref]})
    assert code == 400 and r["ok"] is False and "attachment" in r["error"], r
    assert _sent(shell) == []


def test_too_many_attachments_are_refused(shell):
    _, up = _upload(shell["base"], "a.txt", b"hi")
    code, r = _post(shell["base"] + "/api/session/alpha/send", {"text": "x", "files": [up["ref"]] * (attachments.FILES_MAX + 1)})
    assert code == 400 and _sent(shell) == []


def test_the_coordinator_gets_the_paths_and_a_layout_word_with_a_file_is_not_a_layout_command(shell):
    _, up = _upload(shell["base"], "people bigger.txt", b"hi")
    code, r = _post(shell["base"] + "/api/chat", {"text": "people bigger", "files": [up["ref"]]})
    assert code == 200 and r.get("why") == "queued" and "applied" not in r, r
    assert _sent(shell)[-1].startswith("people bigger [attached: `") and r["sent"] == _sent(shell)[-1]


def test_a_local_model_gets_a_text_file_inline_and_hears_that_a_picture_could_not_go(shell):
    _post(shell["base"] + "/api/persona-brain", {"persona": "companion", "brain": "lmstudio"})
    _, t = _upload(shell["base"], "notes.txt", b"remember the milk")
    _, p = _upload(shell["base"], "shot.png", PNG)
    code, r = _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "and?", "files": [t["ref"], p["ref"]]})
    msgs = shell["model"].seen[-1]
    _, v = _req(shell["base"] + "/api/persona-chat/companion")
    assert code == 200 and msgs[-1]["role"] == "user" and isinstance(msgs[-1]["content"], str)
    assert "[file notes.txt]\nremember the milk" in msgs[-1]["content"] and msgs[-1]["content"].endswith("and?")
    assert any(m["role"] == "note" and "shot.png" in m["text"] and "text only" in m["text"] for m in v["messages"])
