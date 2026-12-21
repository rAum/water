# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

@tool
@icon("../editor/icons/water_river.svg")
class_name WaterRiver
extends Path3D
## A river or stream drawn as a path. Edit the curve with the normal Path3D
## tools; drag the side handles to set the width per point. "Rebuild mesh"
## builds the ribbon, "Bake" computes the flow (water_baker.gd).
##
## The curve marks the water SURFACE line; depth comes from raycasts against
## `collision_mask` at bake time.

const ROW_STEP := 0.25                 # metres covered by one baked texture row
const MARGIN := 0.4                    # ribbon extends this far past the width
const CHUNK_LENGTH := 40.0
const SEGMENT_LENGTH := 1000.0         # max metres per baked segment
const STEEP_SLOPE := 0.15
const MESH_STEP_FLAT := 0.5
const MESH_STEP_STEEP := 0.25
const MESH_STEP_FALL := 0.1
## Metres over which the churn of a plunge pool fades downstream.
const PLUNGE_REACH := 1.6
## Metres from a pond junction within which the ribbon is checked against
## the pond (cross-fade and lift).
const JUNCTION_REACH := 14.0
## Metres past an open end (no junction) that queries still find water:
## the ribbon's margin and one row.
const END_REACH := MARGIN + ROW_STEP

## Furthest the water looks for a bank past its drawn width (m).
const FILL_REACH := 4.0

## Half width in metres at each curve point.
@export var widths: PackedFloat32Array = []:
	set(v):
		widths = v
		_mark_dirty()

@export var style: WaterStyle:
	set(v):
		if style != null and style.changed.is_connected(_on_style_changed):
			style.changed.disconnect(_on_style_changed)
		style = v
		if style != null:
			style.changed.connect(_on_style_changed)
		_apply_style()

## What the bake raycasts against (terrain and rocks).
@export_flags_3d_physics var collision_mask: int = 1
## Water carried by the river (m^3/s).
@export var discharge := 1.5:
	set(v):
		discharge = v
		_mark_dirty()
## Where the bed is wider than the drawn width (a plunge pool), the water
## fills it level to the banks, up to FILL_REACH metres further on each side.
## Off, or where there is no bank to hold it, the surface runs down to the bed
## at the sides. Takes effect with the next bake.
@export var fill_to_banks := true
## Rows steeper than this are waterfalls.
@export_range(0.1, 2.0) var waterfall_threshold := 0.3:
	set(v):
		waterfall_threshold = v
		_falls_valid = false
		_mark_dirty()
## How waterfalls show the volume of water they carry (experimental). With
## none ticked a fall is a sheet as thick as its solid water alone.
## Every option works from the flow per metre of width (discharge over the
## width that reaches the brink) and the height fallen; no re-bake needed.
## Break-up: the sheet whitens and tears by height against the break-up
## length of that much water, not by fraction of the drop.
## Air bulking: turbulence and entrained air widen the jet as it falls.
## Ropes: the thickness gathers into ropes with hollows between them.
## Gathering: a deep, narrow stream draws together into a column.
## Impact: boil, churn, spray and mist scale with the power of the fall.
## Pool behind: the pool runs on behind the fall, back to the rock.
@export_flags("Break-up by height", "Air bulking", "Ropes", "Gathering", "Impact", "Pool behind") var fall_volume: int = 0:
	set(v):
		fall_volume = v
		_fall_look_changed()
## Scales the thickness of the falls when fall_volume is on (1 = physical).
@export_range(0.25, 3.0) var fall_thickness := 1.0:
	set(v):
		fall_thickness = v
		_fall_look_changed()
## Falls lower than this (m) are drawn without a volume: on the low ledges of a
## cascade the thick body shows as a pale line along the brink. (Not together
## with "Pool behind", which shapes every fall of the river.)
@export_range(0.0, 10.0, 0.1) var fall_volume_min_drop := 0.0:
	set(v):
		fall_volume_min_drop = maxf(v, 0.0)
		_fall_look_changed()
## How far the falls are thrown from the cliff: 1 = an arc that lands on the
## foot of the curve, 0 = straight down the rock face (and over its ledges).
## Below 1 the pool fills the ground the fall no longer covers. The handle on
## the orange line at the foot of a fall drags it; no re-bake needed.
@export_range(0.0, 1.0, 0.01) var fall_reach := 1.0:
	set(v):
		fall_reach = clampf(v, 0.0, 1.0)
		_fall_look_changed()
## How much of the void between a fall and the rock behind it the water fills,
## from the brink down to the pool (with fall_volume). It fills what that much
## water can: a heavy fall lies against the rock, a trickle hangs free and a
## cave stays open. 0 = never, 1 = physical guess, 3 = almost any gap.
@export_range(0.0, 3.0, 0.05) var fall_fill := 1.0:
	set(v):
		fall_fill = maxf(v, 0.0)
		_fall_look_changed()
## The foot of a fall is hidden by three layers of particles; each can be
## thinned, thickened or switched off (0) here.
## Churn: a bank of dense white puffs on the line where the sheet meets the pool.
@export_range(0.0, 3.0, 0.05) var fall_churn := 1.0:
	set(v):
		fall_churn = maxf(v, 0.0)
		_fall_spray_changed()
## Burst: drops thrown up and out of the impact.
@export_range(0.0, 3.0, 0.05) var fall_burst := 1.0:
	set(v):
		fall_burst = maxf(v, 0.0)
		_fall_spray_changed()
## Mist: fine spray that rises from the foot and drifts off with the wind.
@export_range(0.0, 3.0, 0.05) var fall_mist := 1.0:
	set(v):
		fall_mist = maxf(v, 0.0)
		_fall_spray_changed()
## Veil: fine mist the falling sheet itself sheds on its way down. Only water
## that has fallen a metre or more sheds it: a 3 m fall has a wisp, a 20 m one
## a veil.
@export_range(0.0, 2.0, 0.05) var fall_veil := 1.0:
	set(v):
		fall_veil = clampf(v, 0.0, 2.0)
		_fall_spray_changed()
## How hard the water turns back in the eddies behind rocks (next bake).
## 0 = only slack water there.
@export_range(0.0, 1.5) var eddies := 1.0:
	set(v):
		eddies = v
		_mark_dirty()
## Cells across the channel in the bake grid.
@export_range(16, 384) var cells_across := 48
## Metres covered along the flow by one baked row (default 0.25 m; raise to
## 1.5-2.5 m for kilometre-scale rivers to keep bake data compact and fast).
@export_range(0.1, 4.0, 0.05) var bake_row_step := 0.25:
	set(v):
		bake_row_step = maxf(v, 0.1)
		_mark_dirty()
		update_configuration_warnings()
## Deepest water depth raycasted during bake (metres; raise for deep gorges/lakes).
@export_range(4.0, 100.0, 1.0) var max_bake_depth := 40.0:
	set(v):
		max_bake_depth = maxf(v, 4.0)
		_mark_dirty()
		update_configuration_warnings()
## Metres of river per mesh chunk (default 40 m; raise to ~100 m on kilometre-scale rivers to reduce draw calls).
@export_range(20.0, 200.0, 10.0) var chunk_length := CHUNK_LENGTH:
	set(v):
		chunk_length = maxf(v, 10.0)
		_mark_dirty()
		update_configuration_warnings()
## When snapping to terrain, the surface sits this high above the bed.
@export var snap_surface_height := 0.3
@export_range(0, 3) var debug_view := 0:
	set(v):
		debug_view = v
		for m in _materials():
			if m != null:
				m.set_shader_parameter("debug_view", v)

## Dark glossy wet strips (Decal nodes) along both banks, for bank materials
## you cannot edit. Materials you can edit should use
## water_receiver.gdshaderinc instead.
@export var bank_wet_decals := false:
	set(v):
		bank_wet_decals = v
		_mark_dirty()

## Baked flow, one WaterData per segment of at most 1 km. Saved as .res next
## to the scene by the Bake button.
@export var baked_segments: Array[WaterData] = []

## The chunks of the mesh with waterfalls in them, kept on disk so a game
## does not build them at load. Written next to the bake when it is saved and
## whenever the scene is saved in the editor; used only while it still matches
## the river (curve, widths, settings, bake). Clear it to build every time.
@export var mesh_cache: WaterMeshCache

## Set when a collider inside the river bounds moved since the last bake.
var bake_out_of_date := false

var _material: ShaderMaterial
var _far_material: ShaderMaterial
# per-segment material clones (segment > 0 of a long river gets its own
# textures; segment 0 uses _material/_far_material directly)
var _seg_mats: Dictionary = {}
var _chunks: Array[MeshInstance3D] = []
var _chunk_segments: PackedInt32Array = []
# per chunk: [s of its first row, s of its last row, whether the mesh cache may
# hold it, its first foot point, the end of its foot points]
var _chunk_info: Array = []
var _dirty := true
var _spray: Node3D
var _junction_a: Node = null   # junction at the start, if any
var _junction_b: Node = null   # junction at the end, if any
var _hash_check_accum := 0.0
# world points along the feet of the falls, as drawn, and per point the
# downstream direction (world xz) with the landing speed in y
var _foot_points := PackedVector3Array()
var _foot_dirs := PackedVector3Array()

signal baked

## Optional, set by a game's loading screen: called with 0..1 after each chunk of a mesh
## build, so it can draw a frame. A long river's build runs for seconds on the main
## thread. Unset (the editor, the plugin alone) it costs one check per chunk.
static var build_progress: Callable


func _ready() -> void:
	curve_changed.connect(_on_curve_changed)
	if curve == null:
		curve = Curve3D.new()
	if curve.point_count == 0 and Engine.is_editor_hint():
		curve.add_point(Vector3.ZERO)
		curve.add_point(Vector3(0, -1, 20))
	_ensure_widths()
	_make_materials()
	rebuild_mesh()
	_manager_call("register_body", self)
	if not Engine.is_editor_hint():
		_build_spray()


func _exit_tree() -> void:
	_manager_call("unregister_body", self)


func _enter_tree() -> void:
	if is_node_ready():
		_manager_call("register_body", self)


func _process(delta: float) -> void:
	_update_lod()
	if not Engine.is_editor_hint():
		_plunge_ripples(delta)
		_update_fall_hits(delta)
	if Engine.is_editor_hint():
		_hash_check_accum += delta
		if _hash_check_accum > 2.0:
			_hash_check_accum = 0.0
			_check_bake_freshness()


var _plunge_accum := 0.0

## Falling water keeps the pool below it moving: rings radiate from the
## foot of every waterfall near the camera.
func _plunge_ripples(delta: float) -> void:
	_plunge_accum += delta
	if _plunge_accum < 0.14:
		return
	_plunge_accum = 0.0
	var mgr := _manager()
	var cam := get_viewport().get_camera_3d() if get_viewport() != null else null
	if mgr == null or cam == null:
		return
	for data in baked_segments:
		if data == null or data.mist_points.is_empty():
			continue
		var pt := data.mist_points[randi() % data.mist_points.size()]
		if cam.global_position.distance_to(pt) < 30.0:
			# (rings, not a churned trench: the sim adds them up)
			mgr.add_ripple(pt, 0.012 + randf() * 0.012, 0.4)


func _on_curve_changed() -> void:
	_falls_valid = false
	_point_offsets_curve = null
	_ensure_widths()
	_mark_dirty()


func _on_style_changed() -> void:
	_apply_style()


## The mesh and the spray carry the falls' volume: rebuild both.
func _fall_look_changed() -> void:
	if not is_node_ready():
		return
	_fall_lines.clear()
	rebuild_mesh()
	update_gizmos()
	if not Engine.is_editor_hint():
		_build_spray()


func _fall_spray_changed() -> void:
	if is_node_ready() and not Engine.is_editor_hint():
		_build_spray()


func _mark_dirty() -> void:
	_dirty = true
	if Engine.is_editor_hint() and is_node_ready():
		rebuild_mesh()
	update_gizmos()
	update_configuration_warnings()


func _get_configuration_warnings() -> PackedStringArray:
	var out := PackedStringArray()
	if _uphill_length() > 0.05:
		out.append("Part of the river goes uphill (%.1f m). Use \"Make downhill\"." % _uphill_length())
	if baked_segments.is_empty():
		out.append("Not baked yet. Press \"Bake\" after shaping the river.")
	elif bake_out_of_date:
		out.append("Bake is out of date: a collider inside the river bounds moved.")
	if curve != null:
		var len_m := curve.get_baked_length()
		if len_m > 600.0 and bake_row_step < 0.75:
			out.append("Long river (%.0f m) with fine bake_row_step (%.2f m). Consider the \"Great River\" scale preset or raising bake_row_step to 1.5-2.0 m." % [len_m, bake_row_step])
		if len_m > 1000.0 and chunk_length < 60.0:
			out.append("Long river (%.0f m) with short chunk_length (%.0f m) increases draw calls. Consider chunk_length = 80-120 m." % [len_m, chunk_length])
	return out


# ------------------------------------------------------------------ widths --

func _ensure_widths() -> void:
	var n := curve.point_count if curve != null else 0
	while widths.size() < n:
		widths.append(widths[widths.size() - 1] if widths.size() > 0 else 2.0)
	if widths.size() > n:
		widths.resize(n)


func width_at_offset(offset: float) -> float:
	return _drawn_width(offset) + _fill_at(offset)


## What the last bake added to the drawn width to reach the banks.
func _fill_at(offset: float) -> float:
	if baked_segments.is_empty() or curve == null:
		return 0.0
	var seg := _segment_of(offset)
	var data: WaterData = baked_segments[seg] if seg < baked_segments.size() else null
	if data == null or data.row_fill.is_empty():
		return 0.0
	var fj := clampf((offset - _segment_range(seg).x) / _row_step(), 0.0, float(data.row_fill.size() - 1))
	var j := mini(int(fj), data.row_fill.size() - 2)
	var a := data.row_fill[j]
	var b := data.row_fill[j + 1]
	if _pool_behind() and absf(b - a) > 0.3:
		# the step from the fall to its pool, which starts at the foot
		if not _falls_valid:
			_update_falls()
		for f: Array in _falls:
			if absf(offset - float(f[1])) < _row_step() * 1.5:
				return b if offset >= float(f[1]) - 0.001 else a
	return lerpf(a, b, fj - float(j))


func _drawn_width(offset: float) -> float:
	var n := curve.point_count
	if n == 0 or widths.is_empty():
		return 2.0
	if n == 1:
		return widths[0]
	# interpolate by the arc offsets of the control points (cached: see _point_offsets)
	var offs := _point_offsets()
	var p := n - 1
	if _point_offsets_sorted:
		p = clampi(offs.bsearch(offset), 1, n - 1)
	else:
		# (a curve that doubles back on itself: its points are not in order)
		for k in range(1, n):
			if offset <= offs[k]:
				p = k
				break
	var prev_off := offs[p - 1]
	var off := offs[p]
	var t := 0.0 if off <= prev_off else clampf((offset - prev_off) / (off - prev_off), 0.0, 1.0)
	return lerpf(widths[mini(p - 1, widths.size() - 1)], widths[mini(p, widths.size() - 1)], t)


# Arc offset of each control point (the last one is the baked length). Finding one
# searches the whole baked curve, and width_at_offset runs for every row of a mesh or
# bake, walking the points from the start: uncached, a long river's build went
# quadratic in its length (a 400 m river: ~1.2 s, its last rows ~10x slower
# than its first). Recomputed when the curve changes.
var _point_offsets_cache := PackedFloat64Array()
var _point_offsets_curve: Curve3D = null
var _point_offsets_length := -1.0
var _point_offsets_sorted := true


func _point_offsets() -> PackedFloat64Array:
	var n := curve.point_count
	var length := curve.get_baked_length()
	# the signal clears it; the checks catch a curve swapped or edited before _ready
	if _point_offsets_curve != curve or _point_offsets_cache.size() != n or _point_offsets_length != length:
		_point_offsets_cache.resize(n)
		for p in n:
			_point_offsets_cache[p] = curve.get_closest_offset(curve.get_point_position(p))
		_point_offsets_cache[n - 1] = length
		_point_offsets_cache[0] = 0.0
		_point_offsets_sorted = true
		for p in range(1, n):
			if _point_offsets_cache[p] < _point_offsets_cache[p - 1]:
				_point_offsets_sorted = false
		_point_offsets_curve = curve
		_point_offsets_length = length
	return _point_offsets_cache


# ------------------------------------------------------------- frame sampling --

## Local-space frame of the surface at arc offset s.
func frame_at(s: float) -> Dictionary:
	var length := curve.get_baked_length()
	s = clampf(s, 0.0, length)
	var pos := curve.sample_baked(s, true)
	var ahead := curve.sample_baked(minf(s + 0.5, length), true)
	var behind := curve.sample_baked(maxf(s - 0.5, 0.0), true)
	var delta := ahead - behind
	var dir_h := Vector3(delta.x, 0.0, delta.z)
	if dir_h.length() < 0.001:
		dir_h = Vector3(0, 0, 1)
	dir_h = dir_h.normalized()
	var run := Vector2(delta.x, delta.z).length()
	var slope := -delta.y / maxf(run, 0.05)       # positive = downhill
	# Waterfalls: water leaves the lip level and falls in a free-fall arc
	# (a parabola from the lip to the foot), not down a ramp.
	var fall_t := 0.0
	var fallen := 0.0      # metres dropped since the lip
	if not _falls_valid:
		_update_falls()
	for f: Array in _falls:
		if s > f[0] and s < f[1]:
			var lip: Vector2 = f[4]
			fall_t = clampf(Vector2(pos.x - lip.x, pos.z - lip.y).length() / f[5], 0.0, 1.0)
			var drop: float = f[2] - f[3]
			pos.y = f[2] - drop * fall_t * fall_t
			slope = 2.0 * drop * fall_t / f[5]
			fallen = drop * fall_t * fall_t
			break
	return {
		"pos": pos, "dir": dir_h,
		"side": Vector3(dir_h.z, 0.0, -dir_h.x),
		"slope": maxf(slope, -2.0),
		"half_width": width_at_offset(s),
		"fall_t": fall_t,
		"fallen": fallen,
	}


# cached waterfall sections: [s_lip, s_foot, y_lip, y_foot, lip_xz, horizontal_run]
var _falls: Array = []
var _falls_valid := false
# per fall: centre line of the sheet, top to bottom, as
# [pos (local), dir, side, half width incl. margin] every FALL_LINE_STEP
var _fall_lines: Array = []
# per fall: [WaterData it was read from, lead, throw] for queries
var _fall_cols: Array = []


func _update_falls() -> void:
	_falls.clear()
	_fall_lines.clear()
	_fall_cols.clear()
	_falls_valid = true
	if curve == null or curve.get_baked_length() < 1.0:
		return
	var length := curve.get_baked_length()
	var s := 0.0
	var start := -1.0
	while s <= length:
		var a := curve.sample_baked(maxf(s - 0.25, 0.0), true)
		var b := curve.sample_baked(minf(s + 0.25, length), true)
		var raw := -(b.y - a.y) / maxf(Vector2(b.x - a.x, b.z - a.z).length(), 0.05)
		if raw > waterfall_threshold:
			if start < 0.0:
				start = maxf(s - 0.25, 0.0)
		elif start >= 0.0:
			_add_fall(start, minf(s + 0.1, length))
			start = -1.0
		s += 0.1
	if start >= 0.0:
		_add_fall(start, length)


func _add_fall(s0: float, s1: float) -> void:
	var p0 := curve.sample_baked(s0, true)
	var p1 := curve.sample_baked(s1, true)
	if p0.y - p1.y < 0.3:
		return
	var run := maxf(Vector2(p1.x - p0.x, p1.z - p0.z).length(), 0.2)
	_falls.append([s0, s1, p0.y, p1.y, Vector2(p0.x, p0.z), run])


func _uphill_length() -> float:
	if curve == null or curve.get_baked_length() < 0.1:
		return 0.0
	var total := 0.0
	var length := curve.get_baked_length()
	var s := 0.0
	var prev_y := curve.sample_baked(0.0, true).y
	while s < length:
		s = minf(s + 1.0, length)
		var y := curve.sample_baked(s, true).y
		if y > prev_y + 0.005:
			total += 1.0
		prev_y = y
	return total


# ------------------------------------------------------------ editor actions --

## Lowers points so the path only descends or stays level.
func make_downhill() -> void:
	var low := INF
	for p in curve.point_count:
		var pos := curve.get_point_position(p)
		low = minf(low, pos.y)
		if pos.y > low:
			pos.y = low
			curve.set_point_position(p, pos)
		low = pos.y
	_mark_dirty()


