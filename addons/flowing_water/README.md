# Flowing Water

Rivers, streams, waterfalls and ponds for Godot 4.7. Draw a river down a
slope, press **Bake**, and get water that flows correctly around rocks,
reacts to the player, and carries floating objects. It has a Steam Deck
quality preset (not yet measured on a Deck). Pure GDScript and shaders — no GDExtension, nothing to compile.

The flow is **baked once** from the river bed and the obstacles (the same
pipeline as the mountain-stream prototype: depth → Manning speed → constant
discharge → pressure projection on face fluxes → wake, foam, aeration,
surface offset). The game only draws it; gameplay queries read baked CPU
arrays, never the GPU.

---

## Installing and enabling

1. Copy `addons/flowing_water/` into your project.
2. Project → Project Settings → Plugins → enable **Flowing Water**.

Enabling registers the `WaterManager` autoload, the gizmos, the inspector
buttons and the shader globals (written to your project settings so exports
work). Disabling removes the autoload and editor hooks; the shader-global
declarations stay (they are inert and removing them would break saved water
scenes).

The plugin is self-contained and works in an empty project.

## Scale and conventions

Build in metres: the water nodes assume real-world sizes (a person is about
1.75 m tall, a mountain stream 3-5 m wide, a lowland river about 15 m).
The bake raycasts against your collision shapes (`StaticBody3D` terrain and
rocks), so give the river bed and every rock in the water a collider.

**Interacting with floating objects**: anything with a `WaterFloater` joins
the `flowing_water_grabbable` group, so game code can find bodies to shove,
pick up or throw; a `WaterInteractor` on your character reports depth and
the current's push (see "Character and floating-object API").

This repository contains the addon only. The example scenes and the demo
seen in the images are not distributed with it: they use third-party
textures and models that are not redistributed here.

## Drawing a river

1. Add a **WaterRiver** node. It is a `Path3D`: edit the curve with the
   normal path tools. The curve marks the **water surface** line.
2. Drag the handles on each side of every point to set the width there.
3. Use the inspector buttons:
   - **Snap to terrain** — drops every point onto the colliders below
     (+`snap_surface_height`).
   - **Make downhill** — lowers points so the path only descends. A scene
     warning appears while any part runs uphill.
   - **Rebuild mesh** — rebuilds the ribbon (rows every 0.5 m, 0.25 m when
     steeper than 15 %, 0.1 m on waterfalls; ~40 m chunks, one material).
   - **Bake** — raycasts the bed against `collision_mask`, runs the solver
     on a worker thread (progress on the button), and saves the result as
     `.res` next to the scene.

**Waterfalls** need no special node: wherever the curve drops steeper than
`waterfall_threshold` (0.3), the river becomes a fall. It is still the
same river - the bake accelerates the water with gravity
(`v = sqrt(v0^2 + 2 g h)`), so speed and white water rise smoothly through
the lip. What a fall adds, following how real falls and production game
falls are built:

- **A free-fall arc**: the surface leaves the lip in a parabola. The
  horizontal distance between the lip and the foot of your curve is how
  far the fastest water is thrown.
