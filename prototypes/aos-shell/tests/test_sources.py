import subprocess
import time

from aos import sources

REGISTRY = """# Project Registry

## Machines

| Machine ID | Platform | Home |
|-----------|----------|------|
| `wsl-user` | WSL2 | `/home/user/` |

## Projects

| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|--------------|----------|------|-------|-------|
| alpha | P1 | — | `~/alpha` | `x/alpha` | wsl | research + writing + code | authoring | **Book** and papers |
| side-fleet | P2 | cfg-agent-fleet | `~/side-fleet` (build/canonical) | x | wsl | config | parked | parked \\| piped |
| safety | P2 | work | `~/work/safety` | x | wsl | code | active | demo |
| oldthing | P5 | — | `~/oldthing` | x | wsl | code | dormant | ~~gone~~ kept |
"""


def test_load_projects_reads_only_the_projects_table():
    projects = sources.load_projects(REGISTRY, home="/h")
    names = [p["name"] for p in projects]
    assert names == ["alpha", "side-fleet", "safety", "oldthing"]


def test_load_projects_fields_are_clean():
    p = {x["name"]: x for x in sources.load_projects(REGISTRY, home="/h")}
    assert p["alpha"]["priority"] == 1
    assert p["alpha"]["path"] == "/h/alpha"
    assert p["alpha"]["parent"] is None
    assert p["alpha"]["notes"] == "Book and papers"
    assert p["side-fleet"]["path"] == "/h/side-fleet"
    assert p["side-fleet"]["parent"] == "cfg-agent-fleet"
    assert p["side-fleet"]["notes"] == "parked | piped"
    assert p["oldthing"]["notes"] == "kept"
    assert p["safety"]["id"] == "project:safety"


CONTACTS = """# People & Organizations Catalog

## Researchers

| # | Name | Affiliation | Research Area | Cluster | Twitter | Email Known | Relationship | Notes |
|---|------|------------|---------------|---------|---------|-------------|-------------|-------|
| 1 | Ada Lovelace | Analytical | Engines | X | — | Yes | Active | **Comms:** [tag: non-trusted] English |
| 2 | Alan Turing | Bletchley | Machines | X | — | Yes | Not yet | — |

## Media & Podcasts

| # | Target | Type | Contact Method | Relationship | Notes |
|---|--------|------|---------------|-------------|-------|
| 1 | Some Podcast | Podcast | DM | Not yet | — |

## Organizations

| # | Name | Type | Relevance | Website |
|---|------|------|-----------|---------|
| 1 | AMCS | Conference | x | y |

## Colleagues

| # | Name | Role | Department | Relationship | Notes |
|---|------|------|-----------|-------------|-------|
| 1 | Grace Hopper | CTO | R&D | Direct manager | Reports to |

## Personal

| # | Name | Relation | Relationship | Notes |
|---|------|----------|--------------|-------|
| P2 | Ann Example | Friend since school | Active | ~~old note~~ |
"""


def test_load_people_keeps_people_sections_only():
    people = sources.load_people(CONTACTS)
    assert [p["name"] for p in people] == ["Ada Lovelace", "Alan Turing", "Grace Hopper", "Ann Example"]
    groups = {p["name"]: p["group"] for p in people}
    assert groups["Grace Hopper"] == "Colleagues"
    assert groups["Ann Example"] == "Personal"
    # a section the core does not know is no people section (an installation's overlay may name its own)
    other = sources.load_people(CONTACTS.replace("## Colleagues", "## Work Friends"))
    assert [p["name"] for p in other] == ["Ada Lovelace", "Alan Turing", "Ann Example"]


def test_load_people_role_relationship_and_trust_flag():
    p = {x["name"]: x for x in sources.load_people(CONTACTS)}
    assert p["Ada Lovelace"]["non_trusted"] is True
    assert p["Alan Turing"]["non_trusted"] is False
    assert p["Grace Hopper"]["role"] == "CTO"
    assert p["Ann Example"]["role"] == "Friend since school"
    assert p["Alan Turing"]["role"] == "Bletchley"
    assert p["Grace Hopper"]["relationship"] == "Direct manager"
    assert p["Ada Lovelace"]["id"] == "person:ada-lovelace"


CATALOG = """# Professional Documents

| ID | Name | Date | Type | Storage | Backup | Tags | Notes |
|----|------|------|------|---------|--------|------|-------|
| PRO-001 | CV Full | 2020-03 | pdf | win:/Documents/CV/cv.pdf | nas:x | CV, professional | n |
| PRO-002 | Scrum cert | 2011 | pdf | ext8tb:/unsorted/Zeugnisse/a.pdf | nas:y | certification, professional | |
| PRO-003 | Lost thing | 2018 | scan | LOCATION_UNKNOWN |  | certification | |
"""


def test_presentation_explicit_words_first_then_first_name():  # the DEV 2026-12-03 Q-AOS-NAMES: first names count
    txt = ("## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n"
           "| P1 | Sonja Beispiel | the user's sister (life relationships.md) | Active | |\n"
           "| P2 | Bernhard Beispiel | the user's best friend | Active | |\n"
           "| P3 | Kim Doe | Colleague | Active | **Comms:** she prefers mail |\n"
           "| P4 | Alex Roe | Neighbour | Active | his kids |\n"
           "| P5 | Andrea Hoffmann | Schwester von X | Active | |\n")
    p = {x["name"]: x["presentation"] for x in sources.load_people(txt)}
    assert p == {"Sonja Beispiel": "feminine", "Bernhard Beispiel": "masculine", "Kim Doe": "feminine",
                 "Alex Roe": "masculine", "Andrea Hoffmann": "feminine"}