## Snaps every point onto the terrain below (surface sits snap_surface_height
## above the hit).
func snap_to_terrain() -> void:
	var space := get_world_3d().direct_space_state
	if space == null:
		return
	for p in curve.point_count:
		var local := curve.get_point_position(p)
		var world := to_global(local)
		var ray := PhysicsRayQueryParameters3D.create(
			world + Vector3.UP * 50.0, world + Vector3.DOWN * 200.0, collision_mask)
		var hit := space.intersect_ray(ray)
		if not hit.is_empty():
			local.y = to_local(hit["position"]).y + snap_surface_height
			curve.set_point_position(p, local)
	_mark_dirty()


# -------------------------------------------------------------------- meshing --

func rebuild_mesh() -> void:
	# the mesh reads per-cell data (where each column of a fall drops away):
	# with it streamed out, keep the mesh as it is until it is back
	for data in baked_segments:
		if data != null and not data.is_resident():
			_rebuild_when_loaded = true
			return
	_rebuild_when_loaded = false
	for c in _chunks:
		if is_instance_valid(c):
			c.queue_free()
	_chunks.clear()
	_foot_points.clear()
	_foot_dirs.clear()
	_chunk_segments = PackedInt32Array()
	_chunk_info.clear()
	_lod_dirty = true
	var mgr := _manager()
	if mgr != null and mgr.has_method("invalidate_query_grid"):
		mgr.invalidate_query_grid()
	if curve == null or curve.get_baked_length() < 1.0:
		return
	var length := curve.get_baked_length()
	for j in [_junction_a, _junction_b]:
		if j != null and is_instance_valid(j) and j.has_method("refresh_cache"):
			j.refresh_cache()

	_fall_flows.clear()

	# adaptive row positions: 0.5 m, 0.25 m above 15 % slope, 0.1 m on falls
	var row_s := PackedFloat32Array()
	var frames := []           # per row: its frame, when the loop below took one
	var s := 0.0
	row_s.append(0.0)
	while s < length:
		var f := frame_at(s)
		frames.append(f)
		var slope: float = f["slope"]
		var step := maxf(MESH_STEP_FLAT, _row_step())
		if slope > waterfall_threshold:
			step = MESH_STEP_FALL
		elif slope > STEEP_SLOPE:
			step = MESH_STEP_STEEP
		if not _fall_near(s + 0.5).is_empty():
			# columns leave the ground up to a few metres above the lip, each
			# at its own row: the brink runs across the ribbon at a slant, and
			# only fine rows bend the sheet over it without a sawtooth
			step = MESH_STEP_FALL
		if _pool_behind():
			# the sheet ends and the pool begins exactly at the foot
			for fl: Array in _falls:
				if s < float(fl[1]) - 0.001 and s + step > float(fl[1]):
					step = float(fl[1]) - s
		s = minf(s + step, length)
		row_s.append(s)

	# emit chunks of about 40 m, all sharing one material
	# A chunk ends where plain water meets the surroundings of a fall or a
	# junction: plain chunks are built far faster (see _build_plain_chunk), so
	# the slow kind should hold nothing but what needs it.
	var plain := PackedByteArray()
	plain.resize(row_s.size())
	for n in row_s.size():
		plain[n] = 1 if _chunk_is_plain(row_s[n], row_s[n]) else 0
	var cache := _usable_mesh_cache()
	var chunk_start := 0
	while chunk_start < row_s.size() - 1:
		var chunk_end := chunk_start + 1
		var is_plain := plain[chunk_start] == 1 and plain[chunk_end] == 1
		var seg_start := _segment_of(row_s[chunk_start])
		var seg_end_s := float(seg_start + 1) * SEGMENT_LENGTH
		while chunk_end < row_s.size() - 1 and row_s[chunk_end] - row_s[chunk_start] < _chunk_length():
			if row_s[chunk_end] >= seg_end_s - 0.001:
				break
			if plain[chunk_end + 1] == 0 if is_plain else plain[chunk_end] == 1:
				break
			chunk_end += 1
		var s0 := row_s[chunk_start]
		var s1 := row_s[chunk_end]
		var foot0 := _foot_points.size()
		var cacheable := false
		if plain_fast_path and is_plain and _chunk_is_plain(s0, s1):
			_build_plain_chunk(row_s, frames, chunk_start, chunk_end)
		else:
			# (not next to a junction: there the mesh depends on the pond too)
			cacheable = not _near_junction(s0, s1)
			var cached := cache.find(s0, s1) if cache != null and cacheable else -1
			if cached >= 0:
				_add_cached_chunk(cache, cached, _segment_of(s0))
			else:
				_build_chunk(row_s, chunk_start, chunk_end)
		_chunk_info.append([s0, s1, cacheable, foot0, _foot_points.size()])
		chunk_start = chunk_end
		if build_progress.is_valid():
			build_progress.call(float(chunk_end) / float(row_s.size() - 1))
	_rebuild_bank_decals()
	_dirty = false
	_apply_style()


static var _bank_decal_tex: ImageTexture

static func _bank_decal_texture() -> ImageTexture:
	if _bank_decal_tex != null:
		return _bank_decal_tex
	var n := 32
	var img := Image.create_empty(n, n, false, Image.FORMAT_RGBA8)
	for y in n:
		# dark band fading upward (v = 0 at the waterline)
		var a := clampf(1.0 - float(y) / float(n - 1), 0.0, 1.0)
		for x in n:
			img.set_pixel(x, y, Color(0.06, 0.07, 0.08, a * a * 0.55))
	_bank_decal_tex = ImageTexture.create_from_image(img)
	return _bank_decal_tex


var _bank_decals: Array[Decal] = []
## Wet bank bands fade out from x metres over the next y.
const BANK_DECAL_FADE := Vector2(90.0, 30.0)

func _rebuild_bank_decals() -> void:
	for d in _bank_decals:
		if is_instance_valid(d):
			d.queue_free()
	_bank_decals.clear()
	if not bank_wet_decals or curve == null or curve.get_baked_length() < 2.0:
		return
	var length := curve.get_baked_length()
	var s := 2.0
	while s < length - 2.0:
		var f := frame_at(s)
		for sign_v in [-1.0, 1.0]:
			var d := Decal.new()
			d.texture_albedo = _bank_decal_texture()
			d.size = Vector3(4.0, 1.4, 1.6)
			d.cull_mask = 0xFFFFF
			# a long river places hundreds of these: past where a dark band
			# a metre tall is still visible they would only fill the clusters
			d.distance_fade_enabled = true
			d.distance_fade_begin = BANK_DECAL_FADE.x
			d.distance_fade_length = BANK_DECAL_FADE.y
			var c: Vector3 = f["pos"] + f["side"] * (f["half_width"] + MARGIN * 0.5) * sign_v
			add_child(d, false, Node.INTERNAL_MODE_BACK)
			d.position = c + Vector3.UP * 0.35
			var dir3: Vector3 = f["dir"]
			d.rotation.y = atan2(dir3.x, dir3.z)
			_bank_decals.append(d)
		s += 4.0


## Adds a surface with no waterfall in it (ponds, junctions) to a mesh. Such a
## surface carries no CUSTOM0 (the flight data of falls), which the shader
## reads as zeros; but OpenGL reads a missing attribute as (0, 0, 0, 1), a fall
## landing everywhere, so the Compatibility renderer gets real zeros.
static func add_still_surface(mesh: ArrayMesh, arrays: Array) -> void:
	var format := 0
	if RenderingServer.get_current_rendering_method() == "gl_compatibility":
		var flight := PackedFloat32Array()
		flight.resize((arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() * 4)
		arrays[Mesh.ARRAY_CUSTOM0] = flight
		format = Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, format)


func _build_chunk(row_s: PackedFloat32Array, first: int, last: int) -> void:
	var ax := cells_across + 1
	# the rows to build: [s, 0 = on the ribbon, 1 = foot of a fall, 2 = the
	# skirt that takes its boil under the pool's surface]
	var plan := []
	# With a pool behind the fall the sheet is a piece of its own that plunges
	# into the pool: no quads after these rows.
	var cut := {}
	var pools := []            # [first pool row, fall]
	var behind := _pool_behind()
	for n in range(first, last + 1):
		plan.append([row_s[n], 0])
		if not behind or n == first:
			continue
		for fl: Array in _falls:
			if absf(row_s[n] - float(fl[1])) < 0.002:
				plan.pop_back()
				plan.append([row_s[n], 1])
				plan.append([row_s[n], 2])
				if n < last or row_s[n] < curve.get_baked_length() - 0.3:
					cut[plan.size() - 1] = true
					pools.append([plan.size(), fl])
					plan.append([row_s[n], 0])
	var rows := plan.size()
	var pos := PackedVector3Array()
	var nrm := PackedVector3Array()
	var tan := PackedFloat32Array()
	var uv := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var col := PackedColorArray()
	# CUSTOM0: (seconds since the water left the lip, its speed in m/s,
	# metres fallen, plunge) - the shader scrolls the falling water's texture
	# on time of flight, so it stretches as the water accelerates; plunge
	# (1 where a fall lands, fading downstream) churns the pool under it
	var flight := PackedFloat32Array()
	flight.resize(ax * rows * 4)
	# CUSTOM1, falls with fall_volume: (flow per metre of width in m^2/s,
	# metres fallen / break-up length, solid thickness, widening by air)
	var volume := PackedFloat32Array()
	volume.resize(ax * rows * 4)
	pos.resize(ax * rows)
	nrm.resize(ax * rows)
	tan.resize(ax * rows * 4)
	uv.resize(ax * rows)
	uv2.resize(ax * rows)
	col.resize(ax * rows)
	# sheet thickness per vertex (0 = not in the air) and which rows fall
	var thick := PackedFloat32Array()
	thick.resize(ax * rows)
	# how far the back reaches on to fill the void between it and the rock
	var fills := PackedVector3Array()
	fills.resize(ax * rows)
	# what a rock or a pond leaves of the water, whatever the flow (0..1)
	var clear := PackedFloat32Array()
	clear.resize(ax * rows)
	clear.fill(1.0)
	var row_air := PackedByteArray()
	row_air.resize(rows)
	var row_plain := PackedByteArray() # rows of a fall too low for a volume
	row_plain.resize(rows)
	var state := PackedByteArray()     # per vertex: 1 = in the air, 2 = landed
	state.resize(ax * rows)
	var v0 := _brink_speed()
	var p := 0
	var length := curve.get_baked_length()
	var gt := global_transform if is_inside_tree() else transform
	var space: PhysicsDirectSpaceState3D = null
	if is_inside_tree() and get_world_3d() != null:
		space = get_world_3d().direct_space_state
	var chunk_seg := _segment_of(float(plan[0][0])) if not plan.is_empty() else 0
	var chunk_seg_range := _segment_range(chunk_seg)
	for r in rows:
		var s: float = plan[r][0]
		var kind: int = plan[r][1]
		# (rows are stored as 32 bit floats: the foot's own row must not count
		# as the last of the fall)
		var f := frame_at(s + (0.002 if behind else 0.0))
		# where this river runs into or out of a pond, the ribbon cross-fades
		# with the pond's surface (only over it) and rides just above it
		var junction: Node = null
		if _junction_b != null and is_instance_valid(_junction_b) and length - s < JUNCTION_REACH:
			junction = _junction_b
		elif _junction_a != null and is_instance_valid(_junction_a) and s < JUNCTION_REACH:
			junction = _junction_a
		if junction != null and not junction.has_method("overlap_weights"):
			junction = null
		var c: Vector3 = f["pos"]
		var side: Vector3 = f["side"]
		var dir: Vector3 = f["dir"]
		var hw: float = f["half_width"] + MARGIN
		# segment-local texture v (locked to chunk's segment so boundary triangles never wrap)
		var seg := chunk_seg
		var seg_range := chunk_seg_range
		var v := clampf((s - seg_range.x) / maxf(seg_range.y - seg_range.x, 0.001), 0.0, 1.0)
		# A waterfall is not one straight line across the ribbon: the bake
		# knows where each column's bed drops away (its brink can lie upstream
		# of the lip) and how far its speed throws it, so every column gets its
		# own free-fall arc.
		var fall := _fall_near(s + (0.002 if behind else 0.0))
		var data: WaterData = baked_segments[seg] if seg < baked_segments.size() else null
		var has_cols := data != null and data.fall_lead.size() == data.cells_across * data.rows \
			and data.fall_sheet.size() == data.fall_lead.size() \
			and data.fall_wet.size() == data.fall_lead.size()
		var fj := (s - seg_range.x) / _row_step()
		var along := 0.0     # metres the row's centre is past the lip (negative above it)
		if not fall.is_empty():
			along = float(f["fall_t"]) * float(fall[5]) if s > fall[0] else s - float(fall[0])
		# Where each column leaves the brink (lead) and how far it is thrown
		# vary from cell to cell in the bake; taken raw, neighbouring columns
		# fall at different rates and the sheet folds into teeth. Smoothed
		# across the ribbon (the brink a gentle curve, the throw a broad
		# swell), every column bends over the lip like its neighbours.
		var row_lead := PackedFloat32Array()
		var row_throw := PackedFloat32Array()
		if not fall.is_empty() and has_cols:
			row_lead.resize(ax)
			row_throw.resize(ax)
			var jn0 := float(clampi(roundi(fj), 0, data.rows - 1))
			for i in ax:
				var fi0 := float(i) / float(ax - 1) * float(cells_across) - 0.5
				row_lead[i] = data.sample_array(data.fall_lead, fi0, jn0)
				row_throw[i] = clampf(data.sample_array(data.fall_throw, fi0, jn0), 0.4, 1.0)
			row_lead = _smooth_across(row_lead, 3)
			row_throw = _smooth_across(row_throw, 9)
		# With a volume, the sheet's front stands out from its arc by the air
		# it took in. The pool rows past the foot are pushed along with it, less
		# and less, so the ribbon stays in one piece and never folds.
		var shaped := fall_volume != 0 or behind
		var vol_fall := fall if shaped else []
		if shaped and fall.is_empty():
			vol_fall = _fall_above(s + (0.002 if behind else 0.0))
		if not vol_fall.is_empty() and _plain_fall(vol_fall):
			row_plain[r] = 1
			vol_fall = []
		var flow: Dictionary = _fall_flow(vol_fall) if not vol_fall.is_empty() else {}
		if not flow.is_empty():
			if fall.is_empty():
				along = float(vol_fall[5]) + s - float(vol_fall[1])
				row_lead = flow["lead"]
			elif has_cols:
				# Thick water falls as one body: every column still leaves the
				# rock at its own brink, but they all land on one line (columns
				# that land early draw a skirt of white down the fall's sides).
				for i in ax:
					row_throw[i] = 1.0 + maxf(row_lead[i], 0.0) / float(fall[5])
					if behind:
						row_throw[i] = maxf(1.0 + row_lead[i] / float(fall[5]), 0.1)
		# the pool below: whole, whatever the fall above it does
		var pool_fall := []
		if behind and kind == 0 and fall.is_empty() and not vol_fall.is_empty():
			pool_fall = vol_fall
			flow = {}
			if s < float(pool_fall[1]) + POOL_START:
				# (the bake's last falling rows reach into the first ones)
				v = _pool_v(pool_fall, seg_range)
		if behind and not flow.is_empty() and (kind != 0 or s > float(fall[0])):
			# the sheet is as wide as the lip it came over, not as the pool
			hw = width_at_offset(vol_fall[0]) + MARGIN
			if fall_volume == 0:
				# (the last rows of the baked fall already hold the pool, whose
				# depth and waves would swell the sheet)
				v = (lerpf(vol_fall[0], s, 0.7) - seg_range.x) / maxf(seg_range.y - seg_range.x, 0.001)
		if kind == 2:
			v = _pool_v(vol_fall, seg_range)
		for i in ax:
			var u := float(i) / float(ax - 1)
			var d := -hw + u * 2.0 * hw
			var y := c.y
			var slope: float = f["slope"]
			var ft := 0.0
			var th := 0.0
			var wet := 1.0
			var t_fl := 0.0
			var spd := v0
			var fallen_v := 0.0
			var push := 0.0        # metres the front stands out downstream
			var squeeze := 1.0     # how far the column has drawn together
			var plunge := _plunge_at(s) if pool_fall.is_empty() \
				else _pool_churn(pool_fall, float(pool_fall[5]) + s - float(pool_fall[1]), d)
			var bend := Vector3.ZERO      # tangent of a shaped fall
			if not fall.is_empty():
				var lead := 0.0
				var throw := 1.0
				var fi := u * float(cells_across) - 0.5
				if has_cols:
					lead = row_lead[i]
					wet = smoothstep(0.1, 0.7, data.sample_array(data.fall_wet, fi, fj))
					throw = row_throw[i]
				var x := along + lead
				# A rock standing on the brink parts the sheet: the bake
				# fills the rock's own cells with the water around it (no
				# holes in the river), but where the water goes over the
				# edge that fill would be drawn as a white film across the
				# rock's lower ledges.
				if not flow.is_empty() and x > 0.0:
					# (with one landing line the baked mask no longer fits
					# near the foot: there is water where there is flow)
					wet = minf(smoothstep(0.02, 0.2, float(flow["q"][i]) / float(flow["mean"])), 1.0)
				if has_cols and x > -0.25 and data.obstacle.size() == data.cells_across * data.rows:
					clear[p] = 1.0 - smoothstep(0.35, 0.8, _sample_bytes(data, data.obstacle, fi, fj))
					wet *= clear[p]
				var run: float = float(fall[5]) * throw
				var drop: float = float(fall[2]) - float(fall[3])
				if s > fall[0]:
					y = fall[2]
					slope = 0.0
				# before the lip: still the river, arriving at the brink speed
				t_fl = minf(x, 0.0) / v0
				if x > 0.0 and x < run:
					ft = x / run
					var fallen := drop * ft * ft
					fallen_v = fallen
					t_fl = sqrt(2.0 * fallen / 9.81)
					spd = sqrt(v0 * v0 + 19.62 * fallen)
					y -= fallen
					slope = 2.0 * drop * ft / run
					if has_cols:
						th = data.sample_array(data.fall_sheet, fi, fj)
					else:
						# not baked yet: an even sheet that thins toward its edges
						var t0 := clampf(discharge / (v0 * 2.0 * float(f["half_width"])), 0.1, 0.7)
						th = maxf(t0 * v0 / sqrt(v0 * v0 + 19.62 * fallen), 0.035) \
							* smoothstep(0.0, 0.25, minf(u, 1.0 - u))
						wet = smoothstep(0.0, 0.02, th)
					row_air[r] = 1
					state[p] = 1
				elif x >= run:
					state[p] = 2
					# landed: this is the pool now, water across the whole
					# ribbon (the sheet's mask only says where it falls)
					wet = 1.0
					fallen_v = drop
					spd = sqrt(v0 * v0 + 19.62 * drop)
					t_fl = sqrt(2.0 * drop / 9.81) + (x - run) / spd
					plunge = exp(-(x - run) / _plunge_reach(fall))
					# landed already: pool at the foot of the fall
					y = fall[3]
					slope = 0.0
			if kind != 0:
				# the foot of the sheet, and its skirt
				state[p] = 1 + kind
				wet = minf(smoothstep(0.02, 0.2, float(flow["q"][i]) / float(flow["mean"])), 1.0)
				y = float(vol_fall[3])
				slope = 0.0
				plunge = 1.0
				fallen_v = float(vol_fall[2]) - y
				spd = sqrt(v0 * v0 + 19.62 * fallen_v)
				t_fl = sqrt(2.0 * fallen_v / 9.81) + (0.05 if kind == 2 else 0.0)
			if not flow.is_empty() and fall_volume != 0:
				var q: float = flow["q"][i]
				var vdrop: float = float(vol_fall[2]) - float(vol_fall[3])
				var x := along + (row_lead[i] if not row_lead.is_empty() else 0.0)
				var past := along - float(vol_fall[5])
				if row_lead.is_empty() or row_lead[i] < 0.0:
					past = x - float(vol_fall[5])
				if kind != 0:
					past = 0.0
				if past < 0.0:
					squeeze = _fall_squeeze(flow, fallen_v)
					var body := _fall_body(q, fallen_v)
					body.x /= squeeze
					if state[p] == 1:
						th = maxf(body.x + body.y, 0.0) + _brink_fill(flow, i, fallen_v)
						push = body.y * FRONT_SHARE
						volume[p * 4] = q
						volume[p * 4 + 1] = fallen_v / _breakup_length(q)
						volume[p * 4 + 2] = body.x
						volume[p * 4 + 3] = body.y
				else:
					squeeze = lerpf(1.0, _fall_squeeze(flow, vdrop), exp(-past / 1.2))
					var body := _fall_body(q, vdrop)
					push = body.y * FRONT_SHARE
					# (the foot of the sheet is the first pool row: it still
					# carries the fall's volume, or the boil would thin out)
					volume[p * 4] = q
					volume[p * 4 + 1] = vdrop / _breakup_length(q)
					volume[p * 4 + 2] = body.x / squeeze
					volume[p * 4 + 3] = body.y
					if state[p] == 2:
						fills[p] = dir * -_void_fill(flow, i, 1.0)
					if push > 0.001:
						push *= exp(-past / (2.0 * push))
			if behind and not flow.is_empty() and (state[p] == 1 or kind != 0):
				# from where the curve has the column to where it really falls
				var lead_i: float = row_lead[i] if not row_lead.is_empty() else 0.0
				var at := _path_at(flow, i, ft if kind == 0 else 1.0)
				push += at.x - (along + lead_i)
				if fall_volume == 0 and kind == 0:
					th = maxf(_fall_body(flow["q"][i], fallen_v).x / fall_thickness, 0.035) * wet
				if kind == 0:
					bend = dir * at.y + Vector3.DOWN * (2.0 * ft * (float(vol_fall[2]) - float(vol_fall[3])))
				elif kind == 2:
					push += 0.3 + 0.2 * (volume[p * 4 + 2] + volume[p * 4 + 3])
					y -= 0.12
			var t3 := (dir + Vector3.DOWN * slope).normalized()
			if bend.length_squared() > 0.0001:
				t3 = bend.normalized()
			var n3 := side.cross(t3).normalized()
			# (a sheet that falls straight down has no up side: its front is
			# the one that faces downstream)
			if (n3.dot(dir) if bend.length_squared() > 0.0001 else n3.y) < 0.0:
				n3 = -n3
			if state[p] == 1 and not flow.is_empty() and fall_volume != 0:
				# (at the height of the back itself, which is offset from the
				# front along its normal)
				var low := (float(vol_fall[2]) - (y - n3.y * th)) / (float(vol_fall[2]) - float(vol_fall[3]))
				fills[p] = dir * -_void_fill(flow, i, sqrt(clampf(low, 0.0, 1.0)))
			pos[p] = Vector3(c.x, y, c.z) + side * (d * squeeze) + dir * push
			nrm[p] = n3
			tan[p * 4] = t3.x
			tan[p * 4 + 1] = t3.y
			tan[p * 4 + 2] = t3.z
			tan[p * 4 + 3] = 1.0
			uv[p] = Vector2(u, v)
			uv2[p] = Vector2(d, s)
			thick[p] = th
			flight[p * 4] = t_fl
			flight[p * 4 + 1] = spd
			flight[p * 4 + 2] = fallen_v
			flight[p * 4 + 3] = plunge * wet
			# in the air the ribbon only exists where there is water: red
			# fades it out past the edges of the sheet
			# (where the void behind it is filled the front is whole until it
			# meets the back: through a faded edge the eye would look in)
			if (state[p] == 1 or kind == 1) and flow.has("whole"):
				wet = maxf(wet, clear[p] * flow["whole"][i])
			# (the skirt runs out under the pool's surface: it thins to nothing
			# there instead of ending in the cut edge of its mesh)
			col[p] = Color(0.0 if kind == 2 else wet, 0.0, ft)
			# A sheet whose arc meets a rock (one standing in the pool under
			# the fall) breaks on it: it ends there instead of skimming a
			# finger above the rock's top, where its white would show as
			# slivers on the stone.
			# (one that keeps to the rock runs over it instead)
			if state[p] == 1 and ft > 0.2 and space != null and fall_reach > 0.999:
				var wp := gt * pos[p]
				var ray := PhysicsRayQueryParameters3D.create(
					wp + Vector3.UP * 0.6, wp + Vector3.DOWN * 4.0, collision_mask)
				var hit := space.intersect_ray(ray)
				if not hit.is_empty():
					var over := smoothstep(0.04, 0.2, wp.y - (hit["position"] as Vector3).y)
					clear[p] *= over
					col[p].r *= over
			if junction != null:
				var jw: Vector2 = junction.overlap_weights(gt * pos[p], hw - absf(d))
				clear[p] *= jw.x
				col[p].r *= jw.x
				col[p].g = jw.y
			p += 1
	# Columns land at different places, so along the foot of the fall a
	# vertex still in the air has neighbours already on the pool. Those are
	# the sheet's foot (progress 1): the shader turns it into the ragged,
	# boiling white where the fall hits the pool (fading the ribbon out here
	# instead leaves a see-through gap between the sheet and the pool).
	for r in rows:
		for i in ax:
			var q := r * ax + i
			if state[q] != 2:
				continue
			if (r > 0 and state[q - ax] == 1) or (i > 0 and state[q - 1] == 1) \
					or (i < ax - 1 and state[q + 1] == 1):
				# (no foot under a column that carries no water)
				if fall_volume != 0 and row_plain[r] == 0 and r > 0 and state[q - ax] == 1 and col[q - ax].r < 0.3:
					continue
				col[q].b = 1.0
				# where the sheet hits the pool: spray and mist rise here
				if col[q].r > 0.3:
					var dq := gt.basis * Vector3(tan[q * 4], 0.0, tan[q * 4 + 2])
					dq = Vector3(dq.x, 0.0, dq.z).normalized()
					_foot_points.append(gt * pos[q])
					_foot_dirs.append(Vector3(dq.x, flight[q * 4 + 1], dq.z))
	# A waterfall is a sheet with thickness: an upper surface (the ribbon)
	# and a lower one behind it. The sheet is as thick as the flow at the
	# brink and thins as it speeds up (thickness x speed stays constant); at
	# its side edges the thickness runs out, so the two surfaces close.
	var idx := PackedInt32Array()
	# the pool behind a fall, drawn before the fall itself
	for pl: Array in pools:
		var pr: int = pl[0]
		var grid := _pool_pocket(pl[1], pos.slice(pr * ax, pr * ax + ax), space, gt)
		var n_back: int = grid.size() / ax
		var base := pos.size()
		var foot_s: float = plan[pr][0]
		var seg_range := _segment_range(_segment_of(foot_s))
		for n in n_back:
			for i in ax:
				var src := pr * ax + i
				var at: Vector3 = grid[n * ax + i]
				var k := at.distance_to(pos[src])
				pos.append(at)
				nrm.append(nrm[src])
				tan.append_array([tan[src * 4], tan[src * 4 + 1], tan[src * 4 + 2], tan[src * 4 + 3]])
				uv.append(Vector2(uv[src].x, _pool_v(pl[1], seg_range, k)))
				uv2.append(uv2[src] - Vector2(0.0, k))
				col.append(Color(col[src].r, col[src].g, 0.0))
				flight.append_array([0.0, flight[src * 4 + 1], 0.0,
					_pool_churn(pl[1], float(pl[1][5]) - k, uv2[src].x)])
				volume.append_array([0.0, 0.0, 0.0, 0.0])
		for n in n_back - 1:
			for i in ax - 1:
				var a := base + n * ax + i
				idx.append_array([a, a + ax, a + 1, a + 1, a + ax, a + ax + 1])
	var back_first := -1
	var back_rows := PackedInt32Array()
	for r in rows:
		if row_air[r] == 1 or (r + 1 < rows and row_air[r + 1] == 1) or (r > 0 and row_air[r - 1] == 1):
			back_rows.append(r)
	if back_rows.size() >= 2:
		back_first = pos.size()
		for br in back_rows.size():
			var r := back_rows[br]
			for i in ax:
				var src := r * ax + i
				# (never exactly in the upper surface: the two would fight
				# for the same depth and tear a crack along the brink)
				if fall_volume != 0 and row_plain[r] == 0 and state[src] == 2 and col[src].b > 0.999 and r > 0:
					# the back of a thick body lands too, as far behind its
					# front as it is thick, and runs on down: into the pool behind
					# it, or to the bed when there is none
					var back_dir := Vector3(tan[src * 4], 0.0, tan[src * 4 + 2]).normalized()
					pos.append(pos[src] - back_dir * (volume[src * 4 + 2] + volume[src * 4 + 3])
						+ fills[src] + Vector3.DOWN * (0.2 if behind else 1.2))
					nrm.append(-nrm[src - ax])
				else:
					# (the back of a thick body starts at the surface itself: from
					# beside the fall a step there is a slit to the rock behind)
					var step := 0.002 if fall_volume != 0 and row_plain[r] == 0 and state[src] == 0 else 0.02
					pos.append(pos[src] - nrm[src] * maxf(thick[src], step) + fills[src])
					nrm.append(-nrm[src])
				tan.append_array([tan[src * 4], tan[src * 4 + 1], tan[src * 4 + 2], tan[src * 4 + 3]])
				uv.append(uv[src])
				# (metres back along its side count as metres across, or the
				# strands would be drawn out from the front to the rock)
				uv2.append(uv2[src] - Vector2(signf(uv2[src].x) * fills[src].length(), 0.0))
				flight.append_array([flight[src * 4], flight[src * 4 + 1], flight[src * 4 + 2], 0.0])
				volume.append_array([volume[src * 4], volume[src * 4 + 1], volume[src * 4 + 2], volume[src * 4 + 3]])
				# alpha 0 marks the lower surface
				var there := col[src].r
				if fall_volume != 0 and row_plain[r] == 0 and state[src] == 1:
					# (the side of a thick body is there as far out as it has
					# any thickness, even where little water still flows)
					there = maxf(there, clear[src] * smoothstep(0.02, 0.1, thick[src]))
				col.append(Color(there, col[src].g, col[src].b, 0.0))
		# A thick body bends over the brink tighter than it is thick: offset
		# from its front, its back would fold over itself there. Each row's
		# back lies no further out and no lower than the next one's.
		if fall_volume != 0:
			for br in range(back_rows.size() - 2, -1, -1):
				if back_rows[br + 1] != back_rows[br] + 1 or row_plain[back_rows[br]] == 1:
					continue
				for i in ax:
					var src := back_rows[br] * ax + i
					if state[src] != 1 or state[src + ax] != 1:
						continue
					var a := back_first + br * ax + i
					var out := Vector3(tan[src * 4], 0.0, tan[src * 4 + 2])
					if out.length_squared() < 0.0001:
						continue
					out = out.normalized()
					pos[a] -= out * maxf((pos[a] - pos[a + ax]).dot(out), 0.0)
					pos[a].y = maxf(pos[a].y, pos[a + ax].y)
		# the lower surface is drawn first, the upper one over it
		for i in _middle_out(ax - 1):
			for br in back_rows.size() - 1:
				if back_rows[br + 1] != back_rows[br] + 1:
					continue
				# only where the sheet has thickness: a lower surface lying
				# in the upper one would hide it
				var q := back_rows[br] * ax + i
				if behind and _dry_quad(col, state, q, q + 1, q + ax, q + ax + 1):
					continue
				if thick[q] <= 0.0 and thick[q + 1] <= 0.0 and thick[q + ax] <= 0.0 and thick[q + ax + 1] <= 0.0:
					continue
				var a := back_first + br * ax + i
				if absf(pos[a].y - pos[a + ax + 1].y) < absf(pos[a + 1].y - pos[a + ax].y) - 0.002:
					idx.append_array([a, a + ax + 1, a + ax, a, a + 1, a + ax + 1])
				else:
					idx.append_array([a, a + 1, a + ax, a + 1, a + ax + 1, a + ax])
	var back_idx := idx.duplicate()
	for quad in _quad_order(_draw_order(rows, cut), ax - 1, row_air):
		var a := quad.x * ax + quad.y
		if behind and _dry_quad(col, state, a, a + 1, a + ax, a + ax + 1):
			continue
		# split each quad along the diagonal whose ends lie at the more
		# similar height: across a slanted brink that diagonal follows the
		# bend, and the quad does not fold into a tooth
		if absf(pos[a].y - pos[a + ax + 1].y) < absf(pos[a + 1].y - pos[a + ax].y) - 0.002:
			idx.append_array([a, a + ax, a + ax + 1, a, a + ax + 1, a + 1])
		else:
			idx.append_array([a, a + ax, a + 1, a + 1, a + ax, a + ax + 1])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = pos
	arrays[Mesh.ARRAY_NORMAL] = nrm
	arrays[Mesh.ARRAY_TANGENT] = tan
	arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_TEX_UV2] = uv2
	arrays[Mesh.ARRAY_COLOR] = col
	arrays[Mesh.ARRAY_CUSTOM0] = flight
	arrays[Mesh.ARRAY_INDEX] = idx
	var format := Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	if fall_volume != 0:
		arrays[Mesh.ARRAY_CUSTOM1] = volume
		format |= Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [],
		_chunk_lods(pos, col, flight, row_air, rows, ax, back_idx, cut, state if behind else PackedByteArray()),
		format)
	_add_chunk(mesh, _segment_of(row_s[first]))


