#!/usr/bin/env python3
"""Import the hatching animation from its drawn sheet into Assets/Hatch/.

Twelve frames, six to a row, from a still speckled egg to Coco standing in her exact
idle pose — quantised onto the same 2x2 canvas-pixel art grid as `Assets/Sprites/`.

Three things make this more than a crop:

**Exact 2x2 pixel-art grid, zero fringe.** The source sheet is drawn on a uniform
pixel-art grid over solid magenta (`#FF00FF`). Measuring Frame 11 against `idle.png`'s
art-pixel height gives the exact pitch (~7.2 source px per art pixel). Each cell is
phase-aligned to its grid edges, sampled from the interior of each art-pixel block with
hard binary alpha and anti-fringe outline cleanup, then doubled cleanly 2x2 to match
`Assets/Sprites/*.png` (drawn at `Canvas.pointsPerPixel = 1.25`, i.e. 2.5 pt / 5 Retina
device pixels per art pixel).

**The frames must not jump.** Frames 00–06 keep the egg cup centred horizontally with
its bottom pinned to the ground line. Frame 07 (the mid-air leap out of the splitting
shell) rests the broken shell halves on the ground line while Coco jumps above them.
Frames 08–11 keep Coco horizontally anchored by her head/body and pin her feet directly
to the same ground line, so flying shell shards never swing or bounce the bird.

**Seamless handover.** Frame 11 (`hatch11.png`) uses the canonical `Assets/Sprites/idle.png`
bird art on the exact same 2x2 grid, so when the hatching panel hands over to the live
bird there is zero shift in style, colour, size, or position.

    python3 scripts/import-hatch.py
"""
import math
import struct
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SHEET = ROOT / "Assets" / "Hatch" / "source" / "sheet.png"
IDLE = ROOT / "Assets" / "Sprites" / "idle.png"
OUT = ROOT / "Assets" / "Hatch"

COLS, ROWS = 6, 2
ART_PIXEL = 2          # 2x2 canvas pixels per art pixel (matches Assets/Sprites/*.png)
MARGIN_X = 6           # art pixels (12 canvas px)
MARGIN_TOP = 6         # art pixels (12 canvas px)
MARGIN_BOTTOM = 4      # art pixels (8 canvas px, leaves room for crumbs under ground line)
CHEEK_TO_ANCHOR_X = 5.5  # art pixels left of Coco's blue cheek dot -> egg/body centre


def read_png(path):
    """Minimal stdlib PNG reader supporting 8-bit RGB and RGBA non-interlaced PNGs."""
    with open(path, "rb") as f:
        data = f.read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", f"Not a PNG: {path}"
    pos = 8
    idat = bytearray()
    w = h = ct = 0
    while pos < len(data):
        length, ctype = struct.unpack(">I4s", data[pos:pos + 8])
        chunk = data[pos + 8:pos + 8 + length]
        pos += 12 + length
        if ctype == b"IHDR":
            w, h, bd, ct, _comp, _flt, inter = struct.unpack(">IIBBBBB", chunk)
            assert bd == 8 and inter == 0, f"Unsupported PNG format in {path}"
        elif ctype == b"IDAT":
            idat.extend(chunk)
        elif ctype == b"IEND":
            break
    raw = zlib.decompress(bytes(idat))
    bpp = 4 if ct == 6 else (3 if ct == 2 else None)
    assert bpp is not None, f"Unsupported colour type {ct} in {path}"
    stride = w * bpp
    out = bytearray(w * h * bpp)

    def paeth(a, b, c):
        p = a + b - c
        pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
        return a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)

    i = 0
    for y in range(h):
        ft = raw[i]
        i += 1
        rs = y * stride
        for x in range(stride):
            v = raw[i]
            i += 1
            a = out[rs + x - bpp] if x >= bpp else 0
            b = out[rs - stride + x] if y > 0 else 0
            c = out[rs - stride + x - bpp] if (x >= bpp and y > 0) else 0
            if ft == 0:
                r = v
            elif ft == 1:
                r = (v + a) & 255
            elif ft == 2:
                r = (v + b) & 255
            elif ft == 3:
                r = (v + ((a + b) >> 1)) & 255
            elif ft == 4:
                r = (v + paeth(a, b, c)) & 255
            else:
                raise ValueError(f"Unknown PNG filter {ft}")
            out[rs + x] = r
    return w, h, bpp, out


