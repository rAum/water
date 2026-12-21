#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0
"""Composes two split-screen wiping comparison MP4 videos & 2x3 contact sheets:
  1. tools/clips/nextgen_interactivity.mp4  (wade, shove, carry, fall, rain, polarizer)
  2. tools/clips/nextgen_styles.mp4         (spring, clear_mountain, lowland, peat, muddy, flow_surge)

Usage:
  python3 tools/make_nextgen_showcase.py [--check]
"""
import math
import os
import subprocess
import sys
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "clips", "nextgen_showcase")
W, H, FPS = 1280, 720, 30
FONT = "/System/Library/Fonts/HelveticaNeue.ttc"
TITLE_S, END_S, FADE = 2.8, 3.8, 12

INTERACTIVITY_SHOTS = [
    ("wade", "Wading upstream", "Ripples, bow wake, foam & current push against the player."),
    ("shove", "Shoving a floating log", "Buoyancy roll, wave packets, splash & downstream drift."),
    ("carry", "Pick up & throw log", "Throw splash boil opening into a torn ring of foam."),
    ("fall", "Stepping into the waterfall", "Falling sheet parts around the player with thickened ropes."),
    ("rain", "Heavy downpour & storm mud", "Falling rain streaks, raindrop rings & runoff turbidity."),
    ("polarizer", "Nextgen polarizing lens (key P)", "Cuts s-polarized surface glare to reveal pebbles & Jacobian caustics."),
]

STYLE_SHOTS = [
    ("spring", "Style: spring", "Crystal-clear spring water with sharp wave-coupled Jacobian caustics."),
    ("clear_mountain", "Style: clear_mountain", "Two-segment Beer-Lambert optics with clean Fresnel reflections."),
    ("lowland", "Style: lowland", "Wide slow silty river with glassy slicks & spectral wind ripples."),
    ("peat", "Style: peat", "Tannin-stained dark amber forest water with shallow bed visibility."),
    ("muddy", "Style: muddy", "Opaque ochre flood water with lit suspended sediment & dirty foam."),
    ("flow_surge", "Discharge x1.6 (re-baked live)", "Fast high-water surge with rolling packets & spilling crest foam."),
]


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


def divider(t):
    if t < 0.22:
        return 0.5
    u = (t - 0.22) / 0.78
    return 0.5 + 0.34 * math.sin(2 * math.pi * u) * math.sin(math.pi * min(1.0, u * 4, (1 - u) * 4) / 2)


def compose(a, b, share, over, old_tag, new_tag):
    x = int(W * share)
    out = b.copy()
    out.paste(a.crop((0, 0, x, H)), (0, 0))
    d = ImageDraw.Draw(out)
    d.rectangle((x - 1, 0, x + 1, H), fill=(255, 255, 255))
    out.paste(over, (0, 0), over)
    if x - old_tag.width - 14 >= 8:
        out.paste(old_tag, (x - old_tag.width - 14, 20), old_tag)
    if x + 14 + new_tag.width <= W - 8:
        out.paste(new_tag, (x + 14, 20), new_tag)
    return out


def card(bg, lines):
    out = Image.blend(bg, Image.new("RGB", (W, H), (7, 16, 24)), 0.62)
    d = ImageDraw.Draw(out, "RGBA")
    for y, s, size, bold in lines:
        text(d, (W / 2, y), s, font(size, bold), anchor="mm")
    return out


def load(p):
    return Image.open(p).convert("RGB")


def tags_for(shot, default_old, default_new, pol_old, pol_new):
    if shot == "polarizer":
        return pol_old, pol_new
    return default_old, default_new


def make_grid(stills, grid_name):
    cols, rows = 2, 3
    tw, th = 640, 360
    grid = Image.new("RGB", (cols * tw, rows * th), (10, 16, 22))
    for i, im in enumerate(stills[:6]):
        r, c = divmod(i, cols)
        grid.paste(im.resize((tw, th), Image.LANCZOS), (c * tw, r * th))
    out = os.path.join(SRC, grid_name)
    grid.save(out, quality=92)
    print("grid:", out)


