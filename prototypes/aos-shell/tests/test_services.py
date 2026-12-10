from aos import services

MACHINE = """# Machine: WSL
## Local Service Ports

Long-lived local servers on this box.

| Port | Project | Service |
|------|---------|---------|
| 8090 | alpha | server |
| 8420 | beta | beta-gallery |
| 8888 | searxng | SearXNG (`~/searxng/start.sh`) |
| 8431 | cfg-agent-fleet | aos-shell — agentic OS UI prototype (CFG-1194), loopback only |
| junk | x | y |

## Next section
| 9999 | not | this |
"""


def test_the_machine_files_port_table_lists_the_fleet_apps_but_not_the_shell_itself():
    assert services.parse_ports(MACHINE) == [(8090, "alpha", "server"), (8420, "beta", "beta-gallery"), (8888, "searxng", "SearXNG")]
    assert services.parse_ports("") == []


def test_the_machine_file_is_the_one_claude_local_md_points_at(tmp_path):
    (tmp_path / ".claude" / "machines").mkdir(parents=True)
    (tmp_path / ".claude" / "machines" / "wsl.md").write_text(MACHINE)
    (tmp_path / "CLAUDE.local.md").write_text("@~/.claude/machines/wsl.md\n")
    assert services.machine_file(str(tmp_path)).endswith("machines/wsl.md")
    assert services.machine_file(str(tmp_path / "nowhere")) is None


def test_fleet_apps_are_probed_and_get_their_project_and_url():
    up = {8090}
    probe = lambda hosts, timeout: [{"name": n, "host": h, "port": p, "up": p in up, "ms": 1 if p in up else None} for n, h, p in hosts]  # noqa: E731
    apps = services.fleet_apps(MACHINE, probe=probe)
    assert apps == [{"id": "svc:8090", "name": "server", "project": "alpha", "port": 8090, "url": "http://127.0.0.1:8090/", "up": True},
                    {"id": "svc:8420", "name": "beta-gallery", "project": "beta", "port": 8420, "url": "http://127.0.0.1:8420/", "up": False},
                    {"id": "svc:8888", "name": "SearXNG", "project": "searxng", "port": 8888, "url": "http://127.0.0.1:8888/", "up": False}]
