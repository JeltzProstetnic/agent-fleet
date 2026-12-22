"""The Z8 browser's image and its install script (CFG-1302 S3, design §2.2, §5 S3 "a lint of the image: no --no-sandbox, no
--bwsi, blocklist not *"). No container runs here: the files are linted, and tools/afos-browser.sh runs against stub podman,
systemctl and openssl in a temporary HOME — the files it writes, their modes and the podman run line are checked."""
import base64
import configparser
import hashlib
import json
import os
import re
import stat
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
BR = os.path.join(ROOT, "browser")
SCRIPT = os.path.join(ROOT, "tools", "afos-browser.sh")


def _read(name):
    with open(os.path.join(BR, name), encoding="utf-8") as fh:
        return fh.read()


def _chromium_command():
    cp = configparser.RawConfigParser()
    cp.read_string(_read("supervisord.chromium.conf"))
    return cp.get("program:chromium", "command").split()


def test_the_base_image_is_neko_chromium_pinned_by_digest():
    text = _read("Containerfile")
    base = re.search(r"^ARG NEKO_BASE=(\S+)$", text, re.M)
    assert base, "the base is one ARG"
    assert re.fullmatch(r"ghcr\.io/m1k1o/neko/chromium:[\w.]+@sha256:[0-9a-f]{64}", base.group(1)), base.group(1)
    assert re.search(r"^FROM \$\{NEKO_BASE\}$", text, re.M)
    froms = re.findall(r"^FROM .*$", text, re.M)
    assert froms == ["FROM ${NEKO_BASE}"], froms


def test_chromium_runs_sandboxed_without_bwsi_and_loads_afos_hands():
    cmd = _chromium_command()
    assert cmd[:2] == ["/usr/bin/chromium-unlock", "/usr/bin/chromium"], cmd[:2]
    for bad in ("--no-sandbox", "--bwsi", "--disable-setuid-sandbox", "--remote-debugging-port", "--remote-debugging-pipe",
                "--disable-web-security", "--headless"):
        assert not any(a == bad or a.startswith(bad + "=") for a in cmd), bad
    assert "--load-extension=/opt/afos-hands" in cmd
    assert "--user-data-dir=/home/neko/.config/chromium" in cmd
    whole = _read("supervisord.chromium.conf")
    assert not re.search(r"^\s*--(no-sandbox|bwsi)\b", whole, re.M), "neither flag on any command line"


def test_the_unlock_wrapper_ships_clears_stale_profile_locks_and_execs(tmp_path):
    # live Z8 2026-12-22: the conf named /usr/bin/chromium-unlock but nothing built it → "can't find command", chromium FATAL.
    # The profile is a bind mount that outlives the container, so a killed Chromium leaves Singleton* behind (bound to the
    # dead container's hostname) and the next start refuses the profile; the wrapper drops exactly those three, then execs.
    cf = _read("Containerfile")
    assert re.search(r"^COPY chromium-unlock /usr/bin/chromium-unlock$", cf, re.M), cf
    assert "chmod 755 /usr/bin/chromium-unlock" in cf
    script = os.path.join(ROOT, "browser", "chromium-unlock")
    prof = tmp_path / ".config/chromium"
    prof.mkdir(parents=True)
    for n in ("SingletonLock", "SingletonSocket", "SingletonCookie", "Local State"):
        (prof / n).write_text("x")
    (prof / "Default").mkdir()
    r = subprocess.run(["sh", script, "sh", "-c", 'echo "ran:$*"', "x", "--flag"], capture_output=True, text=True,
                       env={"HOME": str(tmp_path), "PATH": os.environ.get("PATH", "")})
    assert r.returncode == 0, r.stderr
    assert r.stdout.strip() == "ran:--flag"
    assert sorted(p.name for p in prof.iterdir()) == ["Default", "Local State"]


def test_the_policies_lift_the_extension_blocklist_and_keep_devtools_and_passwords_off():  # pragma: allowlist secret (a field name / fake test value)
    p = json.loads(_read("policies.json"))
    assert "*" not in p.get("ExtensionInstallBlocklist", []), "neko's blocklist '*' would block afos-hands"
    assert p.get("ExtensionInstallForcelist", []) == [], "nothing installed from the web store behind his back"
    assert p["DeveloperToolsAvailability"] == 2, "devtools off"
    assert p["PasswordManagerEnabled"] is False and p["AutofillCreditCardEnabled"] is False  # pragma: allowlist secret (a field name / fake test value)
    assert p["DownloadRestrictions"] == 0 and p["DownloadDirectory"] == "/home/neko/Downloads" and p["PromptForDownloadLocation"] is False
    assert p["AllowFileSelectionDialogs"] is True
    assert p["BrowserSignin"] == 0 and p["SyncDisabled"] is True
    assert "file://*" in p["URLBlocklist"]
    assert p["URLAllowlist"] == ["file:///home/neko/Downloads"]


