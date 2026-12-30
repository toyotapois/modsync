#!/usr/bin/env python3
"""Build-time icon generator for ModSync (not bundled at runtime).

Takes ``assets/icon/app_icon_source.jpg`` and produces:

* ``assets/icon/app_icon.png`` - 1024x1024 opaque legacy / Windows icon.
* ``assets/icon/app_icon_foreground.png`` - 1024x1024 transparent Android
  adaptive foreground with the cube + arrows centred inside a ~70% safe zone.
* ``windows/runner/resources/app_icon.ico`` (with ``--ico-only`` or full run) -
  multi-resolution Windows icon: 16, 24, 32, 48, 64, 128 and 256 px.

Requires Python 3 + Pillow. Run after ``flutter pub get``:

    python tools/generate_icons.py            # source -> PNGs (no .ico)
    dart run flutter_launcher_icons           # Android mipmaps + manifest
    python tools/generate_icons.py --ico-only # expand Windows .ico to 7 sizes

(The last step replaces the single-size .ico written by flutter_launcher_icons
with a multi-resolution icon; Android generation does not touch the .ico.)
"""
from __future__ import annotations

import argparse
import math
import os
import statistics
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "assets" / "icon"
SOURCE = ASSETS / "app_icon_source.jpg"
ICON = ASSETS / "app_icon.png"
FOREGROUND = ASSETS / "app_icon_foreground.png"
WINDOWS_ICO = ROOT / "windows" / "runner" / "resources" / "app_icon.ico"
ICO_SIZES = [16, 24, 32, 48, 64, 128, 256]
SIZE = 1024
SAFE_FILL = 0.70  # cube + arrows (bright core) occupy ~70% of the 1024 canvas
BACKGROUND_HEX = "#0a1b22"


def _pixels(im: Image.Image) -> list:
    getter = getattr(im, "get_flattened_data", None)
    return list(getter() if getter is not None else im.getdata())


def _avg_color(im: Image.Image, box: tuple[int, int, int, int]) -> tuple[int, int, int]:
    crop = im.crop(box)
    data = _pixels(crop)
    return tuple(round(sum(p[i] for p in data) / len(data)) for i in range(3))  # type: ignore[return-value]


def _hex(rgb: tuple[int, int, int]) -> str:
    return "#%02x%02x%02x" % rgb


def _remove_watermark_if_present(im: Image.Image) -> tuple[bool, tuple[int, int, int]]:
    """Inspect the bottom-right corner and paint out a generator watermark.

    The supplied artwork has no visible watermark (the bottom-right 128x128
    corner is flat dark slate, 22..26/255 brightness). If a future source has
    a bright mark there, we cover that corner with a soft blend of the sampled
    surrounding background colour.
    """
    w, h = im.size
    corner_box = (w - 128, h - 128, w, h)
    pixels = _pixels(im.crop(corner_box))
    max_brightness = max(max(p) for p in pixels)
    mean_brightness = statistics.fmean(statistics.fmean(p) for p in pixels)
    # Sample the dark background just left of / above the corner.
    edge_samples = []
    for box in [
        (w - 256, h - 128, w - 160, h),
        (w - 128, h - 256, w, h - 160),
        (0, h - 32, 32, h),
        (w - 32, 0, w, 32),
    ]:
        edge_samples.append(_avg_color(im, box))
    bg = tuple(round(statistics.median(s[i] for s in edge_samples)) for i in range(3))
    has_watermark = max_brightness > 42 and (max_brightness - mean_brightness) > 14

    if has_watermark:
        # Rounded, feathered patch in the bottom-right corner using sampled bg.
        patch = Image.new("RGB", (148, 148), bg)  # type: ignore[arg-type]
        mask = Image.new("L", (148, 148), 0)
        draw = ImageDraw.Draw(mask)
        draw.rounded_rectangle((0, 0, 147, 147), radius=26, fill=255)
        blurred = mask.filter(__import__("PIL.ImageFilter", fromlist=["GaussianBlur"]).GaussianBlur(14))
        im.paste(patch, (w - 148, h - 148), blurred)
    return has_watermark, bg  # type: ignore[return-value]


