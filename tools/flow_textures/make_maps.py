#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0
"""Makes the two textures of the "flow textures" water shader from nothing but
a random seed. Needs numpy and Pillow; takes about a minute.

    python3 tools/flow_textures/make_maps.py      (then let Godot re-import)

water_flow_waves.png   rg = slopes of the chop, ba = slopes of the swell
water_flow_foam.png    r = survival threshold (flat histogram: thresholding at
                       1 - c covers the fraction c of the water), g = shade,
                       ba = slopes of the foam's relief

Slopes are dh/du, dh/dv (v = down the image = downstream), 0.5 = flat.
Everything is computed on a torus, so the maps tile by construction, and no
column is whiter than another (scrolled downstream, a white column would draw
a permanent white lane along the river).

pack.py makes the same two textures from pictures instead.
"""
import os
import sys
import numpy as np
from PIL import Image

sys.dont_write_bytecode = True
from pack import blur, equalise, pack_slopes, save

N = 1024
rng = np.random.default_rng(8)
FY = np.fft.fftfreq(N)[:, None] * N      # cycles per tile
FX = np.fft.fftfreq(N)[None, :] * N
K = np.hypot(FX, FY)


def field(spec):
    """Random periodic field with the given amplitude spectrum, rms 1."""
    f = np.fft.fft2(rng.standard_normal((N, N))) * spec
    f[0, 0] = 0
    a = np.fft.ifft2(f).real
    return a / a.std()


def band(lo, hi, p):
    return np.where((K >= lo) & (K <= hi), np.maximum(K, 1e-9) ** -p, 0.0)


def grad(a):
    f = np.fft.fft2(a)
    return (np.fft.ifft2(2j * np.pi * FX * f).real, np.fft.ifft2(2j * np.pi * FY * f).real)


def sample(a, x, y):
    """Bilinear read at pixel coordinates, wrapping."""
    x0 = np.floor(x).astype(np.int64)
    y0 = np.floor(y).astype(np.int64)
    fx = x - x0
    fy = y - y0
    x0 %= N
    y0 %= N
    x1 = (x0 + 1) % N
    y1 = (y0 + 1) % N
    return ((a[y0, x0] * (1 - fx) + a[y0, x1] * fx) * (1 - fy)
            + (a[y1, x0] * (1 - fx) + a[y1, x1] * fx) * fy)


def waves(k0, width, spread, sharp, bend, patchy, curl=0.28):
    """Short-crested waves around k0 cycles per tile running down the image:
    crests pinched, troughs wide, bent and grouped by the eddies under them."""
    along = np.abs(FY) / np.maximum(K, 1e-9)                   # 1 = runs downstream
    spec = np.exp(-(np.log(np.maximum(K, 1e-9) / k0) / width) ** 2) * (0.12 + along ** spread)
    h = field(spec)
    # crests: folding two independent wave fields gives ridges that fork and
    # end like real ones
    h = h - sharp * np.sqrt(h ** 2 + 0.05) - 0.6 * sharp * np.sqrt(field(spec) ** 2 + 0.05)
    h *= np.exp(patchy * field(band(2, 10, 1.0)))
    # two rounds of bending: a large slow one, then the small eddies
    yy, xx = np.mgrid[0:N, 0:N].astype(np.float64)
    for lo, hi, m in ((1, 5, 1.0), (5, 18, curl)):
        wx, wy = field(band(lo, hi, 1.4)), field(band(lo, hi, 1.4))
        h = sample(h, xx + wx * bend * m * 0.7, yy + wy * bend * m)
    g = np.stack(grad(blur(h - h.mean(), 0.9)), -1)
    return g / g.std()


