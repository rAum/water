#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0
"""Packs pictures of water (normal maps, a foam map) into the two textures of
the "flow textures" water shader, for WaterStyle.wave_maps and foam_map. The
built-in maps are not made here but by make_maps.py. Needs numpy and Pillow.

    python3 tools/flow_textures/pack.py      (reads and writes source/)

source/ is not in the repository: put your own pictures there and adapt the
names and crops in main().

water_flow_waves.png   rg = slopes of the chop, ba = slopes of the swell
water_flow_foam.png    r = survival threshold (flat histogram: thresholding at
                       1 - c covers the fraction c of the water), g = shade,
                       ba = slopes of the foam's relief

Slopes are dh/du, dh/dv (v = down the image = downstream), 0.5 = flat.

Such pictures rarely tile, and normal maps disagree on the direction of green.
The ones this was written for:
  rapid_normal_dx.jpg    green points down (DirectX)
  rapid_sheet.webp       2x2 sheet, labels burnt in; its normal map is OpenGL
"""
import os
import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "source")
OUT = os.path.join(HERE, "..", "..", "addons", "flowing_water", "render")
SIZE = 1024


def load(name):
    return np.asarray(Image.open(os.path.join(SRC, name)).convert("RGB")).astype(np.float64) / 255.0


def resize(a, w, h):
    ch = [np.asarray(Image.fromarray(a[..., i].astype(np.float32), "F").resize((w, h), Image.LANCZOS))
          for i in range(a.shape[2])]
    return np.stack(ch, -1).astype(np.float64)


def seamless_axis(a, band, axis):
    """Cross-fades the last `band` pixels over the first ones. The weights are
    normalised by their RMS, so the overlap keeps the contrast of the rest
    (a plain cross-fade leaves a flat, blurry stripe at every seam)."""
    a = np.moveaxis(a, axis, 0)
    n = a.shape[0] - band
    t = (np.arange(band) + 0.5) / band
    t = t * t * (3 - 2 * t)
    t = t.reshape((-1,) + (1,) * (a.ndim - 1))
    out = a[:n].copy()
    out[:band] = (a[:band] * t + a[n:] * (1 - t)) / np.sqrt(t * t + (1 - t) ** 2)
    return np.moveaxis(out, 0, axis)


def seamless(a, frac):
    m = a.mean((0, 1))
    a = a - m
    a = seamless_axis(a, int(a.shape[0] * frac), 0)
    return seamless_axis(a, int(a.shape[1] * frac), 1) + m


def blur(a, sx, sy=None):
    """Gaussian blur that wraps around, so tiling survives it."""
    sy = sx if sy is None else sy
    fy = np.fft.fftfreq(a.shape[0])[:, None]
    fx = np.fft.fftfreq(a.shape[1])[None, :]
    g = np.exp(-2 * np.pi ** 2 * ((fx * sx) ** 2 + (fy * sy) ** 2))
    return np.fft.ifft2(np.fft.fft2(a) * g).real


def equalise(a):
    r = np.empty(a.size)
    r[np.argsort(a, axis=None, kind="stable")] = (np.arange(a.size) + 0.5) / a.size
    return r.reshape(a.shape)


def slopes(rgb, green_down):
    n = rgb * 2 - 1
    z = np.maximum(n[..., 2], 0.3)
    s = np.stack([-n[..., 0] / z, (-n[..., 1] if green_down else n[..., 1]) / z], -1)
    return s


def pack_slopes(s, rms):
    """Same strength for every map: the shader decides how rough water is."""
    s = s - s.mean((0, 1))
    s = s * (rms / np.sqrt((s ** 2).mean()))
    return 0.5 + 0.5 * np.tanh(s)      # soft clip: no flattened peaks


def wrap_error(a):
    inner = np.abs(np.diff(a, axis=0)).mean() + np.abs(np.diff(a, axis=1)).mean()
    return (np.abs(a[0] - a[-1]).mean() + np.abs(a[:, 0] - a[:, -1]).mean()) / inner


def save(a, name, folder=OUT):
    print("%s: wrap error %.2f x the interior gradient (1 = seamless)" % (name, wrap_error(a)))
    Image.fromarray((np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8), "RGBA").save(
        os.path.join(folder, name), optimize=True)


def main():
    # chop: the large normal map (its outermost pixels are a dirty border)
    chop = slopes(load("rapid_normal_dx.jpg")[6:-6, 6:-6], True)
    chop = resize(seamless(chop, 0.14), SIZE, SIZE)
    # swell: the sheet's normal map, above its burnt-in label; smoothed, its
    # foam speckle belongs to the foam map and not to the water
    sheet = load("rapid_sheet.webp")
    swell = slopes(sheet[6:408, 606:1194], False)
    swell = resize(seamless(swell, 0.22), SIZE, SIZE)
    swell = np.stack([blur(swell[..., i], 3.5) for i in range(2)], -1)
    save(np.concatenate([pack_slopes(chop, 0.42), pack_slopes(swell, 0.42)], -1), "water_flow_waves.png", SRC)

    foam = load("rapid_foam.webp").mean(2)[4:-4, 4:-4, None]
    foam = resize(seamless(foam, 0.12), SIZE, SIZE)[..., 0]
    f = blur(foam, 1.3)                 # the source is dithered
    # Order in which the water turns white. The painted map is mostly pure
    # black and pure white; wider blurs rank the pixels inside those, so foam
    # grows out of its streaks and strands instead of switching on as a decal.
    order = 0.62 * f + 0.24 * blur(foam, 5, 10) + 0.14 * blur(foam, 16, 34)
    # The painting has whole columns that are mostly white or mostly black.
    # Scrolled downstream they would draw permanent white lanes along the
    # river: level it, so that only the baked flow decides where foam is.
    order -= blur(order, 70, 110)
    order /= np.sqrt(blur(order ** 2, 70, 110)) + 1e-3
    survive = equalise(order)
    # shade: bubbles in front of each other, darker pores
    d = f - blur(foam, 9, 14)
    shade = np.clip(0.72 + d * 0.55 + 0.2 * (blur(foam, 3) - 0.5), 0, 1)
    h = blur(foam, 2.2) * 0.6 + blur(foam, 6) * 1.4
    rel = np.stack([np.roll(h, -1, 1) - np.roll(h, 1, 1), np.roll(h, -1, 0) - np.roll(h, 1, 0)], -1)
    save(np.concatenate([survive[..., None], shade[..., None], pack_slopes(rel, 0.4)], -1), "water_flow_foam.png", SRC)


if __name__ == "__main__":
    main()