def test_first_name_is_the_weakest_signal(monkeypatch):
    import pytest
    pytest.importorskip("gender_guesser")
    assert sources.name_presentation("Bernhard Beispiel") == "masculine"
    assert sources.name_presentation("Dr. Fabian Muster") == "masculine"
    assert sources.name_presentation("Magdalena Muster") == "feminine"
    assert sources.name_presentation("Naotsugu Example") is None
    txt = ("## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n"
           "| P1 | Bernhard Beispiel | the user's best friend | Active | |\n"
           "| P2 | Andrea Roe | the user's brother | Active | |\n")
    p = {x["name"]: (x["presentation"], x["presentation_from"]) for x in sources.load_people(txt)}
    assert p == {"Bernhard Beispiel": ("masculine", "first name"), "Andrea Roe": ("masculine", "contact notes")}


def test_load_topics_aggregates_tags_and_folders():
    t = sources.load_topics({"professional.md": CATALOG})
    assert len(t["documents"]) == 3
    topics = {x["label"]: x for x in t["topics"]}
    assert topics["certification"]["count"] == 2
    assert topics["professional"]["count"] == 2
    assert topics["cv"]["count"] == 1
    assert topics["certification"]["categories"] == ["Professional"]
    assert t["topics"][0]["count"] >= t["topics"][-1]["count"]
    folders = {f["folder"]: f["count"] for f in t["folders"]}
    assert folders["win:/Documents/CV"] == 1
    assert folders["(location unknown)"] == 1


def test_load_topics_categories_with_top_labels():
    cats = sources.load_topics({"professional.md": CATALOG})["categories"]
    assert cats == [{"name": "Professional", "count": 3, "labels": ["certification", "professional", "cv"]}]


def test_confidential_projects_by_parent_and_root():
    projects = sources.load_projects(REGISTRY, home="/h")
    conf = "# c\nconfidential_parent=work\nconfidential_root=~/oldthing\n"
    assert sources.confidential_projects(conf, projects, home="/h") == {"safety", "oldthing"}
    assert sources.confidential_projects("", projects, home="/h") == set()


def test_parse_pending_header_work_block_and_due():
    text = ("<!-- Action: act -->\n<!-- Work: stage=scheduled; status=open; next=Mon 2026-12-21 renew the PAT; "
            "approved=2026-10-27 the DEV -->\n<!-- Tracked-by: CFG-859 -->\n# Title here\n")
    h = sources.parse_pending_header(text, "pending-token-renewal-2026-12-21.md")
    assert h["action"] == "act"
    assert h["work"]["next"] == "Mon 2026-12-21 renew the PAT"
    assert h["work"]["status"] == "open"
    assert h["due"] == "2026-12-21"
    assert h["title"] == "Title here"


def test_meaningful_commit_subject():
    assert not sources.meaningful("Auto-sync: session rotation 2026-12-02 22:43")
    assert not sources.meaningful("auto-sync: deploy")
    assert not sources.meaningful("cls 2026-12-03 ~02:xx (caretaker self-restart)")
    assert not sources.meaningful("checkpoint 71 %")
    assert sources.meaningful("CFG-1190 built on branch")


def test_parse_pending_header_due_line_wins_and_bare_file():
    h = sources.parse_pending_header("<!-- Due: 2027-01-05 -->\n# T\n", "pending-x.md")
    assert h["due"] == "2027-01-05"
    assert h["due_from"] == "line"
    assert sources.parse_pending_header("# T\n", "pending-x-2026-12-21.md")["due_from"] == "name"
    assert h["action"] == "triage"
    assert h["work"] == {}


def test_git_activity_reads_commit_times(tmp_path):
    repo = tmp_path / "r"
    repo.mkdir()
    env = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t",
           "GIT_COMMITTER_EMAIL": "t@t", "PATH": "/usr/bin:/bin", "HOME": str(tmp_path)}
    subprocess.run(["git", "init", "-q", str(repo)], check=True, env=env)
    for i in range(3):
        (repo / f"f{i}").write_text(str(i))
        subprocess.run(["git", "-C", str(repo), "add", "."], check=True, env=env)
        subprocess.run(["git", "-C", str(repo), "commit", "-q", "-m", f"commit {i}"], check=True, env=env)
    events = sources.git_activity(str(repo), since_days=30)
    assert len(events) == 3
    assert all(abs(ts - time.time()) < 600 for ts, _ in events)
    assert {s for _, s in events} == {"commit 0", "commit 1", "commit 2"}


def test_git_activity_missing_path_is_empty(tmp_path):
    assert sources.git_activity(str(tmp_path / "nope"), since_days=30) == []


def test_load_youtube(tmp_path):
    f = tmp_path / "yt.json"
    f.write_text('{"tabs": [{"url": "https://y/1", "title": "A talk", "saved_at": "2026-03-06T15:59:30Z"}]}')
    tabs = sources.load_youtube(str(f))
    assert tabs == [{"url": "https://y/1", "title": "A talk", "saved_at": "2026-03-06T15:59:30Z"}]
    assert sources.load_youtube(str(tmp_path / "none.json")) == []