- **A brink per column, baked**: the fall does not start on one straight
  line across the ribbon. The bake compares the bed under every column
  with the channel just upstream: where the ground has dropped away the
  water is already in the air, up to 2.5 m above the curve's lip, so the
  sheet starts where the rock ends. Each column then falls on its own arc
  from its own brink, thrown as far as its baked speed carries it (slow
  shallow water at the sides lands closer to the rock, 75-100 % of the
  curve's throw), and a column that lands early becomes pool. A bank that
  is dry at the brink stays dry all the way down, so the sheet is only as
  wide as the water that reaches the edge. None of this costs anything at
  runtime: it is stored in the WaterData (`fall_lead`, `fall_throw`,
  `fall_sheet`, `fall_wet`, per-cell `cell_slope`) and built into the
  mesh. Re-bake after moving the terrain or rocks at a fall.
- **Thickness**: the fall is a sheet with an upper and a lower surface.
  It is as thick as the flow at the brink (0.715 of the flow depth, the
  classic free-overfall result) and thins as it accelerates, because
  thickness x speed stays constant. Each column starts from its own depth
  at the brink and the sheet thins out toward its sides, where the upper
  and lower surface meet. The surface also draws down over the last metre
  before the brink and leaves it at that height, and the river's own
  colour and foam carry on over the edge, so there is no seam between
  river and fall.
- **Volume** (experimental, off by default): `fall_volume` on the river
  makes a fall as thick, white and violent as the water it carries and the
  height it drops: break-up by height, widening by entrained air, ropes,
  gathering into a column, and impact, each on its own switch.
  `fall_thickness` scales the thickness. *Pool behind* carries the pool's
  surface on behind the fall, back to the rock. `fall_fill` lets heavy water
  fill the void between the fall and the rock, from the lip down to the
  pool; light falls hang free and caves stay open. `fall_volume_min_drop`
  keeps falls lower than that many metres as thin sheets (on the low ledges
  of a cascade the thick body shows as a pale line along the brink); not
  together with *Pool behind*. No re-bake needed.
- **Distance from the cliff**: `fall_reach` on the river, or the handle on
  the orange line below each fall. 1 lands on the foot of the curve (the
  full arc), 0 runs straight down the rock face and over its ledges. One
  value for all falls of a river; no re-bake needed.
- **Filling the bed**: where the bed is wider than the drawn width, as in a
  plunge pool, the bake lets the water fill it level to its banks
  (`fill_to_banks`, on by default, up to 4 m a side). Rivers baked before
  this need a re-bake. With no bank to hold it, the surface still runs down
  to the ground at the sides.
- **Aeration**: clear and glassy where it leaves the lip unbroken, white
  once it has taken in air, tearing into separate strands lower down.
  Thin water breaks up first: the baked thickness x speed (the water
  passing per metre of width) runs out toward the sides of the fall, and
  there the sheet frays into strands and beads instead of ending in a cut.
- **Structure**: a fall texture (`render/water_fall.res`, generated by
  `WaterNoise.generate_fall`) holds what the eye reads in a real fall:
  long columns from the uneven lip, *jets* - lumps of water with a dense
  head and a fraying tail, splatted as particles - and fine fibres. The
  shader reads it in the water's own frame: its coordinate down the fall
  is time of flight since the lip (the mesh carries it per vertex, with
  the speed and metres fallen, in `CUSTOM0`), so every feature rides
  down with its water and stretches as the water accelerates: compact
  jets at the lip, long fast streaks lower down. Columns wander apart
  the longer they fly. Both surfaces scroll at slightly different speeds
  - parallax through the sheet. Thin water between strands stays
  translucent. The sheet billows more the further it has fallen.
- **Impact**: the last half metre of the sheet is a ragged, heaving wall
  of boiling white, and the pool right under the fall (`CUSTOM0.w`,
  fading over a few metres downstream) is beaten into closed foam that
  breaks into lace as it drifts away, so the sheet never meets the pool
  in a line. Drops fall alongside with the baked velocity, drawn as soft
  streaks along their own velocity that lengthen as they speed up
  (`render/water_droplet.gdshader`), most of them shed by the thin edges
  of the sheet. Three layers of particles along the foot of the sheet as
  drawn hide what is left of the line: *churn*, a bank of dense white puffs
  that rolls out over the pool in tongues and fades into the foam; *burst*,
  drops thrown up and downstream on arcs, as fast as the water that lands;
  and *mist*, which rises from the foot and drifts off with the wind.
  `fall_churn`, `fall_burst` and `fall_mist` on the river set the amount of
  each (0 = off, 1 = default, up to 3); no re-bake needed.
  A higher fall also sheds fine mist on its way down: a thin *veil* that
  comes off water more than a metre below the brink, is carried down and
  out from the face, then hangs and goes with the wind (`fall_veil`, 0 =
  none, up to 2; a 3 m fall has a wisp, a 20 m one a veil).
  Mist and spray are lit (darker in shade, glowing with the sun behind
  them) and fade out within a few metres of the camera, so standing in
  the mist does not put a veil over the screen. Rings keep the pool
  moving.
- **Bodies in the fall**: a `WaterInteractor` (a character) or a
  `WaterFloater` (a log held in the water) that stands in a falling sheet
  parts it. The water it catches is not lost: some bursts off as spray
  and the rest runs off the body's sides, so a gap opens below it with a
  fuller, thicker, whiter rope of water down each side. The gap starts
  as an arch (a body's top is round) and narrows as it falls, as the
  water beside it spreads in. When it steps out, the
  gap and the ropes travel down with the water and the fall closes from
  the top. This is a small grid in the fall's own frame (across x time
  of flight, `render/fall_hits.gd`) that holds how much water falls in
  each column (flux), its sideways velocity and how torn it is. In that
  frame all water moves down at one second per second, so moving it down
  is just advancing a ring buffer; only the rows a body has disturbed
  are stepped (their flux drifts sideways and is conserved).
  Anything can take part: join the `flowing_water_fall_blockers` group
  and return `[[bottom: Vector3, top_y: float, radius: float], ...]`
  from `fall_blocker_shapes()`.

**Banks**: the river needs ground to end against. Where water reaches the
side of the ribbon (the bank there is lower than the surface), the bake
draws the surface down to the bed over the last 0.9 m, and at low view
angles the shader trusts the baked depth rather than the depth buffer, so
the ribbon never hangs over a low bank as a flat slab. It is still better
to make the ribbon a little wider than the channel.

**Rocks in the water**: the surface never stops short of a rock. Cells
under an obstacle are filled from the water around them, so flow, foam and
waves run right up to it and the rock simply stands in the water, with a
wake behind it. Behind every rock wider than three cells the water turns: a
pair of eddies runs back towards it at about a third of the river's speed.
Floating things feel them too. `eddies` on the river sets their strength at
the next bake (0 = slack water only). A rock in a waterfall's path parts the sheet: water falls
on both sides, with a gap below the rock and a splash on top.

Rivers longer than 1 km are split into segments with their own textures,
overlapping one row so there is no seam.

## Drawing a pond

Add a **WaterPond**, move it to the water level (its Y **is** the level),
and drag the outline handles. Bake raycasts a world-space grid (0.25 m
cells, capped at 512², coarser for big ponds). A pond with no junctions has
zero flow and gets gentle wind ripples instead (strength from `WindField`
if your project has one).

## Junctions

A **WaterJunction** links one end of a river to a pond
(`RIVER_INTO_POND` or `POND_INTO_RIVER`) and enforces:

- **Height** — *Snap to pond level* flattens the river's last metres onto
  the pond level without a kink; a warning shows if the river arrives low.
- **Flow** — the river's last baked row becomes the pond's inflow boundary
  (a pale fan of foam and aeration spreads from the mouth); an outgoing
  river starts at the pond's speed. **Bake river + pond** bakes everything
  in the right order (inlet rivers → pond → outlet rivers). Never bake the
  pond before its rivers.
- **Look** — the river ribbon extends `blend_length` metres into the pond
  and fades out, drawn above the pond (render priority + 2 mm lift, so the
  two surfaces never flicker), while standing waves, foam, stretch and all
  style parameters blend from river to pond values. Both bodies must use
  the same shader variant (stylized or not; realistic and flow textures mix); the editor warns if not.

A waterfall into a pond is just a river whose last rows are a fall: plunge
foam, mist and ripples appear at the landing point.

## Baking, and when to re-bake

Bake in the editor, ship the `.res`. The plugin **never re-bakes at
runtime**. If a
collider inside a body's bounds moves, the node shows **"Bake is out of
date"** in the scene tree — press Bake again; flow, foam and spray all
update. Target: a 300 m river bakes in a few seconds; the pressure solve
runs on a compute shader when a RenderingDevice exists, with a GDScript
fallback.

## Styles

A **WaterStyle** resource holds everything about the look; swap it without
re-baking. Make your own: right-click -> New Resource -> WaterStyle, or
duplicate a preset from `styles/`:

| Preset | Water |
|---|---|
| `spring` | Crystal clear: every stone visible, strong caustics |
| `clear_mountain` | Clear mountain stream, a trace of rock flour, bright white water |
| `glacial` | Milky turquoise meltwater |
| `lowland` | Slow lowland river: green-brown, about half a metre of visibility, glassy slicks |
| `peat` | Forest/bog water: clear but stained dark amber by tannins |
| `muddy` | After heavy rain: opaque ochre, dirty foam |
| `rapids` | `clear_mountain` water with higher standing waves, for fast boulder rivers |
| `stylized` | Saturated blue-green, soft colour bands, hard foam edges |
| `toon` | Three flat colour bands, thick white foam lines, sharp highlights |

`lowland`, `peat` and `muddy` are meant for wide, slow rivers.

### Flow textures

This is the default: all presets but `stylized` and `toon`, new styles, and
bodies without a style draw their detail from wave and foam maps. Set a
style's `shader_variant` to **Realistic** for the older procedural noise. The idea is Source-engine water: two normal maps sliding over each
other at different speeds, plus a foam map. There the speed is one number per
surface; here it comes from the bake:

- **Every reach runs at its own speed.** The maps are laid out along the
  river by *travel time* (the integral of reference speed / baked speed), so
  scrolling them at one rate moves them at the speed of the current, without
  resets or shear, and stretches them where the water accelerates.
- **Around rocks** the same map runs at several speeds at once (backwards,
  at rest, at half the current, ...) and every pixel takes the one nearest to
  its own baked speed; two short-lived flow phases carry the small rest. So
  foam in an eddy really runs back upstream. (Not on the Low preset, which
  has no flow phases: it follows the speed along the river, not across it.)
- **Layers**: the chop rides at `chop_speed` (1.0) of the current, the swell
  at `swell_speed` (0.6), the foam always at the full speed.
- **White water from speed**: `speed_whitewater` adds foam where the Froude
  number (speed against the speed of shallow waves) passes 1, on top of the
  baked foam mask. More discharge whitens a river by itself.

On a **pond** the two wave maps run over each other with the wind, each at
the speed waves of its length have, and the foam a river brings in drifts with
the pond's baked current, drawn out into lines along the wind. Falling sheets
are the same in both variants.

The built-in maps are computed, not painted: millions of specks drift on a
simulated turbulent surface until they gather in lines, as foam does. They
tile by construction.

To use your own maps, set `wave_maps` (rg = slopes of the chop, ba = slopes of
the swell) and `foam_map` (r = survival threshold with a flat histogram,
g = shade, ba = relief slopes). Slopes are dh/du, dh/dv with v downstream and
0.5 = flat. The maps must tile, and no column of the foam map may be whiter
than the rest, or it draws a permanent lane down the river.

### NEXTGEN variant

Set a style's `shader_variant` to **NEXTGEN** (`WaterStyle.Variant.NEXTGEN`)
for the upgraded, physically grounded renderer designed for every regime from
shallow streams and boulder rapids to wide meandering rivers and lakes:

- **2-band directional spectral wind**: 80-mode GPU compute spectrum
  (`render/wind_spectrum.glsl`) with compute-generated mipmaps
  (`render/wind_mipgen.glsl`) for anti-tiled swells, cat's-paws and capillary
  ripples. Zero GPU cost when no visible body uses `NEXTGEN`.
- **Rolling wave packets & orbital lift**: 6 staggered finite-duration rolling
  wave packets over deeper rapids, mirrored on the CPU in
  `WaterRiver.drawn_height()` for buoyancy and underwater detection.
- **3D Snell refraction & wave-coupled Jacobian caustics**: shallow-safe
  two-sample bed ray refraction and subtle chromatically dispersed caustics
  driven by the wave maps in rivers and the wind spectrum in lakes.
- **Two-segment Beer-Lambert optics**: clear shallows over dark deep channels,
  streak-modulated subsurface aeration and backlit breaking crest translucency.
- **Linear-HDR planar reflections & sun glitter**: half-resolution planar mirror
  (`render/water_planar_mirror.gd`) for lakes and gentle rivers (with SSR
  fallback and live preview in the 3D editor viewport), exact s/p Fresnel, an
  adjustable polarizing analyser (`nextgen_polarizer`), anisotropic GGX sun
  disk with capillary micro-facet glitter, and advected close-range 3D foam
  bubble relief.

Built-in NEXTGEN presets live in `styles/`:

| Preset | Look |
|---|---|
| `nextgen_mountain_stream.tres` | Clear fast alpine stream with crisp caustics and rolling rapids |
| `nextgen_great_river.tres` | Wide river tuned from 0.3 m gravel bars down to 30 m deep gorges |
| `nextgen_lake.tres` | Still lake with spectral wind swells, shoaling swash and planar reflections |
| `nextgen_lowland.tres` | Slow meandering lowland river with subtle silt and glassy slicks |
| `nextgen_muddy_flood.tres` | High-turbidity flood water with heavy sediment scattering |

**Whirlpools (`WaterVortex`)**: add a `WaterVortex` node over any water body
for a free-surface Euler pressure-balance funnel with swirling inward velocity
injected into `WaterManager` CPU queries (so floaters spiral in and tilt with
the funnel walls). It includes an interactive 3D gizmo with draggable handles
for core radius, outer radius and funnel depth (with Undo/Redo).

**Editor UX & DX**:
- The `WaterStyle` inspector shows only the parameter groups relevant to the
  active `shader_variant`.
- A compact **Water** button in the 3D viewport toolbar opens a live,
  non-destructive preview popup for quality/platform (`High`, `Medium`,
  `Deck / Web`, `Low`), debug view, storm turbidity, rain and editor planar
  mirror preview.
- `WaterRiver` displays length/segment/speed/depth telemetry, warns on
  kilometre-scale baking settings, and provides 1-click **Stream**, **River**
  and **Great River** scale presets plus `bake_row_step`, `chunk_length` and
  `max_bake_depth`.

### From clear to muddy

Two different things make water hard to see through, and the style has a
control for each:

- **Absorption + Clarity** tint the water without clouding it. High
  absorption with low turbidity is tea-coloured bog water (`peat`): dark,
  but you still see the bed in the shallows.
- **Turbidity + Sediment colour** are suspended silt. Sediment scatters
  light back, so turbid water looks like a lit, coloured surface and the
  bed disappears within a visibility distance: turbidity 0.2 is roughly
  2 m, 0.4 about half a metre, 0.9 a few centimetres. `Turbidity
  variation` breaks it into clouds drifting with the current.
- **Surface slicks** add the smooth, glassy patches that slide along a
  slow, deep river and break up its ripples.

**Rain and floods at runtime**: `WaterManager.storm_turbidity` (0-1) is
added to every style, and `WaterManager.storm_color` is the mud it washes
in. Tween it up after rain and every river in the level turns brown
together - no re-bake, no material swaps.

### Rain

Three settings on `WaterManager`, all 0 (off) by default and independent of
each other, and an optional node for the light. The dial changes the kind of
rain, not just the amount:

| | Drizzle (0.2) | Shower (0.55) | Downpour (1) |
|---|---|---|---|
| Falling | few fine, slow drops, short streaks | more and larger | dense, long fast streaks, in sheets |
| On the water | a smooth surface, single rings | many rings of all sizes | crowded with small rings, splashes, blurred reflections |
| Weather node | closed bright sky | greyer, hazy | dark, the far bank fades |

- `rain_intensity`: falling rain around the camera (`render/water_rain.gd`).
  Each drop has a size and the fall speed that goes with it. They are lit by
  the scene, so they show against dark trees, vanish against the sky and
  catch the light of a lamp. Wind (`get_wind()`) and your own speed slant
  them. There is no particle simulation: a drop's place is worked out in the
  vertex shader. `rain_color` sets tint and opacity.
- `rain_ripples`: drops landing on the water. Rings spread at the speed of
  real ripples, ride the current and are left out of white water and falls.
  Too far away to draw they become a fine chop and a duller reflection.
  Small splashes stand on the water near the camera (not on Low).
- `rain_wetness`: soaked ground. Materials that use
  `render/water_receiver.gdshaderinc` darken and turn glossy.
- **`WaterRainWeather`** (a node; add one to the scene): clouds, flat light,
  haze and wetness that follow `rain_intensity` and clear up after it. Rain
  under a blue sky and a hard sun does not look right, so use this node or
  do the same in your own weather system. It changes the scene's
  Environment and sun while it rains and puts them back afterwards.

```gdscript
WaterManager.rain_intensity = 1.0   # falling rain
WaterManager.rain_ripples = 1.0     # drops on the water
WaterManager.storm_turbidity = 0.5  # and the runoff muddies the rivers
```

Nothing shelters from the rain: it also falls under a roof or a bridge.

Cost of a downpour, measured on an M4 Pro at 2560x1600 with the pond filling
the view (whole-frame times, as Metal has no GPU timestamps, and noisy): on
High about 1-2 ms for the ripples and splashes and about 2 ms with falling
rain and weather; with the Deck preset on the same Mac about 0.6 and 0.8 ms.
Not yet measured on a Steam Deck. At 0 the rain is freed and the shader skips
it.

### Caustics

Caustics are drawn **by the water surface itself**: it reconstructs the
point under each pixel from the depth buffer and brightens it with a
drifting light network. So they land on whatever is under the water -
your terrain, rocks, props, a character's legs - with **no changes to
those materials**. Per style: `Caustics strength` (0 = off) and `Caustics
size`. They focus a hand's depth down, fade in deep water, and are hidden
automatically by sediment, so a muddy river has none without you doing
anything.

High/Medium use two samples (a sharp network), Deck one. The Low preset
has no depth buffer, so there the alternative is material-side:
`water_caustics()` in `render/water_receiver.gdshaderinc` (the shipped
rock material has a `material_caustics` switch for it).

Three compiled shader variants (pick per style): **Flow Textures** (the
default, see above), **Realistic** (physically
based, refraction, depth-buffer thickness) and **Stylized** (banded depth
colour, hard foam edges, shoreline foam lines, optional depth-gradient
texture, sharp highlights - and the cheapest to render).

Realistic foam (High/Medium/Deck) gets a close-range bubble texture
(`render/water_foam.res`, generated by `WaterNoise.generate_foam()`): a
tileable raft of bubbles of many sizes, each with the coverage it survives
to. Within ~20 m of the camera it is added to the foam threshold, so a foam
patch thins and breaks up bubble by bubble, a dense mat keeps darker pores
and bright walls between bubbles, and the bubble domes shade and bend the
normal. Its three flow phases are thresholded separately (not averaged),
so bubbles stay crisp while they drift. `foam_tile_size` scales the bubbles
with the rest of the foam. Further away the foam is the same lace as before.

## Character and floating-object API

**WaterInteractor** (child of your character). The plugin never moves your
character; it reports and your controller decides:

```gdscript
var in_water: bool
var depth_at_feet: float
var submerged_ratio: float          # 0-1 of `height`
func get_push() -> Vector3          # force from the current, ∝ depth × speed²
signal entered_water(speed)
signal exited_water()
signal swept_away()                 # push exceeded `sweep_threshold`
```

Moving through the water (or standing in a current) it pushes a wake: a
bow wave ahead, a trough behind and, above a walking pace, foam that drifts
off with the current. Jumping in throws up a crown of drops and spray;
running through shallow water kicks up drops at every stride. Scale each
with `wake_strength`, `foam_strength` and `splash_strength`. Standing in a
waterfall parts the falling sheet around the character. (Splashes need
Forward+ or Mobile; on Compatibility, the web included, ripples and wake
foam run on a slower fallback, one step per frame.)

**WaterFloater** (child of a RigidBody3D): 4–8 sample points
(auto-generated from the collision shape, or your own `Marker3D` children),
per-point buoyancy so the body tilts with slope and waves, drag toward
`get_flow()` so it drifts downstream and turns in eddies. Forces are
clamped per step; sleeps out of water; falls freely over waterfalls.

**Queries** (`WaterManager` autoload — baked CPU arrays, no GPU readback):

```gdscript
WaterManager.get_height(pos)   # NAN if no water here (baked mean level)
WaterManager.drawn_height(pos) # the surface as drawn this frame, waves included
WaterManager.get_flow(pos)     # Vector3, m/s
WaterManager.get_depth(pos)
WaterManager.get_body(pos)
WaterManager.add_ripple(pos, strength, radius, foam)
WaterManager.add_wake(pos, rel_vel, radius, amount, dt)   # every frame, for your own bodies
WaterManager.add_splash(pos, vel, strength, radius)        # drops + spray
WaterManager.storm_turbidity = 0.6   # rain: every river turns muddy
WaterManager.rain_intensity = 1.0    # falling rain around the camera
WaterManager.rain_ripples = 1.0      # raindrops ringing the water
WaterManager.storm_color = Color(0.33, 0.24, 0.13)
```

In a junction blend zone the queries return the weighted mix of both bodies.
Around a waterfall they answer for the water at or below the position: in
the air in front of the sheet or behind it that is the pool, not the water
falling past.

**Receiving the water in your materials**: include
`render/water_receiver.gdshaderinc` in your terrain/rock shaders for
caustics below the surface and a dark glossy wet band up to 0.3 m above it.
A ready-made rock material is
`render/rock_receiver.gdshader`. For materials you cannot edit, enable
`bank_wet_decals` on the river for a decal strip along both banks.

## Underwater

When the camera goes below the surface of a water body, the view takes on
that body's style from the inside. Nothing to set up: `WaterManager` adds
a compositor effect (`render/underwater_effect.gd` + `underwater.glsl`) to
the active camera and feeds it every frame. It works on any material,
because everything is reconstructed from the depth buffer.

- **Fog with real absorption.** The same Beer-Lambert numbers as the
  surface: the style's `Absorption`/`Clarity` per colour channel plus the
  sediment from `Turbidity`. Red goes first, so distance turns blue-green
  in clear water and brown in silt. `spring` sees across a pool; `lowland`
  about half a metre; `muddy` a hand's length. The scattered light is
  brighter looking up and darker looking down, and all of it darkens as
  the camera goes deeper.
- **Caustics on everything below the surface**, projected along the
  refracted sun direction, drifting with the current, fading with depth
  and silt (style: `Caustics strength`, `Caustics size`). Nothing above
  the waterline is lit; the caustics the surface draws when seen from
  above are not drawn twice.
- **Light shafts** (Medium/High): the same light network marched through
  the water, so shafts end on the caustics they cast. A trace of silt
  makes them visible, a lot swallows them.
- **Suspended particles** (Medium/High) that stay put in the water, drift
  with the flow and multiply with turbidity.
- **Lens** (Medium/High): a slight wavy distortion, a mild blur with
  distance, a soft vignette.
- **Waterline.** With the camera half in the water the split follows the
  water height across the screen - including the player's ripples - with
  a thin meniscus line, instead of switching the whole screen.
- **The surface from below**: a bright Snell's window overhead; outside it
  the surface is a mirror (total internal reflection) that on Medium/High
  reflects the bed and rocks beneath it.

Settings:

| Where | Property | What it does |
|---|---|---|
| WaterStyle > Underwater | `underwater_fog_density` | Scales absorption and sediment for the view from below (1 = same water as from above) |
| WaterStyle > Underwater | `underwater_shafts` | Strength of the sun shafts, 0 = none |
| WaterStyle > Underwater | `underwater_particles` | Amount of drifting particles, 0 = none |
| WaterStyle > Caustics | `caustics_strength`, `caustics_size` | Shared with the surface |
| WaterManager | `underwater_enabled` | Master switch |
| WaterManager | `underwater_caustics` | Multiplies every style's caustics below the surface |
| WaterManager | `underwater_distortion` | Lens wobble and blur, 0 = off |
| WaterManager | `underwater_vignette` | Corner darkening, 0 = off |
| WaterManager | `sun_light` | The DirectionalLight3D for caustics and shafts (default: the first visible one) |

The effect goes on the camera's compositor. A camera without one gets the
compositor of the first node in the `world_compositor` group (a
WorldEnvironment, say, whose compositor effects would otherwise stop
running behind the camera's), or a new one when there is none.

`WaterManager.is_camera_underwater()` tells gameplay code when the eye is
under the surface **as drawn**: the CPU reproduces the vertex shader's
standing waves and wind swell exactly (`drawn_height()`), because every
water surface animates on the manager's clock (`WaterManager.water_time`,
the `flowing_water_time` shader global) instead of the engine's `TIME`.
The pass itself switches on within 0.3 m above the surface and finds the
waterline pixel by pixel (player ripples included). A third-person camera
must not sink into the terrain: buried in the ground it sees the water from
beneath with no water around the lens (sweep your camera boom against the
world). `storm_turbidity` muddies the underwater view together with
the surface.

Cost of the pass at 1280x800 on the development machine (Apple M4 Pro,
frame-time difference with the effect on and off):
High about 0.55 ms, Medium 0.4 ms, Deck/Low 0.15 ms. Not yet measured on
a Steam Deck.

Limits: the waterline uses the queried water height plus the ripple
simulation, not the standing waves of rapids, so in rough water it can
sit a few centimetres off the drawn surface. Shafts and caustics are not
shadowed by rocks or banks. If your own materials call `water_caustics()`
(the Low-preset path), they add to these under water - switch one of the
two off. The pass needs Forward+ (a half-float colour buffer); on
Compatibility the view falls back to plain environment fog.

## Shadows on white water

White water shows shadow noise more than anything else in a scene. With a
soft sun (`light_angular_distance` above 0) and Godot's default shadow
filter, a waterfall in the dappled shade of trees gets a fine speckle that
makes it look like cloth. Raise *Project Settings → Rendering → Lights and
Shadows → Directional Shadow → Soft Shadow Filter Quality* to **Soft High**
(this project does), or use a hard sun. Water and spray do not cast shadows
themselves.

## Quality presets and Steam Deck

`WaterManager.quality` ∈ `DECK, LOW, MEDIUM, HIGH`. On a Steam Deck
(detected via the `SteamDeck=1` environment variable Steam sets) the Deck
preset is picked automatically at startup; set `quality` yourself to
override.

| Setting | Deck | Low | Medium | High |
|---|---|---|---|---|
| Detail layers | 1 | 1 | 2 | 2 |
| Refraction | simple | off | full | full |
| Vertex waves beyond | 25 m off | 20 m off | 40 m off | 60 m off |
| Ripple grid | 128² | off | 192² | 256² |
| Ripple steps/frame | 1 | – | 2 | 2 |
| World water map | 128² | 128² | 256² | 256² |
| Caustics (from the surface) | 1 sample | off | 2 samples | 2 samples |
| Spray amount | 35 % | 20 % | 70 % | 100 % |
| Rain: ring layers / falling drops / splashes | 2 / 6000 / 400 | 1 / 3500 / – | 4 / 12000 / 900 | 4 / 20000 / 1600 |
| Underwater | fog, 1-sample caustics, waterline | same as Deck | + shafts (6 steps), 2 particle shells, lens, bed mirror | + shafts (12 steps), 4 particle shells |

Quality levels are **compiled shader variants** (`render/water_*.gdshader`
are thin `#define` wrappers around one shader body), not runtime branches.
Texture reads per pixel on the water surface (when the ripple grid is
active near the player; 3 fewer when not):

| Variant | Reads/px (fragment) |
|---|---|
| `water_full` (High/Medium) | 19 base (2 baked + 1 jitter + 6 detail + 3 ripple + 2 screen + 2 depth + 2 caustics, +1 mip-blurred), +3 for the fine foam layer within 14 m of the camera where there is foam, +3 for foam bubbles within 22 m where foam can show, plus screen-space reflections on smooth water: up to 23 depth taps (18 steps, 5 shortened at the screen edge) plus up to 3 six-tap refinements + 1 colour, early-out on first real hit and skipped under foam/falls |
| `water_deck` | 13 (2 + 1 + 3 detail + 3 ripple + 2 screen + 1 depth + 1 caustics), +3 for foam bubbles within 22 m where foam can show, no SSR, no fine foam |
| `water_low` | 9 (no screen/depth textures at all) |
| `water_far` (distance LOD) | 6 |

Screen-space reflections (banks, rocks and trees mirrored in calm water)
are compiled only into `water_full`; the Deck preset keeps sky reflections
only, unless you give it a skyline.

### Cheap reflections: the skyline map

`NEXTGEN` water can mirror banks and woods off a map of heights instead of
the screen. It works on every quality level, fills what planar and
screen-space reflections miss, and does not break off at the screen's edge.
It shows soft shapes in the ground's colour, not a picture: no trunks, no
houses or rocks unless you put them into the heights. Nothing is mirrored
until you give it a map:

```gdscript
# heights: one float (m, world) per metre of ground, row by row along +z
var area := Rect2(-256, -256, 512, 512)              # world x, z
var trees := [[Vector3(10, 2, -40), 18.0, 2.4, 0.0]] # foot, height, crown radius, 0 cone .. 1 dome
var tops := WaterSkylineMap.tops(heights, 512, 512, area, trees)
WaterManager.set_skyline(tops, ground_colour, area)  # ground_colour: the ground seen from above
WaterManager.skyline_light = sky_colour              # linear; follow the time of day
```

`skyline_tree_color` tints the trees, `skyline_enabled` switches it (for
example off on the levels that have SSR), and `clear_skyline()` forgets the
map when the level changes. The shader walks up to 17 steps of one read each
(10 on far chunks) and stops at the first solid hit. In one game on an M4 Pro
it took about 0.2 ms at 1600×900 with 0.77 render scale; it has
not been measured on a Deck. Not available on Compatibility, where the
sampler limit is already used up.

Far chunks switch to the `_far` variant with hysteresis at a distance where
vertex waves and refraction have already faded to zero, so there is no pop.
Water never stacks: only the junction blend zone is drawn twice. Bodies
outside camera range skip particles, audio and low-rate their floaters.

### Large and open worlds

What the water does to stay cheap from afar, and the one setting to make:

- **Draw distance**: set `WaterManager.draw_distance` (metres, 0 = no
  limit, the default) to where your terrain and fog stop. Every river
  chunk, pond tile and junction gets that visibility range and fades out
  over the last `draw_distance_fade` (10 %) instead of popping.
- **Mesh LOD**: each 40 m river chunk carries four coarser index buffers
  (every 2nd, 4th, 8th, 16th row and column) for Godot's automatic mesh
  LOD. Rows that a straight interpolation would spoil (falling sheets,
  their foot, junction fades, plunge churn) stay in every level, and each
  level declares its real geometric error, so Godot switches levels before
  the error is visible. (Checked on the author's scenes with the LODs forced
  coarse: no cracks showed.)
  The levels start around 160 m on a 1080p screen (well past the vertex
  waves) and double per level. `rendering/mesh_lod/lod_change/threshold_pixels`
  and `GeometryInstance3D.lod_bias` tune them as for any mesh.
- **Mesh build at load**: a river's mesh is built when its node enters the
  tree, not stored in the scene. Plain water (no fall, no junction) is built
  a row at a time by the engine: a 5.9 km river of 96 cells across (1.2
  million vertices) takes about 90 ms on an M4 Pro, where it took 2 s.
  The chunks around a waterfall are built a vertex at a time (30 to 100 ms
  per fall), so those are kept in a file next to the bake,
  `<scene>_<node>_water_mesh.res` (about 0.5 to 1 MB per fall), and read
  instead: the three falls of the cascade example take 3 ms instead of
  210 ms. The editor writes the file when you bake and again when you save
  the scene after changing the river or moving a rock near it; ship it
  with the bake. A file that no longer matches the river (curve, widths,
  settings, bake) is ignored and the falls are built as before, so a stale
  file costs time, never a wrong mesh. Two limits: a fall within 14 m of a
  junction is always built, and in an exported game the file is not
  checked against rocks moved after the scene was last saved in the
  editor. Clear the river's `mesh_cache` property to build every time.
  `WaterRiver.build_progress` can still draw a loading bar during a build.
- **Pond tiles**: a pond is cut into 48 m tiles, and each tile switches
  to the far shader by its own nearest point, so a lake no longer pays for
  the full shader out to its far shore.
- **Queries** (`WaterManager.query()` and the `get_*` wrappers, floaters,
  interactors, underwater) look bodies up in a 32 m grid of their chunk
  boxes instead of asking every body: with 100 rivers in the scene a query
  costs about 1 µs instead of 350 µs (measured on an M4 Pro). Bodies moved at runtime are
  re-indexed within half a second.
- **The near/far shader check** reruns only after the camera moves 2 m.
- **Wet bank decals** fade out from 90 m.
- **The world water map** follows the camera on its own once the water
  spans more than 8 km (see below).

**Sleep and streaming** are measured from `WaterManager.sim_focus`, your
player node (left empty, the camera is used):

```gdscript
WaterManager.sim_focus = $Player
WaterManager.sim_distance = 150.0    # floaters sleep beyond (default; 0 = never)
WaterManager.stream_distance = 400.0 # flow data streams beyond (default 0 = off)
```

- **Floaters sleep** further than `sim_distance` (150 m by default): the
  body is frozen where it is and no buoyancy, drag or query runs for it.
  When the focus comes back within range it carries on with the speed it
  had. A body in the air (going over a fall) sleeps once it lands, and one
  your game has frozen (held, parked) is left alone. Between 60 m and
  `sim_distance` the forces are still refreshed at a lower rate.
  `WaterFloater.set_sim_asleep()` parks one by hand, and its
  `sim_sleep_changed` signal tells you when it goes or wakes.
- **Flow data streams**: with `stream_distance` set, a body further than
  that releases its per-cell flow arrays, the bulk of its memory and only
  read by CPU queries. The surface keeps drawing: its mesh, textures and
  per-row data stay. When the focus comes back within range the arrays are
  read back from the bake's file in the background (about 0.3 s for the
  author's demo scene on an M4 Pro) and `stream_changed(body, loaded)` fires.
  While a body's data is out, queries over a river find no water and a
  pond answers with its level and still water. Floaters never wake over
  water that is out (`is_loaded_at()`), so nothing sinks. Keep
  `stream_distance` above `sim_distance`. Only bakes saved to their own
  `.res` files (the default) stream; data shared by duplicated bodies is
  released only when all of them are far.

The meshes and textures of every body stay in memory while its node is in
the tree: load and unload whole bodies with your own world streaming.

### Renderer support

Developed and tested with Forward+ on macOS (Metal). Mobile uses the same
shaders and draws the author's demo scene without errors. Compatibility (OpenGL) was tested
on macOS only, with that demo and a waterfall scene:

| On Compatibility | |
|---|---|
| Works | every quality preset and style with the same shader variants (including `NEXTGEN`): flow, foam, waves, refraction, depth colour, caustics, screen-space reflections, waterfalls with spray and mist, rain, wet banks, floaters and queries; player ripples and wake foam (a canvas-shader fallback for the compute simulation, one step per frame). `NEXTGEN` stays within 16 fragment samplers by falling back to an animated wind map and analytical 6-mode vertex swell, and web exports automatically select `Quality.DECK` |
| Off | splash particles; `NEXTGEN` planar mirror and skyline map (falls back to SSR + sky IBL) |
| Simpler | under water: environment fog instead of the underwater pass (no shafts, particles, lens or waterline); the bake's pressure solve runs on the CPU |
| Looks different | the scene is brighter and mist is fainter: the renderer has no SSAO and blends in sRGB |

Performance there has not been measured.

If you write your own materials for Compatibility:

- OpenGL guarantees only 16 textures per shader, and the engine takes up to
  six for sky, shadows, two reflection probes and area lights (lightmaps
  take two more). `water_receiver.gdshaderinc` adds two.
- On GPUs with exactly 16 units a texture in use must not be the 8th, 9th,
  14th or 15th one declared, where the engine puts probes, shadows and sky:
  the mesh then silently disappears.
- `ALBEDO` and `EMISSION` are sRGB values there.
- A `MultiMesh` with custom data but without colours gets a garbage vertex
  `COLOR` (Godot 4.7).

**Benchmark**: measured by flying a fixed path through the author's demo
scene (stream, waterfall, pond, outlet) at all four presets, twice each
(water shown/hidden), comparing frame and GPU time. Targets (not yet checked on that hardware):
Deck ≤ 2.5 ms at 1280×800, Medium ≤ 2.5 ms at 1080p on a mid-range GPU.

Measured on the development machine (Apple M4 Pro, 1280x800, Forward+,
vsync off, flying the demo scene's fixed path; Metal does not expose GPU
timestamps, so only frame times and the water frame-time delta are
meaningful there):

```
Deck:   frame avg 3.01 ms, worst  9.5 ms, water frame delta ~0.32 ms
Low:    frame avg 3.08 ms, worst 18.5 ms, water frame delta ~0.46 ms
Medium: frame avg 3.36 ms, worst 20.0 ms, water frame delta ~0.64 ms
High:   frame avg 3.33 ms, worst 12.2 ms, water frame delta ~0.58 ms
```

On this GPU the water costs about half a millisecond. **Not yet measured on
a Steam Deck** (Vulkan reports real GPU timings there). If the Deck preset
misses 2.5 ms, the next things to cut are the
ripple grid (128² → 96²), the spray amount, and the detail tile count
(raise `foam_tile_size`).

## The world water map (wet banks, caustics, ripples)

Terrain, rock and your own materials that include
`render/water_receiver.gdshaderinc` read a map of the water (level, depth,
flow) to darken and gloss wet banks, tint and light the bed under water,
and the player ripples read it for flow. `WaterManager.map_mode`:

| Mode | What it covers | Cost |
|---|---|---|
| `WHOLE_SCENE` (default) | every water body at once, built from the bakes at load and again only after a re-bake | about 2.6 MB and 80 ms once for a ~115 m scene (573² texels at `map_texel` 0.2 m) |
| `FOLLOW_CAMERA` | a `map_follow_extent` (64 m) square around the camera, rebuilt in the background every 6 m | constant memory; the effect fades out between `map_follow_fade` 14 and 20 m |

`WHOLE_SCENE` has no edge, so nothing pops or fades as you move. A scene
larger than `map_max_size` × 4 texels (8 km at 0.2 m) falls back to
following the camera; above `map_max_size` (2048) the texel grows.
Earlier versions only had a 32 m camera-following map with a hard edge:
beyond 16 m the bed rendered dry and bright, and a square of it turned
dark at once whenever the map caught up.

## Spray and mist at night

Spray, mist, splashes and falling drops are drawn unlit (they are many
layers deep near a fall), so they take their light from the sun and from
`WaterManager.sky_light`: the sky's light, linear, a clear day by default.
A game with a time of day sets it with its sky, or the spray stays daytime
white at night. `WaterManager.mist_texture` (optional) is a tileable cloud
noise, a different one in each RGBA channel, that churns inside every mist
and splash sprite in place of the addon's soft round sprite.

## Connecting to wind, fog and the larger water system

At startup the manager looks for `WindField`, `FogSim` and `WaterSystem`
autoloads (one adapter: `_resolve_adapters()` in `water_manager.gd`). If
present, mist drifts with `WindField.get_wind()` and pond wind-ripples
scale with it. If absent, nothing breaks and nothing is logged.

## Changes from the plan, and why

1. **World water map is built on the CPU, not with a SubViewport render.**
   The plan called for an orthographic SubViewport with a data material.
   A 3D viewport's output buffer is 8-bit sRGB after tonemapping (HDR float
   output only exists for the 2D path), which is not enough precision for
   surface heights, and behaves differently per renderer. Instead each
   water body splats its baked grid straight into an RGBAH buffer
   (`splat_water_map`), a bounded number of texels per frame, and the
   texture swaps when complete. Exact float data, identical on every
   renderer, no render-layer bookkeeping, and about a millisecond of CPU
   on the frames that rebuild. The map also carries the water level on
   the banks beside the water, so wet bands filter cleanly at the
   shoreline. `render/world_map.gdshader` from the planned tree therefore
   does not exist.
