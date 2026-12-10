"""A persona's own chats on any brain (UN-117, CFG-1267).

The DEV ~02:4x: "i just see that <the companion> and <the designer> are "on the agent fleet". that should not prevent an
additional <companion>-only chat." — Chat directly always opens the persona's own tab, whatever brain she is on. Q-PERSONA-OWNCHAT "Lightweight
persona chat": behind it runs the fleet's Claude with the persona's character and her own chat history (her mini project,
UN-108), no tools; when work is ordered she suggests starting that project's session. A persona can hold one or several
persona chats. UN-108: "persona sessions go to the persona session history" — nothing is typed from one session into
another. Fakes only: the headless Claude Code is a recorded runner; no model, no Azure, no LM Studio, no live session."""
import json

import pytest

import server
from aos import brains, personachat
from test_attachments import PNG, _upload
from test_persona_brains import LOCAL_REPLY, _json, _post, _state, shell  # noqa: F401  (the fixture: a real server on a fake fleet)

RESULT = '{"type":"result","subtype":"success","is_error":false,"result":%s}'
HERE_REPLY = "Here, on Claude."


class FakeClaude:
    """The headless `claude -p` the shell runs: what it was given, and the stream-json it answers with."""

    def __init__(self, *replies):
        self.replies, self.calls = list(replies) or [HERE_REPLY], []

    def __call__(self, argv, stdin, env, cwd, timeout):
        self.calls.append({"argv": argv, "stdin": stdin, "env": env, "cwd": cwd, "timeout": timeout})
        reply = self.replies.pop(0) if len(self.replies) > 1 else self.replies[0]
        if isinstance(reply, tuple):
            return reply
        lines = ['{"type":"system","subtype":"init","tools":[]}',
                 '{"type":"assistant","message":{"content":[{"type":"text","text":"x"}]}}', RESULT % json.dumps(reply)]
        return 0, "\n".join(lines) + "\n", ""

    def message(self, i=-1):
        """The one user message on stdin: its content as text (the blocks' text joined)."""
        lines = [line for line in self.calls[i]["stdin"].splitlines() if line.strip()]
        assert len(lines) == 1, lines
        msg = json.loads(lines[0])
        assert msg["type"] == "user" and msg["message"]["role"] == "user", msg
        c = msg["message"]["content"]
        return c if isinstance(c, str) else "\n".join(b.get("text", "") for b in c if b.get("type") == "text")

    def arg(self, flag, i=-1):
        argv = self.calls[i]["argv"]
        return argv[argv.index(flag) + 1]


@pytest.fixture
def claude(shell):  # noqa: F811
    fake = FakeClaude()
    shell["app"].claude = brains.ClaudeBrain(str(shell["tmp"] / "state" / "claude-config"), str(shell["tmp"]), runner=fake)
    return fake


# ---- the headless Claude itself (aos/brains.py) ----
def test_the_lightweight_brain_is_headless_claude_code_with_no_tools_and_a_clean_config(tmp_path):
    fake = FakeClaude("Hi.")
    b = brains.ClaudeBrain(str(tmp_path / "cfg"), str(tmp_path / "home"), runner=fake)
    reply = b.chat("You are the Companion.", "how are you")
    call = fake.calls[0]
    argv, env = call["argv"], call["env"]
    print("argv:", argv[1:], "| cwd:", call["cwd"], "| env keys:", sorted(env))
    assert reply == "Hi."
    assert argv[0].endswith("claude.exe") and "-p" in argv
    assert fake.arg("--tools") == "" and "--strict-mcp-config" in argv and "--no-session-persistence" in argv
    assert fake.arg("--system-prompt") == "You are the Companion."
    assert fake.arg("--input-format") == "stream-json" and fake.arg("--output-format") == "stream-json" and "--verbose" in argv
    assert fake.arg("--model") == brains.CLAUDE_MODEL and fake.arg("--effort") == brains.CLAUDE_EFFORT
    # its own config dir (no fleet hooks, CLAUDE.md, MCP servers); the fleet's login borrowed from the mclaude mirror
    assert env["CLAUDE_CONFIG_DIR"] == str(tmp_path / "cfg")
    assert env["CLAUDE_SECURESTORAGE_CONFIG_DIR"] == str(tmp_path / "home" / ".cc-mirror" / "mclaude" / "config")
    assert not call["cwd"].startswith(str(tmp_path / "home")), "started inside HOME: Claude Code would load the fleet's CLAUDE.md"
    assert fake.message() == "how are you" and call["timeout"] == brains.ClaudeBrain.TIMEOUT


