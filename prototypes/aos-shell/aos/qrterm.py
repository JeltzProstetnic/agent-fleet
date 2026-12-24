"""A minimal QR encoder for the console (CFG-1311 S1, design §3 and D6: the first passkey is enrolled from a QR code shown on
the console, LAN only): byte mode, error correction level M, versions 1–10 (up to 213 bytes — an enrol link is ~80), no
dependency. Rendered with half-block characters, two module rows per line, so a 37-module code is 23 lines.

The spec's tables are here for level M only (ISO/IEC 18004: the block structure per version); everything else — the
Reed-Solomon code over GF(256), the BCH format and version words, the function patterns, the zigzag placement, the eight masks
and their penalty score — is computed. tests/test_qrterm.py checks the output with a decoder written from the spec."""

# version → (EC codewords per block, ((blocks, data codewords per block), ...)) at level M
EC_M = {1: (10, ((1, 16),)), 2: (16, ((1, 28),)), 3: (26, ((1, 44),)), 4: (18, ((2, 32),)), 5: (24, ((2, 43),)),
        6: (16, ((4, 27),)), 7: (18, ((4, 31),)), 8: (22, ((2, 38), (2, 39))), 9: (22, ((3, 36), (2, 37))),
        10: (26, ((4, 43), (1, 44)))}
MAX_VERSION = max(EC_M)
PAD = (0xEC, 0x11)

# GF(256) with the QR primitive polynomial x^8 + x^4 + x^3 + x^2 + 1
_EXP, _LOG = [0] * 512, [0] * 256
_x = 1
for _i in range(255):
    _EXP[_i], _LOG[_x] = _x, _i
    _x <<= 1
    if _x & 0x100:
        _x ^= 0x11D
for _i in range(255, 512):
    _EXP[_i] = _EXP[_i - 255]


def _gmul(a, b):
    return 0 if a == 0 or b == 0 else _EXP[_LOG[a] + _LOG[b]]


def _rs_generator(n):
    g = [1]
    for i in range(n):
        g = [(g[j] if j < len(g) else 0) ^ (_gmul(g[j - 1], _EXP[i]) if j else 0) for j in range(len(g) + 1)]
    return g


def _rs_ec(data, n):
    """The n Reed-Solomon error-correction codewords of a data block."""
    gen = _rs_generator(n)
    rem = list(data) + [0] * n
    for i in range(len(data)):
        c = rem[i]
        if c:
            for j in range(1, len(gen)):
                rem[i + j] ^= _gmul(gen[j], c)
    return rem[len(data):]


def data_codewords(v):
    return sum(cnt * k for cnt, k in EC_M[v][1])


def capacity(v):
    """Bytes of byte-mode data a version holds at level M: the data bits less mode (4) and count (8, or 16 from version 10)."""
    return (data_codewords(v) * 8 - 4 - (16 if v >= 10 else 8)) // 8


def version_for(n):
    for v in range(1, MAX_VERSION + 1):
        if n <= capacity(v):
            return v
    raise ValueError(f"{n} bytes do not fit a version-{MAX_VERSION} code at level M ({capacity(MAX_VERSION)} at most)")


def _codewords(data, v):
    """Mode, count, the bytes, terminator, pad bytes; blocks; their EC words; both interleaved as the spec places them."""
    ec, groups = EC_M[v]
    ncw = data_codewords(v)
    bits = []

    def put(val, n):
        bits.extend((val >> (n - 1 - i)) & 1 for i in range(n))
    put(0b0100, 4)
    put(len(data), 16 if v >= 10 else 8)
    for b in data:
        put(b, 8)
    put(0, min(4, ncw * 8 - len(bits)))
    while len(bits) % 8:
        bits.append(0)
    cw = [int("".join(map(str, bits[i:i + 8])), 2) for i in range(0, len(bits), 8)]
    cw += [PAD[i % 2] for i in range(ncw - len(cw))]
    blocks, pos = [], 0
    for cnt, k in groups:
        for _ in range(cnt):
            blocks.append(cw[pos:pos + k])
            pos += k
    ecs = [_rs_ec(b, ec) for b in blocks]
    out = [b[i] for i in range(max(len(b) for b in blocks)) for b in blocks if i < len(b)]
    out += [e[i] for i in range(ec) for e in ecs]
    return out


def _format_bits(mask, ecl=0b00):
    data = ecl << 3 | mask
    rem = data
    for _ in range(10):
        rem = (rem << 1) ^ ((rem >> 9) * 0x537)
    return ((data << 10) | rem) ^ 0x5412


def _version_bits(v):
    rem = v
    for _ in range(12):
        rem = (rem << 1) ^ ((rem >> 11) * 0x1F25)
    return v << 12 | rem


def alignment_centres(v):
    if v == 1:
        return []
    num = v // 7 + 2
    step = 26 if v == 32 else (v * 4 + num * 2 + 1) // (num * 2 - 2) * 2
    out, pos = [6], 4 * v + 17 - 7
    for _ in range(num - 1):
        out.insert(1, pos)
        pos -= step
    return out


def _format_positions(n):
    """For bit i (0 = LSB) of the format word: its module in the first copy (around the top-left finder) and the second."""
    first = [(i, 8) for i in range(6)] + [(7, 8), (8, 8), (8, 7)] + [(8, 5 - i) for i in range(6)]
    second = [(8, n - 1 - i) for i in range(8)] + [(n - 15 + i, 8) for i in range(8, 15)]
    return list(zip(first, second))