func _add_chunk(mesh: ArrayMesh, seg: int) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = _material
	# water is see-through: as a shadow caster it would be dithered, which
	# speckles the falling sheet with its own shadow
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# room for vertex waves and surface offset
	mi.custom_aabb = mesh.get_aabb().grow(0.6)
	var mgr := _manager()
	if mgr != null:
		mgr.set_draw_range(mi)
	add_child(mi, false, Node.INTERNAL_MODE_BACK)
	_chunks.append(mi)
	_chunk_segments.append(seg)


# ---------------------------------------------------------- plain chunks --
# Nearly all of a long river is plain water: no fall, no pool under one, no
# junction. There every row is a straight line of vertices that share one
# normal and tangent, and the index buffers depend only on the size of the
# grid. Such a chunk is built a row at a time by the engine (transforming a
# template row) instead of a vertex at a time in script: about 20x faster,
# which is what a river of several kilometres needs at load.

## Off: every chunk takes the general, per-vertex path (for comparing the two).
static var plain_fast_path := true
# (rows, columns of vertices) -> [indices, [[stride, kept rows, indices], ...]]
static var _plain_index_cache: Dictionary = {}
# columns of vertices -> [row of (-1..1, 0, 0), row of (-1..1, 0), row of (0..1, 0)]
static var _plain_row_cache: Dictionary = {}


## Whether a row from s0 to s1 lies where the ribbon fades into a pond.
func _near_junction(s0: float, s1: float) -> bool:
	if _junction_a != null and is_instance_valid(_junction_a) and s0 < JUNCTION_REACH + 0.1:
		return true
	return _junction_b != null and is_instance_valid(_junction_b) \
		and curve.get_baked_length() - s1 < JUNCTION_REACH + 0.1


## Whether no row from s0 to s1 has anything to do with a fall or a junction.
func _chunk_is_plain(s0: float, s1: float) -> bool:
	if _near_junction(s0, s1):
		return false
	if not _falls_valid:
		_update_falls()
	for f: Array in _falls:
		# from where the first column leaves the ground to where the churn of
		# the pool and the push of the sheet have died out
		var after := maxf(12.0, _plunge_reach(f) * 4.0) + 0.1
		if s1 > float(f[0]) - 3.1 and s0 < float(f[1]) + after:
			return false
	return true


static func _plain_rows(ax: int) -> Array:
	if not _plain_row_cache.has(ax):
		var across := PackedVector3Array()
		var across2 := PackedVector2Array()
		var u_row := PackedVector2Array()
		for i in ax:
			var u := float(i) / float(ax - 1)
			across.append(Vector3(u * 2.0 - 1.0, 0.0, 0.0))
			across2.append(Vector2(u * 2.0 - 1.0, 0.0))
			u_row.append(Vector2(u, 0.0))
		_plain_row_cache[ax] = [across, across2, u_row]
	return _plain_row_cache[ax]


## Index buffers of a plain grid: the full one and one per distance LOD (see
## _chunk_lods, whose choices these are for a grid with no special rows).
static func _plain_indices(rows: int, ax: int) -> Array:
	var key := Vector2i(rows, ax)
	if _plain_index_cache.has(key):
		return _plain_index_cache[key]
	var idx := PackedInt32Array()
	idx.resize((rows - 1) * (ax - 1) * 6)
	var w := 0
	for r in rows - 1:
		for i in ax - 1:
			var a := r * ax + i
			idx[w] = a
			idx[w + 1] = a + ax
			idx[w + 2] = a + 1
			idx[w + 3] = a + 1
			idx[w + 4] = a + ax
			idx[w + 5] = a + ax + 1
			w += 6
	var lods := []
	if rows >= 3 and ax >= 3:
		for st: int in LOD_STRIDES:
			if st >= ax - 1 and st >= rows - 1:
				break
			var kc := PackedInt32Array()
			for i in range(0, ax, st):
				kc.append(i)
			if kc[kc.size() - 1] != ax - 1:
				kc.append(ax - 1)
			var kr := PackedInt32Array()
			for r in rows:
				if r == 0 or r == rows - 1 or r % st == 0:
					kr.append(r)
			var lod := PackedInt32Array()
			lod.resize((kr.size() - 1) * (kc.size() - 1) * 6)
			w = 0
			for k in kr.size() - 1:
				for m in kc.size() - 1:
					var a := kr[k] * ax + kc[m]
					var b := kr[k] * ax + kc[m + 1]
					var c := kr[k + 1] * ax + kc[m]
					var d := kr[k + 1] * ax + kc[m + 1]
					lod[w] = a
					lod[w + 1] = c
					lod[w + 2] = b
					lod[w + 3] = b
					lod[w + 4] = c
					lod[w + 5] = d
					w += 6
			lods.append([st, kr, lod])
	_plain_index_cache[key] = [idx, lods]
	return _plain_index_cache[key]


func _build_plain_chunk(row_s: PackedFloat32Array, frames: Array, first: int, last: int) -> void:
	var ax := cells_across + 1
	var rows := last - first + 1
	var templates := _plain_rows(ax)
	var across: PackedVector3Array = templates[0]
	var across2: PackedVector2Array = templates[1]
	var u_row: PackedVector2Array = templates[2]
	var behind := _pool_behind()
	var pos := PackedVector3Array()
	var nrm := PackedVector3Array()
	var tan4 := PackedVector4Array()
	var uv := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var row_nrm := PackedVector3Array()
	row_nrm.resize(ax)
	var row_tan := PackedVector4Array()
	row_tan.resize(ax)
	var chunk_seg := _segment_of(row_s[first])
	var seg_range := _segment_range(chunk_seg)
	var seg_span := maxf(seg_range.y - seg_range.x, 0.001)
	for n in range(first, last + 1):
		var s := row_s[n]
		var f: Dictionary
		# (the rows shared with the chunks before and after are taken exactly as
		# the general path takes them, so the two never differ along a seam)
		if not behind and n < frames.size() and n != first and n != last:
			f = frames[n]
		else:
			f = frame_at(s + (0.002 if behind else 0.0))
		var c: Vector3 = f["pos"]
		var side: Vector3 = f["side"]
		var dir: Vector3 = f["dir"]
		var hw: float = f["half_width"] + MARGIN
		var v := clampf((s - seg_range.x) / seg_span, 0.0, 1.0)
		var t3 := (dir + Vector3.DOWN * float(f["slope"])).normalized()
		var n3 := side.cross(t3).normalized()
		if n3.y < 0.0:
			n3 = -n3
		pos.append_array(Transform3D(Basis(side * hw, Vector3.UP, dir), c) * across)
		row_nrm.fill(n3)
		nrm.append_array(row_nrm)
		row_tan.fill(Vector4(t3.x, t3.y, t3.z, 1.0))
		tan4.append_array(row_tan)
		uv.append_array(Transform2D(Vector2.RIGHT, Vector2.DOWN, Vector2(0.0, v)) * u_row)
		uv2.append_array(Transform2D(Vector2(hw, 0.0), Vector2.DOWN, Vector2(0.0, s)) * across2)
	var count := ax * rows
	var col := PackedColorArray()
	col.resize(count)
	col.fill(Color(1.0, 0.0, 0.0))
	# (no time of flight, the brink speed, nothing fallen, no plunge)
	var flight4 := PackedVector4Array()
	flight4.resize(count)
	flight4.fill(Vector4(0.0, _brink_speed(), 0.0, 0.0))
	var indices := _plain_indices(rows, ax)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = pos
	arrays[Mesh.ARRAY_NORMAL] = nrm
	arrays[Mesh.ARRAY_TANGENT] = tan4.to_byte_array().to_float32_array()
	arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_TEX_UV2] = uv2
	arrays[Mesh.ARRAY_COLOR] = col
	arrays[Mesh.ARRAY_CUSTOM0] = flight4.to_byte_array().to_float32_array()
	arrays[Mesh.ARRAY_INDEX] = indices[0]
	var format := Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
	if fall_volume != 0:
		var volume := PackedFloat32Array()
		volume.resize(count * 4)
		arrays[Mesh.ARRAY_CUSTOM1] = volume
		format |= Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT
	# The error of each LOD: the furthest a dropped vertex lies from the coarse
	# surface. Rows are straight, so a dropped column loses nothing; along a
	# dropped row the distance changes linearly, and is largest at one end.
	var lods := {}
	var prev_key := 0.0
	for lod: Array in indices[1]:
		var kr: PackedInt32Array = lod[1]
		var err := 0.0
		for k in kr.size() - 1:
			var r0 := kr[k]
			var r1 := kr[k + 1]
			if r1 - r0 < 2:
				continue
			var a0 := pos[r0 * ax]
			var a1 := pos[r1 * ax]
			var b0 := pos[r0 * ax + ax - 1]
			var b1 := pos[r1 * ax + ax - 1]
			for r in range(r0 + 1, r1):
				var tr := float(r - r0) / float(r1 - r0)
				err = maxf(err, maxf(pos[r * ax].distance_to(a0.lerp(a1, tr)),
					pos[r * ax + ax - 1].distance_to(b0.lerp(b1, tr))))
		var key := maxf(maxf(err, LOD_ERROR_FLOOR * float(lod[0])), prev_key * 1.05 + 0.001)
		lods[key] = lod[2]
		prev_key = key
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], lods, format)
	_add_chunk(mesh, _segment_of(row_s[first]))