2. **Compatibility renderer: ripples run as a SubViewport ping-pong**
   (`render/ripples_compat.gdshader`, the same step as `ripples.glsl` as a
   canvas shader into two RGBA16F viewports, one step per frame). It was
   left out at first to keep one simulation backend, but without it the
   web exports had no interaction with the water at all. Keep the two
   shaders in step when changing the simulation.
3. **Pressure solve** optionally runs as a red-black SOR compute shader on
   a local RenderingDevice (`bake/bake_pressure.glsl`) when grids are
   large, since plain GDScript misses the 10 s target on long rivers; the
   GDScript loop remains as reference and fallback.
4. **Mesh frame attributes**: instead of the prototype's `aFrame` custom
   attribute, the ribbon stores the downstream direction in `TANGENT` and
   the base normal in `NORMAL` (the curve bends in Godot, so the frame must
   vary per vertex anyway); `COLOR` carries the junction fade/lift masks.
   `CUSTOM0` is unused.
5. **Far-distance LOD** does not cross-fade two overlapping surfaces
   (pitfall 8): instead, the expensive effects (vertex waves, refraction)
   fade with distance *inside* the full shader, and the chunk switches to
   the cheap variant with hysteresis only past the distance where they
   have already faded out, so the switch is invisible.
6. **Underwater effect** uses a uniform buffer instead of push constants
   (the parameter block exceeds 128 bytes, the push-constant size Vulkan
   guarantees on every GPU). It runs on every preset (Deck/Low leave out the
   shafts, particles and lens); only the Compatibility renderer falls back
   to environment fog.
