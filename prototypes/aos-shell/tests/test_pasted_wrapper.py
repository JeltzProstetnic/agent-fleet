"""CFG-1711 page side (the owner 2026-12-23 16:43, relayed by a session: "the long message sarting with "once everyrhing we talked about..." is STILL
hanging in the afos queue labeled as "queued (session busy)""): Claude Code 2.1.348 records a long bracketed paste wrapped —
'\\n\\n<pasted_content id="X">\\n<his line>\\n</pasted_content id="X">\\n'. AFOS read that wrapped text as his line, so the chat and
the console showed the tags, and the page's queue (sendq.js confirm: the transcript's user lines compared with the sent text)
never found the line it had sent. His line alone in one such wrapper is his line."""
import json

from aos import transcript

LINE = "once everything we talked about is built, the long-term plan is this [AFOS view: desktop Mixed]"
WRAPPED = f'\n\n<pasted_content id="45ed">\n{LINE}\n</pasted_content id="45ed">\n'


def _w(path, rows):
    path.write_text("\n".join(json.dumps(r) for r in rows) + "\n")


def _rows(content):
    return [{"type": "user", "timestamp": "2026-12-23T15:27:00Z", "message": {"role": "user", "content": content}},
            {"type": "assistant", "timestamp": "2026-12-23T15:27:05Z", "message": {"role": "assistant", "content": [{"type": "text", "text": "On it."}]}}]


def test_the_chat_shows_his_line_without_the_wrapper(tmp_path):
    f = tmp_path / "t.jsonl"
    _w(f, _rows(WRAPPED))
    assert [(m["role"], m["text"]) for m in transcript.conversation(str(f))] == [("user", LINE), ("assistant", "On it.")]


def test_the_chat_unwraps_a_text_block_too(tmp_path):
    f = tmp_path / "t.jsonl"
    _w(f, _rows([{"type": "text", "text": WRAPPED}]))
    assert transcript.conversation(str(f))[0]["text"] == LINE


def test_the_console_shows_his_line_without_the_wrapper(tmp_path):
    f = tmp_path / "t.jsonl"
    _w(f, _rows(WRAPPED))
    users = [e["text"] for e in transcript.console_view(str(f), limit=100) if e["kind"] == "user"]
    assert users == [LINE], users


def test_other_text_around_the_wrapper_is_kept(tmp_path):
    f = tmp_path / "t.jsonl"
    _w(f, _rows("see this:\n" + WRAPPED))
    assert "<pasted_content" in transcript.conversation(str(f))[0]["text"]   # not his line alone: shown as recorded
