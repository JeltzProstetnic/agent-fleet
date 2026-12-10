from aos import board

BACKLOG = """# Backlog
## Open
- [ ] [P1] `CFG-1` (P1, the DEV 2026-12-03) **Fix the thing**: details here
- [ ] [P3] `CFG-2` **Someday maybe**: later
- [>] [P1] `CFG-3` (+notes) **Building it now**: x
- [?] [P2] `CFG-4` **Shipped, waiting for proof**: y
- [x] [P1] `CFG-5` (DONE 2026-12-01) **Finished work**: z
- [ ] `CFG-6` plain title without bold
- not a task line
  - [ ] [P1] `CFG-7` **an indented sub-item counts too**
"""


def test_backlog_lines_become_board_cards():
    cards = board.parse_backlog(BACKLOG)
    assert [(c["id"], c["state"], c["prio"]) for c in cards] == [
        ("CFG-1", "selected", "P1"), ("CFG-2", "backlog", "P3"), ("CFG-3", "progress", "P1"), ("CFG-4", "review", "P2"),
        ("CFG-5", "done", "P1"), ("CFG-6", "backlog", ""), ("CFG-7", "selected", "P1")]
    assert cards[0]["title"] == "Fix the thing" and cards[5]["title"] == "plain title without bold"


def test_board_reads_every_project_but_never_a_confidential_ones_items(tmp_path):
    (tmp_path / "a").mkdir()
    (tmp_path / "a" / "backlog.md").write_text(BACKLOG)
    (tmp_path / "secret").mkdir()
    (tmp_path / "secret" / "backlog.md").write_text("- [ ] [P1] `SEC-1` **Do not show me**\n")
    projects = [{"name": "a", "path": str(tmp_path / "a")}, {"name": "secret", "path": str(tmp_path / "secret")},
                {"name": "gone", "path": str(tmp_path / "missing")}]
    b = board.read_board(projects, confidential={"secret"})
    assert {c["project"] for c in b["cards"]} == {"a"} and b["projects"] == ["a"]
    assert b["confidential"] == ["secret"]
    assert len(board.read_board(projects, confidential=set(), project="a")["cards"]) == 7


def test_done_cards_are_capped_per_project(tmp_path):
    (tmp_path / "p").mkdir()
    (tmp_path / "p" / "backlog.md").write_text("".join(f"- [x] [P2] `P-{i}` **done {i}**\n" for i in range(40)))
    cards = board.read_board([{"name": "p", "path": str(tmp_path / "p")}], confidential=set())["cards"]
    assert len(cards) == board.DONE_CAP