def write_png_rgba(path, w, h, rgba):
    """Minimal stdlib RGBA PNG32 writer."""
    def chunk(ctype, payload):
        c = ctype + payload
        return struct.pack(">I", len(payload)) + c + struct.pack(">I", zlib.crc32(c) & 0xffffffff)

    raw = bytearray()
    stride = w * 4
    for y in range(h):
        raw.append(0)
        raw.extend(rgba[y * stride:(y + 1) * stride])
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)
    data = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
        + chunk(b"IEND", b"")
    )
    with open(path, "wb") as f:
        f.write(data)


def is_magenta(r, g, b):
    return r > 155 and b > 155 and g < 115 and (r - g) > 75 and (b - g) > 75


def is_dark_magenta_fringe(r, g, b):
    return (r - g) > 35 and (b - g) > 35 and g < 65


def load_idle_canvas():
    """Load `Assets/Sprites/idle.png` cropped at full 1:1 canvas resolution + its eye & cheek."""
    w, h, bpp, px = read_png(IDLE)
    xs = [x for y in range(h) for x in range(w) if px[(y * w + x) * bpp + 3] > 127]
    ys = [y for y in range(h) for x in range(w) if px[(y * w + x) * bpp + 3] > 127]
    minx, maxx, miny, maxy = min(xs), max(xs), min(ys), max(ys)
    cw, ch = maxx - minx + 1, maxy - miny + 1
    rgba = bytearray(cw * ch * 4)
    blues = []
    for y in range(ch):
        for x in range(cw):
            si = ((miny + y) * w + (minx + x)) * bpp
            di = (y * cw + x) * 4
            rgba[di:di + 4] = px[si:si + 4]
            if px[si + 3] > 127 and px[si + 2] > 160 and px[si] < 140 and px[si + 2] - px[si + 1] > 30:
                blues.append((x, y))
    cheek_x = sum(x for x, _ in blues) / len(blues)
    cheek_y = sum(y for _, y in blues) / len(blues)
    cx0, cx1 = min(x for x, _ in blues), max(x for x, _ in blues)
    cy0, cy1 = min(y for _, y in blues), max(y for _, y in blues)
    cheek_set = set(blues)
    cheek_patch = [
        [
            (rgba[(y * cw + x) * 4], rgba[(y * cw + x) * 4 + 1], rgba[(y * cw + x) * 4 + 2])
            if (x, y) in cheek_set
            else None
            for x in range(cx0, cx1 + 1)
        ]
        for y in range(cy0, cy1 + 1)
    ]

    # Extract the exact 6x6 round eye from `idle.png` (all dark + white pixels above cheek).
    eye_pts = [
        (x, y)
        for y in range(max(0, int(cheek_y) - 16), max(0, int(cheek_y) - 4))
        for x in range(max(0, int(cheek_x) - 6), min(cw, int(cheek_x) + 8))
        if rgba[(y * cw + x) * 4 + 3] > 127
        and (
            (rgba[(y * cw + x) * 4] < 45 and rgba[(y * cw + x) * 4 + 1] < 45 and rgba[(y * cw + x) * 4 + 2] < 45)
            or min(rgba[(y * cw + x) * 4], rgba[(y * cw + x) * 4 + 1], rgba[(y * cw + x) * 4 + 2]) > 200
        )
    ]
    ex0, ex1 = min(x for x, _ in eye_pts), max(x for x, _ in eye_pts)
    ey0, ey1 = min(y for _, y in eye_pts), max(y for _, y in eye_pts)
    eye_patch = []
    for y in range(ey0, ey1 + 1):
        row = []
        for x in range(ex0, ex1 + 1):
            if (x, y) in eye_pts:
                di = (y * cw + x) * 4
                row.append((rgba[di], rgba[di + 1], rgba[di + 2]))
            else:
                row.append(None)
        eye_patch.append(row)

    # Measure `idle.png`'s exact horizontal distances from the right edge of the forehead
    # (just above the beak/cere) so every hatching frame puts the eye and blue cheek at
    # the exact same facial proportions as `idle.png`.
    forehead_r = max(x for x in range(ex0, cw) if rgba[((ey0 - 2) * cw + x) * 4 + 3] > 127)

    return dict(
        w=cw,
        h=ch,
        art_w=cw // ART_PIXEL,
        art_h=ch // ART_PIXEL,
        rgba=rgba,
        cheek=(cheek_x, cheek_y),
        forehead_r=forehead_r,
        eye_patch=eye_patch,
        cheek_patch=cheek_patch,
        fh_to_eye_x=forehead_r - ex0,
        fh_to_cheek_x=forehead_r - cx0,
        eye_to_cheek_y=cy0 - ey0,
    )


