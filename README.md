# Flowing Water

Rivers, streams, waterfalls and ponds for **Godot 4.7**. Draw a river down a
slope, press **Bake**, and get water that flows around rocks, pushes the
player and carries floating objects. A Steam Deck quality preset is
included (not yet measured on a Deck). Pure GDScript and shaders: no
GDExtension, nothing to compile.

<p align="center">
  <img src="docs/images/waterfall.jpg" alt="A cascade: a stream stepping down over two rock ledges into a foaming pool" width="800">
</p>
<p align="center">
  See here how I use it in my game and check youtube video:
</p>

  [![Interactive water in Jan Twardowski game (Godot)](https://img.youtube.com/vi/tzGb0UrBmG4/maxresdefault.jpg)](https://www.youtube.com/watch?v=tzGb0UrBmG4)

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue" alt="License: Apache-2.0"></a>
  <img src="https://img.shields.io/badge/Godot-4.7-478cbf" alt="Godot 4.7">
</p>

## In motion

<table>
  <tr>
    <td><img src="docs/images/clip_wade.gif" alt="Wading down a stream: ripples, a wake and floating logs drifting past" width="320"></td>
    <td><img src="docs/images/clip_fall.gif" alt="Stepping into the waterfall: the falling sheet parts around the body" width="320"></td>
  </tr>
  <tr>
    <td align="center">Wading: ripples, wake, the current's push</td>
    <td align="center">Step into a waterfall and the sheet parts around you</td>
  </tr>
  <tr>
    <td><img src="docs/images/clip_shove.gif" alt="Running into a floating log knocks it away" width="320"></td>
    <td><img src="docs/images/clip_carry.gif" alt="Picking up a log and throwing it into the stream" width="320"></td>
  </tr>
  <tr>
    <td align="center">Shove floating logs</td>
    <td align="center">Pick them up and throw them back in</td>
  </tr>
  <tr>
    <td><img src="docs/images/clip_styles.gif" alt="Cycling through the water style presets on the same pool" width="320"></td>
    <td><img src="docs/images/clip_flow.gif" alt="Raising the river's discharge: the flow is re-baked live and runs faster and whiter" width="320"></td>
  </tr>
  <tr>
    <td align="center">Style presets, from glacial to muddy to toon</td>
    <td align="center">More water: the flow is re-baked live</td>
  </tr>
  <tr>
    <td><img src="docs/images/clip_cascade.gif" alt="Wading up to a cascade: two falls one above the other, each landing in its own foaming pool" width="320"></td>
    <td><img src="docs/images/cascade.jpg" alt="The cascade from the side: the lower fall pouring between boulders" width="320"></td>
  </tr>
  <tr>
    <td align="center">Cascades: every steep step of a river is a fall</td>
    <td align="center">Each fall lands in its own boiling pool</td>
  </tr>
</table>

Images and clips are recorded in the author's demo scenes, which are not part
of this repository (see [License](#license)). The cascade (top image, last row)
has `fall_volume` on; the other clips use the defaults.

## Waterfalls with volume

<p align="center">
  <img src="experiments/waterfalls/compare/01_void.jpg" alt="Three heavy waterfalls, 2, 7 and 20 m high: above with a gap behind the water, below filled back to the rock" width="800">
</p>

Optionally (`fall_volume`, experimental), a fall is as thick and violent as
the water it carries. Heavy falls fill the gap back to the rock (below;
above, with `fall_fill` at 0). To try it, open this repository in Godot 4.7
and run the [waterfall gallery](experiments/waterfalls/README.md).

## What's new in 1.5.0

- **Skyline reflections**: `NEXTGEN` water can mirror banks and woods off a
  map of heights (`WaterSkylineMap`, `WaterManager.set_skyline()`). A cheap
  stand-in for screen-space reflections on the Deck and Low presets. Off
  until you give it a map; see the
  [manual](addons/flowing_water/README.md#cheap-reflections-the-skyline-map).

## What's new in 1.4.0

- **NEXTGEN water variant** (`WaterStyle.Variant.NEXTGEN`): optional
  physically grounded renderer with 2-band GPU spectral wind, rolling wave
  packets, 3D Snell refraction, wave-coupled Jacobian caustics, two-segment
  Beer-Lambert depth optics, half-resolution linear-HDR planar reflections,
  anisotropic GGX sun glitter, polarizer and advected close-range foam relief.
  Adds zero GPU cost when no visible body uses `NEXTGEN`.
- **`WaterVortex` node**: free-surface Euler pressure-balance whirlpool with
  CPU buoyancy/velocity queries and an interactive 3D gizmo (Undo/Redo).
- **WebGL2 / Compatibility support**: `NEXTGEN` runs on `gl_compatibility`
  within the 16-sampler limit via animated wind fallback and analytical
  6-mode vertex swell, with automatic `Quality.DECK` on web exports.
- **Editor UX/DX**: contextual `WaterStyle` inspector, five ready-made
  `nextgen_*.tres` presets, a 3D viewport **Water** live preview toolbar,
  river telemetry, scale warnings and 1-click **Stream / River / Great River**
  presets (`bake_row_step`, `chunk_length`, `max_bake_depth`).

<table>
  <tr>
    <td><img src="docs/images/clip_nextgen_stream.gif" alt="NEXTGEN mountain rapids rushing past boulders with rolling waves, Snell refraction and Jacobian caustics" width="320"></td>
    <td><img src="docs/images/clip_nextgen_great_river.gif" alt="5 km Great River reach with shallow gravel bars, sun glitter and planar tree reflections" width="320"></td>
  </tr>
  <tr>
    <td align="center">NEXTGEN mountain rapids: rolling waves, Snell refraction and Jacobian caustics</td>
    <td align="center">5 km Great River: shallow gravel bars, sun glitter and planar tree reflections</td>
  </tr>
  <tr>
    <td><img src="docs/images/clip_nextgen_gorge.gif" alt="30 m deep canyon gorge showing Beer-Lambert depth optics and rippling planar mirror reflections" width="320"></td>
    <td><img src="docs/images/clip_nextgen_vortex.gif" alt="Alpine lake with spectral wind swells and an active WaterVortex whirlpool pulling floating logs" width="320"></td>
  </tr>
  <tr>
    <td align="center">30 m deep canyon gorge: Beer-Lambert depth optics and rippling planar mirror</td>
    <td align="center">Alpine lake &amp; WaterVortex: spectral wind swells and live whirlpool pulling logs</td>
  </tr>
</table>

## Install

1. Copy [`addons/flowing_water/`](addons/flowing_water) into your project's
   `addons/` folder (or download the repository zip and keep only that folder).
2. **Project → Project Settings → Plugins** → enable **Flowing Water**.

The addon is self-contained and works in an empty project. The full manual
(nodes, baking, styles, gameplay API, underwater, quality presets) is in
[addons/flowing_water/README.md](addons/flowing_water/README.md).

## Getting started

1. Add a **WaterRiver** node and draw its curve down a slope over ground
   that has a collider (terrain and rocks as `StaticBody3D`).
2. Set the width per point, then press **Bake** in the inspector.
3. Add a **WaterInteractor** to your character and a **WaterFloater** to
   anything that should float.

Ponds (**WaterPond**), river-to-pond joins (**WaterJunction**), styles,
quality presets and the gameplay API are covered in the
[manual](addons/flowing_water/README.md).

## Repository layout

```
addons/flowing_water/   the addon: the only folder you need in your game
docs/                   images for this page
experiments/waterfalls/ waterfall gallery: heights, flows, widths and settings compared
tools/                  a check of what counts as water around a fall
project.godot           opens the gallery
```

## License

Copyright 2026 Piotr Gródek and the Flowing Water contributors. Licensed
under the [Apache License, Version 2.0](LICENSE); see also [NOTICE](NOTICE).

This repository contains no third-party code or assets. The images on this
page are the author's own renders. The demo scenes are not distributed
here; they use CC0 textures and rock scans from
[Poly Haven](https://polyhaven.com), which are not included.

## Disclaimer

Flowing Water is a personal, open-source project developed in the author's
spare time, on personal equipment. It is not affiliated with, sponsored or
endorsed by, and does not represent any current or former employer of the
author; the views and code here are the author's own. Names of third-party
projects (Godot Engine, Poly Haven, Steam Deck) are used only to identify
the software, assets and hardware involved and do not imply endorsement by
their owners.

Generative AI tools were used in developing this project, including code
and documentation.

Flowing Water is provided "as is", without warranty of any kind (see the
license). To the maximum extent permitted by applicable law, the author
accepts no liability for any damages or losses arising from its use.
