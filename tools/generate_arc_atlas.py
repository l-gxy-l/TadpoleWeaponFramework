"""Bake static base/mask alpha textures for the native-driven arc HUD.

Run from the project root:
    python tools/generate_arc_atlas.py

Inner tracks are 12 separate tick segments. The outermost track on each side is
one uninterrupted rounded ribbon. Runtime clipping reveals either shape from
bottom to top and tints the white mask cyan/orange; no Lua progress frames exist.
"""

from __future__ import annotations

import argparse
import math
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw


# Radius 335 + 6px ribbon width needs 338px from the centred origin. The old
# 640 tile clipped the rightmost part of the outer track; 704 keeps both sides
# complete at the existing radius without moving either arc.
TILE = 704
FRAMES = 13
SUPERSAMPLE = 4
SEGMENTS = 12
SPAN_DEGREES = 64.0
SEGMENT_WIDTH = 5.0
SEGMENT_HEIGHT = 14.0
# Inner slots keep the segmented tick marks. The outermost slot on each side
# uses one uninterrupted ribbon so the two tracks are distinguishable at a
# glance while sharing the exact same native clipping driver at runtime.
OUTER_ARC_WIDTH = 6.0
OUTER_ARC_SAMPLES = 96

# Linear colours/alpha formerly passed to UImage:SetColorAndOpacity.
TRACK = ((0.16, 0.24, 0.30), 0.28)
FILL = ((0.34, 0.88, 0.82), 0.86)
READY = ((1.00, 0.30, 0.12), 0.96)  # orange-red full-charge state


def srgb_byte(linear: float) -> int:
    if linear <= 0.0031308:
        value = 12.92 * linear
    else:
        value = 1.055 * (linear ** (1.0 / 2.4)) - 0.055
    return round(max(0.0, min(1.0, value)) * 255.0)


def rgba_bytes(linear_rgb: tuple[float, float, float], alpha: float) -> tuple[int, int, int, int]:
    return (srgb_byte(linear_rgb[0]), srgb_byte(linear_rgb[1]), srgb_byte(linear_rgb[2]), round(alpha * 255.0))


def segment_polygon(radius: float, segment_index: int) -> list[tuple[float, float]]:
    angle = math.radians(-SPAN_DEGREES * 0.5 + SPAN_DEGREES * (segment_index - 1) / (SEGMENTS - 1))
    c, s = math.cos(angle), math.sin(angle)
    cx = TILE * 0.5 + radius * c
    cy = TILE * 0.5 + radius * s
    half_w, half_h = SEGMENT_WIDTH * 0.5, SEGMENT_HEIGHT * 0.5
    local = [(-half_w, -half_h), (half_w, -half_h), (half_w, half_h), (-half_w, half_h)]
    return [((cx + x * c - y * s) * SUPERSAMPLE, (cy + x * s + y * c) * SUPERSAMPLE) for x, y in local]


def continuous_arc_points(radius: float) -> list[tuple[float, float]]:
    """Dense centreline samples for a smooth, unbroken curved bar."""
    points: list[tuple[float, float]] = []
    for index in range(OUTER_ARC_SAMPLES + 1):
        t = index / OUTER_ARC_SAMPLES
        angle = math.radians(-SPAN_DEGREES * 0.5 + SPAN_DEGREES * t)
        c, s = math.cos(angle), math.sin(angle)
        points.append(((TILE * 0.5 + radius * c) * SUPERSAMPLE, (TILE * 0.5 + radius * s) * SUPERSAMPLE))
    return points


def render_continuous_arc(radius: float, width: float, colour: tuple[tuple[float, float, float], float]) -> Image.Image:
    """Render one solid arc ribbon with rounded ends (no segment gaps)."""
    size = TILE * SUPERSAMPLE
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(canvas, "RGBA")
    fill = rgba_bytes(*colour)
    draw.line(continuous_arc_points(radius), fill=fill, width=round(width * SUPERSAMPLE), joint="curve")
    cap_radius = width * 0.5 * SUPERSAMPLE
    for angle_degrees in (-SPAN_DEGREES * 0.5, SPAN_DEGREES * 0.5):
        angle = math.radians(angle_degrees)
        cx = (TILE * 0.5 + radius * math.cos(angle)) * SUPERSAMPLE
        cy = (TILE * 0.5 + radius * math.sin(angle)) * SUPERSAMPLE
        draw.ellipse((cx - cap_radius, cy - cap_radius, cx + cap_radius, cy + cap_radius), fill=fill)
    return resize_premultiplied(np.asarray(canvas))


