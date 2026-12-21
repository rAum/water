#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0
"""Composes side-by-side wiping comparison video & stills:
CURRENT (FLOW_TEXTURES) on the left vs NEW (NEXTGEN) on the right.

    python3 tools/make_nextgen_compare.py [out.mp4] [--check] [--bench "text"]
"""
import math
import os
import subprocess
import sys
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "clips", "nextgen_compare")
W, H, FPS = 1280, 720, 30
FONT = "/System/Library/Fonts/HelveticaNeue.ttc"

SHOTS = [
    ("rapids", "Boulder rapids", "Rolling wave packets, orbital crests, backlit translucency & close parallax foam."),
    ("narrows", "Into the narrows", "3D Snell-refracted bed ray & wave-coupled Jacobian caustics."),
    ("boulders", "Mountain stream", "Exact s/p dielectric Fresnel, aerated subsurface cloud & meniscus contact."),
    ("pond", "Spectral wind pond", "2-band directional spectrum (Grainger 2023), anisotropic glitter & swash waves."),
    ("waterfall", "Waterfall & plunge pool", "Subsurface aerated bubble cloud under Fresnel reflection + boiling foam."),
    ("glacial", "Glacial style", "Two-segment Beer-Lambert optics with Snell emergence & bed return."),
    ("vortex", "Free-surface whirlpool", "Euler pressure-balanced funnel, spiral foam & spiraling floating logs."),
]
TITLE_S, END_S, FADE = 3.2, 4.8, 12


def font(size, bold=False):
    try:
        return ImageFont.truetype(FONT, size, index=1 if bold else 0)
    except Exception:
        return ImageFont.load_default()


def text(d, xy, s, f, fill=(255, 255, 255, 255), anchor="la"):
    d.text((xy[0] + 1, xy[1] + 2), s, font=f, fill=(0, 0, 0, 185), anchor=anchor)
    d.text(xy, s, font=f, fill=fill, anchor=anchor)


def frames(side, shot):
    d = os.path.join(SRC, side, shot)
    if not os.path.isdir(d):
        return []
    return [os.path.join(d, f) for f in sorted(os.listdir(d)) if f.endswith(".jpg")]


def overlay(head, sub):
    o = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    grad = Image.linear_gradient("L").resize((W, 125)).point(lambda v: int(v * 0.58))
    o.paste(Image.new("RGBA", (W, 125), (0, 0, 0, 255)), (0, H - 125), grad)
    d = ImageDraw.Draw(o)
    text(d, (36, H - (90 if sub else 68)), head, font(32, True))
    if sub:
        text(d, (36, H - 48), sub, font(19), (225, 234, 240, 255))
    return o


def tag(s, color):
    f = font(18, True)
    w = int(f.getlength(s)) + 28
    t = Image.new("RGBA", (w, 38), (0, 0, 0, 0))
    d = ImageDraw.Draw(t)
    d.rounded_rectangle((0, 0, w - 1, 37), 8, fill=color)
    d.text((w / 2, 19), s, font=f, fill=(255, 255, 255, 255), anchor="mm")
    return t


OLD = NEW = None


def divider(t):
    if t < 0.22:
        return 0.5
    u = (t - 0.22) / 0.78
    return 0.5 + 0.34 * math.sin(2 * math.pi * u) * math.sin(math.pi * min(1.0, u * 4, (1 - u) * 4) / 2)


def compose(a, b, share, over):
    x = int(W * share)
    out = b.copy()
    out.paste(a.crop((0, 0, x, H)), (0, 0))
    d = ImageDraw.Draw(out)
    d.rectangle((x - 1, 0, x + 1, H), fill=(255, 255, 255))
    out.paste(over, (0, 0), over)
    if x - OLD.width - 14 >= 8:
        out.paste(OLD, (x - OLD.width - 14, 20), OLD)
    if x + 14 + NEW.width <= W - 8:
        out.paste(NEW, (x + 14, 20), NEW)
    return out


def card(bg, lines):
    out = Image.blend(bg, Image.new("RGB", (W, H), (7, 16, 24)), 0.62)
    d = ImageDraw.Draw(out, "RGBA")
    for y, s, size, bold in lines:
        text(d, (W / 2, y), s, font(size, bold), anchor="mm")
    return out