def test_pictures_go_as_image_blocks_in_the_one_user_message(tmp_path):
    fake = FakeClaude("A cat.")
    img = {"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": "AAAA"}}
    brains.ClaudeBrain(str(tmp_path / "cfg"), str(tmp_path), runner=fake).chat("s", [{"type": "text", "text": "what is it"}, img])
    content = json.loads(fake.calls[0]["stdin"])["message"]["content"]
    assert content == [{"type": "text", "text": "what is it"}, img], content


@pytest.mark.parametrize("answer, why", [
    ((0, RESULT.replace("false", "true") % json.dumps("Credit balance is too low") + "\n", ""), "Credit balance is too low"),
    ((1, "", "Error: not logged in\n"), "not logged in"),
    ((0, '{"type":"system"}\n', ""), "no answer"),
    ((127, "", ""), "not installed"),
])
def test_a_failed_claude_is_a_brain_error_with_the_reason(tmp_path, answer, why):
    b = brains.ClaudeBrain(str(tmp_path / "cfg"), str(tmp_path), runner=FakeClaude(answer))
    with pytest.raises(brains.BrainError) as e:
        b.chat("s", "hi")
    assert why in str(e.value), str(e.value)


def test_a_claude_that_runs_too_long_is_a_brain_error(tmp_path):
    def slow(argv, stdin, env, cwd, timeout):
        raise TimeoutError
    with pytest.raises(brains.BrainError) as e:
        brains.ClaudeBrain(str(tmp_path / "cfg"), str(tmp_path), runner=slow).chat("s", "hi")
    assert "did not answer within" in str(e.value)


def test_a_switched_off_brain_never_runs_claude(tmp_path):
    fake = FakeClaude()
    with pytest.raises(brains.BrainError) as e:
        brains.ClaudeBrain(str(tmp_path / "cfg"), str(tmp_path), runner=fake, enabled=False).chat("s", "hi")
    assert fake.calls == [] and "8431" in str(e.value), str(e.value)


def test_a_test_copy_or_a_test_switches_the_lightweight_brain_off(tmp_path):
    cfg = server.Config(fleet_root=str(tmp_path), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0)
    assert server.App(cfg).claude.enabled is False   # no platform: tests, never a real claude


def test_the_chat_so_far_and_the_new_line_become_one_message():
    one = brains.transcript_prompt([{"role": "user", "content": "hi"}], "Companion")
    many = brains.transcript_prompt([{"role": "user", "content": "draft a toast"}, {"role": "assistant", "content": "To us."},
                                     {"role": "user", "content": "shorter"}], "Companion")
    print(many)
    assert one == "hi"
    assert many.index("User: draft a toast") < many.index("Companion: To us.") < many.index("shorter") and many.endswith("shorter")


@pytest.mark.parametrize("text, want", [
    ("That is work for the life session.\nSTART SESSION: life", ("That is work for the life session.", "life")),
    ("Start it.\n\n**START SESSION:** `Life`.\n", ("Start it.", "life")),
    ("Let us talk about it.", ("Let us talk about it.", None)),
    ("Hm.\nSTART SESSION: nowhere", ("Hm.", None)),
    ("START SESSION: life\nand more words after it", ("START SESSION: life\nand more words after it", None)),
])
def test_the_session_suggestion_is_read_off_the_last_line(text, want):
    assert brains.split_suggestion(text, ["cfg-agent-fleet", "life", "alpha"]) == want


def test_the_persona_prompt_says_to_suggest_a_session_for_work_and_lists_the_projects():
    p = {"name": "Companion", "role": "Companion", "line": "Hi."}
    s = brains.system_prompt(p, "warm", ["life", "alpha"])
    bare = brains.system_prompt(p, "warm")
    assert "START SESSION:" in s and "life, alpha" in s and "no fleet tools" in s, s
    assert "START SESSION:" in bare and "life" not in bare


