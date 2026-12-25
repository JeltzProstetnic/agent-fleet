"""An opened HTML page loads its sibling assets (CFG-1750). Measured 2026-12-24: /open/<id>/ plus ANY sub-path returned the opened
HTML itself, so every relative <img> and stylesheet of such a page was broken. Now, under an HTML open's id, AFOS serves the files
of the opened file's own directory and its subdirectories, read-only, with their content types — confined to that directory
(realpath), never a listing, a dotfile, a dot-directory or a credential-looking name; a missing asset is a 404, never the page.
A PDF or an image open keeps its single-file behaviour."""
import os

import pytest

from aos import opens
from test_opens import PDF, _get, _page_polls, _post, afos  # noqa: F401 — afos is the server fixture

PNG = b"\x89PNG\r\n\x1a\n" + b"\0" * 16
HTML = b"<html><img src='b88.png'><img src='orig/b88.png'></html>"


@pytest.fixture
def page(afos, tmp_path):  # noqa: F811
    """An HTML report in its folder, with sibling assets and things that must never be served; opened through the door."""
    port, app = afos
    app.hands.connected = lambda: True
    _page_polls(port)
    site = tmp_path / "site"
    (site / "orig").mkdir(parents=True)
    (site / "index.html").write_bytes(HTML)
    (site / "b88.png").write_bytes(PNG)
    (site / "orig" / "b88.png").write_bytes(PNG + b"orig")
    (site / "style.css").write_bytes(b"body{}")
    (site / "pic one.svg").write_bytes(b"<svg xmlns='http://www.w3.org/2000/svg'/>")
    (site / ".env").write_bytes(b"SECRET=1")
    (site / ".git").mkdir()
    (site / ".git" / "config").write_bytes(b"[core]")
    for name in ("server.key", "cert.pem", "id_ed25519", "aws.credentials.json", ".netrc", "vault.json", "vault.json.enc"):
        (site / name).write_bytes(b"secret")
    (tmp_path / "outside.png").write_bytes(PNG + b"outside")
    os.symlink(tmp_path / "outside.png", site / "link-out.png")
    os.symlink(site / "b88.png", site / "link-in.png")
    os.symlink(tmp_path, site / "updir")
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(site / "index.html")})
    assert (st, r["ok"], r["kind"]) == (200, True, "web"), r
    base = r["href"].rsplit("/", 1)[0]
    return port, base, r["href"]


def test_the_opened_page_itself_is_served_as_before(page):
    port, base, href = page
    st, h, raw = _get(port, href)
    assert (st, h["Content-Type"], raw) == (200, "text/html; charset=utf-8", HTML)


def test_a_sibling_image_is_served_with_its_type(page):
    port, base, _ = page
    st, h, raw = _get(port, base + "/b88.png")
    assert (st, h["Content-Type"], raw) == (200, "image/png", PNG)
    assert h["X-Content-Type-Options"] == "nosniff" and h["Cache-Control"] == "no-store"


def test_a_subdirectory_asset_is_served(page):
    port, base, _ = page
    st, h, raw = _get(port, base + "/orig/b88.png")
    assert (st, h["Content-Type"], raw) == (200, "image/png", PNG + b"orig")
    st, h, raw = _get(port, base + "/style.css")
    assert (st, h["Content-Type"].split(";")[0], raw) == (200, "text/css", b"body{}")


def test_an_svg_sibling_runs_in_the_sandbox_and_a_quoted_name_is_found(page):
    port, base, _ = page
    st, h, _ = _get(port, base + "/pic%20one.svg")
    assert (st, h["Content-Type"]) == (200, "image/svg+xml")
    csp = h.get("Content-Security-Policy", "")
    assert csp.startswith("sandbox") and "allow-same-origin" not in csp, csp


def test_a_missing_asset_is_a_404_never_the_page(page):
    port, base, _ = page
    for sub in ("/nope.png", "/orig/nope.png", "/orig", "/b88.chung-kyun.svg", "/nope/b88.png"):
        st, _, raw = _get(port, base + sub)
        assert st == 404 and HTML not in raw, (sub, st)


