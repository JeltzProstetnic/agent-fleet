"""tools/office-code.sh and setup/config/systemd/afos-office.service (CFG-1507 C2; design §2 "Container"; the owner's Q-1507-WHERE,
Q-1507-NET, Q-1507-JAIL, Q-1507-PROOF; review 2026-12-31 HIGH-1 with infrastructure's INF-275 measurement): Collabora Online as a
rootless podman container on the Z8, pinned BY DIGEST, loopback only, copy-mode jail, admin console and update check off, its WOPI
host AFOS's own WOPI listener, its processes in a DEDICATED uid/gid slice that infrastructure's nft rules match. No container runs
here: the unit is linted, and the script runs against stub podman, skopeo, systemctl, curl, ss and nft in a temporary HOME — the
files it writes, their content and the commands it issues."""
import os
import re
import stat
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
REPO = os.path.dirname(os.path.dirname(ROOT))
SCRIPT = os.path.join(ROOT, "tools", "office-code.sh")
UNIT = os.path.join(REPO, "setup", "config", "systemd", "afos-office.service")
DIGEST = "sha256:" + "ab" * 32
RULES = ('table inet afos_office_egress {\n chain output {\n  type filter hook output priority filter; policy accept;\n'
         '  meta skuid 160000-162001 ip daddr 127.0.0.1 tcp dport 8434 accept\n'
         '  meta skuid 160000-162001 tcp sport 9980 ct state established accept\n'
         '  meta skuid 160000-162001 counter reject\n }\n}')

STUB = r"""#!/usr/bin/env bash
echo "$(basename "$0") $*" >> "$STUB_LOG"
case "$(basename "$0")" in
  skopeo) [[ -n "${FAKE_SKOPEO_DIGEST:-}" ]] && echo "$FAKE_SKOPEO_DIGEST" ;;
  podman) case "$1" in
            image) echo "${FAKE_PODMAN_DIGEST:-}" ;;
            run) case "$*" in
                   *"/dev/tcp/127.0.0.53/53"*) exit "${FAKE_PROVE_DNS:-1}" ;;
                   *"/dev/tcp/127.0.0.1/${FAKE_WOPI_PORT:-8434}"*) exit "${FAKE_PROVE_WOPI:-0}" ;;
                   *"/dev/tcp/"*) exit "${FAKE_PROVE_EXT:-1}" ;;
                 esac ;;
            inspect) case "$*" in *NetworkMode*) echo host ;; *Cap*) echo "[ALL] [CHOWN FOWNER SYS_CHROOT SETUID SETGID SETPCAP DAC_OVERRIDE FSETID KILL]" ;;
                                  *Running*) echo "${FAKE_RUNNING:-true}" ;; esac ;;
            top) printf 'HUSER USER\n%b\n' "${FAKE_TOP-160000 root\n161001 cool\n161001 cool}" ;;
            exec) case "$*" in
                    *"/dev/tcp/127.0.0.1/${FAKE_WOPI_PORT:-8434}"*) exit "${FAKE_EXEC_WOPI:-0}" ;;
                    *"/dev/tcp/127.0.0.1/8431"*) exit "${FAKE_EXEC_8431:-1}" ;;
                    *"/dev/tcp/127.0.0.53/53"*) exit "${FAKE_EXEC_DNS:-1}" ;;
                    *) exit "${FAKE_EXEC_EXT:-1}" ;;
                  esac ;;
          esac ;;
  systemctl) if [[ "$*" == *is-active* ]]; then echo "${FAKE_ACTIVE:-active}"; [[ "${FAKE_ACTIVE:-active}" == active ]]; exit $?; fi ;;
  curl) case "$*" in
          */wopi/files/x) printf '%s' "${FAKE_WOPI_A:-401}" ;;
          */api/state) printf '%s' "${FAKE_WOPI_B:-404}" ;;
          *) echo "${FAKE_DISCOVERY-<wopi-discovery><net-zone/></wopi-discovery>}" ;;
        esac ;;
  ss) printf '%s\n' "${FAKE_SS-LISTEN 0 4096 127.0.0.1:9980 0.0.0.0:*}" ;;
  nft) [[ -n "${FAKE_NFT_DENIED:-}" ]] && { echo "Operation not permitted" >&2; exit 1; }; printf '%s\n' "${FAKE_NFT-__RULES__}" ;;
esac
exit 0
""".replace("__RULES__", RULES.replace("\n", "\\n"))


