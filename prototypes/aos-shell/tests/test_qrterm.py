"""aos/qrterm.py (CFG-1311 S1, design §3 and D6: the first passkey is enrolled from a QR code on the console) — a minimal QR
encoder (byte mode, EC level M, versions 1–10, no dependency) and its half-block terminal rendering; and tools/afos-enrol.py
`link --qr` plus the state-dir fix (design §1's footgun: the tool wrote the checkout's state/ while the unit ran
~/.local/state/afos).

The check is a small decoder written here from the spec, not from the encoder: format information (BCH), the function
patterns, unmasking, the zigzag read-out, de-interleaving, Reed-Solomon syndromes of every block, and the byte-mode
bitstream back to the input. A code that passes it is a code a phone reads."""
import importlib.util
import os
import subprocess
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
from aos import qrterm  # noqa: E402

CLI = os.path.join(os.path.dirname(HERE), "tools", "afos-enrol.py")

# ---- the spec's tables, kept here independently of the encoder's ------------------------------------------------------
# version → (ec codewords per block, [(blocks, data codewords per block), ...]) at level M (ISO 18004 table 9)
BLOCKS_M = {1: (10, [(1, 16)]), 2: (16, [(1, 28)]), 3: (26, [(1, 44)]), 4: (18, [(2, 32)]), 5: (24, [(2, 43)]),
            6: (16, [(4, 27)]), 7: (18, [(4, 31)]), 8: (22, [(2, 38), (2, 39)]), 9: (22, [(3, 36), (2, 37)]),
            10: (26, [(4, 43), (1, 44)])}
CAPACITY_M = {1: 14, 2: 26, 3: 42, 4: 62, 5: 84, 6: 106, 7: 122, 8: 152, 9: 180, 10: 213}   # bytes, byte mode
VERSION_INFO = {7: 0x07C94, 8: 0x085BC, 9: 0x09A99, 10: 0x0A4D3}   # the 18-bit version information words

# GF(256) with the QR primitive polynomial, built here
_EXP, _LOG = [0] * 512, [0] * 256
_x = 1
for _i in range(255):
    _EXP[_i], _LOG[_x] = _x, _i
    _x <<= 1
    if _x & 0x100:
        _x ^= 0x11D
for _i in range(255, 512):
    _EXP[_i] = _EXP[_i - 255]


def gmul(a, b):
    return 0 if a == 0 or b == 0 else _EXP[_LOG[a] + _LOG[b]]


def bch_ok(value, nbits, gen, gbits):
    """True when the nbits-wide value is a codeword of the BCH code with generator gen (gbits wide): remainder zero."""
    for i in range(nbits - 1, gbits - 2, -1):
        if value >> i & 1:
            value ^= gen << (i - (gbits - 1))
    return value == 0


# ---- the decoder -----------------------------------------------------------------------------------------------------

def function_mask(v):
    """Which modules are function patterns (finders, separators, timing, alignment, format, version, dark module)."""
    n = 4 * v + 17
    f = [[False] * n for _ in range(n)]
    for cx, cy in ((3, 3), (n - 4, 3), (3, n - 4)):   # finders with their separators
        for y in range(cy - 4, cy + 5):
            for x in range(cx - 4, cx + 5):
                if 0 <= x < n and 0 <= y < n:
                    f[y][x] = True
    for i in range(9):   # the format information beside the top-left finder (row 8 and column 8), timing crossing included
        f[8][i] = f[i][8] = True
    for i in range(n - 8, n):   # its second copy: row 8 under the top-right finder, column 8 beside the bottom-left (+ dark module)
        f[8][i] = f[i][8] = True
    for i in range(n):
        f[6][i] = f[i][6] = True
    centres = alignment_centres(v)
    for cy in centres:
        for cx in centres:
            if (cy, cx) in ((6, 6), (6, centres[-1]), (centres[-1], 6)):   # the three finder corners: no alignment pattern
                continue   # (the others on row/column 6 overlap the timing pattern and ARE drawn)
            for y in range(cy - 2, cy + 3):
                for x in range(cx - 2, cx + 3):
                    f[y][x] = True
    if v >= 7:
        for i in range(18):
            a, b = n - 11 + i % 3, i // 3
            f[b][a] = f[a][b] = True
    return f


def alignment_centres(v):
    if v == 1:
        return []
    num = v // 7 + 2
    step = 26 if v == 32 else (v * 4 + num * 2 + 1) // (num * 2 - 2) * 2
    out = [6]
    pos = 4 * v + 17 - 7
    for _ in range(num - 1):
        out.insert(1, pos)
        pos -= step
    return out


