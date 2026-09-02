#!/usr/bin/env python3
"""Generates the FortiBackup app icons, replacing Flutter's default logo.

One vector-ish shield mark, rendered at every size the two platforms want:

  web/favicon.png                    16/32/48 - browser tab
  web/icons/Icon-192.png             PWA
  web/icons/Icon-512.png             PWA
  web/icons/Icon-maskable-192.png    PWA, content inside the safe zone
  web/icons/Icon-maskable-512.png    PWA, content inside the safe zone
  windows/runner/resources/app_icon.ico   taskbar + title bar + explorer

Brand comes from lib/theme/app_theme.dart: a cyan -> violet ramp
(#00E5C7 -> #7C6CFF) on the near-black canvas (#06090F), and the shield the
console already uses as its mark (Icons.shield_outlined).

Everything is drawn at 4x and downsampled with LANCZOS, because the shield's
diagonal shoulders and the notch in the checkmark alias badly if rasterised
directly at 16 or 32 px.

Usage:  python tool/gen_app_icons.py
"""

from __future__ import annotations

from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent

CANVAS = (11, 16, 23)          # #0B1017  surfaceLow
ACCENT = (0, 229, 199)         # #00E5C7  signal cyan
ACCENT_ALT = (124, 108, 255)   # #7C6CFF  violet
SS = 4                         # supersampling factor


def lerp(a: tuple[int, int, int], b: tuple[int, int, int], t: float):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(3))


def gradient(size: int, top: tuple, bottom: tuple, shape=None):
    """Cyan (top-left) -> violet (bottom-right) ramp across `shape`.

    The ramp is normalised over the diagonal extent of the polygon actually
    being filled, not over its bounding box. A shield tapers to a centre
    point, so its filled pixels never reach the bottom-right corner of its
    bbox - normalising there caps the ramp at about 75% and the mark reads
    cyan-to-blue with the violet end never appearing at all.
    """
    img = Image.new("RGB", (size, size))
    px = img.load()
    if shape:
        diag = [p[0] + p[1] for p in shape]
        lo, hi = min(diag), max(diag)
    else:
        lo, hi = 0, 2 * (size - 1)
    span = max(hi - lo, 1e-6)
    for y in range(size):
        for x in range(size):
            t = (x + y - lo) / span
            px[x, y] = lerp(top, bottom, min(1.0, max(0.0, t)))
    return img


def _quad(p0, p1, p2, steps: int):
    """Samples a quadratic bezier, used for the shield's lower curves."""
    out = []
    for i in range(steps + 1):
        t = i / steps
        u = 1 - t
        out.append((u * u * p0[0] + 2 * u * t * p1[0] + t * t * p2[0],
                    u * u * p0[1] + 2 * u * t * p1[1] + t * t * p2[1]))
    return out


def shield_polygon(size: int, inset: float):
    """A heater shield: flat top, straight flanks, curved sweep to a point.

    Built from beziers rather than straight segments because the earlier
    all-polygon version read as a pentagon at icon sizes - the eye needs the
    concave sweep from flank to tip to recognise it as a shield.
    """
    w = size * (1 - 2 * inset)
    x0, y0 = size * inset, size * inset
    cx = x0 + w / 2

    top = y0
    tip = y0 + w * 1.10
    flank = y0 + w * 0.52          # where the straight sides end
    left, right = x0, x0 + w
    r = w * 0.10                   # shoulder radius

    pts = [(left + r, top), (right - r, top)]
    # top-right shoulder
    pts += _quad((right - r, top), (right, top), (right, top + r), 8)
    pts.append((right, flank))
    # right flank sweeping into the tip
    pts += _quad((right, flank), (right - w * 0.02, tip - w * 0.30),
                 (cx, tip), 16)
    # left side, mirrored
    pts += _quad((cx, tip), (left + w * 0.02, tip - w * 0.30),
                 (left, flank), 16)
    pts.append((left, top + r))
    pts += _quad((left, top + r), (left, top), (left + r, top), 8)
    return pts


def draw_mark(size: int, safe: float = 1.0, rounded_bg: bool = True):
    """Renders the icon at `size` px. `safe` shrinks the mark for maskable."""
    s = size * SS
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)

    # background plate
    if rounded_bg:
        d.rounded_rectangle([0, 0, s - 1, s - 1], radius=int(s * 0.22),
                            fill=CANVAS + (255,))
    else:
        d.rectangle([0, 0, s - 1, s - 1], fill=CANVAS + (255,))

    # shield, gradient-filled via a mask
    inset = (1 - 0.62 * safe) / 2
    poly = shield_polygon(s, inset)
    mask = Image.new("L", (s, s), 0)
    ImageDraw.Draw(mask).polygon(poly, fill=255)
    ramp = gradient(s, ACCENT, ACCENT_ALT, shape=poly)
    img.paste(ramp.convert("RGBA"), (0, 0), mask)

    # checkmark knocked out of the shield in the canvas colour
    w = s * (1 - 2 * inset)
    cx, cy = s / 2, s * inset + w * 0.48
    t = w * 0.115                                  # stroke thickness
    d.line([(cx - w * 0.20, cy),
            (cx - w * 0.045, cy + w * 0.155),
            (cx + w * 0.215, cy - w * 0.175)],
           fill=CANVAS + (255,), width=int(t), joint="curve")
    # round the stroke ends, which ImageDraw.line leaves square
    for pt in [(cx - w * 0.20, cy), (cx + w * 0.215, cy - w * 0.175)]:
        d.ellipse([pt[0] - t / 2, pt[1] - t / 2, pt[0] + t / 2, pt[1] + t / 2],
                  fill=CANVAS + (255,))

    return img.resize((size, size), Image.LANCZOS)


def main() -> None:
    written = []

    def save(img: Image.Image, relative: str):
        path = ROOT / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        img.save(path)
        written.append((relative, path.stat().st_size))

    # --- web -------------------------------------------------------------
    save(draw_mark(192), "web/icons/Icon-192.png")
    save(draw_mark(512), "web/icons/Icon-512.png")
    # Maskable: Android crops to a circle, so keep the mark inside ~80%.
    save(draw_mark(192, safe=0.78, rounded_bg=False),
         "web/icons/Icon-maskable-192.png")
    save(draw_mark(512, safe=0.78, rounded_bg=False),
         "web/icons/Icon-maskable-512.png")

    favicon = draw_mark(64)
    path = ROOT / "web/favicon.png"
    favicon.save(path)
    written.append(("web/favicon.png", path.stat().st_size))

    # --- windows ---------------------------------------------------------
    # A real multi-resolution .ico: Windows picks 16 for the title bar, 32 for
    # the taskbar, 256 for large Explorer tiles. Shipping one size makes the
    # others look smeared.
    sizes = [16, 24, 32, 48, 64, 128, 256]
    ico_path = ROOT / "windows/runner/resources/app_icon.ico"
    draw_mark(256).save(ico_path, format="ICO",
                        sizes=[(n, n) for n in sizes])
    written.append(("windows/runner/resources/app_icon.ico",
                    ico_path.stat().st_size))

    print()
    for relative, size in written:
        print(f"  {relative:<44} {size:>8,} bytes")
    print(f"\n  {len(written)} icons written, ico contains "
          f"{'/'.join(str(n) for n in sizes)}\n")


if __name__ == "__main__":
    main()