def foam_lines():
    """Foam gathers where the surface water sinks. Let millions of specks
    drift on a turbulent surface whose flow is partly convergent: they end up
    in the lace of lines and knots seen on every river. The flow is stretched
    downstream, as the current stretches it."""
    n = 2600
    g = (np.arange(n) + 0.5) / n * N
    px, py = [a.ravel() + rng.uniform(-0.2, 0.2, n * n) for a in np.meshgrid(g, g)]
    ky = FY * 1.9                # downstream scales are longer than across
    kk = np.hypot(FX, ky)
    amp = np.where((kk >= 3) & (kk <= 70), np.maximum(kk, 1e-9) ** -1.55, 0.0)

    def potential():
        return np.fft.fft2(rng.standard_normal((N, N))) * amp / np.maximum(kk, 1e-9)

    psi = [potential(), potential()]
    phi = [potential(), potential()]
    steps = 34
    for s in range(steps):
        a = 0.5 * np.pi * s / steps * 1.6             # the eddies slowly change
        ps = psi[0] * np.cos(a) + psi[1] * np.sin(a)
        ph = phi[0] * np.cos(a) + phi[1] * np.sin(a)
        u = np.fft.ifft2(1j * FY * ps * 0.8 + 1j * FX * ph * 0.62).real
        v = np.fft.ifft2(-1j * FX * ps * 0.8 + 1j * FY * ph * 0.62).real
        m = np.sqrt((u ** 2 + v ** 2).mean())
        if s == 0:
            scale = 1.7 / m
        du, dv = sample(u, px, py) * scale, sample(v, px, py) * scale
        px, py = px + du, py + dv
    xi, yi = np.floor(px).astype(np.int64) % N, np.floor(py).astype(np.int64) % N
    d = np.bincount(yi * N + xi, minlength=N * N).reshape(N, N).astype(np.float64)
    return d / d.mean()


def bubbles(count, size):
    """Distance to the nearest of `count` bubbles over its size: pores."""
    d2 = np.full((N, N), 9.0)
    for x, y, r in zip(rng.uniform(0, N, count), rng.uniform(0, N, count), size * rng.lognormal(0, 0.45, count)):
        w = int(r * 1.8) + 2
        xs = np.arange(int(x) - w, int(x) + w + 1)
        ys = np.arange(int(y) - w, int(y) + w + 1)
        q = ((xs[None, :] - x) ** 2 + (ys[:, None] - y) ** 2) / r ** 2
        ix = np.ix_(ys % N, xs % N)
        d2[ix] = np.minimum(d2[ix], q)
    return np.sqrt(d2)


def main():
    chop = waves(30.0, 0.5, 1.4, 0.5, 34.0, 0.35, 0.1) + 0.75 * waves(56.0, 0.5, 1.0, 0.45, 26.0, 0.4, 0.1) \
        + 0.35 * waves(100.0, 0.4, 0.8, 0.3, 18.0, 0.45, 0.1)
    swell = waves(8.0, 0.5, 1.6, 0.6, 60.0, 0.35) + 0.5 * waves(19.0, 0.5, 1.4, 0.5, 44.0, 0.5)
    swell = np.stack([blur(swell[..., i], 2.2) for i in range(2)], -1)
    save(np.concatenate([pack_slopes(chop, 0.42), pack_slopes(swell, 0.42)], -1), "water_flow_waves.png")

    d = foam_lines()
    dens = np.log(0.04 + blur(d, 0.9)) * 0.55 + np.log(0.1 + blur(d, 2.6, 3.4)) * 0.55 \
        + np.log(0.2 + blur(d, 9, 14)) * 0.35
    dens /= dens.std()
    # bubbles: domes that stand in the foam, open pores where it is thin
    big, small = bubbles(2600, 7.5), bubbles(16000, 3.4)
    pore = np.maximum(np.clip(1 - big, 0, 1), 0.7 * np.clip(1 - small, 0, 1))
    wall = np.exp(-((big - 1) / 0.16) ** 2) + 0.6 * np.exp(-((small - 1) / 0.25) ** 2)
    order = dens - 0.75 * pore + 0.28 * wall
    # nothing larger than a patch of foam may be whiter than the rest
    order -= blur(order, 80, 120)
    order /= np.sqrt(blur(order ** 2, 80, 120)) + 1e-3
    order -= order.mean(0, keepdims=True) * 0.8
    thick = equalise(blur(dens, 2.0))
    shade = np.clip(0.52 + 0.34 * thick + 0.16 * wall - 0.24 * pore, 0, 1)
    h = blur(thick, 2.5) * 5.0 + blur(0.6 * wall - 0.5 * pore, 1.0)
    save(np.concatenate([equalise(order)[..., None], shade[..., None],
                         pack_slopes(np.stack(grad(h), -1), 0.4)], -1), "water_flow_foam.png")


main()