def render_pack(shots, out_mp4, grid_name, title_lines, end_lines, check_only):
    def_old = tag("CURRENT (FLOW_TEXTURES)", (125, 52, 44, 228))
    def_new = tag("NEW (NEXTGEN)", (20, 118, 130, 228))
    pol_old = tag("NEXTGEN (POLARIZER OFF)", (115, 76, 40, 228))
    pol_new = tag("NEXTGEN (POLARIZER ON)", (20, 118, 130, 228))

    if check_only:
        stills = []
        for s in shots:
            fa, fb = frames("old", s[0]), frames("new", s[0])
            if not fa or not fb:
                print("missing:", s[0])
                continue
            k = int(min(len(fa), len(fb)) * 0.45)
            ot, nt = tags_for(s[0], def_old, def_new, pol_old, pol_new)
            im = compose(load(fa[k]), load(fb[k]), 0.5, overlay(*s[1:]), ot, nt)
            out_p = os.path.join(SRC, "check_%s.jpg" % s[0])
            im.save(out_p, quality=92)
            print("still:", out_p)
            stills.append(im)
        if stills:
            make_grid(stills, grid_name)
        return

    os.makedirs(os.path.dirname(out_mp4), exist_ok=True)

    def video():
        def title():
            fr = frames("new", shots[0][0]) or frames("old", shots[0][0])
            for k in range(int(TITLE_S * FPS)):
                yield card(load(fr[k % len(fr)]), title_lines)

        def part(shot, head, sub):
            fa, fb = frames("old", shot), frames("new", shot)
            if not fa or not fb:
                return
            over = overlay(head, sub)
            ot, nt = tags_for(shot, def_old, def_new, pol_old, pol_new)
            n = min(len(fa), len(fb))
            for k in range(n):
                yield compose(load(fa[k]), load(fb[k]), divider(k / max(n - 1, 1)), over, ot, nt)

        def end():
            fr = frames("new", shots[-1][0]) or frames("new", shots[0][0])
            for k in range(int(END_S * FPS)):
                yield card(load(fr[k % len(fr)]), end_lines)

        tail = []
        for gen in [title()] + [part(*s) for s in shots] + [end()]:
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
        "-movflags", "+faststart", out_mp4
    ], stdin=subprocess.PIPE)
    n = 0
    for im in video():
        ff.stdin.write(im.tobytes())
        n += 1
    ff.stdin.close()
    if ff.wait() != 0:
        sys.exit("ffmpeg failed for " + out_mp4)
    print("%s: %.1f s (%d frames)" % (out_mp4, n / FPS, n))


def main():
    check_only = "--check" in sys.argv
    render_pack(
        INTERACTIVITY_SHOTS,
        os.path.join(HERE, "clips", "nextgen_interactivity.mp4"),
        "interactivity_grid.jpg",
        [
            (260, "Flowing Water — NEXTGEN Interactivity", 52, True),
            (345, "Wading, floating logs, waterfall parting, downpour & polarizer", 25, False),
            (415, "Branch: nextgen-water  |  CURRENT vs NEW", 21, False),
        ],
        [
            (230, "Interactivity on branch nextgen-water", 44, True),
            (315, "Full ripple sim, wakes, splash boil & torn rings preserved", 23, False),
            (360, "Waterfall sheet parting & floating log buoyancy on wave packets", 23, False),
            (405, "Key 6: FLOW_TEXTURES / NEXTGEN / REALISTIC  |  Key P: Polarizer", 21, False),
        ],
        check_only,
    )
    render_pack(
        STYLE_SHOTS,
        os.path.join(HERE, "clips", "nextgen_styles.mp4"),
        "styles_grid.jpg",
        [
            (260, "Flowing Water — NEXTGEN Styles Showcase", 52, True),
            (345, "spring • clear_mountain • lowland • peat • muddy • flow x1.6", 25, False),
            (415, "Branch: nextgen-water  |  CURRENT vs NEW", 21, False),
        ],
        [
            (230, "All water styles supported", 44, True),
            (315, "Two-segment optics adapt to clear, tannin, glacial & flood water", 23, False),
            (360, "Spectral wind ripples & Jacobian caustics scale with turbidity", 23, False),
            (405, "Try in examples: key 5 cycles styles  |  key 6 switches variant", 21, False),
        ],
        check_only,
    )


if __name__ == "__main__":
    main()
