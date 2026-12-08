#!/usr/bin/env python3
"""A small QR code writer (byte mode, error correction L, versions 1 to 14: up to 458 bytes), standard library only.
Made for WireGuard client configs, which the WireGuard phone apps import by scanning (docs/vpn.md).

    scripts/qrmini.py FILE [--png OUT.png] [--no-terminal]      print FILE as a QR code and/or write a PNG
    from qrmini import make; rows = make(b"text")             a list of rows of booleans (True = dark)

The code is checked by decoding its PNG with macOS Vision (tests/test_vpn_add.py does it when it can)."""
import struct, sys, zlib

# (total codewords, ec codewords per block, [(blocks, data codewords per block), ...]) per version, level L
_L = {1: (26, 7, [(1, 19)]), 2: (44, 10, [(1, 34)]), 3: (70, 15, [(1, 55)]), 4: (100, 20, [(1, 80)]), 5: (134, 26, [(1, 108)]),
      6: (172, 18, [(2, 68)]), 7: (196, 20, [(2, 78)]), 8: (242, 24, [(2, 97)]), 9: (292, 30, [(2, 116)]),
      10: (346, 18, [(2, 68), (2, 69)]), 11: (404, 20, [(4, 81)]), 12: (466, 24, [(2, 92), (2, 93)]), 13: (532, 26, [(4, 107)]),
      14: (581, 30, [(3, 115), (1, 116)])}
_ALIGN = {1: [], 2: [6, 18], 3: [6, 22], 4: [6, 26], 5: [6, 30], 6: [6, 34], 7: [6, 22, 38], 8: [6, 24, 42], 9: [6, 26, 46],
          10: [6, 28, 50], 11: [6, 30, 54], 12: [6, 32, 58], 13: [6, 34, 62], 14: [6, 26, 46, 66]}
_EXP, _LOG = [0] * 512, [0] * 256
_x = 1
for _i in range(255):
    _EXP[_i] = _x; _LOG[_x] = _i
    _x <<= 1
    if _x & 0x100: _x ^= 0x11D
for _i in range(255, 512): _EXP[_i] = _EXP[_i - 255]


def _mul(a, b): return 0 if a == 0 or b == 0 else _EXP[_LOG[a] + _LOG[b]]


def _rs(data, n):
    """The n Reed-Solomon check codewords of data."""
    gen = [1]
    for i in range(n):
        nxt = [0] * (len(gen) + 1)
        for j, c in enumerate(gen):
            nxt[j] ^= c; nxt[j + 1] ^= _mul(c, _EXP[i])
        gen = nxt
    rem = [0] * n
    for b in data:
        f = b ^ rem[0]; rem = rem[1:] + [0]
        for j in range(n): rem[j] ^= _mul(gen[j + 1], f)
    return rem


def _bits(value, n): return [(value >> i) & 1 for i in range(n - 1, -1, -1)]


def capacity(version):
    data = sum(b * d for b, d in _L[version][2])
    return (data * 8 - 4 - (8 if version < 10 else 16)) // 8