def _build_foreground(source: Image.Image, bg: tuple[int, int, int]) -> Image.Image:
    """Cut the glowing cube + arrows out of the dark background -> alpha."""
    src = source.convert("RGB")
    w, h = src.size
    px = src.load()
    rgba = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    out = rgba.load()
    bg_lum = 0.299 * bg[0] + 0.587 * bg[1] + 0.114 * bg[2]

    def smoothstep(edge0: float, edge1: float, x: float) -> float:
        t = max(0.0, min(1.0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)

    for y in range(h):
        for x in range(w):
            r, g, b = px[x, y]
            # Perceptual colour distance from the dark slate edge colour.
            dr, dg, db = r - bg[0], g - bg[1], b - bg[2]
            dist = math.sqrt(0.299 * dr * dr + 0.587 * dg * dg + 0.114 * db * db)
            lum = 0.299 * r + 0.587 * g + 0.114 * b
            # Glow pixels are only slightly above bg; core voxels are far above.
            delta = max(dist, max(0.0, lum - bg_lum) * 1.4)
            alpha = smoothstep(7.0, 38.0, delta)
            if alpha <= 0.004:
                continue
            out[x, y] = (r, g, b, int(round(alpha * 255)))

    # Find the bright core (cube + arrows + gear, excluding the soft glow) and
    # scale the whole RGBA layer so that core fills ~70% of the 1024 canvas,
    # centred. The glow extends gently past the core while staying inside the
    # canvas, and Android's adaptive mask keeps the core in the safe zone.
    core = [(x, y) for y in range(h) for x in range(w) if max(px[x, y]) > 70]
    if not core:
        raise RuntimeError("Foreground extraction produced an empty core")
    min_x = min(x for x, _ in core)
    max_x = max(x for x, _ in core)
    min_y = min(y for _, y in core)
    max_y = max(y for _, y in core)
    core_bbox = (min_x, min_y, max_x + 1, max_y + 1)
    core_w = max_x - min_x + 1
    core_h = max_y - min_y + 1
    target = SIZE * SAFE_FILL
    scale = target / max(core_w, core_h)
    scaled_side = max(1, round(SIZE * scale))
    resized = rgba.resize((scaled_side, scaled_side), Image.Resampling.LANCZOS)
    core_cx = (min_x + max_x) / 2 * scale
    core_cy = (min_y + max_y) / 2 * scale
    dx = round(SIZE / 2 - core_cx)
    dy = round(SIZE / 2 - core_cy)
    canvas = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    canvas.paste(resized, (dx, dy), resized)
    placed = (round(core_w * scale), round(core_h * scale))
    return canvas, core_bbox, placed, (dx, dy)  # type: ignore[return-value]


def _build_square_icon(source: Image.Image, bg: tuple[int, int, int]) -> Image.Image:
    # Keep the original artwork (1024x1024) and gently clamp JPEG edge noise to
    # the sampled background so the legacy icon matches the adaptive colour.
    im = source.convert("RGB")
    if im.size != (SIZE, SIZE):
        im = im.resize((SIZE, SIZE), Image.Resampling.LANCZOS)
    # No visual crop: the artwork already has safe margins around the cube.
    out = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 255))
    out.paste(im, (0, 0))
    return out


def _write_ico(icon_path: Path, ico_path: Path) -> None:
    im = Image.open(icon_path).convert("RGBA")
    ico_path.parent.mkdir(parents=True, exist_ok=True)
    # Pillow writes every requested size into one multi-image .ico file.
    im.save(ico_path, format="ICO", sizes=[(s, s) for s in ICO_SIZES])


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ico-only", action="store_true", help="only rebuild the multi-size Windows .ico from app_icon.png")
    args = parser.parse_args()

    if args.ico_only:
        if not ICON.exists():
            raise SystemExit(f"Missing {ICON}; run without --ico-only first.")
        _write_ico(ICON, WINDOWS_ICO)
        print(f"ICO {WINDOWS_ICO} sizes={ICO_SIZES} bytes={WINDOWS_ICO.stat().st_size}")
        return

    if not SOURCE.exists():
        raise SystemExit(f"Missing source image: {SOURCE}")
    source = Image.open(SOURCE).convert("RGB")
    print(f"Source: {SOURCE} size={source.size} mode={source.mode} bytes={SOURCE.stat().st_size}")

    corners = {
        "top-left": _avg_color(source, (0, 0, 32, 32)),
        "top-right": _avg_color(source, (source.width - 32, 0, source.width, 32)),
        "bottom-left": _avg_color(source, (0, source.height - 32, 32, source.height)),
        "bottom-right": _avg_color(source, (source.width - 32, source.height - 32, source.width, source.height)),
    }
    for name, rgb in corners.items():
        print(f"Edge {name}: {_hex(rgb)} rgb{rgb}")
    br = source.crop((source.width - 128, source.height - 128, source.width, source.height))
    br_pixels = _pixels(br)
    vals = [max(p) for p in br_pixels]
    print(f"Bottom-right 128x128: max-brightness={max(vals)} mean={statistics.fmean(statistics.fmean(p) for p in br_pixels):.1f}")

    watermarked, bg = _remove_watermark_if_present(source)
    print(f"Watermark detected={watermarked}; sampled background={_hex(bg)} (configured {BACKGROUND_HEX})")

    icon = _build_square_icon(source, bg)
    ASSETS.mkdir(parents=True, exist_ok=True)
    icon.save(ICON, format="PNG", optimize=True)
    print(f"Wrote {ICON} size={icon.size} mode={icon.mode} bytes={ICON.stat().st_size}")

    foreground, bbox, new_size, offset = _build_foreground(source, bg)
    foreground.save(FOREGROUND, format="PNG", optimize=True)
    print(
        f"Wrote {FOREGROUND} size={foreground.size} mode={foreground.mode} bytes={FOREGROUND.stat().st_size} "
        f"source_bbox={bbox} placed={new_size} offset={offset} fill={max(new_size) / SIZE:.3f}"
    )

    # Preview composited over the adaptive background colour for visual checks.
    preview = Image.new("RGBA", foreground.size, bg + (255,))
    preview.alpha_composite(foreground)
    preview_path = Path(os.environ.get("TEMP", str(ROOT))) / "opencode" / "app_icon_adaptive_preview.png"
    preview_path.parent.mkdir(parents=True, exist_ok=True)
    preview.convert("RGB").save(preview_path)
    print(f"Preview (foreground over {_hex(bg)}): {preview_path}")


if __name__ == "__main__":
    main()
