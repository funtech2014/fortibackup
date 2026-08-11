"""Generates the static backdrop images used by the login screen.

Pure-stdlib PNG writer (zlib + struct) so no Pillow dependency is needed.
Run:  python tool/gen_login_bg.py
"""

import math
import os
import random
import struct
import zlib

OUT_DIR = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "assets", "images"
)

# 4x4 Bayer matrix, scaled to about +/-1.5 levels. Ordered dithering hides the
# banding a smooth gradient would otherwise show, without the random noise that
# would wreck PNG compression.
BAYER = (
    (-1.5, 0.5, -1.0, 1.0),
    (1.25, -1.25, 0.75, -0.75),
    (-0.75, 1.0, -1.5, 0.25),
    (1.5, -0.5, 1.25, -1.25),
)


def write_png(path, width, height, rows, channels=3):
    """rows: list of bytearray, each width*channels bytes (RGB or RGBA, 8bpc).

    Each scanline uses the Sub filter, so a horizontally smooth image reduces to
    near-zero residuals and compresses roughly 20x smaller than unfiltered.
    """
    stride = width * channels
    raw = bytearray()
    for row in rows:
        raw.append(1)  # filter type 1 (Sub)
        line = bytearray(stride)
        line[0:channels] = row[0:channels]
        for i in range(channels, stride):
            line[i] = (row[i] - row[i - channels]) & 0xFF
        raw.extend(line)

    def chunk(tag, data):
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    color_type = 6 if channels == 4 else 2
    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, color_type, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 9))
    png += chunk(b"IEND", b"")

    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as fh:
        fh.write(png)
    print("wrote %s (%dx%d, %.1f KB)" % (path, width, height, len(png) / 1024.0))


def clamp(v, lo=0.0, hi=1.0):
    return lo if v < lo else (hi if v > hi else v)


def smoothstep(edge0, edge1, x):
    t = clamp((x - edge0) / (edge1 - edge0))
    return t * t * (3 - 2 * t)


# --- aurora backdrop ---------------------------------------------------------

# Radial light sources: (cx, cy, radius, (r, g, b), intensity)
GLOWS = (
    (0.16, 0.18, 0.55, (0, 229, 199), 0.85),   # signal cyan, top-left
    (0.78, 0.72, 0.60, (61, 156, 255), 0.55),  # info blue, bottom-right
    (0.62, 0.06, 0.42, (110, 86, 255), 0.38),  # indigo, top-right
    (0.05, 0.92, 0.45, (11, 107, 96), 0.50),   # deep teal, bottom-left
    (0.45, 0.48, 0.70, (18, 60, 82), 0.45),    # broad centre lift
)

BASE_TOP = (7, 11, 18)
BASE_BOTTOM = (3, 5, 9)


def build_backdrop(width, height):
    rows = []
    aspect = width / float(height)
    for y in range(height):
        v = y / float(height - 1)
        bayer_row = BAYER[y & 3]
        row = bytearray(width * 3)
        # vertical base gradient
        br = BASE_TOP[0] + (BASE_BOTTOM[0] - BASE_TOP[0]) * v
        bg = BASE_TOP[1] + (BASE_BOTTOM[1] - BASE_TOP[1]) * v
        bb = BASE_TOP[2] + (BASE_BOTTOM[2] - BASE_TOP[2]) * v
        # per-row terms
        band = math.exp(-((v - 0.62) ** 2) / 0.006)
        for x in range(width):
            u = x / float(width - 1)
            r, g, b = br, bg, bb

            for cx, cy, rad, (gr, gg, gb), inten in GLOWS:
                dx = (u - cx) * aspect
                dy = v - cy
                d = math.sqrt(dx * dx + dy * dy) / rad
                if d < 1.0:
                    f = (1.0 - d) ** 2 * inten
                    r += gr * f
                    g += gg * f
                    b += gb * f

            # soft diagonal light beams
            beam = math.sin((u * 2.4 + v * 1.7) * math.pi * 1.15)
            if beam > 0:
                beam **= 6
                r += 10 * beam
                g += 26 * beam
                b += 30 * beam

            # faint horizon glow
            r += 6 * band
            g += 20 * band
            b += 24 * band

            # vignette
            dxv = (u - 0.5) * 1.25
            dyv = (v - 0.5) * 1.25
            vig = 1.0 - clamp(math.sqrt(dxv * dxv + dyv * dyv) * 0.95) ** 2 * 0.72
            r *= vig
            g *= vig
            b *= vig

            n = bayer_row[x & 3]
            i = x * 3
            row[i] = int(clamp(r + n, 0, 255))
            row[i + 1] = int(clamp(g + n, 0, 255))
            row[i + 2] = int(clamp(b + n, 0, 255))
        rows.append(row)
    return rows


# --- topographic contour overlay --------------------------------------------


def _lattice(seed, gw, gh):
    rnd = random.Random(seed)
    return [[rnd.random() for _ in range(gw + 1)] for _ in range(gh + 1)]


def _value_noise(lat, gw, gh, u, v):
    fx = u * gw
    fy = v * gh
    x0 = int(fx)
    y0 = int(fy)
    tx = fx - x0
    ty = fy - y0
    tx = tx * tx * (3 - 2 * tx)
    ty = ty * ty * (3 - 2 * ty)
    x1 = min(x0 + 1, gw)
    y1 = min(y0 + 1, gh)
    a = lat[y0][x0] + (lat[y0][x1] - lat[y0][x0]) * tx
    b = lat[y1][x0] + (lat[y1][x1] - lat[y1][x0]) * tx
    return a + (b - a) * ty


# Contour lines are drawn in this tint; alpha carries the line intensity so the
# texture can be composited straight over the backdrop with normal blending.
CONTOUR_RGB = (150, 255, 238)


def build_contours(width, height):
    octaves = (
        (_lattice(11, 4, 3), 4, 3, 0.62),
        (_lattice(29, 9, 6), 9, 6, 0.26),
        (_lattice(47, 18, 12), 18, 12, 0.12),
    )
    rows = []
    for y in range(height):
        v = y / float(height - 1)
        row = bytearray(width * 4)
        for x in range(width):
            u = x / float(width - 1)
            n = 0.0
            for lat, gw, gh, amp in octaves:
                n += _value_noise(lat, gw, gh, u, v) * amp

            # isoline extraction -> thin glowing contour rings
            f = n * 26.0
            line = abs(f - math.floor(f) - 0.5) * 2.0
            alpha = smoothstep(0.80, 0.99, line) * 235.0

            # fade contours near the centre so overlaid text stays readable
            alpha *= clamp(abs(u - 0.5) * 2.0) * 0.7 + 0.3
            # and fade the very top/bottom so the texture has no hard seams
            alpha *= smoothstep(0.0, 0.14, v) * (1.0 - smoothstep(0.86, 1.0, v))

            i = x * 4
            row[i] = CONTOUR_RGB[0]
            row[i + 1] = CONTOUR_RGB[1]
            row[i + 2] = CONTOUR_RGB[2]
            row[i + 3] = int(clamp(alpha, 0, 255))
        rows.append(row)
    return rows


if __name__ == "__main__":
    write_png(
        os.path.join(OUT_DIR, "login_backdrop.png"), 1024, 640, build_backdrop(1024, 640)
    )
    write_png(
        os.path.join(OUT_DIR, "login_contours.png"),
        768,
        480,
        build_contours(768, 480),
        channels=4,
    )