# ---- chat ids: the first chat is the persona's key, the others <key>~<n> ----
@pytest.mark.parametrize("cid, want", [("companion", ("companion", 1)), ("coordinator-local", ("coordinator-local", 1)),
                                        ("companion~2", ("companion", 2)), ("companion~9", ("companion", 9)),
                                        ("companion~1", (None, None)), ("companion~10", (None, None)), ("companion~x", (None, None)),
                                        ("Companion", (None, None)), ("../x", (None, None)), ("", (None, None))])
def test_a_chat_id_is_a_persona_and_a_number(cid, want):
    assert personachat.split(cid) == want


# ---- the shell: Chat directly on a persona on the fleet ----
def test_a_persona_on_the_fleet_talks_in_her_own_tab_to_claude_without_tools(shell, claude):  # noqa: F811
    code, r = _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "how are you"})
    code2, v = _json(shell["base"] + "/api/persona-chat/companion")
    system = claude.arg("--system-prompt")
    print("send:", code, r, "| view:", {k: v[k] for k in ("light", "own_brain", "brain", "n")}, "| typed into the fleet:",
          repr(shell["sent"].read_text()))
    assert code == 200 and r["pending"] is True, r
    assert code2 == 200 and v["light"] is True and v["own_brain"] is False and v["brain"]["label"] == brains.LIGHT_LABEL, v
    assert [(m["role"], m["text"]) for m in v["messages"]] == [("user", "how are you"), ("assistant", HERE_REPLY)], v["messages"]
    assert claude.arg("--tools") == "" and "You are Companion" in system and "no fleet tools" in system
    assert claude.message() == "how are you"
    assert shell["sent"].read_text() == "", "a line was typed into the Coordinator session"


def test_her_chat_is_her_own_history_and_the_next_line_brings_it_along(shell, claude):  # noqa: F811
    claude.replies = ["To the long table.", "To us."]
    _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "draft a toast"})
    _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "shorter"})
    saved = json.loads((shell["tmp"] / "state" / "persona-chats" / "companion.json").read_text())
    second = claude.message()
    print("second message:", second)
    assert [(e["role"], e["text"]) for e in saved] == [("user", "draft a toast"), ("assistant", "To the long table."),
                                                       ("user", "shorter"), ("assistant", "To us.")]
    assert "draft a toast" in second and "To the long table." in second and second.endswith("shorter")


def test_her_claude_gets_text_files_inline_and_pictures_as_image_blocks(shell, claude):  # noqa: F811
    _, t = _upload(shell["base"], "notes.txt", b"remember the milk")
    _, p = _upload(shell["base"], "shot.png", PNG)
    code, r = _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "and?", "files": [t["ref"], p["ref"]]})
    content = json.loads(claude.calls[-1]["stdin"])["message"]["content"]
    assert code == 200 and isinstance(content, list), content
    assert content[0]["type"] == "text" and "[file notes.txt]\nremember the milk" in content[0]["text"] and content[0]["text"].endswith("and?")
    assert content[1]["type"] == "image" and content[1]["source"]["media_type"] == "image/png"


def test_when_work_is_ordered_she_suggests_starting_the_projects_session(shell, claude):  # noqa: F811
    claude.replies = ["That is a job for the life session, not for our chat.\nSTART SESSION: life"]
    _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "file my tax papers"})
    v = _json(shell["base"] + "/api/persona-chat/companion")[1]
    last, system = v["messages"][-1], claude.arg("--system-prompt")
    assert (last["role"], last["text"], last.get("suggest")) == ("assistant", "That is a job for the life session, not for our chat.", "life"), last
    assert "START SESSION:" in system and "cfg-agent-fleet" in system and "life" in system
    assert shell["sent"].read_text() == "", "the suggestion started or typed into a session by itself"


def test_a_persona_holds_several_chats_each_with_its_own_history(shell, claude):  # noqa: F811
    _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "first chat"})
    code, r = _post(shell["base"] + "/api/persona-chat/companion/new", {})
    again = _post(shell["base"] + "/api/persona-chat/companion/new", {})[1]   # the new one is still empty: the same one
    _post(shell["base"] + "/api/persona-chat/companion~2/send", {"text": "second chat"})
    third = _post(shell["base"] + "/api/persona-chat/companion/new", {})[1]
    one, two = _json(shell["base"] + "/api/persona-chat/companion")[1], _json(shell["base"] + "/api/persona-chat/companion~2")[1]
    listed = _state(shell)["brains"]["chats"]["companion"]
    print("new:", r, again, third, "| listed:", listed)
    assert code == 200 and (r["chat"], again["chat"], third["chat"]) == ("companion~2", "companion~2", "companion~3"), (r, again, third)
    assert [m["text"] for m in one["messages"] if m["role"] == "user"] == ["first chat"] and one["n"] == 1
    assert [m["text"] for m in two["messages"] if m["role"] == "user"] == ["second chat"] and two["n"] == 2
    assert "first chat" not in claude.message(), "chat 2's Claude got chat 1's history"
    assert [(c["id"], c["n"], c["lines"]) for c in listed] == [("companion", 1, 2), ("companion~2", 2, 2), ("companion~3", 3, 0)], listed
    assert listed[1]["title"] == "second chat"