# ------------------------------------------------------------ mesh cache --
# The chunks around a waterfall are built a vertex at a time, with raycasts
# and the flow over the brink: tens of milliseconds each. They are kept in a
# file (mesh_cache) and taken from it while the river is still what it was
# when the file was written. Plain chunks are never cached: building one is
# faster than reading it.

## Bump when the mesh a river builds from the same inputs changes.
const MESH_CACHE_VERSION := 1
## Off: the cache is never read (for comparing a cached river with a built one).
static var use_mesh_cache := true
# properties that do not shape the mesh
const _MESH_SIGNATURE_SKIP: Array[StringName] = [&"style", &"debug_view", &"baked_segments", &"mesh_cache",
	&"bank_wet_decals", &"snap_surface_height", &"fall_churn", &"fall_burst", &"fall_mist", &"fall_veil"]


## Hash of everything a chunk of the mesh is built from, except the colliders
## around it: the curve, every stored property of the river (one added later
## counts without being listed here), and which bake it is.
func _chunk_length() -> float:
	return maxf(chunk_length, 10.0)


func _mesh_signature() -> int:
	var parts := [MESH_CACHE_VERSION, _chunk_length(), _row_step(), MARGIN, SEGMENT_LENGTH,
		MESH_STEP_FLAT, MESH_STEP_STEEP, MESH_STEP_FALL, STEEP_SLOPE, LOD_STRIDES, LOD_ERROR_FLOOR]
	if curve != null:
		parts.append_array([curve.bake_interval, curve.closed, curve.up_vector_enabled, curve.point_count])
		for p in curve.point_count:
			parts.append_array([curve.get_point_position(p), curve.get_point_in(p),
				curve.get_point_out(p), curve.get_point_tilt(p)])
	for prop: Dictionary in get_property_list():
		var usage: int = prop["usage"]
		if not (usage & PROPERTY_USAGE_SCRIPT_VARIABLE) or not (usage & PROPERTY_USAGE_STORAGE) \
				or _MESH_SIGNATURE_SKIP.has(StringName(prop["name"])):
			continue
		var value = get(prop["name"])
		if value is Object:
			continue
		parts.append(prop["name"])
		parts.append(value)
	for data in baked_segments:
		if data == null:
			parts.append(0)
		else:
			parts.append_array([data.baked_at, data.scene_hash, data.rows, data.cells_across,
				data.discharge, data.total_drop, data.row_fill])
	return parts.hash()


func _usable_mesh_cache() -> WaterMeshCache:
	if not use_mesh_cache or mesh_cache == null or not mesh_cache.is_whole() \
			or mesh_cache.signature != _mesh_signature():
		return null
	return mesh_cache


func _add_cached_chunk(cache: WaterMeshCache, n: int, seg: int) -> void:
	_add_chunk(cache.meshes[n], seg)
	var gt := global_transform if is_inside_tree() else transform
	var at := 0
	for k in n:
		at += cache.foot_counts[k]
	for k in range(at, at + cache.foot_counts[n]):
		var d := cache.foot_dirs[k]
		var dq := gt.basis * Vector3(d.x, 0.0, d.z)
		dq = Vector3(dq.x, 0.0, dq.z).normalized()
		_foot_points.append(gt * cache.foot_points[k])
		_foot_dirs.append(Vector3(dq.x, d.y, dq.z))


## The slow chunks of the mesh as it stands, for saving; null when the river
## has none (no fall).
func make_mesh_cache() -> WaterMeshCache:
	var out := WaterMeshCache.new()
	var gt := global_transform if is_inside_tree() else transform
	var inv := gt.affine_inverse()
	for n in mini(_chunks.size(), _chunk_info.size()):
		var info: Array = _chunk_info[n]
		if not info[2] or not is_instance_valid(_chunks[n]):
			continue
		out.meshes.append(_chunks[n].mesh as ArrayMesh)
		out.spans.append(Vector2(info[0], info[1]))
		out.foot_counts.append(int(info[4]) - int(info[3]))
		for k in range(int(info[3]), int(info[4])):
			var d := _foot_dirs[k]
			var dl := inv.basis * Vector3(d.x, 0.0, d.z)
			dl = Vector3(dl.x, 0.0, dl.z).normalized()
			out.foot_points.append(inv * _foot_points[k])
			out.foot_dirs.append(Vector3(dl.x, d.y, dl.z))
	if out.meshes.is_empty():
		return null
	out.signature = _mesh_signature()
	out.collider_hash = _collider_hash() if is_inside_tree() else 0
	return out


## Where the mesh cache of this river goes: next to its bake. Empty when the
## bake is not in files of its own (then there is no cache).
func _mesh_cache_path() -> String:
	if baked_segments.is_empty() or baked_segments[0] == null:
		return ""
	var path := baked_segments[0].resource_path
	if path == "" or path.contains("::"):
		return ""
	if path.ends_with("_water_0.res"):
		return path.trim_suffix("_0.res") + "_mesh.res"
	return path.get_basename() + "_mesh.res"


## Writes the mesh cache if it no longer matches the river (or `force`).
## Called when the bake is saved and when the editor saves the scene.
func refresh_mesh_cache(force := false) -> void:
	var path := _mesh_cache_path()
	if path == "" or not is_inside_tree() or curve == null or curve.get_baked_length() < 1.0:
		return
	for data in baked_segments:
		if data != null and not data.is_resident():
			return
	if not force and mesh_cache != null and mesh_cache.is_whole() \
			and mesh_cache.signature == _mesh_signature() and mesh_cache.collider_hash == _collider_hash():
		return
	# from a fresh build: a rock may have moved since the chunks were made
	mesh_cache = null
	rebuild_mesh()
	var cache := make_mesh_cache()
	if cache == null:
		return
	cache.take_over_path(path)
	if ResourceSaver.save(cache, path) == OK:
		mesh_cache = cache


func _notification(what: int) -> void:
	if what == NOTIFICATION_EDITOR_PRE_SAVE and Engine.is_editor_hint() and is_node_ready():
		refresh_mesh_cache()


## Column/row strides of the distance LODs, and the smallest error each one
## is declared with (m). Godot draws a level once its error shrinks below a
## pixel; these floors keep even perfectly flat water on the full grid
## until it is well past the distance where vertex waves have died out
## (about 160 m for the first level on a 1080p screen, doubling per level).
const LOD_STRIDES := [2, 4, 8, 16]
const LOD_ERROR_FLOOR := 0.06       # x stride

## Coarser index buffers over the same vertices, for Godot's automatic mesh
## LOD: every n-th row and column of the ribbon. Rows that carry detail a
## straight interpolation would lose (the falling sheet and its foot,
## junction fades, the plunge churn) are always kept, and so is the sheet's
## lower surface. Each level's error is the furthest any dropped vertex
## lies from the coarse surface, so distant water switches without a crack.
func _chunk_lods(pos: PackedVector3Array, col: PackedColorArray, flight: PackedFloat32Array,
		row_air: PackedByteArray, rows: int, ax: int, back_idx: PackedInt32Array,
		cut: Dictionary = {}, state := PackedByteArray()) -> Dictionary:
	var lods := {}
	if rows < 3 or ax < 3:
		return lods
	var special := PackedByteArray()
	special.resize(rows)
	for r in rows:
		var keep := cut.has(r) or cut.has(r - 1) or row_air[r] == 1 or (r > 0 and row_air[r - 1] == 1) or (r + 1 < rows and row_air[r + 1] == 1)
		if not keep:
			for i in ax:
				var q := r * ax + i
				var c := col[q]
				if c.b > 0.0 or c.r < 0.999 or c.g > 0.001 or flight[q * 4 + 3] > 0.01:
					keep = true
					break
		special[r] = 1 if keep else 0
	var prev_key := 0.0
	for st: int in LOD_STRIDES:
		if st >= ax - 1 and st >= rows - 1:
			break
		var kc := PackedInt32Array()
		for i in range(0, ax, st):
			kc.append(i)
		if kc[kc.size() - 1] != ax - 1:
			kc.append(ax - 1)
		var kr := PackedInt32Array()
		for r in rows:
			if r == 0 or r == rows - 1 or r % st == 0 or special[r] == 1:
				kr.append(r)
		# the furthest a dropped vertex lies from the coarse surface: along
		# skipped rows at the edges and the middle (across a plain row the
		# ribbon is straight), across every column of a kept row
		var err := 0.0
		for k in kr.size() - 1:
			var r0 := kr[k]
			var r1 := kr[k + 1]
			for r in range(r0, r1 + 1):
				var tr := float(r - r0) / float(r1 - r0)
				var full_row := r == r0 or r == r1
				for m in kc.size() - 1:
					var c0 := kc[m]
					var c1 := kc[m + 1]
					var cols: Array = range(c0 + 1, c1) if full_row else [c0, (c0 + c1) / 2]
					for c: int in cols:
						var tc := float(c - c0) / float(c1 - c0)
						var top := pos[r0 * ax + c0].lerp(pos[r0 * ax + c1], tc)
						var bot := pos[r1 * ax + c0].lerp(pos[r1 * ax + c1], tc)
						err = maxf(err, pos[r * ax + c].distance_to(top.lerp(bot, tr)))
			# (the last column of skipped rows)
			for r in range(r0 + 1, r1):
				var tr := float(r - r0) / float(r1 - r0)
				var e := pos[r0 * ax + ax - 1].lerp(pos[r1 * ax + ax - 1], tr)
				err = maxf(err, pos[r * ax + ax - 1].distance_to(e))
		var idx := back_idx.duplicate()
		var kcut := {}
		var kair := PackedByteArray()
		for k in kr.size():
			kair.append(row_air[kr[k]])
			if cut.has(kr[k]):
				kcut[k] = true
		for quad in _quad_order(_draw_order(kr.size(), kcut), kc.size() - 1, kair):
			var a := kr[quad.x] * ax + kc[quad.y]
			var b := kr[quad.x] * ax + kc[quad.y + 1]
			var c := kr[quad.x + 1] * ax + kc[quad.y]
			var d := kr[quad.x + 1] * ax + kc[quad.y + 1]
			if not state.is_empty() and _dry_quad(col, state, a, b, c, d):
				continue
			# same diagonal choice as the full grid
			if absf(pos[a].y - pos[d].y) < absf(pos[b].y - pos[c].y) - 0.002:
				idx.append_array([a, c, d, a, d, b])
			else:
				idx.append_array([a, c, b, b, c, d])
		var key := maxf(maxf(err, LOD_ERROR_FLOOR * float(st)), prev_key * 1.05 + 0.001)
		lods[key] = idx
		prev_key = key
	return lods


## Rows of quads in the order they are drawn: past a cut (the foot of a fall)
## lies the pool, which must be there before the sheet is drawn over it.
static func _draw_order(rows: int, cut: Dictionary) -> PackedInt32Array:
	var out := PackedInt32Array()
	var end := rows - 1
	for r in range(rows - 2, -1, -1):
		if cut.has(r):
			out.append_array(range(r + 1, end))
			end = r
	out.append_array(range(0, end))
	return out


