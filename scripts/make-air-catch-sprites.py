#!/usr/bin/env python3
"""Generate mid-air berry-eating sprites (`air_catch_0..3` and `_hat` twins).

Builds directly on the existing aerial sprites (`perch_land_0`, `fly_0`, `fly_2`) so
wing motion, silhouette, shading, and the birthday party hat stay pixel-identical to
the rest of Coco's sheet while adding a clear open-beak snap and happy mid-air chew.

    scripts/make-air-catch-sprites.py

Only the `_hat` twins are built here now. The plain `air_catch_0..3` frames were
redrawn by hand on the 43x34 art grid against the new `perch_land_0` / `fly_0` /
`fly_2`, and this script would overwrite them with the old painted-over version,
so it leaves them alone. Its coordinates still match the old hatted flight sprites.
"""
from PIL import Image

OUTLINE = (32, 16, 24, 255)
BEAK_LIGHT = (232, 198, 138, 255)
BEAK_MID = (206, 162, 102, 255)
BEAK_DARK = (150, 110, 62, 255)
MOUTH_DEEP = (92, 24, 38, 255)
TONGUE = (206, 82, 98, 255)
BERRY_RED = (224, 82, 76, 255)
BERRY_SHINE = (248, 192, 186, 255)
HEAD_YELLOW = (244, 242, 34, 255)
EYE_BLACK = (14, 12, 14, 255)


def paint_block(im, x0, y0, grid, palette, cell=2):
    """Paint a mini pixel-art grid at `cell`x`cell` resolution (matches Coco's 2px grain)."""
    px = im.load()
    w, h = im.size
    for gy, row in enumerate(grid):
        for gx, ch in enumerate(row):
            if ch == ".":
                continue
            col = palette[ch]
            for dy in range(cell):
                for dx in range(cell):
                    x = x0 + gx * cell + dx
                    y = y0 + gy * cell + dy
                    if 0 <= x < w and 0 <= y < h:
                        px[x, y] = col


def draw_happy_eye(im, ex, ey):
    """Replace the round open eye with Coco's curved happy `^` squint (matches `petted`)."""
    px = im.load()
    cx = ex + 3.5
    cy = ey + 3.5
    # Cleanly erase the entire round eye + its anti-aliased fringe back to yellow head fill.
    for y in range(ey - 2, ey + 10):
        for x in range(ex - 2, ex + 10):
            if (x - cx) ** 2 + (y - cy) ** 2 <= 5.5 ** 2:
                r, g, b, a = px[x, y]
                # Keep dark head stripes on far left if outside the yellow face patch,
                # otherwise replace the eye disc cleanly with HEAD_YELLOW.
                if a > 128 and x >= ex - 1:
                    px[x, y] = HEAD_YELLOW
    # Draw crisp 2px-grain `^` arc matching `petted_1.png`.
    arc = [
        ".##.",
        "#..#",
    ]
    paint_block(im, ex, ey + 2, arc, {"#": EYE_BLACK}, cell=2)


def clear_closed_beak(im, bx, by):
    """Erase the closed lower beak so an open beak + mouth cavity reads cleanly."""
    px = im.load()
    for y in range(by, by + 13):
        for x in range(bx, bx + 13):
            if 0 <= x < im.width and 0 <= y < im.height:
                r, g, b, a = px[x, y]
                if a < 128:
                    continue
                is_yellow_cheek = (r > 200 and g > 200 and b < 90)
                is_blue_cere = (b > 160 and r < 150)
                if not is_yellow_cheek and not is_blue_cere:
                    px[x, y] = (0, 0, 0, 0)


# Frame 0: Wide V-shaped open beak with the coral-red berry nestled inside the jaws!
OPEN_BEAK_WITH_BERRY = [
    ".ooooo....",
    "oLLLMMo...",
    "ommmRRo...",
    "oTmRHRo...",
    "ommmRRo...",
    "oDDMMoo...",
    ".oooo.....",
]

# Frame 1: Snappy bite clamping onto the berry with tiny red crumbs popping out!
CHOMP_BERRY = [
    ".oooo.....",
    "oLLMMo....",
    "oMMRo..R..",
    "oDMRo.R...",
    ".oooo.....",
]

# Frame 2: Unmistakable open-mouth `<` mid-air chew (open to sky on the right).
CHEW_OPEN = [
    ".ooooo....",
    "oLLLMMo...",
    "omTTm.....",
    "ommm......",
    "oDDMMo....",
    ".oooo.....",
]

PALETTE = {
    "o": OUTLINE,
    "L": BEAK_LIGHT,
    "M": BEAK_MID,
    "D": BEAK_DARK,
    "m": MOUTH_DEEP,
    "T": TONGUE,
    "R": BERRY_RED,
    "H": BERRY_SHINE,
}

# (output index, source sprite stem, eye_xy, beak_xy, mode)
SPECS = [
    (0, "perch_land_0", (134, 70), (146, 77), "snap_berry"),
    (1, "fly_2",        (135, 73), (147, 80), "chomp_berry"),
    (2, "fly_0",        (136, 74), (147, 80), "chew_open"),
    (3, "fly_2",        (135, 73), (147, 80), "happy_closed"),
]


def build_frame(src_path, dst_path, eye_xy, beak_xy, mode):
    im = Image.open(src_path).convert("RGBA")
    ex, ey = eye_xy
    bx, by = beak_xy

    if mode == "snap_berry":
        clear_closed_beak(im, bx, by)
        paint_block(im, bx, by - 1, OPEN_BEAK_WITH_BERRY, PALETTE, cell=2)
    elif mode == "chomp_berry":
        draw_happy_eye(im, ex, ey)
        clear_closed_beak(im, bx, by)
        paint_block(im, bx, by, CHOMP_BERRY, PALETTE, cell=2)
    elif mode == "chew_open":
        draw_happy_eye(im, ex, ey)
        clear_closed_beak(im, bx, by)
        paint_block(im, bx, by - 1, CHEW_OPEN, PALETTE, cell=2)
    elif mode == "happy_closed":
        draw_happy_eye(im, ex, ey)

    im.save(dst_path)
    print(dst_path)


def main():
    for idx, src, eye_xy, beak_xy, mode in SPECS:
        for suffix in ("_hat",):
            build_frame(
                f"Assets/Sprites/{src}{suffix}.png",
                f"Assets/Sprites/air_catch_{idx}{suffix}.png",
                eye_xy,
                beak_xy,
                mode,
            )


if __name__ == "__main__":
    main()
