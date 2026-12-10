"""The DEV 2026-12-03, after a test instance opened Audacity on the user's desktop: "just make sure in the future i am warned
before sth like this happens". Every aos-shell instance other than the live one (8431) warns the user before it starts,
because a test instance is a real server that can open programs and files on the user's Windows desktop."""
import os
import subprocess

SERVE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "tools", "serve.sh")


def warn(port, tmp_path):
    log = tmp_path / "notified"
    env = dict(os.environ, AOS_NOTIFY=f"cat >> {log}")
    r = subprocess.run(["bash", SERVE, "warn", str(port)], capture_output=True, text=True, env=env, timeout=20)
    return r, (log.read_text() if log.exists() else "")


def test_a_test_instance_warns_before_it_starts(tmp_path):
    r, sent = warn(8437, tmp_path)
    assert r.returncode == 0
    assert "8437" in sent and "open programs" in sent
    assert "8437" in r.stdout and "open programs" in r.stdout


def test_the_live_instance_does_not_warn(tmp_path):
    r, sent = warn(8431, tmp_path)
    assert r.returncode == 0 and sent == "" and r.stdout == ""


# the DEV 2026-12-05: "afos calendar shows: ModuleNotFoundError: No module named 'icalendar'" — a restart from a shell whose PATH put
# miniconda 3.13 first started the live 8431 on an interpreter without the user-site packages (icalendar, faster-whisper,
# gender-guesser live under /usr/bin/python3 = 3.12). The server's interpreter must not depend on the launching shell's PATH.
def interpreter(tmp_path, **env_over):
    fake = tmp_path / "bin"
    fake.mkdir(exist_ok=True)
    (fake / "python3").write_text("#!/bin/sh\necho fake\n")
    (fake / "python3").chmod(0o755)
    env = dict(os.environ, PATH=f"{fake}:{os.environ['PATH']}")
    env.pop("AOS_PYTHON", None)
    env.update(env_over)
    r = subprocess.run(["bash", SERVE, "python"], capture_output=True, text=True, env=env, timeout=20)
    return r


def test_the_server_python_ignores_a_python3_first_on_path(tmp_path):
    r = interpreter(tmp_path)
    assert r.returncode == 0, r.stderr
    print("serve.sh python →", r.stdout.strip())
    assert r.stdout.strip() == "/usr/bin/python3"


def test_aos_python_overrides_the_interpreter(tmp_path):
    r = interpreter(tmp_path, AOS_PYTHON="/opt/other/python3")
    assert r.returncode == 0 and r.stdout.strip() == "/opt/other/python3"
