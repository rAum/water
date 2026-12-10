# Waterfall volume experiments

Open the repository root in Godot 4.7 and run one of the scenes. Keys 1-7
switch the model on every fall, 0 restores the saved one, `[` `]` change the
thickness, `Z` `X` pull the falls in to the cliff or let them arc out, `C` `V`
change how much of the void behind them they fill, `P` switches the pool there; right mouse + WASD/QE to fly.

| Scene | What it compares |
|---|---|
| `01_height_x_flow` | 2 / 7 / 20 m drops x 0.3 / 3 / 16 m³/s, all 4 m wide |
| `02_same_water_by_width` | 6 m³/s over 9 m: 1.5 m chute, 5 m stream, 14 m curtain |
| `03_models_side_by_side` | the same 8 m fall with each option added in turn |
| `04_reach_side_by_side` | the same 8 m fall at `fall_reach` 0, 0.25, 0.5, 0.75, 1 |

`compare/` holds renders of them with the flow-texture water ("before" is no
`fall_volume` and reach 1). `real_scene.jpg` is the `03_waterfall` example of
the development branch, as it is and with every option on at reach 0.35.
`01_void.jpg` shows the void behind heavy falls open (`fall_fill` 0) and filled.
`01_lip.jpg` (the side of a heavy fall's brink), `01_landing_foam.jpg` and
`real_mist.jpg` are close-ups of single fixes.

## Why falls looked thin

1. The sheet was as thick as its solid water only: flow / speed. Falling
   water speeds up, so that shrinks to centimetres. A real fall gets *wider*
   on the way down, because it takes in air.
2. Whitening and tearing followed the fraction of the drop. A torrent over a
   2 m weir broke up just like a trickle down a 20 m cliff.
3. Raising `discharge` sped the water up but never thickened it.

## The options (`WaterRiver.fall_volume`)

All work from q, the discharge per metre of width that reaches the brink, and
the height fallen. No re-bake is needed. With nothing ticked (the default)
falls look as before.

- **Break-up by height**: height against the break-up length `6 q^0.32` m
  decides how white and torn the water is.
- **Air bulking**: thickness = solid water + widening that grows with height
  and flow. This is the one that makes falls thick.
- **Ropes**: the body gathers into ropes, bigger for more water.
- **Gathering**: deep narrow water draws together into a column.
- **Impact**: boil, churn, spray and mist follow flow x height.
- **Pool behind**: the sheet plunges into a pool that runs on behind it, back
  to the rock, instead of being the pool's upstream edge.

`fall_thickness` scales the result (1 = the formula).

Thickness at the foot, solid water -> with air:

| q (m²/s) | break-up length | 2 m drop | 7 m drop | 20 m drop |
|---|---|---|---|---|
| 0.075 | 2.6 m | 0.01 -> 0.05 m | 0.01 -> 0.08 m | 0.00 -> 0.13 m |
| 0.75 | 5.5 m | 0.11 -> 0.26 m | 0.06 -> 0.41 m | 0.04 -> 0.70 m |
| 4 | 9.3 m | 0.51 -> 0.89 m | 0.32 -> 1.34 m | 0.20 -> 2.29 m |

The break-up length is Horeni's fit for rectangular nappes. The widening has
the form used for overflow nappes (gravity thickness plus turbulent spread);
its coefficient, `BULK_TURBULENCE`, is set by eye, not from a source.

## Distance from the cliff (`WaterRiver.fall_reach`)

1 is the arc to the foot of the curve, 0 straight down the rock. Below 1 the
river looks for rock in each column's way and runs over it. The gallery uses
0.35. In the editor, drag the handle on the orange line below the fall.

## The void behind a fall (`WaterRiver.fall_fill`)

Heavy falls used to be full only at the brink, with an empty pocket between the
water and the rock below it. The river now casts back from each column to the
rock at every height, and carries the body back to it from the lip to the pool.
How wide a void it fills follows the flow: 1 m for every m²/s (set by eye), so
trickles still hang free and a cave stays open. A column fills its whole height
or none of it. `fall_fill` scales the limit; 0 turns it off. Needs
`fall_volume`, no re-bake.

## Water that fills its bed (`WaterRiver.fill_to_banks`)

The surface used to bend down at the sides of the pools like the edge of a
box: they are wider than the drawn river, and the bake took "still deep at the
edge" for "no bank here", and ran the surface down to the bed. It now looks
for a bank up to 4 m further out and fills level to it. Needs a re-bake.

## Known issues

- A heavy fall thrown far out (7 m, 16 m³/s at reach 1: 5 m from the rock) is
  beyond the limit and keeps its open pocket under the lip. Lower
  `fall_reach` or raise `fall_fill`.
- Where a rock breaks the lip, a fall with `fall_volume` can show hard-edged
  patches around it, more so at a low `fall_reach`.
- `fall_reach` is one value for all falls of a river.
- With a reach below 1, the foam baked for the old landing place stays in the
  pool until it is covered or re-baked with a shorter curve.
- Only the near, realistic shader has been looked at closely.
- Bodies part the sheet along its centre line, not its thicker front, and
  over uneven rock that line is the middle column's.

## Rebuilding

    godot --path . res://experiments/waterfalls/build_gallery.tscn [-- only=01]
    godot --path . res://experiments/waterfalls/shots.tscn --resolution 960x720 -- scene=01_height_x_flow tag=x flags=31 view=side
    godot --path . res://experiments/waterfalls/reach_check.tscn   # exit 1 on failure