@pytest.mark.parametrize("sub", [
    "/../outside.png", "/orig/../../outside.png", "/%2e%2e/outside.png", "/%2E%2E/outside.png", "/..%2foutside.png",
    "/%2e%2e%2foutside.png", "/..%5coutside.png", "/orig%5c..%5c..%5coutside.png", "/%252e%252e/outside.png",
    "//etc/passwd", "/%2fetc%2fpasswd", "/b88.png%00.html", "/./b88.png", "/orig//b88.png",
    "/link-out.png", "/updir/outside.png",
])
def test_traversal_variants_are_refused(page, sub):
    port, base, _ = page
    st, _, raw = _get(port, base + sub)
    assert st in (403, 404) and PNG not in raw and b"root:" not in raw, (sub, st)


def test_a_link_that_stays_inside_is_served(page):
    port, base, _ = page
    assert _get(port, base + "/link-in.png")[:3:2] == (200, PNG)


@pytest.mark.parametrize("sub", [
    "/.env", "/.git/config", "/.git/", "/server.key", "/cert.pem", "/id_ed25519", "/aws.credentials.json", "/.netrc",
    "/vault.json", "/vault.json.enc", "/%2eenv",
])
def test_dotfiles_and_credential_looking_names_are_refused(page, sub):
    port, base, _ = page
    st, _, raw = _get(port, base + sub)
    assert st in (403, 404) and b"secret" not in raw.lower() and b"[core]" not in raw, (sub, st)


def test_a_directory_is_never_listed(page):
    port, base, _ = page
    for sub in ("/orig/", "/orig"):
        st, _, raw = _get(port, base + sub)
        assert st in (403, 404) and b"b88" not in raw, (sub, st)


def test_an_asset_over_the_size_cap_is_refused(page, tmp_path, monkeypatch):
    port, base, _ = page
    monkeypatch.setattr(opens, "ASSET_MAX_BYTES", 10)
    assert _get(port, base + "/b88.png")[0] == 413


def test_a_pdf_open_keeps_its_single_file_behaviour(afos, tmp_path):  # noqa: F811
    port, app = afos
    app.hands.connected = lambda: True
    _page_polls(port)
    (tmp_path / "docs").mkdir()
    pdf = tmp_path / "docs" / "report.pdf"
    pdf.write_bytes(PDF)
    (tmp_path / "docs" / "fig.png").write_bytes(PNG)
    r = _post(port, "/api/opens", {"op": "request", "path": str(pdf)})[1]
    base = r["href"].rsplit("/", 1)[0]
    for sub in ("/report.pdf", "/fig.png", "/anything"):   # today's behaviour: the one file, whatever the name
        st, h, raw = _get(port, base + sub)
        assert (st, h["Content-Type"], raw) == (200, "application/pdf", PDF), sub


@pytest.fixture(autouse=True)
def _no_inbox_override(monkeypatch):   # the remote inbox is the default under the test's home, never the host's setting
    monkeypatch.delenv("AFOS_REMOTE_INBOX", raising=False)


def test_a_page_in_the_remote_inbox_serves_no_siblings(afos, tmp_path):  # noqa: F811
    """CFG-1750 tightening: a page copied over (CFG-1648 copy_over) lands in the remote inbox's day folder beside files of OTHER
    opens; under its token it is the one file — never another copied file of that day."""
    port, app = afos
    app.hands.connected = lambda: True
    _page_polls(port)
    day = tmp_path / ".local" / "state" / "afos" / "inbox" / "2026-12-25"
    (day / "sub").mkdir(parents=True)
    (day / "ab12-index.html").write_bytes(HTML)
    (day / "cd34-other.png").write_bytes(PNG)
    (day / "sub" / "x.png").write_bytes(PNG)
    r = _post(port, "/api/opens", {"op": "request", "path": str(day / "ab12-index.html")})[1]
    base = r["href"].rsplit("/", 1)[0]
    assert _get(port, r["href"])[::2] == (200, HTML)
    for sub in ("/cd34-other.png", "/sub/x.png", "/b88.png"):
        st, _, raw = _get(port, base + sub)
        assert st in (403, 404) and PNG not in raw and HTML not in raw, (sub, st)


def test_the_pure_asset_lookup(tmp_path):
    (tmp_path / "a.html").write_bytes(HTML)
    (tmp_path / "b.png").write_bytes(PNG)
    o = opens.Opens(token=lambda: "id0")
    o.add("web", "a.html", "chat", None, path=str(tmp_path / "a.html"))
    assert o.asset("id0", "b.png") == (str(tmp_path / "b.png"), "image/png")
    assert o.asset("id0", "a.html") == (str(tmp_path / "a.html"), "text/html; charset=utf-8")
    assert o.asset("id0", "../x") == opens.REFUSED and o.asset("id0", "nope.png") is None and o.asset("zz", "b.png") is None