def test_the_containerfile_copies_our_layer_and_nothing_with_a_secret():
    text = _read("Containerfile")
    for src, dst in (("supervisord.chromium.conf", "/etc/neko/supervisord/chromium.conf"),
                     ("policies.json", "/etc/chromium/policies/managed/policies.json"), ("afos-hands/", "/opt/afos-hands/")):
        assert re.search(rf"^COPY {re.escape(src)} {re.escape(dst)}$", text, re.M), src
    assert not re.search(r"token|password|neko\.env|ext-key", "\n".join(l for l in text.splitlines() if not l.startswith("#")), re.I)  # pragma: allowlist secret (a field name / fake test value)


# ---- the install script, against stubs ------------------------------------------------------------------------------------

STUB = """#!/usr/bin/env bash
echo "$(basename "$0") $*" >> "$STUB_LOG"
"""
OPENSSL = """#!/usr/bin/env bash
echo "openssl $*" >> "$STUB_LOG"
case "$1" in
  rand) echo 0123456789abcdef0123456789abcdef0123456789abcdef ;;
  genrsa) out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -out ]] && out="$2"; shift; done; echo "FAKE KEY" > "$out" ;;
  rsa) printf 'fake-der-public-key' ;;
esac
"""


@pytest.fixture
def box(tmp_path):
    home = tmp_path / "home"
    (home / ".local/state/afos/hands/browsers/z8").mkdir(parents=True)
    (home / ".local/state/afos/hands/browsers/z8/pairing.token").write_text("z8-pairing-token-xyz\n")
    bin_ = tmp_path / "bin"
    bin_.mkdir()
    for name, body in (("podman", STUB), ("systemctl", STUB), ("openssl", OPENSSL)):
        (bin_ / name).write_text(body)
        (bin_ / name).chmod(0o755)
    log = tmp_path / "stub.log"
    env = {"AFOS_BROWSER_LAN_IP": "192.0.2.207", "HOME": str(home), "PATH": f"{bin_}:/usr/bin:/bin", "STUB_LOG": str(log), "USER": "tester",
           "AFOS_BR_PODMAN": str(bin_ / "podman"), "AFOS_BR_SYSTEMCTL": str(bin_ / "systemctl"), "AFOS_BR_OPENSSL": str(bin_ / "openssl")}
    return home, env, log


def _run(env, *args):
    return subprocess.run(["bash", SCRIPT, *args], env=env, capture_output=True, text=True, timeout=60)


def _mode(p):
    return stat.S_IMODE(os.stat(p).st_mode)


def test_the_script_parses():
    r = subprocess.run(["bash", "-n", SCRIPT], capture_output=True, text=True)
    assert r.returncode == 0, r.stderr


