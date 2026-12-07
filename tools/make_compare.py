#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0
"""Joins the two sides filmed by tools/record_compare.gd into one video:
old on the left of a moving divider, new on the right of it.

    python3 tools/make_compare.py [out.mp4] [--check]

--check writes one picture per shot instead. Needs Pillow and ffmpeg.
"""
import math
import os
import subprocess
import sys
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "clips", "compare")
W, H, FPS = 2560, 1440, 60
FONT = "/System/Library/Fonts/HelveticaNeue.ttc"

# shot, heading, what to look at
SHOTS = [
    ("rapids", "Boulder rapids", "Same river, same flow bake, same style values. Only the surface detail differs."),
    ("narrows", "Into the narrows", "The maps stretch where the water speeds up."),
    ("boulders", "White water around rocks", "Foam is torn into streaks, not combed into fur."),
    ("above", "From above", "The foam moves at the calculated speed of the current."),
    ("pool", "Slow pool", "Two wave maps slide over each other at different speeds."),
    ("glacial", "Style: glacial", ""),
    ("peat", "Style: peat", ""),
    ("muddy", "Style: muddy", ""),
    ("rain", "Downpour", "Raindrop rings and storm mud work with both."),
    ("fall", "Waterfall", "The falling sheet is unchanged; the pool below it is new."),
    ("deck", "Quality preset: Deck", ""),
    ("low", "Quality preset: Low", "No depth buffer, no refraction."),
    ("flow_half", "Discharge x0.5, re-baked", "Less water: slower, and the white water dies down."),
    ("flow_more", "Discharge x1.6, re-baked", "More water: faster, and it whitens by itself."),
]
TITLE_S, END_S, FADE = 4.5, 7.0, 18


def font(size, bold=False):
    return ImageFont.truetype(FONT, size, index=1 if bold else 0)


def text(d, xy, s, f, fill=(255, 255, 255, 255), anchor="la"):
    d.text((xy[0] + 2, xy[1] + 3), s, font=f, fill=(0, 0, 0, 170), anchor=anchor)
    d.text(xy, s, font=f, fill=fill, anchor=anchor)


def frames(side, shot):
    d = os.path.join(SRC, side, shot)
    return [os.path.join(d, f) for f in sorted(os.listdir(d))]


def overlay(head, sub):
    """Captions of a shot: drawn once, pasted on every frame."""
    o = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    grad = Image.linear_gradient("L").resize((W, 230)).point(lambda v: int(v * 0.5))
    o.paste(Image.new("RGBA", (W, 230), (0, 0, 0, 255)), (0, H - 230), grad)
    d = ImageDraw.Draw(o)
    text(d, (80, H - (170 if sub else 130)), head, font(64, True))
    if sub:
        text(d, (80, H - 88), sub, font(38), (225, 232, 238, 255))
    return o


def tag(s, color):
    f = font(40, True)
    w = int(f.getlength(s)) + 56
    t = Image.new("RGBA", (w, 76), (0, 0, 0, 0))
    d = ImageDraw.Draw(t)
    d.rounded_rectangle((0, 0, w - 1, 75), 14, fill=color)
    d.text((w / 2, 37), s, font=f, fill=(255, 255, 255, 255), anchor="mm")
    return t


OLD = NEW = None


def divider(t):
    """Share of the width that shows the old side: half and half, then it
    sweeps over the picture once each way."""
    if t < 0.22:
        return 0.5
    u = (t - 0.22) / 0.78
    return 0.5 + 0.36 * math.sin(2 * math.pi * u) * math.sin(math.pi * min(1.0, u * 4, (1 - u) * 4) / 2)


def compose(a, b, share, over):
    x = int(W * share)
    out = b.copy()
    out.paste(a.crop((0, 0, x, H)), (0, 0))
    d = ImageDraw.Draw(out)
    d.rectangle((x - 2, 0, x + 2, H), fill=(255, 255, 255))
    out.paste(over, (0, 0), over)
    out.paste(OLD, (x - OLD.width - 28, 48), OLD)
    out.paste(NEW, (x + 28, 48), NEW)
    return out


def card(bg, lines):
    out = Image.blend(bg, Image.new("RGB", (W, H), (6, 14, 20)), 0.58)
    d = ImageDraw.Draw(out, "RGBA")
    for y, s, size, bold in lines:
        text(d, (W / 2, y), s, font(size, bold), anchor="mm")
    return out


TITLE = [
    (560, "Flowing Water for Godot", 118, True),
    (720, "Flow textures: painted water that rides the calculated current", 58, False),
    (860, "old: procedural noise     new: two wave maps + a foam map", 46, False),
]
END = [
    (390, "How it works", 92, True),
    (560, "Inspired by Source-engine water: two normal maps at different speeds", 50, False),
    (650, "Here the baked flow sets the speed, so every reach runs at its own pace", 50, False),
    (740, "White water appears where the current outruns its own waves", 50, False),
    (900, "Water cost on High at 2560x1600, Apple M4 Pro: 3.9-4.8 ms old, 2.8-3.3 ms new", 42, False),
    (1010, "Try it: examples/08_flow_textures.tscn, key 6 switches old / new", 42, False),
]


def load(p):
    return Image.open(p).convert("RGB")


def video():
    """Yields every frame; neighbouring parts cross-fade over FADE frames."""
    def title():
        fr = frames("new", "boulders")
        for k in range(int(TITLE_S * FPS)):
            yield card(load(fr[k % len(fr)]), TITLE)

    def part(shot, head, sub):
        fa, fb = frames("old", shot), frames("new", shot)
        over = overlay(head, sub)
        n = min(len(fa), len(fb))
        for k in range(n):
            yield compose(load(fa[k]), load(fb[k]), divider(k / n), over)

    def end():
        fr = frames("new", "rapids")
        for k in range(int(END_S * FPS)):
            yield card(load(fr[k % len(fr)]), END)

    tail = []
    for gen in [title()] + [part(*s) for s in SHOTS] + [end()]:
        buf = []
        for k, im in enumerate(gen):
            if k < len(tail):
                im = Image.blend(tail[k], im, (k + 1) / (len(tail) + 1))
            buf.append(im)
            if len(buf) > FADE:
                yield buf.pop(0)
        tail = buf
    yield from tail


def main():
    global OLD, NEW
    OLD, NEW = tag("OLD", (120, 52, 44, 225)), tag("NEW", (24, 110, 120, 225))
    args = [a for a in sys.argv[1:] if a != "--check"]
    if "--check" in sys.argv:
        for s in SHOTS:
            fa, fb = frames("old", s[0]), frames("new", s[0])
            k = int(min(len(fa), len(fb)) * 0.4)
            compose(load(fa[k]), load(fb[k]), divider(0.4), overlay(*s[1:])).save(os.path.join(SRC, "check_%s.jpg" % s[0]))
        return
    out = args[0] if args else os.path.join(HERE, "clips", "flow_textures_old_vs_new.mp4")
    ff = subprocess.Popen(["ffmpeg", "-loglevel", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24",
        "-s", "%dx%d" % (W, H), "-r", str(FPS), "-i", "-",
        "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p",
        "-c:v", "libx264", "-preset", "medium", "-crf", "17", "-maxrate", "40M", "-bufsize", "80M",
        "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709",
        "-movflags", "+faststart", out], stdin=subprocess.PIPE)
    n = 0
    for im in video():
        ff.stdin.write(im.tobytes())
        n += 1
    ff.stdin.close()
    if ff.wait() != 0:
        sys.exit("ffmpeg failed")
    print("%s: %.1f s" % (out, n / FPS))


main()