def read_format(m):
    n = len(m)
    bits1 = 0
    for i in range(6):
        bits1 |= m[8][i] << (14 - i)
    bits1 |= m[8][7] << 8 | m[8][8] << 7 | m[7][8] << 6
    for i in range(6):
        bits1 |= m[5 - i][8] << (5 - i)
    bits2 = 0
    for i in range(8):
        bits2 |= m[8][n - 1 - i] << i
    for i in range(8, 15):
        bits2 |= m[n - 15 + i][8] << i
    assert bits1 == bits2, "both copies of the format information agree"
    raw = bits1 ^ 0x5412
    assert bch_ok(raw, 15, 0x537, 11), "the format information is a valid BCH(15,5) word"
    return raw >> 13, (raw >> 10) & 7   # (ec level bits, mask)


def mask_bit(k, y, x):
    return [lambda: (x + y) % 2 == 0, lambda: y % 2 == 0, lambda: x % 3 == 0, lambda: (x + y) % 3 == 0,
            lambda: (x // 3 + y // 2) % 2 == 0, lambda: x * y % 2 + x * y % 3 == 0,
            lambda: (x * y % 2 + x * y % 3) % 2 == 0, lambda: ((x + y) % 2 + x * y % 3) % 2 == 0][k]()


def read_codewords(m, v, mask):
    """The zigzag read-out of the data region, unmasked: a list of codewords (the remainder bits dropped)."""
    n = len(m)
    f = function_mask(v)
    bits = []
    right = n - 1
    while right >= 1:
        if right == 6:
            right = 5
        for vert in range(n):
            for j in range(2):
                x = right - j
                upward = ((right + 1) & 2) == 0
                y = n - 1 - vert if upward else vert
                if not f[y][x]:
                    bits.append(int(m[y][x]) ^ int(mask_bit(mask, y, x)))
        right -= 2
    return [int("".join(map(str, bits[i:i + 8])), 2) for i in range(0, len(bits) - len(bits) % 8, 8)]


def deinterleave(cw, v):
    ec, groups = BLOCKS_M[v]
    lens = [k for cnt, k in groups for _ in range(cnt)]
    total = sum(lens) + ec * len(lens)
    assert len(cw) >= total, "every codeword is in the matrix"
    cw = cw[:total]
    data = [[] for _ in lens]
    it = iter(cw)
    for i in range(max(lens)):
        for b, k in enumerate(lens):
            if i < k:
                data[b].append(next(it))
    ecs = [[] for _ in lens]
    for i in range(ec):
        for b in range(len(lens)):
            ecs[b].append(next(it))
    return [d + e for d, e in zip(data, ecs)], ec, lens


def syndromes_zero(block, ec):
    for j in range(ec):
        acc = 0
        for c in block:
            acc = gmul(acc, _EXP[j]) ^ c
        if acc:
            return False
    return True


def decode(m):
    """The bytes a reader would see — after checking everything on the way."""
    n = len(m)
    v = (n - 17) // 4
    assert 4 * v + 17 == n and 1 <= v <= 10
    ecl, mask = read_format(m)
    assert ecl == 0, "EC level M"
    assert 0 <= mask <= 7
    blocks, ec, lens = deinterleave(read_codewords(m, v, mask), v)
    for b in blocks:
        assert syndromes_zero(b, ec), "Reed-Solomon syndromes zero: the EC codewords are right"
    data = [c for b, k in zip(blocks, lens) for c in b[:k]]
    bits = "".join(f"{c:08b}" for c in data)
    assert bits[:4] == "0100", "byte mode"
    cbits = 16 if v >= 10 else 8
    count = int(bits[4:4 + cbits], 2)
    body = bits[4 + cbits:4 + cbits + 8 * count]
    out = bytes(int(body[i:i + 8], 2) for i in range(0, len(body), 8))
    rest = bits[4 + cbits + 8 * count:]
    term = rest[:4]
    assert set(term) <= {"0"}, "a terminator (or none, when the data fills the capacity)"
    return out, v, data


def check_patterns(m, v):
    n = len(m)
    finder = [[1, 1, 1, 1, 1, 1, 1], [1, 0, 0, 0, 0, 0, 1], [1, 0, 1, 1, 1, 0, 1], [1, 0, 1, 1, 1, 0, 1],
              [1, 0, 1, 1, 1, 0, 1], [1, 0, 0, 0, 0, 0, 1], [1, 1, 1, 1, 1, 1, 1]]
    for oy, ox in ((0, 0), (0, n - 7), (n - 7, 0)):
        for y in range(7):
            for x in range(7):
                assert m[oy + y][ox + x] == bool(finder[y][x]), f"finder at ({oy},{ox})"
    assert not any(m[7][x] for x in range(8)) and not any(m[y][7] for y in range(8)), "separator around the top-left finder"
    assert not any(m[7][x] for x in range(n - 8, n)) and not any(m[y][n - 8] for y in range(8)), "separator top-right"
    assert not any(m[n - 8][x] for x in range(8)) and not any(m[y][7] for y in range(n - 8, n)), "separator bottom-left"
    for i in range(8, n - 8):
        assert m[6][i] == (i % 2 == 0) and m[i][6] == (i % 2 == 0), "timing patterns alternate, dark on even"
    assert m[4 * v + 9][8], "the dark module"
    if v >= 7:
        bits = 0
        for i in range(18):
            a, b = n - 11 + i % 3, i // 3
            assert m[b][a] == m[a][b], "both copies of the version information agree"
            bits |= m[b][a] << i
        assert bits == VERSION_INFO[v], "the version information word of the spec"
        assert bch_ok(bits, 18, 0x1F25, 13)


# ---- the encoder -----------------------------------------------------------------------------------------------------

@pytest.mark.parametrize("n,version", [(1, 1), (14, 1), (15, 2), (26, 2), (27, 3), (42, 3), (43, 4), (62, 4), (63, 5),
                                       (84, 5), (85, 6), (106, 6), (107, 7), (122, 7), (123, 8), (152, 8), (153, 9),
                                       (180, 9), (181, 10), (213, 10)])
def test_smallest_version_for_the_length(n, version):
    assert qrterm.version_for(n) == version
    m = qrterm.encode(b"a" * n)
    assert len(m) == 4 * version + 17 and all(len(row) == len(m) for row in m)


def test_too_long_is_refused():
    with pytest.raises(ValueError):
        qrterm.version_for(214)
    with pytest.raises(ValueError):
        qrterm.encode("x" * 214)
    with pytest.raises(ValueError):
        qrterm.encode("")


@pytest.mark.parametrize("n", [1, 7, 14, 15, 30, 42, 43, 62, 63, 84, 85, 100, 106, 107, 122, 123, 152, 153, 180, 181, 200, 213])
def test_roundtrip_through_the_decoder(n):
    payload = bytes((i * 37 + n) % 256 for i in range(n))
    m = qrterm.encode(payload)
    v = (len(m) - 17) // 4
    check_patterns(m, v)
    out, dv, data = decode(m)
    assert dv == v and out == payload
    ec, groups = BLOCKS_M[v]
    assert len(data) == sum(cnt * k for cnt, k in groups), "the data codeword count of the spec's table"


def test_padding_after_the_terminator():
    m = qrterm.encode(b"hi")
    out, v, data = decode(m)
    assert out == b"hi" and v == 1
    # 4 mode + 8 count + 16 data = 28 bits, 4 terminator → 32 bits = 4 codewords; then 0xEC, 0x11 alternate to 16
    assert data[4:] == [0xEC, 0x11] * 6


def test_an_enrol_link_as_the_server_prints_it():
    link = "https://afos.example.org/enrol#t=" + "A" * 43
    m = qrterm.encode(link)
    out, v, _ = decode(m)
    assert out.decode() == link and v == 5, "a 76-byte link is a version-5 code (37 modules) — readable on a console"


def test_encoding_is_deterministic_and_the_mask_is_the_lowest_penalty():
    a, b = qrterm.encode("same"), qrterm.encode("same")
    assert a == b
    _, mask = read_format(a)
    scores = [qrterm.penalty(qrterm.apply_mask(qrterm.unmasked("same"), k)) for k in range(8)]
    assert scores[mask] == min(scores), "the spec's choice: the mask whose pattern scores lowest"


def test_text_is_utf8():
    m = qrterm.encode("naïve ✓")
    out, _, _ = decode(m)
    assert out.decode("utf-8") == "naïve ✓"


# ---- the rendering ---------------------------------------------------------------------------------------------------

def unrender(text, invert=False):
    """The half-block text back to a matrix (quiet zone stripped)."""
    light, dark = ("█", " ") if not invert else (" ", "█")
    rows = []
    for line in text.split("\n"):
        top, bottom = [], []
        for ch in line:
            # ▀ draws the upper half in the foreground: on a dark terminal that is the LIGHT module on top, the dark one below
            t, b = {light: (False, False), dark: (True, True), "▀": (invert, not invert), "▄": (not invert, invert)}[ch]
            top.append(t)
            bottom.append(b)
        rows += [top, bottom]
    size = len(rows[0]) - 8
    return [r[4:4 + size] for r in rows[4:4 + size]]


def test_render_half_blocks_with_a_quiet_zone():
    m = qrterm.encode("render me")
    n = len(m)
    text = qrterm.render(m)
    lines = text.split("\n")
    assert len(lines) == (n + 9) // 2 and all(len(l) == n + 8 for l in lines), "two module rows per line, 4 modules of quiet zone (an odd count: the last line's lower half is quiet)"
    assert lines[0] == lines[1] == lines[-1] == lines[-2] == "█" * (n + 8), "the quiet zone is light (full blocks on a dark terminal)"
    assert all(l[:4] == "████" and l[-4:] == "████" for l in lines)
    assert unrender(text) == m
    assert unrender(qrterm.render(m, invert=True), invert=True) == m, "--qr-invert for a light terminal: the same code, colours swapped"


def test_render_ascii_fallback():
    m = qrterm.encode("ascii")
    n = len(m)
    text = qrterm.render(m, ascii=True)
    lines = text.split("\n")
    assert len(lines) == n + 8 and all(len(l) == 2 * (n + 8) for l in lines), "one line per module row, two characters per module"
    assert set("".join(lines)) <= {"#", " "}
    assert lines[0] == " " * (2 * (n + 8))
    got = [[lines[4 + y][2 * (4 + x):2 * (4 + x) + 2] == "##" for x in range(n)] for y in range(n)]
    assert got == m


# ---- tools/afos-enrol.py: --qr and the state dir ---------------------------------------------------------------------

def _cli(env, *args):
    return subprocess.run([sys.executable, CLI, *args], capture_output=True, text=True, env=env, timeout=60)


def test_link_qr_prints_a_code_that_decodes_to_the_link(tmp_path):
    env = dict(os.environ, AOS_STATE=str(tmp_path / "state"), AOS_PUBLIC_ORIGIN="https://afos.example.org", PYTHONIOENCODING="utf-8")
    r = _cli(env, "link", "--qr", "--label", "phone")
    assert r.returncode == 0, r.stderr
    url = [w for w in r.stdout.split() if w.startswith("https://")][0]
    assert url.startswith("https://afos.example.org/enrol#t=")
    qr = [l for l in r.stdout.split("\n") if l and set(l) <= set("█▀▄ ") and "█" in l]
    assert len(qr) >= 20, "the code's lines are in the output"
    out, _, _ = decode(unrender("\n".join(qr)))
    assert out.decode() == url, "the code IS the link"
    assert "state" in r.stderr and str(tmp_path / "state") in r.stderr, "says which state dir the token went to (the footgun)"
    r = _cli(env, "link", "--qr", "--qr-invert")
    assert r.returncode == 0 and "▀" in r.stdout or "▄" in r.stdout
    r = _cli(env, "link")
    assert r.returncode == 0 and "█" not in r.stdout, "no --qr, no code"


def _load_cli_module():
    spec = importlib.util.spec_from_file_location("afos_enrol", CLI)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def test_state_dir_follows_the_installed_unit(tmp_path):
    mod = _load_cli_module()
    home, xdg = tmp_path / "home", tmp_path / "home" / ".config"
    unit = xdg / "systemd" / "user" / "afos.service"
    env = {"HOME": str(home)}
    assert mod.default_state_dir(env) == os.path.join(os.path.dirname(os.path.dirname(CLI)), "state"), \
        "no unit installed: the checkout's state/, as the server run by hand"
    unit.parent.mkdir(parents=True)
    unit.write_text("[Service]\nExecStart=/usr/bin/python3 %h/cfg-agent-fleet/prototypes/aos-shell/server.py --port 8431 --state-dir %h/.local/state/afos\n")
    assert mod.default_state_dir(env) == str(home / ".local" / "state" / "afos"), "the unit's --state-dir, %h expanded"
    env["XDG_CONFIG_HOME"] = str(tmp_path / "other")
    assert mod.default_state_dir(env) == os.path.join(os.path.dirname(os.path.dirname(CLI)), "state"), "XDG_CONFIG_HOME is where the unit is looked for"
    env["AOS_STATE"] = "/elsewhere"
    assert mod.default_state_dir(env) == "/elsewhere", "AOS_STATE wins over the unit"
    # and through the CLI: no AOS_STATE, the unit installed under HOME → the token lands in the unit's state dir
    cenv = {k: v for k, v in os.environ.items() if k not in ("AOS_STATE", "XDG_CONFIG_HOME")}
    cenv.update(HOME=str(home), AOS_PUBLIC_ORIGIN="https://afos.example.org")
    r = _cli(cenv, "link")
    assert r.returncode == 0, r.stderr
    assert (home / ".local" / "state" / "afos" / "auth" / "enrol.json").exists(), "written where the unit's server reads"
    assert str(home / ".local" / "state" / "afos") in r.stderr