def resize_premultiplied(rgba: np.ndarray) -> Image.Image:
    """Downsample a supersampled straight-alpha RGBA array without dark fringes."""
    values = rgba.astype(np.float32) / 255.0
    alpha = values[..., 3]
    premultiplied = values[..., :3] * alpha[..., None]
    channels: list[np.ndarray] = []
    for channel in range(3):
        plane = Image.fromarray(premultiplied[..., channel].astype(np.float32), mode="F")
        channels.append(np.asarray(plane.resize((TILE, TILE), Image.Resampling.LANCZOS), dtype=np.float32))
    alpha_plane = Image.fromarray(alpha.astype(np.float32), mode="F")
    out_alpha = np.asarray(alpha_plane.resize((TILE, TILE), Image.Resampling.LANCZOS), dtype=np.float32)
    out_alpha = np.clip(out_alpha, 0.0, 1.0)
    rgb = np.stack(channels, axis=-1)
    straight = np.zeros_like(rgb)
    np.divide(rgb, out_alpha[..., None], out=straight, where=out_alpha[..., None] > 1e-6)
    straight = np.clip(straight, 0.0, 1.0)
    result = np.empty((TILE, TILE, 4), dtype=np.float32)
    result[..., :3] = straight
    result[..., 3] = out_alpha
    return Image.fromarray(np.clip(np.rint(result * 255.0), 0, 255).astype(np.uint8), mode="RGBA")


def render_row(radius: float, filled_count: int, ready: bool) -> Image.Image:
    size = TILE * SUPERSAMPLE
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(canvas, "RGBA")
    for index in range(1, SEGMENTS + 1):
        if ready:
            colour = READY
        elif index > SEGMENTS - filled_count:
            colour = FILL
        else:
            colour = TRACK
        draw.polygon(segment_polygon(radius, index), fill=rgba_bytes(*colour))
    return resize_premultiplied(np.asarray(canvas))


def render_mask(radius: float) -> Image.Image:
    """Full white arc; runtime tints it cyan/orange. Alpha is edge coverage."""
    size = TILE * SUPERSAMPLE
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(canvas, "RGBA")
    for index in range(1, SEGMENTS + 1):
        draw.polygon(segment_polygon(radius, index), fill=(255, 255, 255, 255))
    return resize_premultiplied(np.asarray(canvas))


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--preview", type=Path, help="optional contact sheet outside the release folder")
    args = parser.parse_args()

    root = Path(__file__).resolve().parents[1]
    output = root / "TadpoleWeaponFramework" / "Textures" / "HUD" / "Arc"
    output.mkdir(parents=True, exist_ok=True)
    for stale in output.glob("*.png"):
        stale.unlink()
    generated: dict[str, list[Image.Image]] = {}
    for side in ("right", "left"):
        for track, radius in (("inner", 290.0), ("outer", 335.0)):
            if track == "outer":
                base = render_continuous_arc(radius, OUTER_ARC_WIDTH, TRACK)
                mask = render_continuous_arc(radius, OUTER_ARC_WIDTH, ((1.0, 1.0, 1.0), 1.0))
            else:
                base = render_row(radius, 0, False)
                mask = render_mask(radius)
            if side == "left":
                base = base.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
                mask = mask.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
            base_name = f"arc_{side}_{track}_f00.png"
            base.save(output / base_name, optimize=True)
            mask_name = f"arc_{side}_{track}_mask.png"
            mask.save(output / mask_name, optimize=True)
            print(f"{base_name} + {mask_name}: {TILE}x{TILE}")
            generated[f"{side}_{track}"] = [base, mask]

    if args.preview:
        # Dark background makes the translucent HUD readable for visual checks.
        sheet = Image.new("RGBA", (TILE * 4, TILE), (14, 23, 31, 255))
        for col, (side, track) in enumerate((("right","inner"),("right","outer"),("left","inner"),("left","outer"))):
            sheet.alpha_composite(generated[f"{side}_{track}"][0], (col * TILE, 0))
        args.preview.parent.mkdir(parents=True, exist_ok=True)
        sheet.save(args.preview)


if __name__ == "__main__":
    main()