@pytest.fixture
def box(tmp_path):
    home = tmp_path / "home"
    home.mkdir()
    bin_ = tmp_path / "bin"
    bin_.mkdir()
    for name in ("podman", "skopeo", "systemctl", "curl", "ss", "nft"):
        (bin_ / name).write_text(STUB)
        (bin_ / name).chmod(0o755)
    (tmp_path / "subuid").write_text("other:200000:65536\ntester:100000:65536\n")
    (tmp_path / "afos-office-egress.loaded").write_text("")   # infrastructure's marker: the table was loaded at boot
    log = tmp_path / "stub.log"
    env = {"HOME": str(home), "PATH": f"{bin_}:/usr/bin:/bin", "STUB_LOG": str(log), "USER": "tester", "AFOS_CODE_SUBUID": str(tmp_path / "subuid"),
           "AFOS_CODE_EGRESS_MARKER": str(tmp_path / "afos-office-egress.loaded"),
           **{f"AFOS_CODE_{n.upper()}": str(bin_ / n) for n in ("podman", "skopeo", "systemctl", "curl", "ss", "nft")}}
    return home, env, log


def _run(env, *args, **extra):
    return subprocess.run(["bash", SCRIPT, *args], env={**env, **extra}, capture_output=True, text=True, timeout=60)


def _log(log):
    return log.read_text() if log.exists() else ""


def _unit():
    with open(UNIT, encoding="utf-8") as fh:
        return fh.read()


def _exec_start():
    return next(line for line in _unit().splitlines() if line.startswith("ExecStart="))


