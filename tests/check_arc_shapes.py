"""Pixel-level regression for inner segmented ticks and outer continuous ribbons."""
from collections import deque
from pathlib import Path

import numpy as np
from PIL import Image


ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "TadpoleWeaponFramework" / "Textures" / "HUD" / "Arc"


def components(path: Path) -> tuple[int, int]:
    image = Image.open(path)
    assert image.mode == "RGBA" and image.size == (704, 704), f"unexpected image format: {path}"
    alpha = np.asarray(image)[..., 3]
    mask = alpha > 32
    seen = np.zeros(mask.shape, dtype=bool)
    sizes: list[int] = []
    height, width = mask.shape
    for y, x in zip(*np.where(mask)):
        if seen[y, x]:
            continue
        queue = deque([(int(y), int(x))])
        seen[y, x] = True
        size = 0
        while queue:
            cy, cx = queue.popleft()
            size += 1
            for dy in (-1, 0, 1):
                for dx in (-1, 0, 1):
                    ny, nx = cy + dy, cx + dx
                    if 0 <= ny < height and 0 <= nx < width and mask[ny, nx] and not seen[ny, nx]:
                        seen[ny, nx] = True
                        queue.append((ny, nx))
        sizes.append(size)
    return len(sizes), max(sizes, default=0)


def main() -> None:
    for side in ("right", "left"):
        for kind in ("f00", "mask"):
            inner_count, inner_size = components(ASSETS / f"arc_{side}_inner_{kind}.png")
            outer_count, outer_size = components(ASSETS / f"arc_{side}_outer_{kind}.png")
            assert inner_count == 12 and inner_size >= 70, (side, kind, "inner", inner_count, inner_size)
            assert outer_count == 1 and outer_size >= 2000, (side, kind, "outer", outer_count, outer_size)
            print(f"{side} {kind}: inner={inner_count} ticks, outer={outer_count} continuous component ({outer_size}px)")
    for track in ("inner", "outer"):
        for kind in ("f00", "mask"):
            right = np.asarray(Image.open(ASSETS / f"arc_right_{track}_{kind}.png"))
            left = np.asarray(Image.open(ASSETS / f"arc_left_{track}_{kind}.png"))
            assert np.array_equal(right, np.flip(left, axis=1)), (track, kind, "left must mirror right")
    print("arc shape check ok: 704px tiles, inner segmented, outer continuous, left/right mirrored")


if __name__ == "__main__":
    main()
