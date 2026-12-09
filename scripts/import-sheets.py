#!/usr/bin/env python3
"""Import Coco's redrawn animation sheets into Assets/Sprites/.

The sheets arrive as large generated PNGs on a magenta field, one folder per state,
each holding a plain and a hatted version. The hat is DRAWN INTO the art now, which is
why nothing is stamped on at runtime any more.

Three things make this more than a resize.

**The sheets are drawn at different scales.** Measured on import, the perched bird is
412 px tall in `idle`, 342 in `blink` and about 237 in `pecked` — nearly 1.9x between
the extremes. Fitting each frame to the canvas would make Coco change size the moment
she started eating, so every sheet is normalised by the bird's STANDING height, taken
as the tallest frame in that sheet, which is always a head-up one.

**A hat is not extra bird.** Normalising the hatted sheets the same way would shrink the
bird under the hat — `idle` measures 412 px tall and `idle_hat` 526, and the difference
is the hat. Width is very nearly hat-invariant (535 against 535), so a hatted sheet is
matched to its plain twin by the width of the SAME frame.

**Frames must register against each other.** The anchor is the TAIL TIP and the GROUND
LINE — the blob's left edge and its bottom. Feet were tried first and are worse than
they sound: with her head down at the ground the lowest pixels ARE the head, so a
"bottom slice" heuristic tracked the beak and reported the anchor swinging 165 px
through the peck cycle. The tail moves 7.

    scripts/import-sheets.py [source-dir]        # default Assets/Sheets/
"""
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "Assets" / "Sprites"
# The drawn sheets live in the repo, beside what they produce. They used to be read
# from the Desktop, which meant the sprite set could only be regenerated on one
# machine — the same trap as a hard-coded developer path in a bundle.
SOURCE = ROOT / "Assets" / "Sheets"
CANVAS_W = 208
CANVAS_H = 168
# The bird standing, in canvas pixels. The old perched sprites were 48 tall in a 64
# canvas, and matching that keeps her the size she already was on screen.
STAND_H = 80
# Points left below the ground line, for a wing that dips under where her feet stand.
# Without it the flight frames had to be slid up to fit, which put her head 21 points
# above where it sits when she is perched and made every take-off jump.
FLOOR_MARGIN = 26
FUZZ = "25%"
PAD = 40        # source px kept around each bird, so loose seeds travel with the frame

# Existing original sheets stay untouched unless explicitly re-imported.
# New sheets added for Window Perching and Mouse Awareness:
# - `sidestep` (frame 0 reused as `look_front`, already in the repo)
# - `perch_idle`, `perch_land`, `perch_takeoff`, `perch_preen`, `look_gaze`
SHEETS = {
    "idle":   dict(rows=1, anchor="perch", names=["idle"]),
    "sad":    dict(rows=1, anchor="perch", names=["sad"]),
    "blink":  dict(rows=2, anchor="perch", names=[f"blink_{i}" for i in range(4)]),
    "petted": dict(rows=2, anchor="perch", names=[f"petted_{i}" for i in range(4)]),
    "walk":   dict(rows=1, anchor="perch", names=[f"walk_{i}" for i in range(4)]),
    "fly":    dict(rows=2, anchor="air",   names=[f"fly_{i}" for i in range(4)]),
    "pecked": dict(rows=2, anchor="perch", names=[f"peck_{i}" for i in range(8)]),
    # Held in the hand and twisting to get out of it. Anchored in the air like flight,
    # and for the same reason: her feet are off the ground, so a ground line would put
    # the bird wherever her dangling toes happened to reach in that frame.
    "struggle": dict(rows=2, anchor="air", names=[f"struggle_{i}" for i in range(8)]),
    # Front-facing standing pose reused from existing `sidestep` sheet (frame 0).
    "sidestep": dict(rows=1, anchor="front", names=["look_front"], indices=[0]),
    # Window-perching animations (tail/claws can dip slightly below rim into FLOOR_MARGIN).
    "perch_idle": dict(rows=1, anchor="air", names=["perch_idle", "perch_blink"], hard_alpha=True),
    "perch_land": dict(rows=2, anchor="perch", ref_index=3,
                       names=[f"perch_land_{i}" for i in range(4)], hard_alpha=True),
    "perch_takeoff": dict(rows=1, anchor="air",
                          names=[f"perch_takeoff_{i}" for i in range(3)], hard_alpha=True),
    "perch_preen": dict(rows=2, anchor="perch",
                        names=[f"perch_preen_{i}" for i in range(4)], hard_alpha=True),
    # Slipping & tumbling when a perched window moves out from under her, then catching air.
    "fall": dict(rows=2, anchor="air",
                 names=[f"fall_{i}" for i in range(4)], hard_alpha=True),
    # Mouse-awareness gaze orientations (profile up/down + front curious head tilt).
    "look_gaze": dict(rows=1, anchor="gaze", ref_index=0,
                      names=["look_up", "look_down", "look_front_tilt"], hard_alpha=True),
}