def test_a_persona_holds_at_most_nine_chats(shell, claude):  # noqa: F811
    for n in range(2, personachat.MAX_CHATS + 1):
        assert _post(shell["base"] + "/api/persona-chat/companion/new", {})[1]["chat"] == f"companion~{n}"
        _post(shell["base"] + f"/api/persona-chat/companion~{n}/send", {"text": f"chat {n}"})
    code, r = _post(shell["base"] + "/api/persona-chat/companion/new", {})
    assert code == 409 and str(personachat.MAX_CHATS) in r["error"], (code, r)


@pytest.mark.parametrize("cid", ["companion~1", "companion~10", "companion~x", "nobody~2", "nobody"])
def test_a_chat_that_cannot_be_is_not_found(shell, claude, cid):  # noqa: F811
    assert _json(shell["base"] + "/api/persona-chat/" + cid)[0] == 404
    assert _post(shell["base"] + f"/api/persona-chat/{cid}/send", {"text": "x"})[0] == 404
    assert claude.calls == []


def test_without_its_runner_a_test_shell_answers_with_a_note_and_runs_nothing(shell):  # noqa: F811
    code, r = _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "hello"})
    v = _json(shell["base"] + "/api/persona-chat/companion")[1]
    assert code == 200 and v["pending"] is False, v
    assert v["messages"][-1]["role"] == "note" and "did not answer" in v["messages"][-1]["text"] and "8431" in v["messages"][-1]["text"]


def test_her_tab_shows_her_working_on_the_badge_while_claude_answers(shell, claude):  # noqa: F811
    later = []
    shell["app"].spawn = later.append
    _post(shell["base"] + "/api/persona", {"id": "persona:companion"})
    _post(shell["base"] + "/api/persona-chat/companion/new", {})
    _post(shell["base"] + "/api/persona-chat/companion~2/send", {"text": "hi"})
    busy = _json(shell["base"] + "/api/persona")[1]
    for f in later:
        f()
    idle = _json(shell["base"] + "/api/persona")[1]
    assert busy == {"active": "persona:companion", "working": True} and idle == {"active": "persona:companion", "working": False}, (busy, idle)


# ---- brain switches with her own chat ----
def test_a_switch_from_the_fleet_after_her_own_chat_keeps_her_chat_and_seeds_nothing(shell, claude):  # noqa: F811
    _post(shell["base"] + "/api/persona-chat/companion/send", {"text": "our own words"})
    code, r = _post(shell["base"] + "/api/persona-brain", {"persona": "companion", "brain": "lmstudio"})
    v = _json(shell["base"] + "/api/persona-chat/companion")[1]
    talk = [m["text"] for m in v["messages"] if m["role"] != "note"]
    assert code == 200 and r["tab"] == "persona:companion", r
    assert talk == ["our own words", HERE_REPLY], talk   # the Coordinator's transcript is not mixed into her chat
    assert v["light"] is False and v["own_brain"] is True and v["brain"]["id"] == "lmstudio"


def test_every_chat_of_a_persona_runs_on_her_brain(shell, claude):  # noqa: F811
    _post(shell["base"] + "/api/persona-brain", {"persona": "companion", "brain": "lmstudio"})
    _post(shell["base"] + "/api/persona-chat/companion/new", {})
    _post(shell["base"] + "/api/persona-chat/companion~2/send", {"text": "on gemma"})
    v = _json(shell["base"] + "/api/persona-chat/companion~2")[1]
    assert claude.calls == [] and shell["model"].seen and shell["model"].seen[-1][-1]["content"] == "on gemma"
    assert v["messages"][-1]["text"] == LOCAL_REPLY and v["brain"]["id"] == "lmstudio", v