# ---- the unit --------------------------------------------------------------------------------------------------------------------------
def test_the_unit_runs_code_rootless_on_the_loopback_in_a_dedicated_uid_slice_in_copy_mode_with_the_admin_and_update_check_off():
    text, run = _unit(), _exec_start()
    assert "podman run --rm --name afos-office --network host --security-opt=label=disable $AFOS_CODE_IDMAP $AFOS_CODE_CAPS $AFOS_CODE_LIMITS" in run, \
        "host networking (Q-1507-NET), the Z8's rootless convention, the uid slice before the rest"
    idmap = re.search(r"^Environment=AFOS_CODE_IDMAP=(.*)$", text, re.M).group(1)
    assert idmap == ("--uidmap 0:60001:2000 --uidmap 53111:62001:1 --uidmap 65534:62002:1 "
                     "--gidmap 0:60001:2000 --gidmap 53111:62001:1 --gidmap 65534:62002:1"), "INF-275: the dedicated slice, uids and gids alike"
    assert "--cgroups" not in text and "Delegate=" not in text and "cgroup" not in run, "a cgroup rule fails open here (INF-275): the slice is matched by skuid"
    assert "--o:net.listen=loopback" in run, "nothing on the LAN"
    assert "--o:net.service_root=/office" in run, "the relay's prefix (aos/officeproxy.py)"
    assert "--o:mount_jail_tree=false" in run, "copy mode first (Q-1507-JAIL)"
    assert "--o:ssl.enable=false --o:ssl.termination=false" in run, "plain http behind AFOS"
    assert "--o:fetch_update_check=0" in run and "--o:admin_console.enable=false" in run, "CODE calls nothing but AFOS; no admin console"
    assert '-e "aliasgroup1=http://127.0.0.1:${AFOS_CODE_WOPI_PORT}"' in run, "the ONE WOPI host CODE talks to: AFOS's WOPI listener (HIGH-1), never :8431"
    assert "8431" not in run and re.search(r"^Environment=AFOS_CODE_WOPI_PORT=8434$", text, re.M)
    assert "server_name" not in run, "CODE takes its WebSocket address from the Host AFOS forwards (design §2)"
    assert "username=" not in text and "password=" not in text, "no admin credentials anywhere"  # pragma: allowlist secret (a field name / fake test value)
    assert run.rstrip().endswith("${AFOS_CODE_IMAGE}"), "the image comes from the pin, never a tag in the unit"
    assert ":latest" not in text and "collabora/code:" not in text
    assert re.search(r"^EnvironmentFile=%h/\.config/afos/office-code\.env$", text, re.M), "REQUIRED (no leading -): unpinned, it never starts"
    caps = re.search(r"^Environment=AFOS_CODE_CAPS=(.*)$", text, re.M).group(1)
    assert caps.startswith("--cap-drop=ALL") and "SYS_ADMIN" not in caps and "--cap-add=SYS_CHROOT" in caps and "--cap-add=CHOWN" in caps and "--cap-add=FOWNER" in caps
    assert "--privileged" not in text and "--cap-add=ALL" not in text and "--userns" not in text
    assert re.search(r"^Environment=AFOS_CODE_LIMITS=--memory=\S+ --pids-limit=\d+$", text, re.M)
    assert re.search(r"^Restart=always$", text, re.M) and re.search(r"^StartLimitIntervalSec=0$", text, re.M) and "WantedBy=default.target" in text
    assert re.search(r"^ExecStop=podman stop -t 20 afos-office$", text, re.M) and re.search(r"^ExecStartPre=-podman rm -f afos-office$", text, re.M)
    pres = [line for line in text.splitlines() if line.startswith("ExecStartPre=")]
    assert pres[0] == "ExecStartPre=/usr/bin/test -e /run/afos-office-egress.loaded", "FAIL CLOSED (INF-275): no egress marker, no start — first, and without the '-' that would ignore its failure"
    assert pres[1] == "ExecStartPre=/usr/bin/bash %h/cfg-agent-fleet/prototypes/aos-shell/tools/office-code.sh prove-egress", \
        "the rule PROVED right after the marker (a runtime nft flush keeps the marker): un-ignored, so a reachable probe stops the start"
    assert pres[2].startswith("ExecStartPre=-podman rm") and len(pres) == 3
    assert "afos_office_egress" in text and "/etc/afos-office-egress.nft" in text and "127.0.0.53" in text, "the header names the table, its file and what is rejected"
    assert '"extra_params=' in run and run.count('"') % 2 == 0, "extra_params is ONE quoted argument (systemd splits unquoted words)"
    for v in ("${AFOS_CODE_PORT}", "${AFOS_CODE_EXTRA}", "${AFOS_CODE_DICT}"):
        assert v in run, v
    assert "/opt/" not in run and " -v " not in run, "no volume: CODE keeps nothing, the documents come over WOPI"
    assert "INF-275" in text and "160000" in text and "NO-GO" in text, "the header says why the slice and that start waits for the rules"