def find_best_phase(sheet_px, sw, bpp, x0, y0, cw, ch, pitch):
    """Find sub-pixel phase (ox, oy) in [0, pitch) aligning grid seams with colour edges."""
    gx = [0.0] * cw
    gy = [0.0] * ch
    for y in range(1, ch):
        for x in range(1, cw):
            i = ((y0 + y) * sw + (x0 + x)) * bpp
            il = ((y0 + y) * sw + (x0 + x - 1)) * bpp
            iu = ((y0 + y - 1) * sw + (x0 + x)) * bpp
            gx[x] += (
                abs(sheet_px[i] - sheet_px[il])
                + abs(sheet_px[i + 1] - sheet_px[il + 1])
                + abs(sheet_px[i + 2] - sheet_px[il + 2])
            )
            gy[y] += (
                abs(sheet_px[i] - sheet_px[iu])
                + abs(sheet_px[i + 1] - sheet_px[iu + 1])
                + abs(sheet_px[i + 2] - sheet_px[iu + 2])
            )

    def best_off(sig):
        best = (-1.0, 0.0)
        for s in range(40):
            off = s * pitch / 40.0
            total = 0.0
            k = off
            while int(round(k)) < len(sig):
                total += sig[int(round(k))]
                k += pitch
            if total > best[0]:
                best = (total, off)
        return best[1]

    return best_off(gx), best_off(gy)


def quantize_cell(sheet_px, sw, bpp, x0, y0, cw, ch, pitch):
    """Quantise one source cell onto a clean 1:1 art-pixel grid."""
    ox, oy = find_best_phase(sheet_px, sw, bpp, x0, y0, cw, ch, pitch)
    gw = int(math.floor((cw - ox) / pitch))
    gh = int(math.floor((ch - oy) / pitch))
    grid = [[None] * gw for _ in range(gh)]

    for gy_i in range(gh):
        sy0 = oy + gy_i * pitch
        sy1 = sy0 + pitch
        iy0 = max(0, int(math.floor(sy0 + pitch * 0.22)))
        iy1 = min(ch, int(math.ceil(sy1 - pitch * 0.22)))
        if iy1 <= iy0:
            iy0, iy1 = int(sy0), min(ch, int(sy0) + 1)

        for gx_i in range(gw):
            sx0 = ox + gx_i * pitch
            sx1 = sx0 + pitch
            ix0 = max(0, int(math.floor(sx0 + pitch * 0.22)))
            ix1 = min(cw, int(math.ceil(sx1 - pitch * 0.22)))
            if ix1 <= ix0:
                ix0, ix1 = int(sx0), min(cw, int(sx0) + 1)

            fg_colors = []
            dark_count = 0
            bright_white = 0
            mag_count = 0
            tot = 0
            for py in range(iy0, iy1):
                for px in range(ix0, ix1):
                    i = ((y0 + py) * sw + (x0 + px)) * bpp
                    r, g, b = sheet_px[i], sheet_px[i + 1], sheet_px[i + 2]
                    tot += 1
                    if is_magenta(r, g, b):
                        mag_count += 1
                    elif is_dark_magenta_fringe(r, g, b):
                        if max(r, b) > 130:
                            mag_count += 1
                        else:
                            dark_count += 1
                            fg_colors.append((0, 0, 0))
                    else:
                        if r < 40 and g < 40 and b < 40:
                            dark_count += 1
                            fg_colors.append((0, 0, 0))
                        else:
                            fg_colors.append((r, g, b))
                            if r > 210 and g > 210 and b > 210:
                                bright_white += 1

            if mag_count > tot * 0.45 or not fg_colors:
                continue

            if bright_white >= max(2, int(len(fg_colors) * 0.22)) and dark_count > 0:
                grid[gy_i][gx_i] = (255, 255, 255)
            elif dark_count >= len(fg_colors) * 0.48:
                grid[gy_i][gx_i] = (0, 0, 0)
            else:
                non_blk = [c for c in fg_colors if c != (0, 0, 0)] or fg_colors
                rs = sorted(c[0] for c in non_blk)
                gs = sorted(c[1] for c in non_blk)
                bs = sorted(c[2] for c in non_blk)
                m = len(non_blk) // 2
                r, g, b = rs[m], gs[m], bs[m]
                if (r - g) > 30 and (b - g) > 30 and g < 80:
                    r = g = b = 0
                grid[gy_i][gx_i] = (r, g, b)

    return gw, gh, grid