def run(args):
    return subprocess.run(args, capture_output=True, text=True, check=True).stdout


def size(path):
    return [int(v) for v in run(["magick", str(path), "-format", "%w %h", "info:"]).split()]


def keyed(path):
    return ["magick", str(path), "-fuzz", FUZZ, "-transparent", "magenta", "-alpha", "set"]


def birds(path, rows):
    """Every bird on the sheet, in reading order.

    Found by connected components over the whole sheet rather than by slicing a grid:
    the drawn cells are not evenly spaced, and cutting on assumed boundaries sheared
    the tail off frames that sat flush against one.
    """
    out = run(keyed(path) + [
        "-alpha", "extract", "-threshold", "50%",
        "-define", "connected-components:verbose=true",
        "-define", "connected-components:area-threshold=400",
        "-connected-components", "8", "null:"])
    found = []
    for line in out.splitlines()[1:]:
        m = re.match(r"\s*\d+:\s+(\d+)x(\d+)\+(\d+)\+(\d+)\s+([\d.]+),([\d.]+)\s+([\d.e+]+)\s+(\S+)",
                     line)
        if not m:
            continue
        w, h, x, y = (int(m.group(i)) for i in (1, 2, 3, 4))
        cx, cy, area, colour = float(m.group(5)), float(m.group(6)), float(m.group(7)), m.group(8)
        if "255,255,255" not in colour and "gray(255)" not in colour:
            continue                                  # the empty field, not the art
        found.append(dict(w=w, h=h, x=x, y=y, cx=cx, cy=cy, area=area))
    if not found:
        return [], []
    sheet_w, sheet_h = size(path)
    # Rules between cells are not found this way: where they cross they form a single
    # blob whose bounding box covers the whole sheet, so it is neither small enough to
    # be debris nor thin enough to look like a line — and a box that size cannot act as
    # a neighbour either. They are found by projection instead, below.
    rules = grid_rules(path)
    if not found:
        return [], rules
    # Birds are all much of a size; seeds and motion ticks are an order smaller.
    biggest = max(f["area"] for f in found)
    found = [f for f in found if f["area"] > biggest * 0.25]
    height = max(f["y"] + f["h"] for f in found)
    band = height / rows
    found.sort(key=lambda f: (int(f["cy"] // band), f["cx"]))
    return found, rules


def grid_rules(path):
    """Columns and rows that are drawn rules between cells, as one-pixel-wide boxes.

    A rule runs the full height or width of the sheet, so it covers its whole column;
    the bird covers at most a third of one. Averaging the alpha down to a single row
    (and a single column) separates them cleanly and costs one resize each.
    """
    w, h = size(path)
    found = []
    for vertical in (True, False):
        geometry = f"{w}x1!" if vertical else f"1x{h}!"
        out = run(keyed(path) + ["-alpha", "extract", "-resize", geometry,
                                 "-depth", "8", "txt:-"])
        for line in out.splitlines()[1:]:
            m = re.match(r"(\d+),(\d+): \((\d+)", line)
            if not m:
                continue
            coverage = int(m.group(3)) / 255
            if coverage < 0.8:
                continue
            i = int(m.group(1)) if vertical else int(m.group(2))
            found.append(dict(x=i, y=0, w=1, h=h) if vertical
                         else dict(x=0, y=i, w=w, h=1))
    return found


def head_metrics(path):
    """(cheek centre, head area) of a rendered frame, or None.

    The periwinkle cheek dot marks the head in any pose, and the bright yellow within
    reach of it is the face — measured with a radius so the yellow-green on her body
    does not join in and make a perched head look three times the size of a flying one.
    """
    out = run(["magick", str(path), "-depth", "8", "txt:-"])
    px = {}
    for line in out.splitlines()[1:]:
        m = re.match(r"(\d+),(\d+): \([^)]*\)\s+#([0-9A-F]{8})", line)
        if m and int(m.group(3)[6:8], 16) > 127:
            px[(int(m.group(1)), int(m.group(2)))] = m.group(3)[:6]
    def rgb(h):
        return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)
    # The party hat is blue-and-white striped, so a plain "find the periwinkle" search
    # finds the HAT and reports her head up where the pom-pom is. A height threshold was
    # tried and cannot separate them — her cheek sits 32% of the way down and the hat
    # reaches 30% — so the blue is grouped into blobs and the LOWEST one wins. The cheek
    # is always below the hat, whatever the pose.
    blue = {q for q, c in px.items()
            if (lambda C: C[2] > 140 and C[2] - C[1] > 25 and C[0] < 160)(rgb(c))}
    if not blue:
        return None
    blobs, seen = [], set()
    for start in blue:
        if start in seen:
            continue
        group, stack = [], [start]
        while stack:
            q = stack.pop()
            if q in seen or q not in blue:
                continue
            seen.add(q)
            group.append(q)
            x, y = q
            stack += [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1),
                      (x + 1, y + 1), (x - 1, y - 1), (x + 1, y - 1), (x - 1, y + 1)]
        blobs.append(group)

    def measure(group):
        cx = sum(x for x, _ in group) / len(group)
        cy = sum(y for _, y in group) / len(group)
        face = [q for q, c in px.items()
                if (lambda C: C[0] > 200 and C[1] > 200 and C[2] < 110)(rgb(c))
                and abs(q[0] - cx) <= 11 and abs(q[1] - cy) <= 11]
        return (cx, cy), len(face)

    # A blob with no yellow around it is not a cheek. Keying magenta out leaves the odd
    # purple pixel along an edge, and a single stray one below her feet is lower than
    # she is, so "the lowest blob wins" handed back a point off the bird with a head
    # area of nothing — which, on an air-anchored sheet, is read as a bird drawn far
    # too small and scaled up until it no longer fits the canvas.
    measured = [(g, measure(g)) for g in blobs]
    best_face = max(face for _, (_, face) in measured)
    if best_face:
        measured = [m for m in measured if m[1][1] >= best_face * 0.4]
    _, result = max(measured, key=lambda m: sum(y for _, y in m[0]) / len(m[0]))
    return result


PERCHED = None
AIR_K = {}


def main():
    global PERCHED
    args = sys.argv[1:]
    only = None
    source = SOURCE
    if "--only" in args:
        idx = args.index("--only")
        only = set(args[idx + 1:])
        args = args[:idx]
    if args:
        source = Path(args[0]).expanduser()

    # Pre-load PERCHED reference from existing idle.png when running selectively.
    if (OUT / "idle.png").exists():
        m = head_metrics(OUT / "idle.png")
        if m:
            PERCHED = dict(cheek=m[0], area=m[1])

    for sheet, spec in SHEETS.items():
        if only is not None and sheet not in only:
            continue
        plain = {}
        for suffix in ("", "_hat"):
            src = source / sheet / f"{sheet}{suffix}.png"
            if not src.exists():
                print(f"  missing: {src}")
                continue
            all_found, rules = birds(src, spec["rows"])
            if not all_found:
                print(f"  {src.name}: nothing found")
                continue
            indices = spec.get("indices")
            found = [all_found[i] for i in indices if i < len(all_found)] if indices else all_found
            ref_override = spec.get("ref_index")
            ref = ref_override if (ref_override is not None and ref_override < len(found)) else max(range(len(found)), key=lambda i: found[i]["h"])
            if suffix == "":
                scale = STAND_H / found[ref]["h"]
                plain = dict(scale=scale, w=found[ref]["w"], index=ref)
                note = f"stand={found[ref]['h']}px"
            else:
                mate = found[plain["index"]] if plain and plain["index"] < len(found) else found[ref]
                scale = plain["scale"] * plain["w"] / mate["w"]
                note = f"width-matched on frame {plain['index']}"
            widest = max(f["w"] for f in found)
            tallest = max(f["h"] for f in found)
            if widest * scale > CANVAS_W:
                scale = CANVAS_W / widest
                note += f", shrunk to fit {widest}px"
            # One placement for the whole sheet, so frames cannot drift against each
            # other: the tail tip sits at a common left margin, the ground line at the
            # canvas floor.
            x0 = (CANVAS_W - widest * scale) / 2

            def margins(f):
                """How far the crop may reach before it meets the next bird."""
                left = right = top = bottom = PAD
                # Rules and ALL birds on the sheet count as neighbours.
                for o in all_found + rules:
                    if o is f:
                        continue
                    if o["x"] + o["w"] <= f["x"]:
                        left = min(left, max(0, f["x"] - (o["x"] + o["w"]) - 2))
                    if o["x"] >= f["x"] + f["w"]:
                        right = min(right, max(0, o["x"] - (f["x"] + f["w"]) - 2))
                    if o["y"] + o["h"] <= f["y"]:
                        top = min(top, max(0, f["y"] - (o["y"] + o["h"]) - 2))
                    if o["y"] >= f["y"] + f["h"]:
                        bottom = min(bottom, max(0, o["y"] - (f["y"] + f["h"]) - 2))
                return left, right, top, bottom

            def emit(name, f, scale, target_x, target_y, ax, ay):
                ml, mr, mt, mb = margins(f)
                cx0, cy0 = max(0, f["x"] - ml), max(0, f["y"] - mt)
                crop = f"{f['w'] + ml + mr}x{f['h'] + mt + mb}+{cx0}+{cy0}"
                vx = (ax - cx0) * scale - target_x
                vy = (ay - cy0) * scale - target_y
                alpha_ops = [
                    "-channel", "A", "-threshold", "50%", "+channel",
                    "(", "+clone", "-alpha", "extract",
                    "-define", "connected-components:area-threshold=30",
                    "-define", "connected-components:mean-color=true",
                    "-connected-components", "8", "-threshold", "50%", ")",
                    "-alpha", "off", "-compose", "CopyOpacity", "-composite",
                ] if spec.get("hard_alpha") else []
                run(keyed(src) + [
                    "-crop", crop, "+repage",
                    "-filter", "Box", "-resize", f"{scale * 100:.4f}%",
                    "-background", "none", "-alpha", "set", "-gravity", "none",
                    "-extent", f"{CANVAS_W}x{CANVAS_H}{vx:+.0f}{vy:+.0f}",
                ] + alpha_ops + [
                    "-alpha", "on", "-strip",
                    f"PNG32:{OUT / (name + suffix + '.png')}"])
                return dict(cx0=cx0, cy0=cy0, vx=vx, vy=vy)

            placed = {}
            for name, f in zip(spec["names"], found):
                if spec["anchor"] == "perch":
                    ax, target_x = f["x"], x0
                    ay, target_y = f["y"] + f["h"], CANVAS_H - 1 - FLOOR_MARGIN
                elif spec["anchor"] == "front":
                    # Horizontally centred on Coco's standing body, feet on the ground line.
                    ax, target_x = f["x"] + f["w"] / 2, CANVAS_W / 2
                    ay, target_y = f["y"] + f["h"], CANVAS_H - 1 - FLOOR_MARGIN
                elif spec["anchor"] == "gaze":
                    if name.startswith("look_front"):
                        ax, target_x = f["x"] + f["w"] / 2, CANVAS_W / 2
                    else:
                        ax, target_x = f["x"], x0
                    ay, target_y = f["y"] + f["h"], CANVAS_H - 1 - FLOOR_MARGIN
                else:
                    ax, target_x = f["x"] + f["w"] / 2, CANVAS_W / 2
                    ay, target_y = f["y"] + f["h"] / 2, CANVAS_H / 2
                placed[name] = emit(name, f, scale, target_x, target_y, ax, ay)

            anchors_air = {}
            if spec["anchor"] == "air" and PERCHED:
                # Flight, calibrated against the perched poses rather than measured on
                # its own. Scaling a wingbeat by its bounding box makes her a smaller
                # bird in the air — the wings inflate the box, so the body shrinks to
                # fit — and centring each frame on its own box makes her bob as the
                # wings change span. Both are fixed by working from the HEAD: match its
                # size, then pin it where it sits when she is perched.
                #
                # Iterated, because one pass does not land it. The head is measured on
                # the rendered frame, and re-rendering at the corrected scale moves
                # which source pixels fall inside it, so the answer shifts a little
                # each time. One pass left her flying 10% small.
                for _ in range(6):
                    metrics = {}
                    for name in spec["names"]:
                        got = head_metrics(OUT / f"{name}{suffix}.png")
                        if got:
                            metrics[name] = got
                    if not metrics:
                        break
                    mean_area = sum(a for _, a in metrics.values()) / len(metrics)
                    if not mean_area:
                        break
                    if suffix and AIR_K.get(sheet):
                        # The hat covers part of her yellow head, so the hatted frames
                        # measure smaller and would be scaled up to compensate: she
                        # would fly a size larger on her birthday. Inherit instead.
                        step = AIR_K[sheet] / (AIR_K.get(sheet + "_applied", 1.0) or 1.0)
                        AIR_K[sheet + "_applied"] = AIR_K[sheet]
                    else:
                        step = (PERCHED["area"] / mean_area) ** 0.5
                        AIR_K[sheet] = AIR_K.get(sheet, 1.0) * step
                    if abs(step - 1) < 0.01:
                        break
                    scale *= step
                    for name, f in zip(spec["names"], found):
                        if name not in metrics:
                            continue
                        (rcx, rcy), _ = metrics[name]
                        prev = placed[name]
                        src_cx = (rcx + prev["vx"]) / (scale / step) + prev["cx0"]
                        src_cy = (rcy + prev["vy"]) / (scale / step) + prev["cy0"]
                        anchors_air[name] = (src_cx, src_cy)
                        placed[name] = emit(name, f, scale, PERCHED["cheek"][0],
                                            PERCHED["cheek"][1], src_cx, src_cy)
                # Then slide the whole sheet just far enough to fit. Her lower wing
                # reaches well below her head in one of the four, and the head is
                # anchored where it sits when she is perched, so the frame can hang off
                # the canvas even when it would otherwise fit. One shift for the sheet,
                # never per frame, or the registration this all exists to protect goes.
                # Worked out from the source boxes and the transform, not measured on
                # the rendered frames: a frame that already hangs off the canvas reads
                # back clipped, so measuring it under-reports exactly the overhang the
                # nudge exists to remove.
                spans = []
                for name, f in zip(spec["names"], found):
                    if name not in anchors_air:
                        continue
                    cx, cy = anchors_air[name]
                    tx, ty = PERCHED["cheek"]
                    spans.append(((f["x"] - cx) * scale + tx,
                                  (f["x"] + f["w"] - cx) * scale + tx,
                                  (f["y"] - cy) * scale + ty,
                                  (f["y"] + f["h"] - cy) * scale + ty))
                if spans:
                    left = min(a for a, _, _, _ in spans)
                    right = max(b for _, b, _, _ in spans)
                    top = min(c for _, _, c, _ in spans)
                    bottom = max(d for _, _, _, d in spans)
                    dx = dy = 0.0
                    if right > CANVAS_W - 2:
                        dx = (CANVAS_W - 2) - right
                    if left + dx < 2:
                        dx = 2 - left
                    if bottom > CANVAS_H - 2:
                        dy = (CANVAS_H - 2) - bottom
                    if top + dy < 2:
                        dy = 2 - top
                    if abs(dx) > 0.5 or abs(dy) > 0.5:
                        for name, f in zip(spec["names"], found):
                            if name not in anchors_air:
                                continue
                            cx, cy = anchors_air[name]
                            emit(name, f, scale, PERCHED["cheek"][0] + dx,
                                 PERCHED["cheek"][1] + dy, cx, cy)
                        note += f", nudged {dx:+.0f},{dy:+.0f} to fit"
                note += f", head-matched to perched ({AIR_K.get(sheet, 1):.3f}x)"

            if sheet == "idle" and suffix == "":
                m = head_metrics(OUT / "idle.png")
                if m:
                    PERCHED = dict(cheek=m[0], area=m[1])

            print(f"  {src.name}: {len(found)} frame(s), {note}, "
                  f"scale={scale:.4f}, box={widest}x{tallest}")


if __name__ == "__main__":
    main()