def test_the_script_parses_is_small_and_has_an_empty_digest_placeholder():
    r = subprocess.run(["bash", "-n", SCRIPT], capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    text = open(SCRIPT, encoding="utf-8").read()
    assert len(text.splitlines()) < 400
    assert re.search(r'^DIGEST=""', text, re.M), "the placeholder stays empty in the repo: pin records the digest in the env file"
    assert "sha256:" + "0" * 10 not in text
    assert os.access(SCRIPT, os.X_OK)
    assert "cgroup" not in text, "the egress is matched on the slice's uids (INF-275), no cgroup rule"
    assert "nft add" not in text, "the script installs no rule and prints none to install: infrastructure's are checked, not written"


# ---- pin ---------------------------------------------------------------------------------------------------------------------------------
def test_pin_resolves_the_tag_with_skopeo_without_a_pull_and_records_the_digest(box):
    home, env, log = box
    r = _run(env, "pin", "26.04.6.2.1", FAKE_SKOPEO_DIGEST=DIGEST)
    assert r.returncode == 0, r.stderr
    envf = home / ".config" / "afos" / "office-code.env"
    text = envf.read_text()
    assert f"AFOS_CODE_IMAGE=docker.io/collabora/code@{DIGEST}\n" in text and "AFOS_CODE_TAG=26.04.6.2.1\n" in text and "AFOS_CODE_PINNED=" in text
    assert stat.S_IMODE(envf.stat().st_mode) == 0o600
    assert "skopeo inspect --format {{.Digest}} docker://docker.io/collabora/code:26.04.6.2.1" in _log(log)
    assert "podman pull" not in _log(log), "skopeo answered: nothing pulled"
    assert DIGEST in r.stdout and "install" in r.stdout
    assert "find" in r.stdout and "-uid +1999 -not -uid 53111 -not -uid 65534" in r.stdout, "the owner re-checks the image's file owners against the uid map"
    assert "podman run" not in _log(log), "… but pin runs no container"
    # a second pin keeps other settings in the file and replaces the pin lines
    envf.write_text(text + "AFOS_CODE_PORT=9981\n")
    r = _run(env, "pin", FAKE_SKOPEO_DIGEST="sha256:" + "cd" * 32)
    assert r.returncode == 0 and envf.read_text().count("AFOS_CODE_IMAGE=") == 1 and "AFOS_CODE_PORT=9981" in envf.read_text()
    assert "AFOS_CODE_TAG=latest" in envf.read_text() and "cd" * 32 in envf.read_text() and "ab" * 32 not in envf.read_text()


def test_pin_falls_back_to_podman_pull_and_inspect_and_refuses_a_bad_digest(box):
    home, env, log = box
    r = _run(env, "pin", "latest", FAKE_PODMAN_DIGEST=DIGEST)   # skopeo answers nothing
    assert r.returncode == 0, r.stderr
    assert "podman pull docker.io/collabora/code:latest" in _log(log) and "podman image inspect --format {{.Digest}} docker.io/collabora/code:latest" in _log(log)
    assert DIGEST in (home / ".config" / "afos" / "office-code.env").read_text()
    r = _run(env, "pin", "x", FAKE_PODMAN_DIGEST="sha256:notahash")
    assert r.returncode == 1 and "no digest" in r.stderr
    r = _run(env, "pin", "../evil tag", FAKE_SKOPEO_DIGEST=DIGEST)
    assert r.returncode == 1 and "tag" in r.stderr


# ---- install / start / stop / status / uninstall --------------------------------------------------------------------------------------------
def test_install_refuses_without_a_pin_then_copies_the_unit_writes_afos_env_and_enables(box):
    home, env, log = box
    r = _run(env, "install")
    assert r.returncode == 1 and "pin" in r.stderr and not (home / ".config" / "systemd").exists()
    assert "systemctl" not in _log(log)
    assert _run(env, "pin", FAKE_SKOPEO_DIGEST=DIGEST).returncode == 0
    (home / ".config" / "afos" / "afos.env").write_text("AOS_NEKO_URL=http://127.0.0.1:8090\nAOS_OFFICE_URL=http://old:1\nAOS_WOPI_PORT=1\n")
    r = _run(env, "install")
    assert r.returncode == 0, r.stderr
    unit = home / ".config" / "systemd" / "user" / "afos-office.service"
    assert unit.read_text() == _unit(), "a verbatim copy of the repo's unit"
    afos_env = (home / ".config" / "afos" / "afos.env").read_text()
    assert afos_env == "AOS_NEKO_URL=http://127.0.0.1:8090\nAOS_OFFICE_URL=http://127.0.0.1:9980\nAOS_WOPI_PORT=8434\n", "the other lines stay, the old office lines go; the WOPI port agrees with the unit's"
    calls = _log(log)
    assert "systemctl --user daemon-reload" in calls and "systemctl --user enable --now afos-office.service" in calls
    assert "restart afos.service" in r.stdout and "check" in r.stdout and "nft" in r.stdout
    for verb, want in (("start", "systemctl --user start afos-office.service"), ("stop", "systemctl --user stop afos-office.service"),
                       ("status", "systemctl --user is-active afos-office.service")):
        log.write_text("")
        assert _run(env, verb).returncode == 0, verb
        assert want in _log(log), verb
    log.write_text("")
    r = _run(env, "uninstall")
    assert r.returncode == 0 and not unit.exists() and "systemctl --user disable --now afos-office.service" in _log(log)
    assert (home / ".config" / "afos" / "office-code.env").exists(), "the pin is kept"
    assert _run(env, "explode").returncode == 2


def test_an_overridden_wopi_port_reaches_afos_env_and_the_checks(box):
    home, env, log = box
    assert _run(env, "pin", FAKE_SKOPEO_DIGEST=DIGEST).returncode == 0
    envf = home / ".config" / "afos" / "office-code.env"
    envf.write_text(envf.read_text() + "AFOS_CODE_WOPI_PORT=8439\n")
    assert _run(env, "install").returncode == 0
    assert "AOS_WOPI_PORT=8439\n" in (home / ".config" / "afos" / "afos.env").read_text()
    r = _run(env, "check", FAKE_WOPI_PORT="8439", FAKE_NFT=RULES.replace("8434", "8439"))
    assert "127.0.0.1:8439 serves /wopi/files/ only" in r.stdout and "ok   nft: table afos_office_egress live for skuid 160000-162001, allowing 127.0.0.1:8439" in r.stdout and r.returncode == 0, r.stdout
    assert "ONLY 127.0.0.1:8439" in r.stdout
    r = _run(env, "check", FAKE_WOPI_PORT="8439")   # the live table still allows 8434: not this port
    assert r.returncode == 1 and "FAIL nft: no table afos_office_egress with skuid 160000-162001 and dport 8439" in r.stdout


# ---- prove-egress: the unit's second ExecStartPre ---------------------------------------------------------------------------------------------
def test_prove_egress_runs_a_throwaway_container_under_the_same_idmap_and_passes_only_when_dns_and_the_outside_are_refused_and_wopi_opens(box):
    home, env, log = box
    r = _run(env, "prove-egress")
    assert r.returncode == 1 and "not pinned" in r.stderr and "podman run" not in _log(log), "nothing to probe with before a pin"
    assert _run(env, "pin", FAKE_SKOPEO_DIGEST=DIGEST).returncode == 0
    log.write_text("")
    r = _run(env, "prove-egress")
    assert r.returncode == 0, r.stderr
    assert "DNS 127.0.0.53:53 and 1.1.1.1:443 refused, 127.0.0.1:8434 open from the slice" in r.stdout
    runs = [line for line in _log(log).splitlines() if line.startswith("podman run")]
    assert len(runs) == 3
    idmap = "--uidmap 0:60001:2000 --uidmap 53111:62001:1 --uidmap 65534:62002:1 --gidmap 0:60001:2000 --gidmap 53111:62001:1 --gidmap 65534:62002:1"
    for line in runs:
        assert line.startswith(f"podman run --rm --network host {idmap} --entrypoint bash docker.io/collabora/code@{DIGEST} -c timeout 3 bash -c 'exec 3<>/dev/tcp/"), line
    assert "/dev/tcp/127.0.0.53/53" in runs[0] and "/dev/tcp/1.1.1.1/443" in runs[1] and "/dev/tcp/127.0.0.1/8434" in runs[2], "the refusals first, then the one port that must open"
    assert "--name" not in _log(log) and "--cap" not in _log(log), "a throwaway: no name, nothing but the slice and the network"
    # any probe wrong: non-zero — the unit does not start
    r = _run(env, "prove-egress", FAKE_PROVE_DNS="0")
    assert r.returncode == 1 and "127.0.0.53:53 REACHABLE" in r.stderr and "not in effect" in r.stderr and "does not start" in r.stderr
    r = _run(env, "prove-egress", FAKE_PROVE_EXT="0")
    assert r.returncode == 1 and "1.1.1.1:443 REACHABLE" in r.stderr
    r = _run(env, "prove-egress", FAKE_PROVE_WOPI="1")
    assert r.returncode == 1 and "127.0.0.1:8434 (AFOS's WOPI listener) NOT reachable" in r.stderr
    # the unit's own values drive it: a drifted idmap or WOPI port in the environment reaches the probe container unchanged
    log.write_text("")
    r = _run(env, "prove-egress", AFOS_CODE_IDMAP="--uidmap 0:70001:2000", AFOS_CODE_WOPI_PORT="8439", FAKE_WOPI_PORT="8439")
    assert r.returncode == 0 and all("--uidmap 0:70001:2000 --entrypoint" in line for line in _log(log).splitlines() if line.startswith("podman run"))
    assert "/dev/tcp/127.0.0.1/8439" in _log(log)
    r = _run(env, "prove-egress", AFOS_CODE_WOPI_PORT="8439")   # the rule (stub) still opens 8434 only: a drifted port fails closed
    assert r.returncode == 1 and "127.0.0.1:8439" in r.stderr


def test_print_shows_the_unit_with_the_pin_resolved_or_a_hint(box):
    home, env, log = box
    r = _run(env, "print")
    assert r.returncode == 0 and "<unpinned: run pin>" in r.stdout and "--o:net.listen=loopback" in r.stdout
    assert _run(env, "pin", FAKE_SKOPEO_DIGEST=DIGEST).returncode == 0
    assert f"docker.io/collabora/code@{DIGEST}" in _run(env, "print").stdout
    assert _log(log).count("skopeo") == 1, "print runs nothing"


# ---- check ---------------------------------------------------------------------------------------------------------------------------------
def test_check_passes_on_a_loopback_only_container_in_the_slice_with_the_rules_live_and_the_probes_right(box):
    home, env, log = box
    assert _run(env, "pin", FAKE_SKOPEO_DIGEST=DIGEST).returncode == 0
    r = _run(env, "check")
    assert r.returncode == 0, r.stdout + r.stderr
    out = r.stdout
    assert "ok   pinned" in out and "ok   afos-office.service active" in out and "ok   port 9980 listens on 127.0.0.1 only" in out
    assert "ok   GET /office/hosting/discovery" in out and "ok   network mode host" in out and "ok   capabilities: ALL dropped, no SYS_ADMIN" in out
    assert "ok   egress marker " in out and "afos-office-egress.loaded present" in out
    assert "ok   every container process runs as a host uid in the dedicated slice 160000-162001: 160000(root) 161001(cool)" in out, "tester's subuid start 100000 + 60001 - 1"
    assert "ok   nft: table afos_office_egress live for skuid 160000-162001, allowing 127.0.0.1:8434" in out
    assert "ok   AFOS's WOPI listener on 127.0.0.1:8434 serves /wopi/files/ only" in out
    assert "ok   from inside: 127.0.0.1:8434 (the WOPI listener) reachable" in out
    assert "ok   from inside: 127.0.0.1:8431 refused" in out and "ok   from inside: 127.0.0.53:53 (DNS) refused" in out and "ok   from inside: 1.1.1.1:443 refused" in out
    assert "rules egress (INF-275, infrastructure's): the container's uids are the dedicated slice host 160000-162001 (= subuid start + 60000 … + 62001)" in out
    assert "table inet afos_office_egress from /etc/afos-office-egress.nft" in out and "ONLY 127.0.0.1:8434" in out and "replies on CODE's own :9980" in out
    assert "internet, LAN, 127.0.0.53 DNS" in out and "skuid" not in out.split("rules egress")[1], "the record names the slice, not a subuid rule of our own"
    assert "all checks passed" in out
    calls = _log(log)
    assert "curl -fsS --max-time 10 http://127.0.0.1:9980/office/hosting/discovery" in calls and "podman top afos-office huser user" in calls
    assert "nft list ruleset" in calls and "nft add" not in calls and "nft insert" not in calls, "nft is only read"
    assert "podman exec afos-office timeout 5 bash -c exec 3<>/dev/tcp/127.0.0.1/8434" in calls
    assert "podman exec afos-office timeout 5 bash -c exec 3<>/dev/tcp/127.0.0.1/8431" in calls and "/dev/tcp/1.1.1.1/443" in calls and "/dev/tcp/127.0.0.53/53" in calls


def test_check_says_so_when_nft_cannot_be_read_and_skips_the_probes_while_the_container_is_down(box):
    home, env, log = box
    assert _run(env, "pin", FAKE_SKOPEO_DIGEST=DIGEST).returncode == 0
    r = _run(env, "check", FAKE_NFT_DENIED="1")
    assert r.returncode == 0 and "note  nft list ruleset is not readable as tester" in r.stdout and "ask infrastructure" in r.stdout, "not a FAIL: it cannot know (the marker and the probes still vouch)"
    assert "ok   nft" not in r.stdout and "FAIL nft" not in r.stdout
    r = _run(env, "check", FAKE_RUNNING="false", FAKE_TOP="")
    assert r.returncode == 1 and "note  the container is not running: the egress probes from inside are skipped" in r.stdout
    assert "FAIL podman top shows no process" in r.stdout and "podman exec" not in _log(log).split("Running")[-1]


def test_check_fails_on_a_lan_listener_a_dead_discovery_an_inactive_unit_a_process_outside_the_slice_missing_rules_or_open_egress(box):
    home, env, log = box
    assert _run(env, "pin", FAKE_SKOPEO_DIGEST=DIGEST).returncode == 0
    r = _run(env, "check", FAKE_SS="LISTEN 0 4096 0.0.0.0:9980 0.0.0.0:*")
    assert r.returncode == 1 and "FAIL port 9980 is open beyond 127.0.0.1" in r.stdout
    r = _run(env, "check", FAKE_SS="LISTEN 0 4096 127.0.0.1:9980 0.0.0.0:*\nLISTEN 0 4096 [::1]:9980 [::]:*")
    assert r.returncode == 1, "an IPv6 loopback listener too is not what the unit asks for: flagged"
    r = _run(env, "check", FAKE_DISCOVERY="<html>nope</html>")
    assert r.returncode == 1 and "FAIL no WOPI discovery" in r.stdout
    r = _run(env, "check", FAKE_ACTIVE="inactive")
    assert r.returncode == 1 and "FAIL afos-office.service not active" in r.stdout
    r = _run(env, "check", FAKE_SS="")
    assert r.returncode == 1 and "FAIL nothing listens on port 9980" in r.stdout
    r = _run(env, "check", FAKE_TOP="160000 root\\n1000 cool")
    assert r.returncode == 1 and "FAIL container processes OUTSIDE the slice 160000-162001" in r.stdout and "1000(cool)" in r.stdout, "a process as the user himself: the rules miss it"
    r = _run(env, "check", FAKE_NFT="table inet filter { chain output { meta skuid 100000-165535 oifname != lo reject } }")
    assert r.returncode == 1 and "FAIL nft: no table afos_office_egress with skuid 160000-162001 and dport 8434" in r.stdout, "the whole-range rule is not the slice's (it would cut off z8-llm)"
    r = _run(env, "check", FAKE_NFT=RULES.replace("afos_office_egress", "filter"))
    assert r.returncode == 1 and "FAIL nft: no table afos_office_egress" in r.stdout, "the right rules in the wrong table are not infrastructure's file"
    r = _run(env, "check", FAKE_EXEC_DNS="0")
    assert r.returncode == 1 and "FAIL from inside: 127.0.0.53:53 (DNS) REACHABLE" in r.stdout
    os.unlink(home.parent / "afos-office-egress.loaded")
    r = _run(env, "check")
    assert r.returncode == 1 and "FAIL egress marker " in r.stdout and "fails closed" in r.stdout and "afos-office-egress.service" in r.stdout
    (home.parent / "afos-office-egress.loaded").write_text("")
    r = _run(env, "check", FAKE_WOPI_B="200")
    assert r.returncode == 1 and "FAIL AFOS's WOPI listener" in r.stdout, "the WOPI port answering /api/state: the door is worth more than WOPI"
    r = _run(env, "check", FAKE_WOPI_A="404")
    assert r.returncode == 1 and "FAIL AFOS's WOPI listener" in r.stdout
    r = _run(env, "check", FAKE_EXEC_EXT="0")
    assert r.returncode == 1 and "FAIL from inside: 1.1.1.1:443 REACHABLE" in r.stdout
    r = _run(env, "check", FAKE_EXEC_8431="0")
    assert r.returncode == 1 and "FAIL from inside: 127.0.0.1:8431 (AFOS's page listener) REACHABLE" in r.stdout
    r = _run(env, "check", FAKE_EXEC_WOPI="1")
    assert r.returncode == 1 and "FAIL from inside: 127.0.0.1:8434 not reachable" in r.stdout
    (tmp := home.parent / "subuid").write_text("other:200000:65536\n")
    r = _run(env, "check")
    assert r.returncode == 1 and "FAIL no subordinate uid range for tester" in r.stdout
    tmp.write_text("tester:100000:65536\n")
    os.unlink(home / ".config" / "afos" / "office-code.env")
    r = _run(env, "check")
    assert r.returncode == 1 and "FAIL not pinned" in r.stdout