def connected_blobs(grid, gw, gh):
    """8-connected foreground components; prunes stray 1-art-pixel specks."""
    seen = set()
    blobs = []
    for y in range(gh):
        for x in range(gw):
            if grid[y][x] is None or (x, y) in seen:
                continue
            stack = [(x, y)]
            pts = []
            while stack:
                cx, cy = stack.pop()
                if (cx, cy) in seen:
                    continue
                seen.add((cx, cy))
                pts.append((cx, cy))
                for dy in (-1, 0, 1):
                    for dx in (-1, 0, 1):
                        nx, ny = cx + dx, cy + dy
                        if 0 <= nx < gw and 0 <= ny < gh and grid[ny][nx] is not None and (nx, ny) not in seen:
                            stack.append((nx, ny))
            blobs.append(pts)
    kept = []
    for pts in blobs:
        if len(pts) == 1:
            x, y = pts[0]
            grid[y][x] = None
        else:
            kept.append(pts)
    return kept


def find_cheek(grid, gw, gh):
    """Centroid of Coco's periwinkle-blue cheek dot in art-pixel coordinates."""
    blues = [
        (x, y)
        for y in range(gh)
        for x in range(gw)
        if grid[y][x] is not None
        and grid[y][x][2] > 160
        and grid[y][x][0] < 140
        and grid[y][x][2] - grid[y][x][1] > 30
    ]
    if not blues:
        return None
    return (
        sum(x for x, _ in blues) / len(blues),
        sum(y for _, y in blues) / len(blues),
    )