class Grid:
    """The matrix (m: True = dark) and which modules are function patterns (f), the data placed and not yet masked."""

    def __init__(self, v):
        self.v, self.n = v, 4 * v + 17
        self.m = [[False] * self.n for _ in range(self.n)]
        self.f = [[False] * self.n for _ in range(self.n)]

    def set(self, y, x, dark):
        if 0 <= y < self.n and 0 <= x < self.n:
            self.m[y][x], self.f[y][x] = dark, True

    def functions(self):
        n = self.n
        for i in range(n):   # timing patterns, dark on even
            self.set(6, i, i % 2 == 0)
            self.set(i, 6, i % 2 == 0)
        for cy, cx in ((3, 3), (3, n - 4), (n - 4, 3)):   # finders with their light separator ring
            for dy in range(-4, 5):
                for dx in range(-4, 5):
                    d = max(abs(dy), abs(dx))
                    self.set(cy + dy, cx + dx, d not in (2, 4))
        centres = alignment_centres(self.v)
        for i, cy in enumerate(centres):
            for j, cx in enumerate(centres):
                if (i == 0 and j in (0, len(centres) - 1)) or (j == 0 and i == len(centres) - 1):
                    continue
                for dy in range(-2, 3):
                    for dx in range(-2, 3):
                        self.set(cy + dy, cx + dx, max(abs(dy), abs(dx)) != 1)
        for a, b in _format_positions(n):   # reserved, written by apply_mask
            self.set(*a, False)
            self.set(*b, False)
        self.set(n - 8, 8, True)   # the dark module
        if self.v >= 7:
            bits = _version_bits(self.v)
            for i in range(18):
                a, b = n - 11 + i % 3, i // 3
                self.set(b, a, bool(bits >> i & 1))
                self.set(a, b, bool(bits >> i & 1))

    def place(self, cw):
        """The codewords' bits along the zigzag: columns in pairs from the right, up then down, skipping the timing column."""
        n, bits, k = self.n, len(cw) * 8, 0
        right = n - 1
        while right >= 1:
            if right == 6:
                right = 5
            for vert in range(n):
                for j in range(2):
                    x = right - j
                    y = n - 1 - vert if ((right + 1) & 2) == 0 else vert
                    if not self.f[y][x] and k < bits:
                        self.m[y][x] = bool(cw[k >> 3] >> (7 - (k & 7)) & 1)
                        k += 1
            right -= 2


def _mask_bit(k, y, x):
    if k == 0:
        return (x + y) % 2 == 0
    if k == 1:
        return y % 2 == 0
    if k == 2:
        return x % 3 == 0
    if k == 3:
        return (x + y) % 3 == 0
    if k == 4:
        return (x // 3 + y // 2) % 2 == 0
    if k == 5:
        return x * y % 2 + x * y % 3 == 0
    if k == 6:
        return (x * y % 2 + x * y % 3) % 2 == 0
    return ((x + y) % 2 + x * y % 3) % 2 == 0


def unmasked(data):
    """The grid with the data placed and no mask applied (the format area blank)."""
    if isinstance(data, str):
        data = data.encode("utf-8")
    if not data:
        raise ValueError("nothing to encode")
    v = version_for(len(data))
    g = Grid(v)
    g.functions()
    g.place(_codewords(data, v))
    return g


def apply_mask(g, k):
    """A copy of the grid's matrix with mask k over the data modules and the format word for k written in."""
    n = g.n
    m = [[g.m[y][x] ^ (not g.f[y][x] and _mask_bit(k, y, x)) for x in range(n)] for y in range(n)]
    bits = _format_bits(k)
    for i, (a, b) in enumerate(_format_positions(n)):
        m[a[0]][a[1]] = m[b[0]][b[1]] = bool(bits >> i & 1)
    return m


def penalty(m):
    """The spec's four penalty rules (N1 3, N2 3, N3 40, N4 10): runs, 2x2 blocks, finder-like patterns, dark proportion."""
    n, score = len(m), 0
    for lines in (m, [list(c) for c in zip(*m)]):
        for line in lines:
            run = 1
            for i in range(1, n):
                if line[i] == line[i - 1]:
                    run += 1
                    continue
                score += 3 + run - 5 if run >= 5 else 0
                run = 1
            score += 3 + run - 5 if run >= 5 else 0
            s = "".join("1" if c else "0" for c in line)
            score += 40 * (s.count("10111010000") + s.count("00001011101"))
    for y in range(n - 1):
        for x in range(n - 1):
            if m[y][x] == m[y][x + 1] == m[y + 1][x] == m[y + 1][x + 1]:
                score += 3
    dark, total = sum(map(sum, m)), n * n
    return score + 10 * ((abs(dark * 20 - total * 10) + total - 1) // total - 1)


def encode(data):
    """The QR matrix (rows of booleans, True = dark) for the text or bytes, with the lowest-penalty mask."""
    g = unmasked(data)
    return min((apply_mask(g, k) for k in range(8)), key=penalty)


def render(m, invert=False, ascii=False):
    """The matrix as text with a 4-module quiet zone. Half blocks: light modules are the terminal's foreground (full
    blocks), dark ones its background — right on a dark terminal, as qrencode's UTF8 output; `invert` for a light one.
    `ascii`: one line per module row, two characters per module ('##' dark), for a console without UTF-8."""
    n, q = len(m), 4
    size = n + 2 * q

    def dark(y, x):
        return 0 <= y - q < n and 0 <= x - q < n and m[y - q][x - q]
    if ascii:
        return "\n".join("".join("##" if dark(y, x) else "  " for x in range(size)) for y in range(size))
    chars = {(False, False): "█", (True, True): " ", (False, True): "▀", (True, False): "▄"}
    if invert:
        chars = {k: {"█": " ", " ": "█", "▀": "▄", "▄": "▀"}[c] for k, c in chars.items()}
    return "\n".join("".join(chars[(dark(y, x), dark(y + 1, x))] for x in range(size)) for y in range(0, size, 2))