def load(p):
    return Image.open(p).convert("RGB")


def make_grid(stills):
    cols, rows = 2, 3
    tw, th = 640, 360
    grid = Image.new("RGB", (cols * tw, rows * th), (10, 16, 22))
    for i, im in enumerate(stills[:6]):
        r, c = divmod(i, cols)
        grid.paste(im.resize((tw, th), Image.LANCZOS), (c * tw, r * th))
    out = os.path.join(SRC, "comparison_grid.jpg")
    grid.save(out, quality=92)
    print("grid:", out)


def main():
    global OLD, NEW
    OLD = tag("CURRENT (FLOW_TEXTURES)", (125, 52, 44, 228))
    NEW = tag("NEW (NEXTGEN)", (20, 118, 130, 228))
    bench_line = "Toggle live in examples: key 6 cycles FLOW_TEXTURES / NEXTGEN / REALISTIC  |  key P polarizer"
    args = sys.argv[1:]
    if "--bench" in args:
        idx = args.index("--bench")
        if idx + 1 < len(args):
            bench_line = args[idx + 1]
        args = args[:idx] + args[idx + 2:]
    check_only = "--check" in args
    args = [a for a in args if a != "--check"]

    if check_only:
        grid_imgs = []
        for s in SHOTS:
            fa, fb = frames("old", s[0]), frames("new", s[0])
            if not fa or not fb:
                continue
            k = int(min(len(fa), len(fb)) * 0.4)
            im = compose(load(fa[k]), load(fb[k]), 0.5, overlay(*s[1:]))
            out_p = os.path.join(SRC, "check_%s.jpg" % s[0])
            im.save(out_p, quality=92)
            print("still:", out_p)
            grid_imgs.append(im)
        if grid_imgs:
            make_grid(grid_imgs)
        return

    out = args[0] if args else os.path.join(HERE, "clips", "nextgen_vs_current.mp4")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    title_lines = [
        (260, "Flowing Water — Branch: nextgen-water", 52, True),
        (345, "Nextgen-inspired upgraded water vs current v1.3.1", 28, False),
        (415, "Spectral wind • Rolling packets • 3D bed ray • Jacobian caustics • Vortex", 21, False),
    ]
    end_lines = [
        (205, "What changed on branch nextgen-water", 44, True),
        (290, "2-band directional wind spectrum (GPU compute) + orbital swell", 23, False),
        (335, "6 rolling wave packets, backlit crests, 2-layer parallax foam", 23, False),
        (380, "3D Snell bed-ray refraction, Jacobian caustics & 2-segment optics", 23, False),
        (425, "Anisotropic sun glitter, polarizer & free-surface WaterVortex node", 23, False),
        (495, bench_line, 19, False),
    ]

    def video():
        def title():
            fr = frames("new", "rapids") or frames("old", "rapids")
            for k in range(int(TITLE_S * FPS)):
                yield card(load(fr[k % len(fr)]), title_lines)

        def part(shot, head, sub):
            fa, fb = frames("old", shot), frames("new", shot)
            if not fa or not fb:
                return
            over = overlay(head, sub)
            n = min(len(fa), len(fb))
            for k in range(n):
                yield compose(load(fa[k]), load(fb[k]), divider(k / max(n - 1, 1)), over)

        def end():
            fr = frames("new", "pond") or frames("new", "rapids")
            for k in range(int(END_S * FPS)):
                yield card(load(fr[k % len(fr)]), end_lines)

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

    ff = subprocess.Popen([
        "ffmpeg", "-loglevel", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24",
        "-s", "%dx%d" % (W, H), "-r", str(FPS), "-i", "-",
        "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p",
        "-c:v", "libx264", "-preset", "medium", "-crf", "19", "-maxrate", "16M", "-bufsize", "32M",
        "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709",
        "-movflags", "+faststart", out
    ], stdin=subprocess.PIPE)
    n = 0
    for im in video():
        ff.stdin.write(im.tobytes())
        n += 1
    ff.stdin.close()
    if ff.wait() != 0:
        sys.exit("ffmpeg failed")
    print("%s: %.1f s (%d frames)" % (out, n / FPS, n))


if __name__ == "__main__":
    main()