def detect_and_clear_face_features(grid, gw, gh, clear_cheek=False):
    """Detect & clear the quantised eye (and optionally blue cheek) back to face yellow.

    Returns `(eye_cx, eye_cy, fh_x, cheek_x)` in art-pixel coordinates.
    """
    cheek = find_cheek(grid, gw, gh)
    if not cheek:
        return None
    cx, cy = int(round(cheek[0])), int(round(cheek[1]))
    ex0, ex1 = max(1, cx - 3), min(gw - 2, cx + 3)
    ey0, ey1 = max(1, cy - 7), min(gh - 2, cy - 2)

    def is_yellow(c):
        return c is not None and c[0] > 180 and c[1] > 180 and c[2] < 120

    def is_blue_cheek(c):
        return c is not None and c[2] > 160 and c[0] < 140 and c[2] - c[1] > 30

    def is_eye_pixel(x, y):
        c = grid[y][x]
        if c is None:
            return False
        is_dark = c[0] < 45 and c[1] < 45 and c[2] < 45
        is_white = min(c) > 200
        if not (is_dark or is_white):
            return False
        for dy in (-1, 0, 1):
            for dx in (-1, 0, 1):
                if grid[y + dy][x + dx] is None:
                    return False
        return True

    eye_pts = [(x, y) for y in range(ey0, ey1 + 1) for x in range(ex0, ex1 + 1) if is_eye_pixel(x, y)]
    if not eye_pts:
        return None
    eye_set = set(eye_pts)
    seen = set()
    clusters = []
    for p in eye_pts:
        if p in seen:
            continue
        stack = [p]
        comp = []
        while stack:
            qx, qy = stack.pop()
            if (qx, qy) in seen:
                continue
            seen.add((qx, qy))
            comp.append((qx, qy))
            for dy in (-1, 0, 1):
                for dx in (-1, 0, 1):
                    nb = (qx + dx, qy + dy)
                    if nb in eye_set and nb not in seen:
                        stack.append(nb)
        clusters.append(comp)
    eye = max(clusters, key=len)
    if len(eye) < 3:
        return None

    # Sample local face yellow around the eye.
    yellows = []
    for x, y in eye:
        for dy in (-1, 0, 1):
            for dx in (-1, 0, 1):
                nx, ny = x + dx, y + dy
                if 0 <= nx < gw and 0 <= ny < gh and is_yellow(grid[ny][nx]):
                    yellows.append(grid[ny][nx])
    if yellows:
        m = len(yellows) // 2
        face_yellow = (
            sorted(c[0] for c in yellows)[m],
            sorted(c[1] for c in yellows)[m],
            sorted(c[2] for c in yellows)[m],
        )
    else:
        face_yellow = (255, 251, 29)

    # Clear the old eye pixels and any dark seam pixels inside its bbox back to face yellow.
    b_minx, b_maxx = min(x for x, _ in eye), max(x for x, _ in eye)
    b_miny, b_maxy = min(y for _, y in eye), max(y for _, y in eye)
    for y in range(b_miny, b_maxy + 1):
        for x in range(b_minx, b_maxx + 1):
            c = grid[y][x]
            if (x, y) in eye_set or (c is not None and c[0] < 190 and c[1] < 190 and c[2] < 130):
                grid[y][x] = face_yellow

    if clear_cheek:
        # Clear the old blue cheek pixels (and transition pixels touching them) back to yellow.
        cheek_pts = [
            (x, y)
            for y in range(max(0, cy - 3), min(gh, cy + 3))
            for x in range(max(0, cx - 3), min(gw, cx + 3))
            if is_blue_cheek(grid[y][x])
        ]
        for x, y in cheek_pts:
            grid[y][x] = face_yellow
        for x, y in cheek_pts:
            for dy in (-1, 0, 1):
                for dx in (-1, 0, 1):
                    nx, ny = x + dx, y + dy
                    if 0 <= nx < gw and 0 <= ny < gh:
                        c = grid[ny][nx]
                        if c is not None and c[2] > 85 and c[0] < 215 and c[1] < 215 and abs(c[0] - c[1]) < 45:
                            grid[ny][nx] = face_yellow

    # Rightmost opaque art-pixel of the forehead, just above the eye/beak.
    fh_y = max(0, b_miny - 1)
    fh_x = b_maxx
    while fh_x + 1 < gw and grid[fh_y][fh_x + 1] is not None:
        fh_x += 1

    ecx = (b_minx + b_maxx + 1) / 2.0
    ecy = (b_miny + b_maxy + 1) / 2.0
    return dict(eye_cx=ecx, eye_cy=ecy, fh_x=fh_x, cheek_x=cheek[0])


def stamp_patch(rgba, out_w, out_h, ox, oy, patch):
    """Stamp a small 1:1 canvas-pixel RGBA patch onto `rgba` at `(ox, oy)`."""
    for dy, row in enumerate(patch):
        ty = oy + dy
        if ty < 0 or ty >= out_h:
            continue
        for dx, col in enumerate(row):
            if col is None:
                continue
            tx = ox + dx
            if tx < 0 or tx >= out_w:
                continue
            idx = (ty * out_w + tx) * 4
            rgba[idx] = col[0]
            rgba[idx + 1] = col[1]
            rgba[idx + 2] = col[2]
            rgba[idx + 3] = 255


