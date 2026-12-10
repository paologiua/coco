#!/usr/bin/env python3
"""Pixel-art berry prop for the Seed Catch mini-game (12x12, drawn at propScale=3).

Matches the coral-red berry + tilted green leaf menu icon (`menu_seed_catch.png`)
so the tossed treat on screen is the exact twin of the menu glyph and reads crisply
against both light and dark desktop windows.

    scripts/make-seed-sprite.py
"""
import subprocess

BERRY_PROP = """
......###...
....##ggg#..
...#gggg#...
..########..
.#rhhrrrrr#.
.#rhrrrrrs#.
.#rrrrrrrs#.
.#rrrrrrss#.
..#rrrrss#..
...#rrss#...
....####....
............"""

COLOURS = {
    "#": (0x1B, 0x2E, 0x14, 255),  # dark olive rim (matches OUTLINE)
    "g": (0x7A, 0xBF, 0x3A, 255),  # budgie green leaf
    "r": (0xE0, 0x52, 0x4C, 255),  # coral-red berry body
    "h": (0xF8, 0xC0, 0xBA, 255),  # crisp blush highlight
    "s": (0xB9, 0x38, 0x36, 255),  # deeper berry underside shade
}

N = 12


def main():
    grid = BERRY_PROP.strip("\n").split("\n")
    assert len(grid) == N, f"expected {N} rows, got {len(grid)}"
    assert all(len(row) == N for row in grid), f"every row must be {N} wide"
    rows = []
    for y, row in enumerate(grid):
        for x, ch in enumerate(row):
            r, g, b, a = COLOURS.get(ch, (0, 0, 0, 0))
            rows.append(f"{x},{y}: ({r},{g},{b},{a})")
    txt = f"# ImageMagick pixel enumeration: {N},{N},255,srgba\n" + "\n".join(rows) + "\n"
    path = "Assets/UI/seed.png"
    subprocess.run(["magick", "txt:-", "-strip", f"PNG32:{path}"],
                   input=txt.encode(), check=True)
    print(path)


if __name__ == "__main__":
    main()