## Columns from the middle of the ribbon to its sides.
static func _middle_out(cols: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	for i in range(cols / 2, cols):
		out.append(i)
	for i in range(cols / 2 - 1, -1, -1):
		out.append(i)
	return out


## Quads (row, column) in the order they are drawn. A falling sheet fades out
## at its sides but writes depth there all the same, and seen from beside the
## fall its side stands in front of the rest. So the rows in the air are drawn
## from the middle out: whichever side is the near one comes last, over the
## water behind it.
static func _quad_order(row_order: PackedInt32Array, cols: int, air: PackedByteArray) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var n := 0
	while n < row_order.size():
		var run := n
		while run < row_order.size() and (air[row_order[run]] == 1 or air[row_order[run] + 1] == 1):
			run += 1
		if run == n:
			for i in cols:
				out.append(Vector2i(row_order[n], i))
			n += 1
			continue
		for i in _middle_out(cols):
			for k in range(n, run):
				out.append(Vector2i(row_order[k], i))
		n = run
	return out


## A quad of a fall without water: invisible, but it would still write depth
## and cut a hole into the pool behind it.
static func _dry_quad(col: PackedColorArray, state: PackedByteArray, a: int, b: int, c: int, d: int) -> bool:
	return state[a] != 0 and state[b] != 0 and state[c] != 0 and state[d] != 0 \
		and col[a].r < 0.02 and col[b].r < 0.02 and col[c].r < 0.02 and col[d].r < 0.02


## Bilinear sample of a per-cell byte mask (0/1) as a float.
static func _sample_bytes(data: WaterData, arr: PackedByteArray, fi: float, fj: float) -> float:
	fi = clampf(fi, 0.0, float(data.cells_across) - 1.001)
	fj = clampf(fj, 0.0, float(data.rows) - 1.001)
	var i := int(fi)
	var j := int(fj)
	var tx := fi - float(i)
	var tz := fj - float(j)
	var k := j * data.cells_across + i
	var a := float(arr[k]) * (1.0 - tx) + float(arr[k + 1]) * tx
	var b := float(arr[k + data.cells_across]) * (1.0 - tx) + float(arr[k + data.cells_across + 1]) * tx
	return a * (1.0 - tz) + b * tz


## Box-smooths a row of per-column values (radius in columns), twice: a
## tent filter that keeps the row's ends in place.
static func _smooth_across(src: PackedFloat32Array, radius: int) -> PackedFloat32Array:
	var cur := src
	var n := src.size()
	for pass_n in 2:
		var out := PackedFloat32Array()
		out.resize(n)
		for i in n:
			var sum := 0.0
			var cnt := 0.0
			for k in range(maxi(i - radius, 0), mini(i + radius, n - 1) + 1):
				sum += cur[k]
				cnt += 1.0
			out[i] = sum / cnt
		cur = out
	return cur


## Churn of the pool below a fall, for a row past the fall's foot (1 at the
## foot, fading downstream).
func _plunge_at(s: float) -> float:
	if not _falls_valid:
		_update_falls()
	for f: Array in _falls:
		var reach := _plunge_reach(f)
		if s >= f[1] and s < f[1] + reach * 4.0:
			return exp(-(s - f[1]) / reach)
	return 0.0


# ------------------------------------------------------- volume of the falls --

## Bits of fall_volume.
enum FallVolume { BREAKUP = 1, BULKING = 2, ROPES = 4, GATHER = 8, IMPACT = 16, POOL = 32 }

## Share of the widening that goes to the front of the sheet (the rest is
## behind it, against the rock).
const FRONT_SHARE := 0.6
## Turbulence at the brink: widening per root of head, for 1 m^2/s.
const BULK_TURBULENCE := 0.065

# lip s of a fall -> what _fall_flow found for it
var _fall_flows: Dictionary = {}


## The flow over a fall, per mesh column: q (m^2/s; the baked profile at the
## brink, scaled so the columns add up to the river's discharge), the lead of
## the columns, and the mean flow and wet width.
func _fall_flow(fall: Array) -> Dictionary:
	var key: float = fall[0]
	if _fall_flows.has(key):
		return _fall_flows[key]
	var ax := cells_across + 1
	var q := PackedFloat32Array()
	q.resize(ax)
	var lead := PackedFloat32Array()
	var depth := PackedFloat32Array()      # of the river at the brink
	depth.resize(ax)
	var seg := _segment_of(fall[0])
	var data: WaterData = baked_segments[seg] if seg < baked_segments.size() else null
	var half := width_at_offset(fall[0])
	var full := half + MARGIN
	if data != null and data.fall_sheet.size() == data.cells_across * data.rows \
			and data.cells_across == cells_across and data.fall_lead.size() == data.fall_sheet.size():
		var start := _segment_range(seg).x
		var j0 := clampi(int((float(fall[0]) - start) / _row_step()), 0, data.rows - 1)
		var j1 := clampi(int((float(fall[1]) - start) / _row_step()), j0, data.rows - 1)
		var mid := float((j0 + j1) / 2)
		lead.resize(ax)
		for i in ax:
			var fi := float(i) / float(ax - 1) * float(cells_across) - 0.5
			var ci := clampi(roundi(fi), 0, cells_across - 1)
			# (the most the column carries anywhere on the way down: the
			# bake slows the last rows before the pool)
			for j in range(j0, j1 + 1):
				var k := j * cells_across + ci
				q[i] = maxf(q[i], data.fall_sheet[k] * data.vel_along[k])
			lead[i] = data.sample_array(data.fall_lead, fi, mid)
			depth[i] = maxf(data.sample_array(data.depth, fi, float(j0)), 0.0)
		depth = _smooth_across(depth, 2)
		lead = _smooth_across(lead, 3)
		q = _smooth_across(q, 2)
	else:
		for i in ax:
			var d := absf(float(i) / float(ax - 1) * 2.0 - 1.0) * full
			q[i] = 1.0 - smoothstep(half - 0.6, half, d)
	# the last columns close the body: its front and back meet there
	for i in 6:
		q[i] *= smoothstep(0.0, 6.0, float(i))
		q[ax - 1 - i] *= smoothstep(0.0, 6.0, float(i))
		depth[i] *= smoothstep(0.0, 6.0, float(i))
		depth[ax - 1 - i] *= smoothstep(0.0, 6.0, float(i))
	var dx := 2.0 * full / float(ax - 1)
	var sum := 0.0
	var top := 0.0
	for v in q:
		sum += v * dx
		top = maxf(top, v)
	var wet := 0.0
	for i in ax:
		wet += dx if q[i] > top * 0.2 else 0.0
		q[i] *= maxf(discharge, 0.0) / maxf(sum, 0.0001)
	wet = maxf(wet, 0.1)
	var out := {"q": q, "lead": lead, "depth": depth, "wet": wet, "mean": maxf(discharge, 0.0) / wet, "fall": fall}
	_fall_flows[key] = out
	return out


## Thickness of a falling jet that carries q (m^2/s), after `fallen` metres:
## x = its solid water (0.715 of critical depth at the brink, then thinning
## as it speeds up), y = how far turbulence and air have widened it. The
## widening grows with both the height and the flow: the form is the one
## used for overflow nappes (gravity thickness + turbulent spread), the
## coefficient is set by eye.
func _fall_body(q: float, fallen: float) -> Vector2:
	if q <= 0.0001:
		return Vector2.ZERO
	var yc := pow(q * q / 9.81, 1.0 / 3.0)
	var vb := q / (0.715 * yc)
	var core := q / sqrt(vb * vb + 19.62 * maxf(fallen, 0.0))
	var spread := 0.0
	if fall_volume & FallVolume.BULKING:
		var head := 1.5 * yc
		spread = 4.0 * BULK_TURBULENCE * pow(q, 0.43) * sqrt(head) * (sqrt(head + maxf(fallen, 0.0)) - sqrt(head))
	return Vector2(core, spread) * fall_thickness


## Extra thickness at the top of a falling column: it leaves the rock as deep
## as the river stands there and only then thins to the jet of _fall_body().
## (Without it a heavy fall floats over the edge of its bed, hollow below.)
func _brink_fill(flow: Dictionary, i: int, fallen: float) -> float:
	var extra: float = flow["depth"][i] - _fall_body(flow["q"][i], 0.0).x
	if extra < 0.01:
		return 0.0
	# (it thins faster than the column falls: the back rises off the edge of
	# the bed and does not hang below it)
	return extra * exp(-fallen / (0.45 * extra))


## How far a fall's back has to reach beyond its own thickness to lie against
## the rock, per column and step of progress (metres). Heavy water leaves no
## pocket there: the body fills it, from the brink down to the pool. Where the
## rock is further than that much water can fill, the pocket stays open.
func _fall_fill_map(flow: Dictionary) -> PackedFloat32Array:
	if flow.has("fill"):
		return flow["fill"]
	var ax := cells_across + 1
	var fill := PackedFloat32Array()
	fill.resize(ax * (PATH_STEPS + 1))
	flow["fill"] = fill
	var space := get_world_3d().direct_space_state if is_inside_tree() and get_world_3d() != null else null
	if space == null or fall_volume == 0 or fall_fill <= 0.0:
		return fill
	var fall: Array = flow["fall"]
	var drop: float = float(fall[2]) - float(fall[3])
	var lead: PackedFloat32Array = flow["lead"]
	var dir := _fall_dir(fall)
	var side := Vector3(dir.z, 0.0, -dir.x)
	var hw := width_at_offset(fall[0]) + MARGIN
	var lip := Vector3(fall[4].x, fall[2], fall[4].y)
	var gt := global_transform
	var mean: float = flow["mean"]
	var most := maxf(fall_fill * fall_thickness * FILL_PER_FLOW * mean, 0.01)
	var deepest := 0.0
	for v: float in flow["depth"]:
		deepest = maxf(deepest, v)
	var own := PackedFloat32Array()       # metres from the column's front to its back
	own.resize(fill.size())
	var widest := PackedFloat32Array()    # void of each column, at its widest
	widest.resize(ax)
	for k in range(1, PATH_STEPS + 1):
		var ft := float(k) / float(PATH_STEPS)
		# (just above the pool at the foot, not along its surface)
		var fallen := minf(drop * ft * ft, drop - 0.05)
		var squeeze := _fall_squeeze(flow, fallen)
		var gap := PackedFloat32Array()
		gap.resize(ax)
		for i in ax:
			var l: float = lead[i] if not lead.is_empty() else 0.0
			var d := (float(i) / float(ax - 1) * 2.0 - 1.0) * hw * squeeze
			var at := lip + side * d + Vector3.DOWN * fallen + dir * (_sheet_front(flow, i, ft) - l)
			own[k * ax + i] = _fall_back(flow, i, ft)
			var back := own[k * ax + i]
			var ray := PhysicsRayQueryParameters3D.create(
				gt * at, gt * (at - dir * (back + 2.0 * most)), collision_mask)
			ray.hit_back_faces = false
			var hit := space.intersect_ray(ray)
			if not hit.is_empty():
				gap[i] = (gt * at).distance_to(hit["position"]) - back
			elif fallen > deepest + 0.3:
				gap[i] = 2.0 * most
			# (else still beside the river itself, above the rock of its bed)
		# the rock is rough: reach the furthest of the neighbours
		var deep := gap.duplicate()
		for i in ax:
			for n in range(maxi(i - 2, 0), mini(i + 2, ax - 1) + 1):
				deep[i] = maxf(deep[i], gap[n])
		deep = _smooth_across(deep, 2)
		for i in ax:
			fill[k * ax + i] = deep[i]
			if flow["q"][i] > 0.18 * mean:
				widest[i] = maxf(widest[i], deep[i])
	# A column fills its void all the way down or not at all: filled only where
	# the rock comes close, the body would be a string of blobs.
	# (the almost dry ones at its sides do as the next one with water)
	for i in range(ax / 2, ax):
		if flow["q"][i] <= 0.18 * mean:
			widest[i] = widest[i - 1]
		if flow["q"][ax - 1 - i] <= 0.18 * mean:
			widest[ax - 1 - i] = widest[ax - i]
	var hold := PackedFloat32Array()
	hold.resize(ax)
	for i in ax:
		hold[i] = 1.0 - smoothstep(most, 1.5 * most, widest[i])
	hold = _smooth_across(hold, 4)
	var whole := PackedFloat32Array()     # columns whose front may not fade
	whole.resize(ax)
	for i in range(1, ax - 1):
		if maxf(flow["q"][i - 1], flow["q"][i + 1]) > 0.005 * mean:
			whole[i] = smoothstep(0.0, 0.25, hold[i])
	flow["whole"] = whole
	# (a side that followed every ledge of the rock would be in steps)
	for i in ax:
		var down := PackedFloat32Array()
		down.resize(PATH_STEPS + 1)
		for k in range(1, PATH_STEPS + 1):
			for n in range(maxi(k - 4, 1), mini(k + 4, PATH_STEPS) + 1):
				down[k] = maxf(down[k], fill[n * ax + i])
		down = _smooth_across(down, 4)
		for k in range(1, PATH_STEPS + 1):
			fill[k * ax + i] = down[k]
	for i in ax:
		# (its side starts where there is enough water for a whole front)
		hold[i] *= smoothstep(0.1, 0.4, float(flow["q"][i]) / mean)
	for k in range(1, PATH_STEPS + 1):
		for i in ax:
			var a := k * ax + i
			fill[a] = (fill[a] + FILL_INTO_ROCK) * hold[i] if fill[a] > 0.0 else 0.0
	# beside the river the back rises straight from where it meets the rock
	for k in range(PATH_STEPS - 1, 0, -1):
		if drop * pow(float(k) / float(PATH_STEPS), 2.0) > deepest + 0.3:
			continue
		for i in ax:
			if hold[i] <= 0.0:
				continue
			var a := k * ax + i
			var below := _sheet_front(flow, i, float(k + 1) / float(PATH_STEPS)) - own[a + ax] - fill[a + ax]
			var here := _sheet_front(flow, i, float(k) / float(PATH_STEPS)) - own[a]
			fill[a] = maxf(fill[a], here - below)
	flow["fill"] = fill
	return fill


func _void_fill(flow: Dictionary, i: int, ft: float) -> float:
	if fall_volume == 0 or fall_fill <= 0.0:
		return 0.0
	var fill := _fall_fill_map(flow)
	var ax := cells_across + 1
	var fk := clampf(ft, 0.0, 1.0) * float(PATH_STEPS)
	var k := mini(int(fk), PATH_STEPS - 1)
	return lerpf(fill[k * ax + i], fill[(k + 1) * ax + i], fk - float(k))


## Thickness of a falling column measured level, front to back.
func _fall_back(flow: Dictionary, i: int, ft: float) -> float:
	var fall: Array = flow["fall"]
	var drop: float = float(fall[2]) - float(fall[3])
	var fallen := drop * ft * ft
	var body := _fall_body(flow["q"][i], fallen)
	if fall_volume != 0:
		body.x += _brink_fill(flow, i, fallen)
	var lean := _path_at(flow, i, ft).y / maxf(2.0 * ft * drop, 0.001)
	return (body.x + body.y) * sqrt(1.0 + lean * lean)


## Metres a sheet carrying q falls before it is broken right through
## (Horeni's fit for rectangular nappes).
static func _breakup_length(q: float) -> float:
	return 6.0 * pow(maxf(q, 0.001), 0.32)


## Width of a column after `fallen` metres, as a fraction of its width at the
## brink: deep narrow water draws together, a wide shallow curtain does not.
func _fall_squeeze(flow: Dictionary, fallen: float) -> float:
	if not (fall_volume & FallVolume.GATHER):
		return 1.0
	var wet: float = flow["wet"]
	var aspect := pow(pow(float(flow["mean"]), 2.0) / 9.81, 1.0 / 3.0) / wet
	return 1.0 - clampf(aspect * 0.9, 0.0, 0.38) * (1.0 - exp(-fallen / (1.0 + wet)))


## Samples of a column's way down, and how far around the arc rock counts as
## something it runs over (a boulder further out stands in the pool).
const PATH_STEPS := 96
# Void behind a fall that its water still fills, in metres per m^2/s of flow,
# and how far the fill goes into the rock (m).
const FILL_PER_FLOW := 1.0
const FILL_INTO_ROCK := 0.15
const PATH_ROCK_REACH := 0.8
## The pool takes its flow from the bake this far past the foot.
const POOL_START := 0.5

## Whether a fall is too low for a volume and keeps its thin sheet.
func _plain_fall(fall: Array) -> bool:
	return not _pool_behind() and float(fall[2]) - float(fall[3]) < fall_volume_min_drop


## Whether the pool is a surface of its own that runs on behind the falls.
func _pool_behind() -> bool:
	return bool(fall_volume & FallVolume.POOL) or fall_reach < 0.999


## Where the columns of a fall come down, per column and step of its progress
## (fallen = drop x progress^2): metres from the column's brink. With
## fall_reach 1 the arc of the curve; less, and the arc closes in on the
## cliff, rolls over the lip and runs out over whatever rock is in its way.
func _fall_path(flow: Dictionary) -> PackedFloat32Array:
	if flow.has("path"):
		return flow["path"]
	var ax := cells_across + 1
	var fall: Array = flow["fall"]
	var drop: float = float(fall[2]) - float(fall[3])
	var lead: PackedFloat32Array = flow["lead"]
	var roll := clampf(0.2 + 0.9 * _fall_body(flow["mean"], 0.0).x, 0.2, 1.2)
	var path := PackedFloat32Array()
	path.resize(ax * (PATH_STEPS + 1))
	for i in ax:
		var run := maxf(float(fall[5]) + (lead[i] if not lead.is_empty() else 0.0), 0.1 * float(fall[5]))
		for k in PATH_STEPS + 1:
			var ft := float(k) / float(PATH_STEPS)
			var f := minf(drop * ft * ft / roll, 1.0)
			var cling := roll * sqrt(1.0 - (1.0 - f) * (1.0 - f))
			path[k * ax + i] = Vector2(fall_reach * run * ft, (1.0 - fall_reach) * cling).length()
	if fall_reach < 0.999 and is_inside_tree() and get_world_3d() != null:
		_path_over_rock(flow, path)
	flow["path"] = path
	return path


func _path_over_rock(flow: Dictionary, path: PackedFloat32Array) -> void:
	var space := get_world_3d().direct_space_state
	if space == null:
		return
	var ax := cells_across + 1
	var fall: Array = flow["fall"]
	var drop: float = float(fall[2]) - float(fall[3])
	var lead: PackedFloat32Array = flow["lead"]
	var fr := frame_at(fall[0])
	var dir := _fall_dir(fall)
	var side := Vector3(dir.z, 0.0, -dir.x)
	var hw: float = float(fr["half_width"]) + MARGIN
	var lip := Vector3(fall[4].x, fall[2], fall[4].y)
	var gt := global_transform
	# However much rock is in its way, water does not get further out than the
	# arc it would fly free: beyond that the rock (the bank beside the fall)
	# covers the water. Pushed out over it, it would stand off as a flap.
	var most := path.duplicate()
	for i in ax:
		var run := maxf(float(fall[5]) + (lead[i] if not lead.is_empty() else 0.0), 0.1 * float(fall[5]))
		for k in PATH_STEPS + 1:
			most[k * ax + i] = maxf(most[k * ax + i], run * float(k) / float(PATH_STEPS))
	var out := PackedFloat32Array()     # the rock's own outline, where it counts
	out.resize(ax)
	out.fill(-INF)
	for k in range(1, PATH_STEPS + 1):
		var ft := float(k) / float(PATH_STEPS)
		var fallen := drop * ft * ft
		var squeeze := _fall_squeeze(flow, fallen)
		var need := PackedFloat32Array()
		need.resize(ax)
		for i in ax:
			var x := path[k * ax + i]
			var l: float = lead[i] if not lead.is_empty() else 0.0
			var d := (float(i) / float(ax - 1) * 2.0 - 1.0) * hw * squeeze
			var at := lip + side * d + Vector3.DOWN * fallen
			var from := maxf(x, out[i]) + PATH_ROCK_REACH
			var ray := PhysicsRayQueryParameters3D.create(
				gt * (at + dir * (from - l)), gt * (at - dir * (l + 0.5)), collision_mask)
			ray.hit_back_faces = false
			var hit := space.intersect_ray(ray)
			if not hit.is_empty() and fallen > 0.02:
				var rock := from - (gt * (at + dir * (from - l))).distance_to(hit["position"])
				var body := _fall_body(flow["q"][i], fallen)
				out[i] = maxf(out[i], rock + 0.1 + 0.25 * (body.x + body.y))
			need[i] = maxf(x, out[i])
		# (the widest of the neighbours: the tip of a bump must not show
		# through the water between two columns)
		for i in ax:
			for n in range(maxi(i - 3, 0), mini(i + 3, ax - 1) + 1):
				path[k * ax + i] = maxf(path[k * ax + i], need[n])
	# Water starts to swing out above a ledge instead of turning on it: going
	# back up, the sheet may only close in on the rock so fast (faster near the
	# lip, where it still comes off level).
	var last := maxf(float(fall[5]) - 0.1, 0.1)
	for pass_n in 2:
		for k in range(PATH_STEPS - 1, 0, -1):
			var f0 := drop * pow(float(k) / float(PATH_STEPS), 2.0)
			var f1 := drop * pow(float(k + 1) / float(PATH_STEPS), 2.0)
			var lean := (0.6 + 1.4 * exp(-f0 / 0.6)) * (f1 - f0)
			for i in ax:
				path[k * ax + i] = minf(maxf(path[k * ax + i], minf(path[(k + 1) * ax + i], last) - lean), most[k * ax + i])
		for k in range(1, PATH_STEPS + 1):
			var row := _smooth_across(path.slice(k * ax, k * ax + ax), 4)
			for i in ax:
				path[k * ax + i] = minf(row[i], maxf(last, path[(k - 1) * ax + i]))
	for pass_n in 4:
		for i in ax:
			var prev := path[i]
			for k in range(1, PATH_STEPS):
				var cur := path[k * ax + i]
				path[k * ax + i] = 0.25 * prev + 0.5 * cur + 0.25 * path[(k + 1) * ax + i]
				prev = cur


## A column's distance from its brink (x) and how fast it grows (y), both at
## progress ft.
func _path_at(flow: Dictionary, i: int, ft: float) -> Vector2:
	var path := _fall_path(flow)
	var ax := cells_across + 1
	var fk := clampf(ft, 0.0, 1.0) * float(PATH_STEPS)
	var k := mini(int(fk), PATH_STEPS - 1)
	var a := path[k * ax + i]
	var b := path[(k + 1) * ax + i]
	# (slopes blended between steps, or the light shows them as bands)
	var k0 := maxi(k - 1, 0)
	var k1 := mini(k + 2, PATH_STEPS)
	var s0 := (b - path[k0 * ax + i]) / float(k + 1 - k0)
	var s1 := (path[k1 * ax + i] - a) / float(k1 - k)
	return Vector2(lerpf(a, b, fk - float(k)), lerpf(s0, s1, fk - float(k)) * float(PATH_STEPS))


## Downstream direction of a fall, lip to foot.
func _fall_dir(fall: Array) -> Vector3:
	var foot := curve.sample_baked(fall[1], true)
	var dir := Vector3(foot.x - fall[4].x, 0.0, foot.z - fall[4].y)
	return dir.normalized() if dir.length() > 0.01 else frame_at(fall[0])["dir"]


## Per fall, at the level of its pool: [point under the lip, foot of the
## curve] (local), the two ends of fall_reach.
func fall_spans() -> Array:
	if not _falls_valid:
		_update_falls()
	var out := []
	for f: Array in _falls:
		var under := Vector3(f[4].x, f[3], f[4].y)
		out.append([under, under + _fall_dir(f) * float(f[5])])
	return out


## Metres from the lip (along the fall's direction) at which the middle of a
## fall lands, as drawn.
func fall_landing(fi: int) -> float:
	if not _falls_valid:
		_update_falls()
	var flow := _fall_flow(_falls[fi])
	var mid := cells_across / 2
	var lead: PackedFloat32Array = flow["lead"]
	return _path_at(flow, mid, 1.0).x - (lead[mid] if not lead.is_empty() else 0.0)


## Churn of the pool at x metres from the lip and d across: 1 where the water
## lands, dying away downstream, faster behind the fall and beside it.
func _pool_churn(fall: Array, x: float, d: float) -> float:
	var flow := _fall_flow(fall)
	var ax := cells_across + 1
	var drop: float = float(fall[2]) - float(fall[3])
	var half: float = (width_at_offset(fall[0]) + MARGIN) * _fall_squeeze(flow, drop)
	var i := clampi(roundi((d / half * 0.5 + 0.5) * float(ax - 1)), 0, ax - 1)
	var lead: PackedFloat32Array = flow["lead"]
	var front := _path_at(flow, i, 1.0).x - (lead[i] if not lead.is_empty() else 0.0)
	var body := _fall_body(flow["q"][i], drop) if fall_volume != 0 else Vector2.ZERO
	front += body.y * FRONT_SHARE
	var reach := _plunge_reach(fall)
	var dx := (x - front) / reach if x > front else maxf(front - body.x - body.y - x, 0.0) / (reach * 0.45)
	var dz := maxf(absf(d) - half + MARGIN, 0.0) / (reach * 0.45)
	return exp(-Vector2(dx, dz).length())


## Texture row the pool is drawn with, k metres upstream of the foot: the
## bake has falling water there, so it mirrors the first metre of the pool.
func _pool_v(fall: Array, seg_range: Vector2, k := 0.0) -> float:
	var s := minf(float(fall[1]) + POOL_START + minf(k, 1.0), seg_range.y)
	return (s - seg_range.x) / maxf(seg_range.y - seg_range.x, 0.001)


## The pool from the first row past the foot (`edge`, local) back under the
## fall to the rock behind it: rows of points, the furthest back first.
func _pool_pocket(fall: Array, edge: PackedVector3Array, space: PhysicsDirectSpaceState3D,
		gt: Transform3D) -> PackedVector3Array:
	var ax := edge.size()
	var dir := _fall_dir(fall)
	var run: float = fall[5]
	var back := PackedFloat32Array()
	back.resize(ax)
	var landing := fall_landing(_falls.find(fall))
	for i in ax:
		# no rock found: as far as the lip above, and a little
		back[i] = run + 0.5
		if space == null:
			continue
		# (from the landing line: a boulder further out stands in the pool)
		var start := maxf(run - landing - 0.1, 0.0)
		var from := edge[i] - dir * start + Vector3.DOWN * 0.05
		var ray := PhysicsRayQueryParameters3D.create(gt * from, gt * (edge[i] - dir * (run + 3.0) + Vector3.DOWN * 0.05), collision_mask)
		ray.hit_back_faces = false
		var hit := space.intersect_ray(ray)
		if not hit.is_empty():
			back[i] = start + (gt * from).distance_to(hit["position"]) + 0.3
	var deep := back.duplicate()
	for i in ax:
		for n in range(maxi(i - 2, 0), mini(i + 2, ax - 1) + 1):
			deep[i] = maxf(deep[i], back[n])
	var longest := 0.0
	for v in deep:
		longest = maxf(longest, v)
	var n_rows := clampi(ceili(longest / 0.2), 2, 100)
	var out := PackedVector3Array()
	for n in n_rows + 1:
		for i in ax:
			out.append(edge[i] - dir * (deep[i] * (1.0 - float(n) / float(n_rows))))
	return out


## Metres each drop of a fall (world positions, as baked) is below its brink.
func _fall_point_drops(pts: PackedVector3Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(pts.size())
	var inv := global_transform.affine_inverse()
	for n in pts.size():
		var at := inv * pts[n]
		for f: Array in _falls:
			var x := Vector3(at.x - f[4].x, 0.0, at.z - f[4].y).dot(_fall_dir(f))
			if x < -3.0 or x > float(f[5]) + 0.5 or at.y > float(f[2]) + 0.3 or at.y < float(f[3]) - 0.3:
				continue
			out[n] = maxf(float(f[2]) - at.y, 0.0)
			break
	return out


## Drops born on the baked arc, moved onto the fall as drawn.
func _move_fall_points(pts: PackedVector3Array) -> PackedVector3Array:
	if fall_reach > 0.999:
		return pts
	var out := pts.duplicate()
	var inv := global_transform.affine_inverse()
	for n in pts.size():
		var at := inv * pts[n]
		for f: Array in _falls:
			var dir := _fall_dir(f)
			var rel := Vector3(at.x - f[4].x, 0.0, at.z - f[4].y)
			var x := rel.dot(dir)
			if x < -3.0 or x > float(f[5]) + 0.5 or at.y > float(f[2]) + 0.3 or at.y < float(f[3]) - 0.3:
				continue
			var hw := width_at_offset(f[0]) + MARGIN
			var d := rel.dot(Vector3(dir.z, 0.0, -dir.x))
			if absf(d) > hw + 1.0:
				continue
			var flow := _fall_flow(f)
			var i := clampi(roundi((d / hw * 0.5 + 0.5) * float(cells_across)), 0, cells_across)
			var lead: PackedFloat32Array = flow["lead"]
			var ft := sqrt(clampf((float(f[2]) - at.y) / (float(f[2]) - float(f[3])), 0.0, 1.0))
			var to := _path_at(flow, i, ft).x - (lead[i] if not lead.is_empty() else 0.0)
			out[n] = global_transform * (at + dir * (to - x))
			break
	return out


## Strength of the impact, 1 for half a cubic metre per second and metre
## falling 4 m (same formula in water_surface_body.gdshaderinc).
func _impact_scale(fall: Array) -> float:
	if not (fall_volume & FallVolume.IMPACT) or _plain_fall(fall):
		return 1.0
	var drop: float = float(fall[2]) - float(fall[3])
	return clampf(pow(float(_fall_flow(fall)["mean"]) * drop / 2.0, 0.35), 0.4, 3.0)


func _plunge_reach(fall: Array) -> float:
	return PLUNGE_REACH * _impact_scale(fall)


## The fall whose foot lies just upstream of a pool row.
func _fall_above(s: float) -> Array:
	# (the nearest one: in a cascade the foot of the fall before it is
	# upstream of the row as well)
	var out := []
	for f: Array in _falls:
		if s >= f[1] and s < f[1] + 12.0 and (out.is_empty() or float(f[1]) > float(out[1])):
			out = f
	return out


## The waterfall section a row belongs to: on its arc, or within the few
## metres above the lip where a column may already have left the ground.
func _fall_near(s: float) -> Array:
	if not _falls_valid:
		_update_falls()
	for f: Array in _falls:
		if s > f[0] - 3.0 and s < f[1]:
			return f
	return []


## Speed of the water as it reaches a waterfall's brink: from the bake when
## there is one, otherwise a typical stream speed.
func _brink_speed() -> float:
	if not baked_segments.is_empty() and baked_segments[0] != null and baked_segments[0].row_mean_speed.size() > 0:
		var data := baked_segments[0]
		for j in range(1, data.rows):
			if data.row_slope[j] > waterfall_threshold:
				return clampf(data.row_mean_speed[j - 1], 0.8, 4.0)
	return 1.6


# ------------------------------------------------------- bodies in the falls --

const FALL_LINE_STEP := 0.05
const FALL_BLOCKER_GROUP := &"flowing_water_fall_blockers"
## Bodies further than this from the camera do not part the falls.
const FALL_HIT_DISTANCE := 40.0

var _fall_hits: WaterFallHits
var _fall_splash: GPUParticles3D
var _fall_hit_range := Vector2(-1.0, -1.0)
var _fall_hit_was_on := true


func _fall_line(fi: int) -> Array:
	if not _falls_valid:
		_update_falls()
	while _fall_lines.size() < _falls.size():
		var f: Array = _falls[_fall_lines.size()]
		var line := []
		var s: float = f[0]
		while s <= float(f[1]):
			var fr := frame_at(s)
			var at: Vector3 = fr["pos"]
			var half: float = fr["half_width"]
			if _pool_behind():
				var flow := _fall_flow(f)
				var mid := cells_across / 2
				var lead: PackedFloat32Array = flow["lead"]
				at += (fr["dir"] as Vector3) * (_path_at(flow, mid, fr["fall_t"]).x
					- (lead[mid] if not lead.is_empty() else 0.0) - float(fr["fall_t"]) * float(f[5]))
				half = width_at_offset(f[0])
			line.append([at, fr["dir"], fr["side"], half + MARGIN])
			s += FALL_LINE_STEP
		_fall_lines.append(line)
	return _fall_lines[fi]


## Where a body standing in a fall meets the sheet: the topmost point of
## the sheet's centre line inside the body. Returns [] when it is not in
## the water, else [t_flight, u, half_width_u, contact (local)].
func _fall_contact(fi: int, bottom: Vector3, top_y: float, radius: float) -> Array:
	var f: Array = _falls[fi]
	for e: Array in _fall_line(fi):
		var c: Vector3 = e[0]
		if c.y > top_y + 0.05:
			continue
		if c.y < bottom.y - 0.05:
			break
		var rel := bottom - c
		var dir: Vector3 = e[1]
		var side: Vector3 = e[2]
		var hw: float = e[3]
		# (the sheet has a thickness and wobbles: a little slack)
		if absf(rel.x * dir.x + rel.z * dir.z) > radius + 0.15:
			continue
		var d := rel.x * side.x + rel.z * side.z
		if absf(d) > hw:
			continue
		var t := sqrt(2.0 * maxf(float(f[2]) - c.y, 0.0) / 9.81)
		return [t, (d + hw) / (2.0 * hw), radius / (2.0 * hw), c + side * d]
	return []


func _update_fall_hits(delta: float) -> void:
	if not _falls_valid:
		_update_falls()
	if _falls.is_empty():
		return
	var cam := get_viewport().get_camera_3d() if get_viewport() != null else null
	if cam == null:
		return
	if _fall_hits == null:
		_fall_hits = WaterFallHits.new()
	elif not _fall_hits.active and not _fall_hit_was_on \
			and get_tree().get_first_node_in_group(FALL_BLOCKER_GROUP) == null:
		return
	var inv := global_transform.affine_inverse()
	var cam_l := inv * cam.global_position
	# one grid per river: it follows the fall nearest the camera
	var best := -1
	var best_d := FALL_HIT_DISTANCE
	for fi in _falls.size():
		var f: Array = _falls[fi]
		var lip := Vector3(f[4].x, f[2], f[4].y)
		var dd := cam_l.distance_to(lip)
		if dd < best_d:
			best_d = dd
			best = fi
	var contact := Vector3.INF
	var contact_dir := Vector3.FORWARD
	if best < 0:
		_fall_hits.step(delta)
	else:
		var f: Array = _falls[best]
		# (water that has reached the pool leaves the record)
		_fall_hits.step(delta, sqrt(2.0 * maxf(float(f[2]) - float(f[3]), 0.0) / 9.81))
		for node in get_tree().get_nodes_in_group(FALL_BLOCKER_GROUP):
			if not node.has_method("fall_blocker_shapes"):
				continue
			for shape: Array in node.fall_blocker_shapes():
				# [bottom (world), top_y (world), radius]
				var b: Vector3 = inv * (shape[0] as Vector3)
				var top_y: float = (inv * Vector3(shape[0].x, shape[1], shape[0].z)).y
				var hit := _fall_contact(best, b, top_y, float(shape[2]))
				if hit.is_empty():
					continue
				# the water a body catches runs off its sides: the faster it
				# was falling, the harder it is thrown outward (m/s, then in
				# ribbon widths: hit[2] is the radius in those). The body's
				# top is round: its sides meet the water a radius lower.
				var v_fall := maxf(9.81 * float(hit[0]), 1.5)
				var out := clampf(0.08 * v_fall, 0.15, 0.6)
				var rad := maxf(float(shape[2]), 0.01)
				_fall_hits.mark(hit[0], hit[1] - hit[2], hit[1] + hit[2], 1.0,
					out * float(hit[2]) / rad, rad / v_fall)
				if contact == Vector3.INF or (hit[3] as Vector3).y > contact.y:
					contact = hit[3]
					contact_dir = _fall_line(best)[0][1]
		_fall_hit_range = Vector2(float(f[0]) - 1.0, float(f[1]) + 0.5)
	_fall_hits.upload()
	# the shader only needs the clock while there is a gap to draw
	var on := _fall_hits.active
	if not on and not _fall_hit_was_on:
		_update_fall_splash(contact, contact_dir)
		return
	_fall_hit_was_on = on
	for m in _all_materials():
		# (a quality or style change rebuilds the materials: bind anew)
		if m.get_shader_parameter("fall_hit_tex") != _fall_hits.texture:
			m.set_shader_parameter("fall_hit_tex", _fall_hits.texture)
			m.set_shader_parameter("fall_hit_rows", float(WaterFallHits.ROWS))
			m.set_shader_parameter("fall_hit_dt", WaterFallHits.ROW_DT)
		m.set_shader_parameter("fall_hit_s", _fall_hit_range)
		m.set_shader_parameter("fall_hit_head", _fall_hits.head)
		m.set_shader_parameter("fall_hit_on", 1.0 if on else 0.0)
	_update_fall_splash(contact, contact_dir)


## Water hitting a body in a fall bursts off it in a spray of drops.
func _update_fall_splash(contact: Vector3, dir: Vector3) -> void:
	if contact == Vector3.INF:
		if _fall_splash != null:
			_fall_splash.emitting = false
		return
	if _fall_splash == null:
		_fall_splash = _make_fall_splash()
		add_child(_fall_splash, false, Node.INTERNAL_MODE_BACK)
	_fall_splash.position = contact
	var pm := _fall_splash.process_material as ParticleProcessMaterial
	# thrown out of the sheet, forward and to the sides, then falling
	pm.direction = (global_transform.basis * (dir + Vector3.UP * 0.6)).normalized()
	_fall_splash.emitting = true


func _make_fall_splash() -> GPUParticles3D:
	var em := GPUParticles3D.new()
	em.amount = 160
	em.lifetime = 0.9
	em.local_coords = false
	em.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 0.15
	pm.direction = Vector3(0, 0.5, 1)
	pm.spread = 75.0
	pm.initial_velocity_min = 1.2
	pm.initial_velocity_max = 3.4
	pm.gravity = Vector3(0, -9.8, 0)
	pm.damping_min = 0.4
	pm.damping_max = 1.2
	pm.scale_min = 0.025
	pm.scale_max = 0.09
	var fade := Gradient.new()
	fade.set_color(0, Color(1, 1, 1, 0.85))
	fade.set_color(1, Color(1, 1, 1, 0.0))
	var ramp := GradientTexture1D.new()
	ramp.gradient = fade
	pm.color_ramp = ramp
	em.process_material = pm
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	var m := StandardMaterial3D.new()
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.billboard_keep_scale = true
	m.vertex_color_use_as_albedo = true
	m.albedo_color = Color(0.92, 0.94, 0.95)
	m.albedo_texture = WaterSprayFactory._soft_circle()
	m.disable_receive_shadows = true
	quad.material = m
	em.draw_pass_1 = quad
	em.custom_aabb = AABB(Vector3(-4, -6, -4), Vector3(8, 10, 8))
	return em


## Every material this river draws with (segment clones included).
func _all_materials() -> Array[ShaderMaterial]:
	var out: Array[ShaderMaterial] = []
	for m in _materials():
		if m != null:
			out.append(m)
	for pair: Array in _seg_mats.values():
		for m in pair:
			out.append(m)
	return out


# ------------------------------------------------------------------- segments --

func _row_step() -> float:
	return maxf(bake_row_step, 0.1)


func segment_count() -> int:
	if curve == null:
		return 0
	return maxi(1, int(ceil(curve.get_baked_length() / SEGMENT_LENGTH)))


func _segment_of(s: float) -> int:
	return clampi(int(s / SEGMENT_LENGTH), 0, segment_count() - 1)


## Returns (start_s, end_s) of a segment, with one ROW_STEP of overlap into
## the previous segment so there is no seam.
func _segment_range(seg: int) -> Vector2:
	var start := float(seg) * SEGMENT_LENGTH
	if seg > 0:
		start -= _row_step()
	var end := minf(float(seg + 1) * SEGMENT_LENGTH, curve.get_baked_length())
	return Vector2(start, end)


# ----------------------------------------------------------------------- bake --

## Main-thread part: builds geometry rows and raycast depths for one segment.
func prepare_bake_data(seg: int) -> WaterData:
	var data := WaterData.new()
	var rng := _segment_range(seg)
	var n_rows := maxi(int(ceil((rng.y - rng.x) / _row_step())) + 1, 2)
	data.cells_across = cells_across
	data.rows = n_rows
	data.cell_length = _row_step()
	data.is_pond_grid = false
	data.row_cell_width.resize(n_rows)
	data.row_slope.resize(n_rows)
	data.row_height.resize(n_rows)
	data.row_center.resize(n_rows)
	data.row_dir.resize(n_rows)
	data.row_half_width.resize(n_rows)
	data.row_fall_t.resize(n_rows)
	data.depth.resize(cells_across * n_rows)
	data.row_mean_speed.resize(n_rows)

	var space := get_world_3d().direct_space_state
	var gt := global_transform
	data.row_fill = _find_banks(rng, n_rows, space)
	for j in n_rows:
		var s := clampf(rng.x + float(j) * _row_step(), 0.0, curve.get_baked_length())
		var f := frame_at(s)
		var c_world: Vector3 = gt * f["pos"]
		var dir_world: Vector3 = (gt.basis * f["dir"]).normalized()
		dir_world.y = 0.0
		dir_world = dir_world.normalized() if dir_world.length() > 0.001 else Vector3(0, 0, 1)
		var side_world := Vector3(dir_world.z, 0.0, -dir_world.x)
		var hw := _drawn_width(s) + MARGIN + (data.row_fill[j] if not data.row_fill.is_empty() else 0.0)
		data.row_center[j] = c_world
		data.row_dir[j] = dir_world
		data.row_half_width[j] = hw
		data.row_height[j] = c_world.y
		data.row_slope[j] = maxf(f["slope"], 0.0)
		data.row_fall_t[j] = f["fall_t"]
		data.row_cell_width[j] = 2.0 * hw / float(cells_across)
		var cw := data.row_cell_width[j]
		for i in cells_across:
			var d := -hw + (float(i) + 0.5) * cw
			var cell_pos := c_world + side_world * d
			cell_pos.y = c_world.y
			var dep := max_bake_depth
			var any_hit := false
			if space != null:
				# The shallowest of five rays over the cell's footprint: a
				# rock's cap that lies between two cell centres (rows are a
				# quarter metre apart) must still count, or the flow is solved
				# straight through a rock that visibly stands in the water.
				for o: Vector2 in [Vector2.ZERO, Vector2(0.35, 0.0), Vector2(-0.35, 0.0),
						Vector2(0.0, 0.4), Vector2(0.0, -0.4)]:
					var at := cell_pos + side_world * (o.x * cw) + dir_world * (o.y * _row_step())
					var ray := PhysicsRayQueryParameters3D.create(
						at + Vector3.UP * 1.5, at + Vector3.DOWN * max_bake_depth, collision_mask)
					var hit := space.intersect_ray(ray)
					if not hit.is_empty():
						any_hit = true
						dep = minf(dep, c_world.y - hit["position"].y)
				if not any_hit:
					dep = 4.0
			else:
				dep = 0.0
			data.depth[j * cells_across + i] = dep
	return data


## How far past the drawn width the water must reach to meet its banks, per
## bake row. 0 where it already does, and where there is no bank.
func _find_banks(rng: Vector2, n_rows: int, space: PhysicsDirectSpaceState3D) -> PackedFloat32Array:
	var fill := PackedFloat32Array()
	if not fill_to_banks or space == null:
		return fill
	fill.resize(n_rows)
	if not _falls_valid:
		_update_falls()
	var length := curve.get_baked_length()
	var gt := global_transform
	var reach := PackedInt32Array()      # which stretch between falls a row is in, -1 = on a fall
	reach.resize(n_rows)
	for j in n_rows:
		var s := clampf(rng.x + float(j) * _row_step(), 0.0, length)
		for n in _falls.size():
			if s >= float(_falls[n][1]) - 0.001:
				reach[j] = n + 1
			elif s > float(_falls[n][0]) - 1.0:
				reach[j] = -1
		# (over a junction the pond is what fills the bed)
		if reach[j] < 0 or (_junction_b != null and length - s < JUNCTION_REACH) \
				or (_junction_a != null and s < JUNCTION_REACH):
			continue
		var f := frame_at(s)
		var hw := _drawn_width(s) + MARGIN
		for sign_v: float in [-1.0, 1.0]:
			var out := (f["side"] as Vector3) * sign_v
			var edge: Vector3 = f["pos"] + out * hw
			var ground := space.intersect_ray(PhysicsRayQueryParameters3D.create(
				gt * (edge + Vector3.UP * 1.5), gt * (edge + Vector3.DOWN * max_bake_depth), collision_mask))
			if not ground.is_empty() and (ground["position"] as Vector3).y > (gt * edge).y - 0.04:
				continue
			var from := gt * (edge + Vector3.DOWN * 0.03)
			var bank := space.intersect_ray(PhysicsRayQueryParameters3D.create(
				from, gt * (edge + out * FILL_REACH + Vector3.DOWN * 0.03), collision_mask))
			if bank.is_empty():
				fill[j] = 0.0
				break
			fill[j] = maxf(fill[j], from.distance_to(bank["position"]) + 0.3)
	# an even shoreline: the widest of the rows around, then smoothed, but not
	# across a fall (above and below it are different water)
	for pass_n in 3:
		var src := fill.duplicate()
		for j in n_rows:
			if reach[j] < 0:
				continue
			var sum := 0.0
			var cnt := 0.0
			var top := 0.0
			for k in range(maxi(j - 3, 0), mini(j + 3, n_rows - 1) + 1):
				if reach[k] == reach[j]:
					sum += src[k]
					cnt += 1.0
					top = maxf(top, src[k])
			fill[j] = top if pass_n == 0 else sum / cnt
	# a fall is as wide as the water that comes to its lip
	for j in range(1, n_rows):
		if reach[j] < 0:
			fill[j] = fill[j - 1]
	if not _pool_behind():
		# there the sheet runs on into the pool: it widens over a few metres
		for fl: Array in _falls:
			for j in range(1, n_rows):
				var past := rng.x + float(j) * _row_step() - float(fl[1])
				if past >= -0.001 and past < 2.5:
					fill[j] = minf(fill[j], lerpf(fill[j - 1], fill[j], 0.15 + past / 3.0))
	return fill


## Main-thread phase: raycast grids for every segment plus the inlet profile
## from an upstream junction. Returns [datas, first_inlet].
func prepare_all_bakes() -> Array:
	WaterBaker.warm_shader_cache()
	var datas: Array[WaterData] = []
	for seg in segment_count():
		datas.append(prepare_bake_data(seg))
	var first_inlet: Array = []
	if _junction_a != null and _junction_a.has_method("river_inlet_profile"):
		first_inlet = _junction_a.river_inlet_profile(self)
	return [datas, first_inlet]


## Pure math over the prepared grids; safe to run on a worker thread.
## Segments chain: each starts from the previous one's last row.
func solve_prepared(datas: Array, first_inlet: Array, progress: Callable = Callable()) -> void:
	var inlet_flux := PackedFloat32Array()
	var inlet_foam := PackedFloat32Array()
	var inlet_aer := PackedFloat32Array()
	if first_inlet.size() == 3:
		inlet_flux = first_inlet[0]
		inlet_foam = first_inlet[1]
		inlet_aer = first_inlet[2]
	for seg in datas.size():
		var data: WaterData = datas[seg]
		var params := WaterBaker.BakeParams.new()
		params.discharge = discharge
		params.waterfall_threshold = waterfall_threshold
		params.eddies = eddies
		params.inlet_flux = inlet_flux
		params.inlet_foam = inlet_foam
		params.inlet_aeration = inlet_aer
		var seg_progress := Callable()
		if progress.is_valid():
			var base := float(seg) / float(datas.size())
			var span := 1.0 / float(datas.size())
			seg_progress = func(f: float, phase: String) -> void:
				progress.call(base + f * span, phase)
		WaterBaker.bake(data, params, seg_progress)
		inlet_flux = _row_fluxes(data, data.rows - 1)
		inlet_foam = _row_array(data.foam, data, data.rows - 1)
		inlet_aer = _row_array(data.aeration, data, data.rows - 1)


## Main-thread phase: textures, assignment, freshness hash, spray.
func finalize_bake(datas: Array) -> void:
	baked_segments.clear()
	for data: WaterData in datas:
		data.build_textures()
		baked_segments.append(data)
	bake_out_of_date = false
	# (the chunks kept on disk were shaped by the old bake)
	mesh_cache = null
	rebuild_mesh()
	_remember_scene_hash()
	_bind_baked_textures()
	_apply_style()
	update_configuration_warnings()
	_invalidate_map()
	if not Engine.is_editor_hint():
		_build_spray()
	baked.emit()


## Convenience: the whole bake on the calling thread (runtime / CLI use).
func bake_segments_blocking(progress: Callable = Callable()) -> void:
	var prep := prepare_all_bakes()
	solve_prepared(prep[0], prep[1], progress)
	finalize_bake(prep[0])


static func _row_fluxes(data: WaterData, j: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(data.cells_across)
	for i in data.cells_across:
		var k := j * data.cells_across + i
		out[i] = data.vel_along[k] * data.depth[k] * data.row_cell_width[j]
	return out


static func _row_array(arr: PackedFloat32Array, data: WaterData, j: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(data.cells_across)
	for i in data.cells_across:
		out[i] = arr[j * data.cells_across + i]
	return out


## Saves the baked segments as .res files. With no argument they go next
## to the edited scene ("<scene>_<node>_water_N.res"); pass a base path
## (without extension) to choose the location.
func save_baked_data(base_path: String = "") -> void:
	if base_path == "":
		var scene := get_tree().edited_scene_root if Engine.is_editor_hint() else null
		base_path = "res://" + String(name)
		if scene != null and scene.scene_file_path != "":
			base_path = scene.scene_file_path.get_base_dir() + "/" \
				+ scene.scene_file_path.get_file().get_basename() + "_" + String(name)
	for seg in baked_segments.size():
		var data := baked_segments[seg]
		if data == null:
			continue
		var path := base_path + "_water_%d.res" % seg
		data.take_over_path(path)
		ResourceSaver.save(data, path, ResourceSaver.FLAG_COMPRESS)
	refresh_mesh_cache(true)


# ---------------------------------------------------------------- freshness --

func _scene_root() -> Node:
	if owner != null:
		return owner
	if Engine.is_editor_hint():
		return get_tree().edited_scene_root
	return get_tree().current_scene


func _collider_hash() -> int:
	if curve == null or curve.get_baked_length() < 1.0:
		return 0
	return WaterBaker.collider_hash(_scene_root(), get_water_aabb().grow(1.0),
		collision_mask, global_transform)


func _remember_scene_hash() -> void:
	for data in baked_segments:
		if data != null:
			data.scene_hash = _collider_hash()


func _check_bake_freshness() -> void:
	if baked_segments.is_empty() or baked_segments[0] == null:
		return
	var fresh := _collider_hash() == baked_segments[0].scene_hash
	if bake_out_of_date == fresh:
		bake_out_of_date = not fresh
		update_configuration_warnings()


# ------------------------------------------------------------------ materials --

func _make_materials() -> void:
	_material = ShaderMaterial.new()
	_far_material = ShaderMaterial.new()
	_refresh_shaders()


func _refresh_shaders() -> void:
	var mgr := _manager()
	var variant := WaterStyle.or_default(style).shader_variant
	if mgr != null:
		_material.shader = mgr.shader_for(variant, false)
		_far_material.shader = mgr.shader_for(variant, true)
	else:
		_material.shader = load(WaterRiver._shader_fallback(variant))
		_far_material.shader = load("res://addons/flowing_water/render/water_far.gdshader")
	_lod_dirty = true
	_bind_baked_textures()


static func _shader_fallback(variant: int) -> String:
	if variant == WaterStyle.Variant.FLOW_TEXTURES:
		return "res://addons/flowing_water/render/water_flowtex_full.gdshader"
	if variant == WaterStyle.Variant.NEXTGEN:
		return "res://addons/flowing_water/render/water_nextgen_full.gdshader"
	return "res://addons/flowing_water/render/water_stylized.gdshader" \
		if variant == WaterStyle.Variant.STYLIZED \
		else "res://addons/flowing_water/render/water_full.gdshader"


func _materials() -> Array[ShaderMaterial]:
	return [_material, _far_material]


func _apply_style() -> void:
	if _material == null:
		return
	_refresh_shaders()
	for m in _materials():
		var look := WaterStyle.or_default(style)
		look.apply_to_material(m)
		look.apply_to_material(m, "style_b_")
		var mgr := _manager()
		if mgr != null:
			m.set_shader_parameter("vertex_wave_max_dist", mgr.vertex_wave_distance())
		m.set_shader_parameter("debug_view", debug_view)
		m.set_shader_parameter("fall_volume", fall_volume)
		m.set_shader_parameter("fall_rope_size", _rope_size())
		if _manager() != null:
			m.set_shader_parameter("noise_tex", _manager().noise_texture)
			m.set_shader_parameter("fall_tex", _manager().fall_texture)
			m.set_shader_parameter("foam_tex", _manager().foam_texture)
	# a junction owns the second style and the blend uniforms: restore them
	for j in [_junction_a, _junction_b]:
		if j != null and is_instance_valid(j) and j.has_method("_update_blend"):
			j._update_blend()


## Width of the ropes a fall gathers into (m): more water, bigger ropes.
func _rope_size() -> float:
	var q := 0.5
	if fall_volume != 0:
		if not _falls_valid:
			_update_falls()
		if not _falls.is_empty():
			q = _fall_flow(_falls[0])["mean"]
	return clampf(1.3 * pow(q, 0.4), 0.45, 3.5)


func apply_quality() -> void:
	_apply_style()


func _bind_baked_textures() -> void:
	if baked_segments.is_empty() or baked_segments[0] == null:
		return
	for m in _materials():
		m.set_shader_parameter("flow_tex", baked_segments[0].flow_tex)
		m.set_shader_parameter("aux_tex", baked_segments[0].aux_tex)
	_bind_travel()
	_seg_mats.clear()
	_lod_dirty = true


## Metres of river per entry of the travel table.
const TRAVEL_STEP := 1.0
## How far the painted maps follow the current's changes of speed by
## stretching: 1 = all the way (a 6x faster chute stretches them 6x), 0 = one
## speed for the whole river. The flow phases make up the difference.
const TRAVEL_STRETCH := 0.8
var _travel_tex: ImageTexture
var _travel_speed := 1.0
## The bake _travel_tex was made from (its per-row arrays never stream out).
var _travel_of: Array = []


func _bind_travel() -> void:
	var v := WaterStyle.or_default(style).shader_variant
	if v != WaterStyle.Variant.FLOW_TEXTURES and v != WaterStyle.Variant.NEXTGEN:
		return
	if _travel_tex == null or _travel_of != baked_segments:
		var table := _travel_table()
		_travel_speed = table[0]
		_travel_tex = ImageTexture.create_from_image(table[1])
		_travel_of = baked_segments.duplicate()
	for m in _materials():
		m.set_shader_parameter("travel_tex", _travel_tex)
		m.set_shader_parameter("travel_step", TRAVEL_STEP)
		m.set_shader_parameter("travel_speed", _travel_speed)


## For the flow-texture shaders: [reference speed (m/s), Image(RGF)] with one
## texel per TRAVEL_STEP metres: r = ride coordinate, the integral of
## reference / bulk speed down the river, g = that bulk speed. A map scrolled
## at the reference speed in ride coordinates moves at the bulk speed in metres.
func _travel_table() -> Array:
	var n := maxi(int(ceil(curve.get_baked_length() / TRAVEL_STEP)) + 1, 2)
	var raw := PackedFloat32Array()
	raw.resize(n)
	for k in n:
		var s := float(k) * TRAVEL_STEP
		var seg := mini(_segment_of(s), baked_segments.size() - 1)
		var data := baked_segments[seg]
		var v := 0.0
		if data != null and not data.row_mean_speed.is_empty():
			var j := int((s - _segment_range(seg).x) / data.cell_length)
			v = data.row_mean_speed[clampi(j, 0, data.row_mean_speed.size() - 1)]
		raw[k] = maxf(v, 0.05)
	# the bulk of the water eases in and out of a constriction
	var bulk := PackedFloat32Array()
	bulk.resize(n)
	var log_sum := 0.0
	for k in n:
		var acc := 0.0
		var wsum := 0.0
		for o in range(-3, 4):
			var w := 4.0 - absf(float(o))
			acc += raw[clampi(k + o, 0, n - 1)] * w
			wsum += w
		bulk[k] = acc / wsum
		log_sum += log(bulk[k])
	var ref := exp(log_sum / float(n))
	var px := PackedFloat32Array()
	px.resize(n * 2)
	var ride := 0.0
	var prev := 0.0
	for k in n:
		var v := ref * pow(bulk[k] / ref, TRAVEL_STRETCH)
		if k > 0:
			ride += TRAVEL_STEP * ref * 0.5 * (1.0 / v + 1.0 / prev)
		prev = v
		px[k * 2] = ride
		px[k * 2 + 1] = v
	return [ref, Image.create_from_data(n, 1, false, Image.FORMAT_RGF, px.to_byte_array())]


## Near/far materials for a segment; segment 0 shares the river materials,
## later segments of a long river get clones with their own textures.
func _segment_materials(seg: int) -> Array:
	if seg == 0 or seg >= baked_segments.size() or baked_segments[seg] == null:
		return [_material, _far_material]
	if not _seg_mats.has(seg):
		var near := _material.duplicate() as ShaderMaterial
		var far := _far_material.duplicate() as ShaderMaterial
		near.set_shader_parameter("flow_tex", baked_segments[seg].flow_tex)
		near.set_shader_parameter("aux_tex", baked_segments[seg].aux_tex)
		far.set_shader_parameter("flow_tex", baked_segments[seg].flow_tex)
		far.set_shader_parameter("aux_tex", baked_segments[seg].aux_tex)
		_seg_mats[seg] = [near, far]
	return _seg_mats[seg]


# ------------------------------------------------------------------------ LOD --

## Metres the camera moves before the near/far shader choice is re-checked.
const LOD_RECHECK_MOVE := 2.0
var _lod_dirty := true
var _lod_cam := Vector3.INF


func apply_draw_distance() -> void:
	var mgr := _manager()
	if mgr == null:
		return
	for c in _chunks:
		if is_instance_valid(c):
			mgr.set_draw_range(c)


## Boxes covering where this river answers queries (one per chunk, and
## the pond of each junction, which the ribbon runs on into), for the
## manager's query grid; empty while there is no mesh (then the river is
## always asked).
var _rebuild_when_loaded := false

## Called by the WaterManager when the flow data was streamed out or back.
func on_stream_changed(loaded: bool) -> void:
	if loaded and _rebuild_when_loaded:
		rebuild_mesh()


func get_water_boxes() -> Array:
	var out := []
	for c in _chunks:
		if is_instance_valid(c):
			out.append(c.global_transform * c.custom_aabb)
	if out.is_empty():
		return out
	for j in [_junction_a, _junction_b]:
		if j != null and is_instance_valid(j) and j.has_method("get_pond"):
			var pond = j.get_pond()
			if pond != null and pond.has_method("get_water_aabb"):
				out.append(pond.get_water_aabb())
	return out


func _update_lod() -> void:
	if _chunks.is_empty():
		return
	var cam: Camera3D = null
	if Engine.is_editor_hint():
		# via the singleton: EditorInterface does not exist in export templates
		var ei: Object = Engine.get_singleton("EditorInterface")
		var vp: Viewport = ei.get_editor_viewport_3d(0) if ei != null else null
		cam = vp.get_camera_3d() if vp != null else null
	else:
		cam = get_viewport().get_camera_3d() if get_viewport() != null else null
	if cam == null:
		return
	# nothing to decide until the camera has moved a little (the switch has
	# metres of hysteresis) or the chunks/materials changed
	var cam_pos := cam.global_position
	if not _lod_dirty and cam_pos.distance_squared_to(_lod_cam) < LOD_RECHECK_MOVE * LOD_RECHECK_MOVE:
		return
	_lod_dirty = false
	_lod_cam = cam_pos
	var mgr := _manager()
	var far_dist: float = mgr.far_lod_distance() if mgr != null else 110.0
	for n in _chunks.size():
		var c := _chunks[n]
		if not is_instance_valid(c):
			continue
		var mats := _segment_materials(_chunk_segments[n] if n < _chunk_segments.size() else 0)
		var aabb := c.global_transform * c.custom_aabb
		var d := cam_pos.distance_to(cam_pos.clamp(aabb.position, aabb.end))
		# hysteresis so the switch never flickers; the far variant only drops
		# effects that have already faded out by this distance, so no pop
		var is_far: bool = c.material_override == mats[1]
		var want_far := d > (far_dist * 0.9 if is_far else far_dist * 1.1)
		c.material_override = mats[1] if want_far else mats[0]


# -------------------------------------------------------------------- queries --

## Water this close under a falling sheet still counts as in it (it wobbles).
const SHEET_SLACK := 0.15
## A sheet with less room than this under it runs over rock: no air there.
const FALL_VOID := 0.6
## A point this far below the bed above a fall may be in a cave behind it.
const BED_SLACK := 0.5


## Which water a point belongs to: Vector2(arc offset of its row, surface
## height in local space, NAN = the row's own height).
##
## Along the river that is the nearest point of the curve. Around a waterfall
## it is not: from the air in front of one or behind it, the nearest point is
## somewhere on the falling water, which is higher up but not overhead. There
## the point is placed in plan: past the foot it is over the pool, on the arc
## it is in or above its column's sheet, and below the sheet the next water
## down is the pool again.
func _water_row(world_pos: Vector3) -> Vector2:
	var local := to_local(world_pos)
	var s := curve.get_closest_offset(local)
	if not _falls_valid:
		_update_falls()
	for fi in _falls.size():
		var f: Array = _falls[fi]
		var s_lip: float = f[0]
		var s_foot: float = f[1]
		var y_foot: float = f[3]
		var s_pool := _pool_row(f)
		if s > s_foot:
			s = maxf(s, s_pool)
			continue
		if s < s_lip - maxf(float(f[2]) - y_foot, 3.0):
			continue
		if _past_row(local, s_foot) >= 0.0:
			# in front of the fall: whatever water lies below
			s = maxf(curve.get_closest_offset(Vector3(local.x, minf(local.y, y_foot), local.z)), s_pool)
			continue
		# metres past the lip (negative above it)
		var along := s - s_lip
		if s > s_lip - 0.3:
			along = _past_row(local, s_lip)
			if along <= 0.0:
				s = maxf(s_lip + along, 0.0)
			else:
				# the row of the arc that runs through the point
				var a := s_lip
				var b := s_foot
				for n in 10:
					s = (a + b) * 0.5
					if _past_row(local, s) > 0.0:
						a = s
					else:
						b = s
				var c := curve.sample_baked(s, true)
				along = (f[4] as Vector2).distance_to(Vector2(c.x, c.z))
		return _fall_row(world_pos, local, fi, s, along)
	return Vector2(s, NAN)


# The row that answers for the pool under a fall. (With a pool behind the
# fall it is drawn from a little past the foot: the bake's last falling rows
# reach into the first ones.)
func _pool_row(fall: Array) -> float:
	var s := float(fall[1]) + POOL_START
	return s if _pool_behind() and s < curve.get_baked_length() else float(fall[1])


# Metres a point lies downstream of the row at s, seen from above (the row's
# direction as in frame_at()).
func _past_row(local: Vector3, s: float) -> float:
	var c := curve.sample_baked(s, true)
	var d := curve.sample_baked(minf(s + 0.5, curve.get_baked_length()), true) \
		- curve.sample_baked(maxf(s - 0.5, 0.0), true)
	return Vector2(local.x - c.x, local.z - c.z).dot(Vector2(d.x, d.z).normalized())


# _water_row() for a point on the arc of fall `fi` or in the reach above its
# lip, `along` metres past the lip on row `s`.
func _fall_row(world_pos: Vector3, local: Vector3, fi: int, s: float, along: float) -> Vector2:
	var f: Array = _falls[fi]
	var y_lip: float = f[2]
	var y_foot: float = f[3]
	var drop := y_lip - y_foot
	var row := Vector2(s, NAN)
	var pool := Vector2(_pool_row(f), NAN)
	if along > -3.0 and (fall_volume != 0 or _pool_behind()) and not _plain_fall(f):
		var in_sheet := _shaped_row(local, f, pool)
		if in_sheet.x >= 0.0:
			return in_sheet
	var seg := _segment_of(s)
	var data := baked_segments[seg] if seg < baked_segments.size() else null
	if data == null or not data.is_valid():
		return row
	var fj := clampf((s - _segment_range(seg).x) / _row_step(), 0.0, float(data.rows) - 1.001)
	var j := int(fj)
	var c := data.row_center[j]
	var d := data.row_dir[j]
	var hw := data.row_half_width[j]
	var u := ((world_pos.x - c.x) * d.z - (world_pos.z - c.z) * d.x + hw) / (2.0 * hw)
	if u < 0.0 or u > 1.0:
		return row      # beside the water
	var fc := u * float(data.cells_across) - 0.5
	# where this column leaves the rock and how far it is thrown, as drawn
	var x := along
	var run: float = f[5]
	var cols := _fall_columns(fi)
	if not cols.is_empty():
		var lead: PackedFloat32Array = cols[1]
		var throw: PackedFloat32Array = cols[2]
		var i := u * float(lead.size() - 1)
		var i0 := mini(int(i), lead.size() - 2)
		x += lerpf(lead[i0], lead[i0 + 1], i - float(i0))
		run *= lerpf(throw[i0], throw[i0 + 1], i - float(i0))
	if x <= 0.0:
		# still on the rock above the fall
		var depth := data.sample_array(data.depth, fc, fj)
		var bed := lerpf(data.row_height[j], data.row_height[j + 1], fj - float(j)) - depth
		return pool if world_pos.y < bed - BED_SLACK and _in_cave(world_pos, bed) else row
	if x >= run:
		return Vector2(s, y_foot)      # this column has landed already
	var t := x / run
	var y := y_lip - drop * t * t
	var slope := 2.0 * drop * t / run
	var thick := data.sample_array(data.depth if cols.is_empty() else data.fall_sheet, fc, fj)
	var under := y - thick * sqrt(1.0 + slope * slope)
	if local.y < under - SHEET_SLACK and (_is_hollow(local, under) \
			or _in_cave(world_pos, _row_height_world(world_pos, under))):
		return pool
	return Vector2(s, y)


# _fall_row() for a fall drawn with a volume or a reach of its own, whose
# sheet is not where the curve has it. x < 0: not past this column's brink.
func _shaped_row(local: Vector3, f: Array, pool: Vector2) -> Vector2:
	var flow := _fall_flow(f)
	var drop := float(f[2]) - float(f[3])
	if local.y <= float(f[3]) and _sheet_gap(flow, local, 0.0).z > 0.0:
		return pool      # below its level, also right under the sheet
	if _sheet_gap(flow, local, 0.0).x <= 0.0:
		return Vector2(-1.0, NAN)
	if _sheet_gap(flow, local, 1.0).x >= 0.0:
		return pool      # in front of where it lands
	# the sheet at the point's own height, front to back (it may hang straight
	# down, so its thickness counts level as well as plumb)
	var fallen := clampf(float(f[2]) - local.y, 0.0, drop)
	var ft := sqrt(fallen / drop)
	var gap := _sheet_gap(flow, local, ft)
	if absf(gap.y) > 1.0:
		return pool      # beside the sheet, which is narrower than the pool
	if gap.x < 0.0:
		# (between two columns: the side of a filled body is steep)
		var u := (gap.y * 0.5 + 0.5) * float(cells_across)
		var i := clampi(int(u), 0, cells_across - 1)
		var back := lerpf(_fall_back(flow, i, ft) + _void_fill(flow, i, ft),
			_fall_back(flow, i + 1, ft) + _void_fill(flow, i + 1, ft), u - float(i))
		if gap.x < -back - SHEET_SLACK:
			return pool      # behind it
	# its surface straight below a point in front of it, or above one in it
	# (over a ledge the sheet swings out and back: only look that way)
	var a := ft if gap.x >= 0.0 else 0.0
	var b := 1.0 if gap.x >= 0.0 else ft
	for n in 10:
		ft = (a + b) * 0.5
		if _sheet_gap(flow, local, ft).x > 0.0:
			a = ft
		else:
			b = ft
	return Vector2(lerpf(f[0], f[1], ft), float(f[2]) - drop * ft * ft)


# Where a point lies to the sheet as drawn at progress ft, seen from above:
# metres in front of it (x), across it (y, -1..1 from edge to edge) and past
# the lip (z). Measured from the row the mesh hangs the column on, so it
# follows a river that bends on its way down.
func _sheet_gap(flow: Dictionary, local: Vector3, ft: float) -> Vector3:
	var fall: Array = flow["fall"]
	var run: float = fall[5]
	var lead: PackedFloat32Array = flow["lead"]
	var half := (width_at_offset(fall[0]) + MARGIN) \
		* _fall_squeeze(flow, (float(fall[2]) - float(fall[3])) * ft * ft)
	var along := ft * run
	var i := 0
	var ahead := 0.0
	var across := 0.0
	# (the row depends on the column's lead, the column on the row)
	for n in 2:
		var fr := _sheet_row(flow, along)
		var rel := Vector2(local.x - fr[0].x, local.z - fr[0].y)
		ahead = rel.dot(fr[1])
		across = rel.dot(Vector2(fr[1].y, -fr[1].x)) / half
		if n == 0 and not lead.is_empty():
			i = clampi(roundi((across * 0.5 + 0.5) * float(cells_across)), 0, cells_across)
			along = ft * maxf(run + lead[i], 0.1 * run) - lead[i]
	i = clampi(roundi((across * 0.5 + 0.5) * float(cells_across)), 0, cells_across)
	var l := lead[i] if not lead.is_empty() else 0.0
	return Vector3(ahead + along + l - _sheet_front(flow, i, ft), across, ahead + along)


# [centre, direction] (both in plan) of the row `along` metres past the lip.
func _sheet_row(flow: Dictionary, along: float) -> PackedVector2Array:
	var fall: Array = flow["fall"]
	var steps := 24
	if not flow.has("rows"):
		var rows := PackedVector2Array()
		var s: float = fall[0]
		for k in steps + 1:
			var at := float(fall[5]) * float(k) / float(steps)
			while s < float(fall[1]) and _past_lip(fall, s) < at:
				s += 0.02
			var fr := frame_at(minf(s, fall[1]))
			rows.append(Vector2(fr["pos"].x, fr["pos"].z))
			rows.append(Vector2(fr["dir"].x, fr["dir"].z))
		flow["rows"] = rows
	var rows: PackedVector2Array = flow["rows"]
	var x := along / float(fall[5]) * float(steps)
	var k := clampi(int(x), 0, steps - 1)
	var w := clampf(x - float(k), 0.0, 1.0)
	var dir := rows[k * 2 + 1].lerp(rows[k * 2 + 3], w).normalized()
	var off := minf(along, 0.0) + maxf(along - float(fall[5]), 0.0)
	return PackedVector2Array([rows[k * 2].lerp(rows[k * 2 + 2], w) + dir * off, dir])


func _past_lip(fall: Array, s: float) -> float:
	var c := curve.sample_baked(s, true)
	return (fall[4] as Vector2).distance_to(Vector2(c.x, c.z))


# Metres from its brink to the front of a column as drawn, at progress ft.
func _sheet_front(flow: Dictionary, i: int, ft: float) -> float:
	var fall: Array = flow["fall"]
	var out := _fall_body(flow["q"][i], (float(fall[2]) - float(fall[3])) * ft * ft).y * FRONT_SHARE
	if _pool_behind():
		return out + _path_at(flow, i, ft).x
	var lead: PackedFloat32Array = flow["lead"]
	return out + ft * (float(fall[5]) + (maxf(lead[i], 0.0) if not lead.is_empty() else 0.0))


# [data, lead, throw] of a fall, smoothed across the ribbon as _build_chunk()
# does for the mesh; [] when the bake has no columns.
func _fall_columns(fi: int) -> Array:
	var f: Array = _falls[fi]
	var mid := (float(f[0]) + float(f[1])) * 0.5
	var seg := _segment_of(mid)
	var data := baked_segments[seg] if seg < baked_segments.size() else null
	if data == null or data.fall_sheet.is_empty() or data.fall_lead.size() != data.cells_across * data.rows:
		return []
	_fall_cols.resize(_falls.size())
	if _fall_cols[fi] == null or _fall_cols[fi][0] != data:
		var row := float(clampi(roundi((mid - _segment_range(seg).x) / _row_step()), 0, data.rows - 1))
		var n := data.cells_across + 1
		var lead := PackedFloat32Array()
		var throw := PackedFloat32Array()
		lead.resize(n)
		throw.resize(n)
		for i in n:
			lead[i] = data.sample_array(data.fall_lead, float(i) - 0.5, row)
			throw[i] = clampf(data.sample_array(data.fall_throw, float(i) - 0.5, row), 0.4, 1.0)
		_fall_cols[fi] = [data, _smooth_across(lead, 3), _smooth_across(throw, 9)]
	return _fall_cols[fi]


# Is there open space under the falling water (its lower side at local height
# `under`), or does it run down over rock?
func _is_hollow(local: Vector3, under: float) -> bool:
	var from := to_global(Vector3(local.x, under + 0.05, local.z))
	return _cast(from, from + Vector3.DOWN * (FALL_VOID + 0.05)).is_empty()


# Is a point below the rock the water runs over (its top near world height
# `bed`) in a cave, with a ceiling overhead, rather than in the ground?
# (From inside the ground the bed is hit from behind, which does not count.)
func _in_cave(world_pos: Vector3, bed: float) -> bool:
	var hit := _cast(world_pos, Vector3(world_pos.x, bed + 0.3, world_pos.z))
	return not hit.is_empty() and (hit["normal"] as Vector3).y < 0.0


func _cast(from: Vector3, to: Vector3) -> Dictionary:
	if not is_inside_tree():
		return {}
	# (with a physics thread, rays can only be cast in the physics step)
	if not Engine.is_in_physics_frame() and ProjectSettings.get_setting("physics/3d/run_on_separate_thread", false):
		return {}
	var space := get_world_3d().direct_space_state
	if space == null:
		return {}
	var ray := PhysicsRayQueryParameters3D.create(from, to, collision_mask)
	ray.hit_back_faces = false
	return space.intersect_ray(ray)


func _row_height_world(world_pos: Vector3, local_y: float) -> float:
	var local := to_local(world_pos)
	return to_global(Vector3(local.x, local_y, local.z)).y


## Returns [] when the position is outside this river, else
## [surface_height, flow (Vector3, world), depth, weight].
func query_water(world_pos: Vector3) -> Array:
	if baked_segments.is_empty() or curve == null:
		return []
	var row := _water_row(world_pos)
	var s := row.x
	var seg := _segment_of(s)
	var data := baked_segments[seg]
	if data == null or not data.is_valid():
		return []
	var rng := _segment_range(seg)
	var fj := clampf((s - rng.x) / _row_step(), 0.0, float(data.rows) - 1.001)
	var j := int(fj)
	var c := data.row_center[j]
	var dir := data.row_dir[j]
	var side := Vector3(dir.z, 0.0, -dir.x)
	var flat := Vector3(world_pos.x - c.x, 0.0, world_pos.z - c.z)
	var across := flat.dot(side)
	var hw := data.row_half_width[j]
	if absf(across) > hw:
		return []
	# past an open end the clamped last row would answer forever along the
	# river's axis (an end in a junction runs on into the pond: its weight
	# below fades it out instead)
	var past := flat.dot(dir)
	var at_end := seg == baked_segments.size() - 1 and j >= data.rows - 2 and past > 0.0
	var at_start := seg == 0 and j == 0 and past < 0.0
	var end_reach := MARGIN + _row_step()
	if (at_end and past > end_reach and (_junction_b == null or not is_instance_valid(_junction_b))) \
			or (at_start and past < -end_reach and (_junction_a == null or not is_instance_valid(_junction_a))):
		return []
	# into a junction the ribbon runs on past the curve's end: its weight
	# fades with how far along that run the point lies, not at the clamped end
	var s_w := s + past if (at_end or at_start) else s
	var fi := clampf((across + hw) / (2.0 * hw) * float(data.cells_across) - 0.5,
		0.0, float(data.cells_across) - 1.001)
	var depth := data.sample_array(data.depth, fi, fj)
	if depth <= 0.03:
		return []
	var u := data.sample_array(data.vel_across, fi, fj)
	var v := data.sample_array(data.vel_along, fi, fj)
	var off := data.sample_array(data.surface_offset, fi, fj)
	var height := data.row_height[j] + off
	if j + 1 < data.rows:
		height = lerpf(data.row_height[j], data.row_height[j + 1], fj - float(j)) + off
	if not is_nan(row.y):
		height = _row_height_world(world_pos, row.y) + off
	var flow := side * u + dir * v
	# weight fades where a junction extension fades the ribbon out
	var weight := 1.0
	if _junction_b != null and _junction_b.has_method("river_tail_weight"):
		weight = _junction_b.river_tail_weight(self, s_w)
	if _junction_a != null and _junction_a.has_method("river_head_weight"):
		weight = minf(weight, _junction_a.river_head_weight(self, s_w))
	return [height, flow, depth, weight]


## Height of the surface as the vertex shader draws it at time `t`
## (WaterManager.water_time): the baked level and offset plus the standing
## waves, term for term as in water_surface_body.gdshaderinc. Player ripples
## are not included (GPU only). NAN outside the water.
func drawn_height(world_pos: Vector3, t: float) -> float:
	if baked_segments.is_empty() or curve == null:
		return NAN
	var mgr := _manager()
	var row := _water_row(world_pos)
	var s := row.x
	var seg := _segment_of(s)
	var data := baked_segments[seg]
	if data == null or not data.is_valid():
		return NAN
	var rng := _segment_range(seg)
	var fj := clampf((s - rng.x) / _row_step(), 0.0, float(data.rows) - 1.001)
	var j := int(fj)
	var c := data.row_center[j]
	var dir := data.row_dir[j]
	var side := Vector3(dir.z, 0.0, -dir.x)
	var across := Vector3(world_pos.x - c.x, 0.0, world_pos.z - c.z).dot(side)
	var hw := data.row_half_width[j]
	if absf(across) > hw:
		return NAN
	var fi := clampf((across + hw) / (2.0 * hw) * float(data.cells_across) - 0.5,
		0.0, float(data.cells_across) - 1.001)
	var base := data.row_height[j]
	if j + 1 < data.rows:
		base = lerpf(data.row_height[j], data.row_height[j + 1], fj - float(j))
	if not is_nan(row.y):
		base = _row_height_world(world_pos, row.y)
	var depth := data.sample_array(data.depth, fi, fj)
	var foam := data.sample_array(data.foam, fi, fj)
	var off := data.sample_array(data.surface_offset, fi, fj)
	var slope_arr := data.cell_slope if data.cell_slope.size() == data.cells_across * data.rows else PackedFloat32Array()
	var slope := data.sample_array(slope_arr, fi, fj) if not slope_arr.is_empty() \
		else (data.row_slope[j] if j < data.row_slope.size() else 0.0)
	var speed := Vector2(data.sample_array(data.vel_across, fi, fj),
		data.sample_array(data.vel_along, fi, fj)).length()
	var fall := smoothstep(0.3, 0.7, slope)
	var shore := smoothstep(0.02, 0.2, depth)
	var wave_amp := style.standing_wave_height if style != null else 0.08
	var amp := wave_amp * (0.3 + 1.2 * foam) * clampf(speed / 2.0, 0.0, 1.3) * (1.0 - fall) * shore
	amp *= 0.85 + 0.15 * sin(t * 1.7 + s * 2.0)
	# wave_h(v_metric, t), v_metric = (across, s)
	var h0 := 0.0
	if mgr != null:
		h0 = mgr.sample_noise(Vector2(across * 0.22, s * 0.16 - t * 0.02), 2) - 0.5
	var lift := (off * (1.0 - fall) + h0 * 2.0 * amp + 0.02 * foam) * shore
	if style != null and style.shader_variant == WaterStyle.Variant.NEXTGEN:
		var energy := shore * smoothstep(0.17, 0.65, foam) * smoothstep(0.48, 3.1, speed) * (1.0 - fall) * style.nextgen_roller_strength
		if energy > 0.001:
			lift += _nextgen_packet_height(Vector2(across, s), t) * energy
	return base + lift


## CPU mirror of nextgen_train() in water_nextgen_inc.gdshaderinc for buoyancy & waterline.
static func _nextgen_packet_height(st: Vector2, t: float) -> float:
	const LIFE := 3.28
	const COUNT := 6
	const PERIOD := LIFE / float(COUNT)
	var base := floori(t / PERIOD)
	var h := 0.0
	for i in COUNT:
		var id := base - i
		var age := t - float(id) * PERIOD
		var env := sin(PI * age / LIFE)
		env *= env
		var seed_i := int(((id * 0x4f1bbcdc) ^ -1204921) & 0x7FFFFFFF)
		var r1 := fmod(absf(sin(float(seed_i) * 0.00137 + 1.17)) * 43758.5453, 1.0)
		var r2 := fmod(absf(sin(float(seed_i) * 0.00291 + 4.31)) * 24634.6345, 1.0)
		var r3 := fmod(absf(sin(float(seed_i) * 0.00419 + 9.07)) * 19571.1371, 1.0)
		var r4 := fmod(absf(sin(float(seed_i) * 0.00571 + 2.71)) * 31337.9123, 1.0)
		var sgn := 1.0 if (id & 1) != 0 else -1.0
		var kx := sgn * (0.38 + 1.05 * r1)
		var kz := 1.38 + 1.92 * r2
		var freq := 1.03 + 1.12 * kz + 1.88 * r3
		var phase := r4 * TAU - age * freq
		var amp := (0.045 + 0.032 * r1) * sqrt(2.15 / kz) * env
		var q := st.x * kx + st.y * kz
		var sn := sin(q + phase)
		h += amp * (sn + 0.109 * (2.0 * sn * sn - 1.0))
	return h


## Surface height of the river beside a position on its bank (within
## `margin` metres of the channel), NAN otherwise. Used for wet banks.
func surface_height_near(world_pos: Vector3, margin: float = 2.5) -> float:
	if baked_segments.is_empty() or curve == null:
		return NAN
	var row := _water_row(world_pos)
	var s := row.x
	var seg := _segment_of(s)
	var data := baked_segments[seg]
	if data == null or not data.is_valid():
		return NAN
	var rng := _segment_range(seg)
	var j := clampi(int((s - rng.x) / _row_step()), 0, data.rows - 1)
	var c := data.row_center[j]
	if Vector2(world_pos.x - c.x, world_pos.z - c.z).length() > data.row_half_width[j] + margin:
		return NAN
	return data.row_height[j] if is_nan(row.y) else _row_height_world(world_pos, row.y)


## Splats this river's baked grid into the world water map (see
## WaterManager.MapBuild). `cursor` is a row index over all segments;
## returns Vector2i(next_cursor or -1 when done, texels written).
func splat_water_map(build, cursor: int, budget: int) -> Vector2i:
	var used := 0
	var row_base := 0
	var half: float = build.texel * float(build.n) * 0.5
	var cx: float = build.ox + half
	var cz: float = build.oz + half
	var length := curve.get_baked_length() if curve != null else 0.0
	for seg in baked_segments.size():
		var data := baked_segments[seg]
		if data == null or not data.is_valid():
			continue
		var rows := data.rows
		if cursor >= row_base + rows:
			row_base += rows
			continue
		var nx := data.cells_across
		var rng := _segment_range(seg)
		# sub-steps along the flow so no map row is skipped
		var sub_n := maxi(1, int(ceil(data.cell_length / build.texel)))
		var j := maxi(cursor - row_base, 0)
		while j < rows:
			var c := data.row_center[j]
			var hw := data.row_half_width[j]
			if absf(c.x - cx) > half + hw + 3.0 or absf(c.z - cz) > half + hw + 3.0:
				j += 1
				continue
			if used >= budget:
				return Vector2i(row_base + j, used)
			var dir := data.row_dir[j]
			var side := Vector3(dir.z, 0.0, -dir.x)
			var cw := data.row_cell_width[j]
			var i_step := maxi(1, int(build.texel / cw))
			var margin_cells := int(2.5 / cw)
			var s := rng.x + float(j) * _row_step()
			var w := 1.0
			if _junction_b != null and _junction_b.has_method("river_tail_weight"):
				w = _junction_b.river_tail_weight(self, s)
			if _junction_a != null and _junction_a.has_method("river_head_weight"):
				w = minf(w, _junction_a.river_head_weight(self, s))
			var jn := mini(j + 1, rows - 1)
			for sub in sub_n:
				var t := float(sub) / float(sub_n)
				var pc := c.lerp(data.row_center[jn], t)
				var h := lerpf(data.row_height[j], data.row_height[jn], t)
				var i := -margin_cells
				while i < nx + margin_cells:
					var across := -hw + (float(i) + 0.5) * cw
					var px := pc.x + side.x * across
					var pz := pc.z + side.z * across
					if i >= 0 and i < nx:
						var k := j * nx + i
						var dep := data.depth[k]
						# rocks stay walls for the ripple simulation
						if dep > 0.03 and (data.obstacle.is_empty() or data.obstacle[k] == 0):
							var u := data.vel_across[k]
							var v := data.vel_along[k]
							build.put_water(px, pz, side.x * u + dir.x * v, side.z * u + dir.z * v,
								h + data.surface_offset[k], dep, w)
						else:
							build.put_bank(px, pz, h)
					else:
						build.put_bank(px, pz, h)
					used += 1
					i += i_step
			j += 1
		row_base += rows
	return Vector2i(-1, used)


func get_water_aabb() -> AABB:
	if _chunks.is_empty():
		return AABB(global_position, Vector3.ONE)
	var aabb: AABB = _chunks[0].global_transform * _chunks[0].custom_aabb
	for c in _chunks:
		if is_instance_valid(c):
			aabb = aabb.merge(c.global_transform * c.custom_aabb)
	return aabb


# ----------------------------------------------------------- junction support --

## Returns true when this changed the river (its mesh then needs a rebuild).
func set_junction(junction: Node, at_end: bool) -> bool:
	if at_end:
		if _junction_b == junction:
			return false
		_junction_b = junction
	else:
		if _junction_a == junction:
			return false
		_junction_a = junction
	return true


## Flow profile of the last baked row: [fluxes, foam, aeration, world
## positions, world dir]; used as the pond's inflow boundary.
func end_flow_profile() -> Array:
	if baked_segments.is_empty():
		return []
	var data := baked_segments[baked_segments.size() - 1]
	if data == null or not data.is_valid():
		return []
	var j := data.rows - 1
	var fluxes := _row_fluxes(data, j)
	var foam_row := _row_array(data.foam, data, j)
	var aer_row := _row_array(data.aeration, data, j)
	var positions := PackedVector3Array()
	for i in data.cells_across:
		positions.append(WaterBaker._cell_to_world(data, i, j))
	return [fluxes, foam_row, aer_row, positions, data.row_dir[j]]


## Downstream end frame in world space.
func end_frame() -> Dictionary:
	var s := curve.get_baked_length()
	var f := frame_at(s)
	var gt := global_transform
	return {
		"pos": gt * f["pos"],
		"dir": (gt.basis * f["dir"]).normalized(),
		"half_width": f["half_width"],
	}


func set_blend_uniforms(blend_start: float, blend_len: float, lift: float,
		fade_start: float, fade_len: float, other_style: WaterStyle, fade_in_len: float = 0.0) -> void:
	for m in _materials():
		m.set_shader_parameter("fade_in_len_m", fade_in_len)
		m.set_shader_parameter("blend_start_m", blend_start)
		m.set_shader_parameter("blend_len_m", blend_len)
		m.set_shader_parameter("blend_lift", lift)
		m.set_shader_parameter("fade_out_start_m", fade_start)
		m.set_shader_parameter("fade_out_len_m", fade_len)
		if other_style != null:
			other_style.apply_to_material(m, "style_b_")


func surface_material() -> ShaderMaterial:
	return _material


# ---------------------------------------------------------------------- spray --

func _build_spray() -> void:
	if _spray != null and is_instance_valid(_spray):
		_spray.queue_free()
		_spray = null
	if baked_segments.is_empty():
		return
	var power := 1.0
	for f: Array in _falls:
		power = maxf(power, _impact_scale(f)) if f != _falls[0] else _impact_scale(f)
	_spray = WaterSprayFactory.build_for(self, baked_segments, _foot_points, _foot_dirs, power,
		bool(fall_volume & FallVolume.IMPACT), _move_fall_points, Vector3(fall_churn, fall_burst, fall_mist),
		fall_veil, _fall_point_drops)
	if _spray != null:
		add_child(_spray, false, Node.INTERNAL_MODE_BACK)


# --------------------------------------------------------------------- helpers --

func _invalidate_map() -> void:
	var mgr := _manager()
	if mgr != null:
		mgr.invalidate_map()


func _manager() -> Node:
	var tree := get_tree()
	if tree == null:
		return null
	return tree.root.get_node_or_null("WaterManager")


func _manager_call(method: String, arg) -> void:
	var mgr := _manager()
	if mgr != null:
		mgr.call(method, arg)