def test_install_writes_private_files_builds_and_starts_the_unit(box):
    home, env, log = box
    r = _run(env, "install", "--afos-port", "8431")
    assert r.returncode == 0, r.stdout + r.stderr
    data, conf = home / ".local/share/afos-browser", home / ".config/afos"
    for d in (data, data / "profile", data / "managed", home / "afos-downloads", conf):
        assert _mode(d) == 0o700, d
    creds = json.loads((conf / "neko.json").read_text())
    assert creds["username"] == "afos" and len(creds["password"]) >= 32  # pragma: allowlist secret (a field name / fake test value)
    assert _mode(conf / "neko.json") == 0o600 and _mode(conf / "neko.env") == 0o600 and _mode(data / "ext-key.pem") == 0o600
    env_file = (conf / "neko.env").read_text()
    assert f"NEKO_MEMBER_MULTIUSER_USER_PASSWORD={creds['password']}" in env_file and "ADMIN_PASSWORD=" in env_file  # pragma: allowlist secret (a field name / fake test value)
    # the extension copy in the build context carries the key; the repo's manifest does not
    pub = base64.b64encode(b"fake-der-public-key").decode()
    built = json.loads((data / "build/afos-hands/manifest.json").read_text())
    assert built["key"] == pub
    assert (data / "build/chromium-unlock").is_file(), "the Containerfile COPYs it from the build context"
    with open(os.path.join(ROOT, "extension/afos-hands/manifest.json"), encoding="utf-8") as fh:
        assert "key" not in json.load(fh), "the PC's extension keeps its own id"
    ext_id = hashlib.sha256(b"fake-der-public-key").hexdigest()[:32].translate(str.maketrans("0123456789abcdef", "abcdefghijklmnop"))
    pol = json.loads((data / "managed/afos-hands.json").read_text())
    assert pol == {"3rdparty": {"extensions": {ext_id: {"server": "ws://127.0.0.1:8431/api/hands?browser=z8", "token": "z8-pairing-token-xyz"}}}}
    assert _mode(data / "managed/afos-hands.json") == 0o600
    assert ext_id in r.stdout
    calls = log.read_text().splitlines()
    assert any(c.startswith(f"podman build --pull=newer -t localhost/afos-browser:latest {data}/build") for c in calls), calls
    assert "systemctl --user enable --now afos-browser.service afos-browser-rebuild.timer" in calls
    unit = (home / ".config/systemd/user/afos-browser.service").read_text()
    for need in ("--network host", "NEKO_SERVER_BIND=127.0.0.1:8090", "NEKO_SESSION_COOKIE_ENABLED=false", "NEKO_WEBRTC_UDPMUX=59000",
                 "NEKO_WEBRTC_NAT1TO1=192.0.2.207", "afos-hands.json:/etc/chromium/policies/managed/afos-hands.json:ro",
                 "--env-file", "Restart=always"):
        assert need in unit, need
    for bad in ("--privileged", "-p ", "--publish", "0.0.0.0", "--cap-add", "seccomp=unconfined"):
        assert bad not in unit, bad
    # live Z8 2026-12-22: under --userns keep-id podman starts the container as uid 1000 and neko's supervisord dies with
    # "Can't drop privilege as nonroot user" — it must start as the container's root (a host sub-uid, never host root)
    assert "--userns keep-id:uid=1000,gid=1000 --user 0:0" in unit
    assert "PASSWORD" not in unit and "z8-pairing-token" not in unit, "secrets stay in the 0600 files"  # pragma: allowlist secret (a field name / fake test value)
    assert (conf / "afos.env").read_text().splitlines() == ["AOS_NEKO_URL=http://127.0.0.1:8090"]
    assert _mode(conf / "afos.env") == 0o600
    assert "OnCalendar=" in (home / ".config/systemd/user/afos-browser-rebuild.timer").read_text()


def test_install_keeps_existing_credentials_and_key_and_other_afos_env_lines(box):
    home, env, log = box
    assert _run(env, "install").returncode == 0
    conf = home / ".config/afos"
    first = (conf / "neko.json").read_text()
    (conf / "afos.env").write_text("AOS_OTHER=1\nAOS_NEKO_URL=http://old\n")
    r = _run(env, "install", "--afos-port", "8500", "--lan-ip", "10.0.0.5")
    assert r.returncode == 0, r.stderr
    assert (conf / "neko.json").read_text() == first, "one credential for good: AFOS keeps working across a reinstall"
    assert log.read_text().count("openssl genrsa") == 1, "the extension key is made once: its id never changes"
    assert (conf / "afos.env").read_text().splitlines() == ["AOS_OTHER=1", "AOS_NEKO_URL=http://127.0.0.1:8090"]
    pol = json.loads((home / ".local/share/afos-browser/managed/afos-hands.json").read_text())
    assert list(pol["3rdparty"]["extensions"].values())[0]["server"] == "ws://127.0.0.1:8500/api/hands?browser=z8"
    assert "NEKO_WEBRTC_NAT1TO1=10.0.0.5" in (home / ".config/systemd/user/afos-browser.service").read_text()


def test_install_refuses_without_afos_token_or_with_bad_options(box):
    home, env, log = box
    os.remove(home / ".local/state/afos/hands/browsers/z8/pairing.token")
    r = _run(env, "install")
    assert r.returncode != 0 and "start AFOS on this machine once first" in r.stderr
    assert "podman build" not in (log.read_text() if log.exists() else "")
    for bad in (["--afos-port", "x"], ["--lan-ip", "0.0.0.0; rm -rf /"], ["--what"]):
        r = _run(env, "install", *bad)
        assert r.returncode != 0, bad


def test_the_afos_unit_reads_the_stream_address_from_an_optional_env_file():
    with open(os.path.join(ROOT, "..", "..", "setup", "config", "systemd", "afos.service"), encoding="utf-8") as fh:
        unit = fh.read()
    assert re.search(r"^EnvironmentFile=-%h/\.config/afos/afos\.env$", unit, re.M), "optional: AFOS runs before the browser is installed"