def make(data):
    if isinstance(data, str): data = data.encode()
    version = next((v for v in _L if capacity(v) >= len(data)), None)
    if version is None: raise ValueError("too much text for a QR code (%d bytes, at most %d)" % (len(data), capacity(14)))
    total, ec, groups = _L[version]
    ncw = sum(b * d for b, d in groups)
    bits = _bits(4, 4) + _bits(len(data), 8 if version < 10 else 16)
    for byte in data: bits += _bits(byte, 8)
    bits += [0] * min(4, ncw * 8 - len(bits))
    bits += [0] * (-len(bits) % 8)
    cws = [int("".join(map(str, bits[i:i + 8])), 2) for i in range(0, len(bits), 8)]
    pad = [0xEC, 0x11]
    while len(cws) < ncw: cws.append(pad[(len(cws) - len(bits) // 8) % 2])
    blocks, pos = [], 0
    for nb, d in groups:
        for _ in range(nb): blocks.append(cws[pos:pos + d]); pos += d
    ecs = [_rs(b, ec) for b in blocks]
    out = []
    for i in range(max(len(b) for b in blocks)):
        out += [b[i] for b in blocks if i < len(b)]
    for i in range(ec): out += [e[i] for e in ecs]
    allbits = []
    for c in out: allbits += _bits(c, 8)
    size = 17 + 4 * version
    m = [[False] * size for _ in range(size)]
    fn = [[False] * size for _ in range(size)]

    def setf(x, y, dark):
        m[y][x] = bool(dark); fn[y][x] = True

    for i in range(size):
        setf(6, i, i % 2 == 0); setf(i, 6, i % 2 == 0)
    for cx, cy in ((3, 3), (size - 4, 3), (3, size - 4)):
        for dy in range(-4, 5):
            for dx in range(-4, 5):
                x, y = cx + dx, cy + dy
                if 0 <= x < size and 0 <= y < size:
                    d = max(abs(dx), abs(dy)); setf(x, y, d not in (2, 4))
    pos_ = _ALIGN[version]
    for i, cy in enumerate(pos_):
        for j, cx in enumerate(pos_):
            if (i == 0 and j == 0) or (i == 0 and j == len(pos_) - 1) or (i == len(pos_) - 1 and j == 0): continue
            for dy in range(-2, 3):
                for dx in range(-2, 3): setf(cx + dx, cy + dy, max(abs(dx), abs(dy)) != 1)

    def format_bits(mask):
        data5 = (1 << 3) | mask            # level L is 01
        rem = data5
        for _ in range(10): rem = (rem << 1) ^ ((rem >> 9) * 0x537)
        return ((data5 << 10) | rem) ^ 0x5412

    def draw_format(mask, grid=None):
        grid = grid if grid is not None else m
        def put(x, y, dark): grid[y][x] = bool(dark); fn[y][x] = True
        b = format_bits(mask); g = lambda i: (b >> i) & 1
        for i in range(0, 6): put(8, i, g(i))
        put(8, 7, g(6)); put(8, 8, g(7)); put(7, 8, g(8))
        for i in range(9, 15): put(14 - i, 8, g(i))
        for i in range(0, 8): put(size - 1 - i, 8, g(i))
        for i in range(8, 15): put(8, size - 15 + i, g(i))
        put(8, size - 8, True)

    draw_format(0)
    if version >= 7:
        rem = version
        for _ in range(12): rem = (rem << 1) ^ ((rem >> 11) * 0x1F25)
        vb = version << 12 | rem
        for i in range(18):
            a, b = size - 11 + i % 3, i // 3
            setf(a, b, (vb >> i) & 1); setf(b, a, (vb >> i) & 1)
    # the data, in the zigzag
    i, up, x = 0, True, size - 1
    cells = []
    while x > 0:
        if x == 6: x -= 1
        rows = range(size - 1, -1, -1) if up else range(size)
        for y in rows:
            for dx in (0, 1):
                if not fn[y][x - dx]: cells.append((x - dx, y))
        up = not up; x -= 2
    for k, (cx, cy) in enumerate(cells): m[cy][cx] = bool(allbits[k]) if k < len(allbits) else False
    masks = [lambda x, y: (x + y) % 2 == 0, lambda x, y: y % 2 == 0, lambda x, y: x % 3 == 0, lambda x, y: (x + y) % 3 == 0,
             lambda x, y: (x // 3 + y // 2) % 2 == 0, lambda x, y: x * y % 2 + x * y % 3 == 0,
             lambda x, y: (x * y % 2 + x * y % 3) % 2 == 0, lambda x, y: ((x + y) % 2 + x * y % 3) % 2 == 0]
    best = None
    for mask in range(8):
        t = [row[:] for row in m]
        for (cx, cy) in cells:
            if masks[mask](cx, cy): t[cy][cx] = not t[cy][cx]
        draw_format(mask, t)
        sc = _penalty(t)
        if best is None or sc < best[0]: best = (sc, mask, t)
    _, mask, m = best
    return m


def _penalty(m):
    n = len(m); score = 0
    for grid in (m, [list(r) for r in zip(*m)]):
        for row in grid:
            run, prev = 1, row[0]
            for v in row[1:]:
                if v == prev: run += 1
                else:
                    if run >= 5: score += run - 2
                    run, prev = 1, v
            if run >= 5: score += run - 2
            s = "".join("1" if v else "0" for v in row)
            score += 40 * (s.count("10111010000") + s.count("00001011101"))
    for y in range(n - 1):
        for x in range(n - 1):
            if m[y][x] == m[y][x + 1] == m[y + 1][x] == m[y + 1][x + 1]: score += 3
    dark = sum(sum(r) for r in m)
    score += (abs(dark * 20 - n * n * 10) // (n * n)) * 10
    return score


def terminal(m, quiet=2):
    """The code as text, two rows to a line with half blocks; dark on a light ground, whatever the terminal's colours."""
    n = len(m); size = n + 2 * quiet
    g = lambda x, y: m[y - quiet][x - quiet] if quiet <= x < n + quiet and quiet <= y < n + quiet else False
    lines = []
    for y in range(0, size, 2):
        line = ""
        for x in range(size):
            top, bot = g(x, y), g(x, y + 1) if y + 1 < size else False
            line += {(False, False): "█", (True, False): "▄", (False, True): "▀", (True, True): " "}[(top, bot)]
        lines.append(line)
    return "\n".join(lines)


def png(m, scale=8, quiet=4):
    n = len(m); size = (n + 2 * quiet) * scale
    raw = bytearray()
    for y in range(size):
        raw.append(0)
        my = y // scale - quiet
        for x in range(size):
            mx = x // scale - quiet
            raw.append(0 if 0 <= mx < n and 0 <= my < n and m[my][mx] else 255)
    def chunk(t, d):
        c = struct.pack(">I", len(d)) + t + d
        return c + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 0, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b"")


if __name__ == "__main__":
    a = sys.argv[1:]
    if not a: sys.exit(__doc__)
    text = open(a[0], "rb").read() if a[0] != "-" else sys.stdin.buffer.read()
    m = make(text.strip() + b"\n")
    if "--png" in a: open(a[a.index("--png") + 1], "wb").write(png(m))
    if "--no-terminal" not in a: print(terminal(m))