7. **`EditorInterface`** is accessed through `Engine.get_singleton()` in
   runtime-reachable scripts, because the class is absent from export
   templates.
8. **Spray** uses one custom particles shader fed by an
   importance-expanded emission-point table (the prototype's cumulative-sum
   sampling, done once on the CPU), rather than per-kind hand placement.

9. **Pond inflow has momentum.** A pure pressure solve spreads a river's
   discharge so thinly that a pond is almost still (centimetres per
   second). The pond bake now seeds a decaying jet from each inlet along
   the river's direction *before* the projection, so the same
   mass-conserving solve yields the fan at the mouth, a visible current
   and return eddies. The inflow is handed to the pond where the river
   crosses the shore (not at the ribbon's tip), so there is no dead zone
   in the blend.
10. **Floaters work free.** Like the prototype's logs ("ran aground: slide
   toward the middle"), a `WaterFloater` that jams on a rock or beaches
   with moving water under it is nudged toward deeper water. Buoyancy is
   draft-based and drag is relative to the water velocity (absolute
   damping made bodies drift at half the current's speed).
11. **Edges and junction fades use real alpha**, not a mix toward the
   screen texture: Godot's screen texture holds only the opaque pass, so
   a river fading over a pond would otherwise fade to the bare bed.
12. **Foam pattern** is a warped cell-wall lace in the shared noise
   texture's alpha (thin connected lines first, closed white water last)
   instead of the prototype's ridged noise, and foam coverage follows a
   curve so calm reaches stay clear.
13. **Higher falls churn a longer plunge reach** (2.7 m scaled by the
   square root of the drop, up to 2.2x).

14. **Sediment is a separate model from absorption** (turbidity, sediment
   colour, drifting silt clouds, runtime storm turbidity), replacing the
   single "milky" control: muddy water is lit scattering, not just a
   darker tint.
15. **Caustics moved into the water shader** (from the depth buffer), so
   they need no receiver materials; the receiver include keeps the wet
   band and an optional material-side caustics function for Low.
16. **Ripples travel at ripple speed** (about a metre per second, slower
   in shallows) rather than the long-wave speed, and the surface shader
   takes their slope per texel.

17. **Waterfalls are accelerated rivers, not a separate effect.** The
   first version switched to a flat white sheet above the slope
   threshold. Now the bake carries speed and foam smoothly through the
   lip; the ribbon follows a free-fall parabola between the lip and the
   foot; a dedicated fall texture and falling droplets (born with the
   baked velocity) add the structure of falling water.
18. **Cells under rocks are filled in** from their neighbours after the
   solve (`WaterData.obstacle` keeps the true mask), so there is no calm,
   transparent ring around obstacles. Ripples still bounce off them.
19. **Everything is built and tested in real metres**, with scenes
   centred on the origin.

20. **Waterfalls have thickness and aeration.** Research into free
   overfalls and game waterfalls (layered meshes, scrolling fluid
   textures, erosion, impact particles) led to a two-surface sheet whose
   thickness follows the flow, clear at the lip and white lower down.