def main():
    sw, sh, sbpp, sheet_px = read_png(SHEET)
    cw, ch = sw // COLS, sh // ROWS
    idle = load_idle_canvas()
    idle_w, idle_h = idle["art_w"], idle["art_h"]

    # Measure Frame 11 height on the sheet to recover the exact art-pixel pitch.
    x11, y11 = (COLS - 1) * cw, (ROWS - 1) * ch
    ys11 = [
        y
        for y in range(ch)
        for x in range(cw)
        if not is_magenta(
            sheet_px[((y11 + y) * sw + (x11 + x)) * sbpp],
            sheet_px[((y11 + y) * sw + (x11 + x)) * sbpp + 1],
            sheet_px[((y11 + y) * sw + (x11 + x)) * sbpp + 2],
        )
    ]
    pitch = (max(ys11) - min(ys11) + 1) / idle_h

    # Distance from right forehead edge to Coco's body anchor in art pixels (derived from idle.png).
    idle_fh_art = idle["forehead_r"] / ART_PIXEL
    idle_anchor_from_fh = idle_fh_art - ((idle["cheek"][0] / ART_PIXEL) - CHEEK_TO_ANCHOR_X)

    frames = []
    for i in range(COLS * ROWS):
        if i == COLS * ROWS - 1:
            # Canonical `idle.png` at full 1:1 canvas resolution -> 100% seamless handover.
            ax = idle_fh_art - idle_anchor_from_fh
            ay = idle_h - 1
            frames.append(dict(
                is_idle=True,
                gw=idle_w,
                gh=idle_h,
                ax=ax,
                ay=ay,
                left=0,
                right=idle_w - 1,
                top=0,
                bottom=idle_h - 1,
            ))
        else:
            row, col = divmod(i, COLS)
            gw, gh, grid = quantize_cell(sheet_px, sw, sbpp, col * cw, row * ch, cw, ch, pitch)
            blobs = connected_blobs(grid, gw, gh)
            realign_face = i in (8, 9)
            face = detect_and_clear_face_features(grid, gw, gh, clear_cheek=realign_face)
            main_blob = max(blobs, key=len)
            main_maxy = max(y for _, y in main_blob)
            pts = [p for b in blobs for p in b]
            all_maxy = max(y for _, y in pts)

            if i <= 6:
                low_xs = [x for x, y in main_blob if y >= main_maxy - 12]
                ax = (min(low_xs) + max(low_xs)) / 2.0
                ay = main_maxy
            elif i == 7:
                # Joyful mid-air leap: ground is the bottom of the broken shell halves.
                ax = face["cheek_x"] - CHEEK_TO_ANCHOR_X
                ay = all_maxy - 1
            elif realign_face:
                # Frames 08 & 09: align head by forehead edge to match idle/10/11 seamlessly.
                ax = (face["fh_x"] + 0.5) - idle_anchor_from_fh
                ay = main_maxy
            else:
                ax = face["cheek_x"] - CHEEK_TO_ANCHOR_X
                ay = main_maxy

            frames.append(dict(
                is_idle=False,
                realign_face=realign_face,
                gw=gw,
                gh=gh,
                grid=grid,
                face=face,
                ax=ax,
                ay=ay,
                left=min(x for x, _ in pts),
                right=max(x for x, _ in pts),
                top=min(y for _, y in pts),
                bottom=max(y for _, y in pts),
            ))

    # Common art-pixel canvas enclosing every frame cleanly.
    min_rel_x = min(math.floor(f["left"] - f["ax"]) for f in frames)
    max_rel_x = max(math.ceil(f["right"] - f["ax"]) for f in frames)
    min_rel_y = min(math.floor(f["top"] - f["ay"]) for f in frames)
    max_rel_y = max(math.ceil(f["bottom"] - f["ay"]) for f in frames)

    art_w = (max_rel_x - min_rel_x + 1) + MARGIN_X * 2
    art_h = (max_rel_y - min_rel_y + 1) + MARGIN_TOP + MARGIN_BOTTOM
    # Keep art dimensions even so canvas dimensions are multiples of 4: at
    # Canvas.pointsPerPixel = 1.25, every frame lands on exact integer points
    # (5 Retina device pixels per art pixel) with zero rounding distortion.
    if art_w % 2:
        art_w += 1
    if art_h % 2:
        art_h += 1
    anchor_x = MARGIN_X - min_rel_x
    anchor_y = MARGIN_TOP - min_rel_y

    out_w = art_w * ART_PIXEL
    out_h = art_h * ART_PIXEL
    print(f"pitch={pitch:.4f} px/artpx (idle {idle_w}x{idle_h} artpx -> {idle['w']}x{idle['h']} canvas px)")
    print(f"canvas={out_w}x{out_h} ({art_w}x{art_h} artpx), anchor=({anchor_x * ART_PIXEL},{anchor_y * ART_PIXEL})")

    for i, f in enumerate(frames):
        dx_shift = int(round(anchor_x - f["ax"]))
        dy_shift = int(round(anchor_y - f["ay"]))
        rgba = bytearray(out_w * out_h * 4)

        if f["is_idle"]:
            # Blit canonical `idle.png` at full 1:1 canvas resolution (preserves exact rounded eye).
            bx0 = dx_shift * ART_PIXEL
            by0 = dy_shift * ART_PIXEL
            iw, ih, irgba = idle["w"], idle["h"], idle["rgba"]
            for y in range(ih):
                ty = by0 + y
                if ty < 0 or ty >= out_h:
                    continue
                for x in range(iw):
                    tx = bx0 + x
                    if tx < 0 or tx >= out_w:
                        continue
                    si = (y * iw + x) * 4
                    if irgba[si + 3] == 0:
                        continue
                    di = (ty * out_w + tx) * 4
                    rgba[di:di + 4] = irgba[si:si + 4]
        else:
            grid = f["grid"]
            for y in range(f["gh"]):
                ty = y + dy_shift
                if ty < 0 or ty >= art_h:
                    continue
                row = grid[y]
                for x in range(f["gw"]):
                    col = row[x]
                    if col is None:
                        continue
                    tx = x + dx_shift
                    if tx < 0 or tx >= art_w:
                        continue
                    r, g, b = col
                    for py in range(ART_PIXEL):
                        ry = (ty * ART_PIXEL + py) * out_w
                        for px in range(ART_PIXEL):
                            idx = (ry + tx * ART_PIXEL + px) * 4
                            rgba[idx] = r
                            rgba[idx + 1] = g
                            rgba[idx + 2] = b
                            rgba[idx + 3] = 255
            if f["face"] is not None:
                ey_px = int(round((f["face"]["eye_cy"] + dy_shift) * ART_PIXEL - len(idle["eye_patch"]) / 2.0))
                if f["realign_face"]:
                    # Frames 08 & 09 only: align both eye and blue cheek to `idle.png`'s exact
                    # horizontal offset from the front edge of the forehead.
                    fh_r_px = (f["face"]["fh_x"] + dx_shift + 1) * ART_PIXEL - 1
                    ex_px = fh_r_px - idle["fh_to_eye_x"]
                    cx_px = fh_r_px - idle["fh_to_cheek_x"]
                    cy_px = ey_px + idle["eye_to_cheek_y"]
                    stamp_patch(rgba, out_w, out_h, ex_px, ey_px, idle["eye_patch"])
                    stamp_patch(rgba, out_w, out_h, cx_px, cy_px, idle["cheek_patch"])
                else:
                    ex_px = int(round((f["face"]["eye_cx"] + dx_shift) * ART_PIXEL - len(idle["eye_patch"][0]) / 2.0))
                    stamp_patch(rgba, out_w, out_h, ex_px, ey_px, idle["eye_patch"])

        write_png_rgba(OUT / f"hatch{i:02d}.png", out_w, out_h, rgba)

    print(f"{len(frames)} frame scritti in Assets/Hatch/")


if __name__ == "__main__":
    main()
