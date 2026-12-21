# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## 5 km x ~90 m wide river scale test scene with variable bathymetry from
## shallow 0.35 m gravel bars down to a 30 m deep rocky canyon gorge.
## Supports instant teleport presets (F1-F6), live telemetry, fast fly camera,
## underwater diving, and full ExampleUI hotkeys (6 NEXTGEN/FLOW_TEXTURES, 5 style,
## M mud, R rain, T ripples, P polarizer, 1-4 debug).

const RIVER_LENGTH := 4998.0
const VALLEY_DROP := 2.5
const HALF_WIDTH_BASE := 45.0
const CORRIDOR_HALF_EXTENT := 420.0
const CHUNK_LEN := 1000.0
const STEP_S := 12.5
const LANDMARK_CHUNKS := 10
const MIRROR_SKIP_LAYER := 1 << 18 # layer 19: skipped in planar reflection pass
const BAKE_DATA_DIR := "res://examples/data"
const BAKE_PREFIX := "10_great_river_5km_water_"

# Non-linear cross-section samples (fraction of corridor, dense near channel & banks)
const ACROSS_SAMPLES := [
	-1.0, -0.78, -0.60, -0.46, -0.36, -0.29, -0.24, -0.20,
	-0.16, -0.13, -0.10, -0.07, -0.04, -0.015, 0.0,
	0.015, 0.04, 0.07, 0.10, 0.13, 0.16, 0.20, 0.24,
	0.29, 0.36, 0.46, 0.60, 0.78, 1.0
]

# Preset definitions: [key_label, title, s_along_m, side_offset_m, height_above_water, look_s_offset_m, look_side_offset_m]
const PRESETS := [
	["F1", "km 0.45  Shallow gravel bars (0.4-3.5 m)", 450.0, -34.0, 14.0, 190.0, 6.0],
	["F2", "km 1.65  Meander cut-bank (0.5 m -> 12 m)", 1650.0, -52.0, 22.0, 220.0, 8.0],
	["F3", "km 2.90  30 m deep canyon gorge overlook", 2900.0, -24.0, 38.0, 280.0, 0.0],
	["F4", "km 3.05  Water-level view in 30 m gorge", 3050.0, -20.0, 5.5, 260.0, 4.0],
	["F5", "km 4.22  Submerged 0.5 m shoal / 18 m drop", 4220.0, -38.0, 16.0, 180.0, 0.0],
	["F6", "km 1.45  Aerial 5 km river overview", 1450.0, -55.0, 128.0, 680.0, 0.0],
]

var _river: WaterRiver
var _cam: Camera3D
var _hud: Label
var _hud_accum := 0.0
var _active_preset := 0
var _built := false
var _preset_override := -1
var _prev_shadow_q := 4


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("preset="):
			_preset_override = clampi(int(a.substr(7)) - 1, 0, PRESETS.size() - 1)
	_prev_shadow_q = int(ProjectSettings.get_setting("rendering/lights_and_shadows/directional_shadow/soft_shadow_filter_quality", 4))
	RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_SOFT_LOW)
	_build_scene()
	if _preset_override >= 0:
		_jump_preset(_preset_override)
	else:
		_jump_preset(2) # start overlooking the dramatic 30 m canyon gorge


func get_river() -> WaterRiver:
	return _river


func _exit_tree() -> void:
	RenderingServer.directional_soft_shadow_filter_set_quality(_prev_shadow_q)
	var mgr := get_tree().root.get_node_or_null("WaterManager")
	if mgr != null:
		mgr.draw_distance = 0.0


func _curve_point_xz(s_norm: float) -> Vector2:
	# Gentle sweeping S-meanders calibrated to prevent any corridor self-overlap
	var z := s_norm * 4820.0
	var x := 230.0 * sin(s_norm * TAU * 0.85) + 85.0 * sin(s_norm * TAU * 1.75 + 0.65)
	return Vector2(x, z)


static func _half_width_at(s: float) -> float:
	# ~84 m to ~108 m full width, averaging ~90 m
	var canyon := exp(-pow((s - 2950.0) / 520.0, 2.0))
	var delta := smoothstep(3500.0, 4400.0, s)
	return HALF_WIDTH_BASE + 5.0 * sin(s * 0.0029) + 3.0 * cos(s * 0.0068) - 4.5 * canyon + 6.5 * delta


static func _water_y_at(s: float) -> float:
	return VALLEY_DROP * (1.0 - clampf(s / RIVER_LENGTH, 0.0, 1.0))


## Signed elevation offset relative to water_y at arc distance s and lateral offset d (m).
## Negative = underwater bed (down to -30.0 m!), positive = banks, hills, canyon cliffs.
static func _bed_offset(s: float, d: float, hw: float) -> float:
	var t := d / maxf(hw, 1.0)
	var at := absf(t)

	# Reach blend weights
	var w_meander := smoothstep(850.0, 1250.0, s) * (1.0 - smoothstep(2000.0, 2350.0, s))
	var w_canyon := smoothstep(2050.0, 2550.0, s) * (1.0 - smoothstep(3350.0, 3800.0, s))
	var w_delta := smoothstep(3400.0, 3900.0, s)
	var w_shallow := clampf(1.0 - w_meander - w_canyon - w_delta, 0.0, 1.0)

	# Micro-relief for natural gravel bars and rocky walls
	var n1 := sin(s * 0.023 + d * 0.061) * cos(s * 0.011 - d * 0.037)
	var n2 := sin(s * 0.071 - d * 0.13) * 0.5 + cos(s * 0.043 + d * 0.095) * 0.5

	if at < 1.0:
		var prof := pow(maxf(0.0, 1.0 - t * t), 0.72)

		# Reach 1: Shallow gravel bars & riffles (0.35 m - 3.5 m)
		var d_shallow := 3.4 * prof
		var bar1 := exp(-pow((s - 430.0) / 140.0, 2.0) - pow((t - 0.18) / 0.34, 2.0))
		var bar2 := exp(-pow((s - 730.0) / 120.0, 2.0) - pow((t + 0.25) / 0.30, 2.0))
		d_shallow = lerpf(d_shallow, 0.42, clampf((bar1 + bar2) * 0.92, 0.0, 0.92))
		d_shallow = maxf(0.28, d_shallow + n1 * 0.32 + n2 * 0.12)

		# Reach 2: Asymmetrical meander cut-bank (0.5 m inner bar -> 12 m outer bend)
		var bias := clampf(sin(s * 0.0052), -1.0, 1.0)
		var asym := clampf(0.5 + 0.5 * bias * t * 1.45, 0.05, 1.0)
		var d_meander := maxf(0.35, 12.2 * prof * asym + n1 * 0.5)

		# Reach 3: Deep Canyon Gorge (15 m - 30.0 m deep!)
		var gorge_peak := exp(-pow((s - 2950.0) / 390.0, 2.0))
		var gorge_depth := lerpf(15.0, 30.2, gorge_peak)
		var wall_prof := pow(maxf(0.0, 1.0 - t * t), 0.42) # steeper plunge walls in canyon
		var d_canyon := maxf(0.5, gorge_depth * wall_prof + n1 * 0.85)

		# Reach 4: Wide delta (18 m deep channel) + crisp 0.5 m submerged shoal reef
		var d_delta := 18.0 * pow(maxf(0.0, 1.0 - t * t), 0.58)
		var reef := exp(-pow((s - 4250.0) / 115.0, 2.0) - pow((t + 0.04) / 0.34, 2.0))
		d_delta = lerpf(d_delta, 0.48, clampf(reef * 0.98, 0.0, 0.98))
		d_delta = maxf(0.32, d_delta + n1 * 0.55)

		var depth := d_shallow * w_shallow + d_meander * w_meander + d_canyon * w_canyon + d_delta * w_delta
		return -depth

	# Above waterline: irregular rolling valley hills and craggy stratified 55-75 m canyon cliffs
	# tapering down at the far edges so distant ridges blend softly into atmospheric haze.
	var bank_dist := absf(d) - hw
	var hill_base := 28.0 * (1.0 - exp(-bank_dist / 64.0)) + bank_dist * 0.04
	var cliff_rise := 52.0 * (1.0 - exp(-bank_dist / 24.0))
	var crag := sin(s * 0.017 + bank_dist * 0.085) * 4.5 \
		+ cos(s * 0.039 - bank_dist * 0.16) * 2.4 \
		+ sin(s * 0.083 + d * 0.047) * 1.3
	var gully := (sin(s * 0.009 + signf(d) * 1.7) * 0.5 + 0.5) * 14.0 * smoothstep(10.0, 95.0, bank_dist)
	var canyon_cliff := w_canyon * (cliff_rise + crag * smoothstep(2.0, 14.0, bank_dist))
	var outer_taper := 1.0 - 0.55 * smoothstep(210.0, CORRIDOR_HALF_EXTENT, bank_dist)
	var ridge_n := (n1 * 5.2 + n2 * 2.1 + gully) * smoothstep(2.0, 26.0, bank_dist)
	return (hill_base + canyon_cliff + ridge_n) * outer_taper


func _build_scene() -> void:
	if _built:
		return
	_built = true

	# 1. Calibrate a smooth 5,000 m Curve3D
	var raw_pts: Array[Vector2] = []
	var cum_len: Array[float] = [0.0]
	const N_CTRL := 64
	for i in N_CTRL:
		var u := float(i) / float(N_CTRL - 1)
		raw_pts.append(_curve_point_xz(u))
		if i > 0:
			cum_len.append(cum_len[i - 1] + raw_pts[i].distance_to(raw_pts[i - 1]))
	var scale_xz := RIVER_LENGTH / maxf(cum_len[N_CTRL - 1], 1.0)

	var curve := Curve3D.new()
	curve.bake_interval = 10.0
	var widths := PackedFloat32Array()
	widths.resize(N_CTRL)
	for i in N_CTRL:
		var s := cum_len[i] * scale_xz
		var p2 := raw_pts[i] * scale_xz
		curve.add_point(Vector3(p2.x, _water_y_at(s), p2.y))
		widths[i] = _half_width_at(s)

	# 2. Environment, Sun & UnderwaterEffect
	var we := WorldEnvironment.new()
	we.name = "Environment"
	var base_env: Environment = load("res://examples/shared/environment.tres")
	var env := base_env.duplicate() as Environment
	if env.sky != null:
		env.sky = env.sky.duplicate() as Sky
		if env.sky.sky_material is ProceduralSkyMaterial:
			var sm := env.sky.sky_material.duplicate() as ProceduralSkyMaterial
			sm.sun_angle_max = 3.5
			sm.sun_curve = 0.06
			env.sky.sky_material = sm
	env.ssao_enabled = false
	env.glow_enabled = false
	env.fog_enabled = true
	env.fog_density = 0.00038
	env.fog_aerial_perspective = 0.72
	env.fog_light_color = Color(0.72, 0.80, 0.90)
	env.tonemap_exposure = 1.02
	we.environment = env

	var comp := Compositor.new()
	var fx := UnderwaterEffect.new()
	comp.compositor_effects = [fx]
	we.compositor = comp
	add_child(we)

	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-24.0, 48.0, 0.0)
	sun.light_color = Color(1.0, 0.95, 0.87)
	sun.light_energy = 1.65
	sun.light_angular_distance = 0.55
	sun.shadow_enabled = true
	sun.shadow_blur = 1.3
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	sun.directional_shadow_max_distance = 200.0
	sun.directional_shadow_split_1 = 0.22
	sun.directional_shadow_pancake_size = 120.0
	sun.directional_shadow_blend_splits = true
	add_child(sun)

	var mgr := get_tree().root.get_node_or_null("WaterManager")
	if mgr != null:
		mgr.draw_distance = 1400.0 if OS.has_feature("web") else 2800.0

	# 3. WaterRiver node (NEXTGEN by default, 5 x 1 km segments, realistic 220 m3/s flow)
	_river = WaterRiver.new()
	_river.name = "River"
	_river.curve = curve
	_river.widths = widths
	_river.discharge = 220.0
	_river.cells_across = 48
	_river.bake_row_step = 2.0
	_river.max_bake_depth = 38.0
	_river.chunk_length = 100.0
	_river.fill_to_banks = false
	_river.waterfall_threshold = 0.8
	_river.eddies = 0.55

	var base_style: WaterStyle = load("res://addons/flowing_water/styles/clear_mountain.tres")
	var st := base_style.duplicate() as WaterStyle
	st.shader_variant = WaterStyle.Variant.NEXTGEN
	st.clarity = 0.90
	st.turbidity = 0.0
	st.sediment_color = Color(0.16, 0.14, 0.10)
	st.absorption = Color(0.38, 0.14, 0.085)
	st.scatter_color = Color(0.008, 0.032, 0.048)
	st.caustics_strength = 1.25
	st.caustics_size = 2.0
	st.standing_wave_height = 0.12
	st.detail_at_rest = 0.42
	st.detail_at_speed = 0.85
	st.foam_amount = 0.75
	st.shore_foam = 0.55
	st.nextgen_glitter_strength = 1.15
	st.nextgen_subsurface_scatter = 1.0
	st.nextgen_roller_strength = 0.65
	st.nextgen_swash_strength = 1.0
	st.nextgen_polarizer = 0.0
	_river.style = st

	# Load pre-baked 5 x 1 km WaterData resources if present
	var loaded: Array[WaterData] = []
	for seg in 5:
		var path := "%s/%s%d.res" % [BAKE_DATA_DIR, BAKE_PREFIX, seg]
		if ResourceLoader.exists(path):
			var d: WaterData = load(path)
			if d != null:
				loaded.append(d)
	if loaded.size() == 5:
		_river.baked_segments = loaded

	add_child(_river)

	# 4. Sculpted 5 km corridor terrain (5 chunks) with PBR terrain_material.tres
	_build_terrain(curve)

	# 5. Scale landmarks (conifers & mossy boulders via MultiMesh)
	_build_landmarks(curve)

	# 6. Spawn floating logs across the depth regimes
	_build_logs(curve)

	# 7. Fast FlyCamera
	_cam = Camera3D.new()
	_cam.name = "FlyCamera"
	_cam.set_script(load("res://examples/shared/fly_camera.gd"))
	_cam.set("speed", 22.0)
	_cam.fov = 62.0
	_cam.near = 0.25
	_cam.far = 4800.0
	add_child(_cam)
	_cam.make_current()

	# 8. Standard ExampleUI (hotkeys 1-4, 5 style, 6 variant, P polarizer, M mud, R rain, T ripples, Q quality)
	var ui := CanvasLayer.new()
	ui.name = "ExampleUI"
	ui.set_script(load("res://examples/shared/example_ui.gd"))
	ui.set("title", "Great River 5 km  (~90 m wide, 0.35-30 m deep)")
	ui.set("description", "F1-F6 jump presets   WASD fly (Shift = 66 m/s)   Q/E down/up   RMB look   6 NEXTGEN/FLOW_TEXTURES   P polarizer   M mud")
	add_child(ui)

	# 9. Right-side live scale telemetry label
	var hud_layer := CanvasLayer.new()
	hud_layer.name = "ScaleTelemetry"
	_hud = Label.new()
	_hud.anchor_left = 1.0
	_hud.anchor_right = 1.0
	_hud.offset_left = -580.0
	_hud.offset_right = -18.0
	_hud.offset_top = 12.0
	_hud.offset_bottom = 260.0
	_hud.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_hud.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hud.add_theme_font_size_override("font_size", 14)
	_hud.add_theme_color_override("font_color", Color(0.95, 0.98, 1.0, 0.94))
	_hud.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.78))
	_hud.add_theme_constant_override("shadow_offset_x", 1)
	_hud.add_theme_constant_override("shadow_offset_y", 1)
	hud_layer.add_child(_hud)
	add_child(hud_layer)


func _build_terrain(curve: Curve3D) -> void:
	var tmat: Material = load("res://examples/shared/terrain_material.tres")
	var total_len := curve.get_baked_length()
	var n_chunks := int(ceil(total_len / CHUNK_LEN))
	var n_across := ACROSS_SAMPLES.size()

	var parent := Node3D.new()
	parent.name = "ValleyTerrain"
	add_child(parent)

	for ch in n_chunks:
		var s_start := float(ch) * CHUNK_LEN
		var s_end := minf(float(ch + 1) * CHUNK_LEN, total_len)
		var n_rows := maxi(2, int(ceil((s_end - s_start) / STEP_S)) + 1)

		var pos := PackedVector3Array()
		var uv := PackedVector2Array()
		var col := PackedColorArray()
		var idx := PackedInt32Array()
		pos.resize(n_rows * n_across)
		uv.resize(n_rows * n_across)
		col.resize(n_rows * n_across)

		for j in n_rows:
			var s := lerpf(s_start, s_end, float(j) / float(n_rows - 1))
			var f := _river.frame_at(s)
			var c_pos: Vector3 = f["pos"]
			var side: Vector3 = f["side"]
			var hw := _half_width_at(s)
			var wy := _water_y_at(s)

			for i in n_across:
				var frac: float = ACROSS_SAMPLES[i]
				# Non-linear lateral placement scaled so +/-1.0 reaches CORRIDOR_HALF_EXTENT
				var d := signf(frac) * (hw * minf(absf(frac) / 0.24, 1.0)
					+ maxf(0.0, (absf(frac) - 0.24) / 0.76) * (CORRIDOR_HALF_EXTENT - hw))
				var dy := _bed_offset(s, d, hw)
				var wp := Vector3(c_pos.x + side.x * d, wy + dy, c_pos.z + side.z * d)
				var k := j * n_across + i
				pos[k] = wp
				uv[k] = Vector2(d * 0.08, s * 0.08)

				# terrain.gdshader: pebbles on bed/waterline, lush green meadow benches, pine-forest slopes
				var bar := 1.0 - smoothstep(-1.5, 2.2, dy)
				var forest := smoothstep(14.0, 44.0, dy) * clampf(0.45 + 0.55 * sin(s * 0.013 + d * 0.029), 0.0, 1.0)
				col[k] = Color(bar, 0.0, forest, 1.0)

		for j in n_rows - 1:
			for i in n_across - 1:
				var a := j * n_across + i
				var b := a + 1
				var c := (j + 1) * n_across + i
				var d := c + 1
				# Godot front-face winding is CLOCKWISE from above: (c - a) x (b - a) points +Y
				var nrm := (pos[c] - pos[a]).cross(pos[b] - pos[a])
				if nrm.y >= 0.0:
					idx.append_array([a, b, c, b, d, c])
				else:
					idx.append_array([a, c, b, b, c, d])

		# Compute smooth vertex normals
		var nrm_acc := PackedVector3Array()
		nrm_acc.resize(pos.size())
		var ti := 0
		while ti < idx.size():
			var ia := idx[ti]
			var ib := idx[ti + 1]
			var ic := idx[ti + 2]
			var fn := (pos[ic] - pos[ia]).cross(pos[ib] - pos[ia])
			if fn.y < 0.0:
				fn = -fn
			nrm_acc[ia] += fn
			nrm_acc[ib] += fn
			nrm_acc[ic] += fn
			ti += 3
		for k in nrm_acc.size():
			var n := nrm_acc[k]
			nrm_acc[k] = n.normalized() if n.length_squared() > 1e-8 else Vector3.UP

		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = pos
		arrays[Mesh.ARRAY_NORMAL] = nrm_acc
		arrays[Mesh.ARRAY_TEX_UV] = uv
		arrays[Mesh.ARRAY_COLOR] = col
		arrays[Mesh.ARRAY_INDEX] = idx

		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var mi := MeshInstance3D.new()
		mi.name = "TerrainChunk_%d" % ch
		mi.mesh = mesh
		mi.material_override = tmat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		parent.add_child(mi)

		var body := StaticBody3D.new()
		body.name = "TerrainBody_%d" % ch
		body.collision_layer = 1
		var shape := ConcavePolygonShape3D.new()
		shape.backface_collision = true
		var faces := PackedVector3Array()
		faces.resize(idx.size())
		for fi in idx.size():
			faces[fi] = pos[idx[fi]]
		shape.set_faces(faces)
		var cs := CollisionShape3D.new()
		cs.shape = shape
		body.add_child(cs)
		mi.add_child(body)


func _build_landmarks(curve: Curve3D) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 509030
	var total_len := curve.get_baked_length()
	var chunk_span := total_len / float(LANDMARK_CHUNKS)

	# Conifers split into 10 spatial MultiMesh chunks for frustum culling + range fade
	var tree_mesh: Mesh = load("res://examples/shared/conifer.res")
	var tree_mat: Material = load("res://examples/shared/tree_material.tres")
	var tree_buckets: Array = []
	tree_buckets.resize(LANDMARK_CHUNKS)
	for c in LANDMARK_CHUNKS:
		tree_buckets[c] = [] as Array[Transform3D]
	for _i in 1150:
		var s := rng.randf_range(0.0, total_len)
		var f := _river.frame_at(s)
		var hw := _half_width_at(s)
		var wy := _water_y_at(s)
		var side_sgn := -1.0 if rng.randf() < 0.5 else 1.0
		var bank_off := rng.randf_range(6.0, 185.0)
		var d := side_sgn * (hw + bank_off)
		var dy := _bed_offset(s, d, hw)
		var dy2 := _bed_offset(s, d + side_sgn * 3.0, hw)
		if dy < 1.2 or absf(dy2 - dy) / 3.0 > 1.15:
			continue
		var c_pos: Vector3 = f["pos"]
		var side: Vector3 = f["side"]
		var sc := rng.randf_range(1.0, 2.25)
		var b := Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3(sc, sc * rng.randf_range(0.9, 1.2), sc))
		var ci := clampi(int(s / chunk_span), 0, LANDMARK_CHUNKS - 1)
		(tree_buckets[ci] as Array[Transform3D]).append(
			Transform3D(b, Vector3(c_pos.x + side.x * d, wy + dy - 0.35, c_pos.z + side.z * d))
		)

	var trees_root := Node3D.new()
	trees_root.name = "ValleyConifers"
	add_child(trees_root)
	for ci in LANDMARK_CHUNKS:
		var bucket: Array[Transform3D] = tree_buckets[ci]
		if bucket.is_empty():
			continue
		var t_mm := MultiMesh.new()
		t_mm.transform_format = MultiMesh.TRANSFORM_3D
		t_mm.mesh = tree_mesh
		t_mm.instance_count = bucket.size()
		for i in bucket.size():
			t_mm.set_instance_transform(i, bucket[i])
		var t_mmi := MultiMeshInstance3D.new()
		t_mmi.name = "Conifers_%d" % ci
		t_mmi.multimesh = t_mm
		t_mmi.material_override = tree_mat
		t_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		t_mmi.visibility_range_end = 700.0 if OS.has_feature("web") else 1150.0
		t_mmi.visibility_range_end_margin = 180.0
		t_mmi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
		trees_root.add_child(t_mmi)

	# Shore & canyon boulders split into 10 chunks, skipped in planar mirror pass (layer 19)
	var rock_mesh: Mesh = load("res://examples/shared/rock_0.res")
	var rock_buckets: Array = []
	rock_buckets.resize(LANDMARK_CHUNKS)
	for c in LANDMARK_CHUNKS:
		rock_buckets[c] = [] as Array[Transform3D]
	for _i in 460:
		var s := rng.randf_range(0.0, total_len)
		var f := _river.frame_at(s)
		var hw := _half_width_at(s)
		var wy := _water_y_at(s)
		var side_sgn := -1.0 if rng.randf() < 0.5 else 1.0
		var d := side_sgn * (hw + rng.randf_range(-4.0, 20.0))
		var dy := _bed_offset(s, d, hw)
		var c_pos: Vector3 = f["pos"]
		var side: Vector3 = f["side"]
		var sc := rng.randf_range(1.0, 3.8)
		var b := Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3(sc * rng.randf_range(0.8, 1.3), sc * rng.randf_range(0.5, 0.9), sc))
		var ci := clampi(int(s / chunk_span), 0, LANDMARK_CHUNKS - 1)
		(rock_buckets[ci] as Array[Transform3D]).append(
			Transform3D(b, Vector3(c_pos.x + side.x * d, wy + dy - 0.35 * sc, c_pos.z + side.z * d))
		)

	var rocks_root := Node3D.new()
	rocks_root.name = "ValleyBoulders"
	add_child(rocks_root)
	for ci in LANDMARK_CHUNKS:
		var rbucket: Array[Transform3D] = rock_buckets[ci]
		if rbucket.is_empty():
			continue
		var r_mm := MultiMesh.new()
		r_mm.transform_format = MultiMesh.TRANSFORM_3D
		r_mm.mesh = rock_mesh
		r_mm.instance_count = rbucket.size()
		for i in rbucket.size():
			r_mm.set_instance_transform(i, rbucket[i])
		var r_mmi := MultiMeshInstance3D.new()
		r_mmi.name = "Boulders_%d" % ci
		r_mmi.multimesh = r_mm
		r_mmi.layers = MIRROR_SKIP_LAYER
		r_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		r_mmi.visibility_range_end = 550.0
		r_mmi.visibility_range_end_margin = 80.0
		r_mmi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
		rocks_root.add_child(r_mmi)


func _build_logs(curve: Curve3D) -> void:
	var log_sc: PackedScene = load("res://examples/shared/log.tscn")
	if log_sc == null:
		return
	var spots := [
		[460.0, -8.0], [510.0, 12.0], [1680.0, -14.0],
		[2940.0, -10.0], [3080.0, 16.0], [4200.0, 8.0],
	]
	for sp in spots:
		var s: float = sp[0]
		var f := _river.frame_at(s)
		var lg := log_sc.instantiate() as Node3D
		add_child(lg)
		var p: Vector3 = f["pos"] + (f["side"] as Vector3) * float(sp[1]) + Vector3.UP * 0.25
		lg.global_position = p
		lg.scale = Vector3.ONE * 1.6


func _jump_preset(idx: int) -> void:
	if _cam == null or _river == null:
		return
	_active_preset = clampi(idx, 0, PRESETS.size() - 1)
	var pr: Array = PRESETS[_active_preset]
	var s: float = pr[2]
	var side_m: float = pr[3]
	var h_above: float = pr[4]
	var look_s: float = clampf(s + float(pr[5]), 0.0, RIVER_LENGTH - 1.0)
	var look_side: float = pr[6]
	var f0 := _river.frame_at(s)
	var f1 := _river.frame_at(look_s)
	var eye: Vector3 = f0["pos"] + (f0["side"] as Vector3) * side_m + Vector3.UP * h_above
	var tgt: Vector3 = f1["pos"] + (f1["side"] as Vector3) * look_side
	_cam.global_position = eye
	_cam.look_at(tgt)
	_cam.set("_yaw", _cam.rotation.y)
	_cam.set("_pitch", _cam.rotation.x)


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	match (event as InputEventKey).keycode:
		KEY_F1: _jump_preset(0)
		KEY_F2: _jump_preset(1)
		KEY_F3: _jump_preset(2)
		KEY_F4: _jump_preset(3)
		KEY_F5: _jump_preset(4)
		KEY_F6: _jump_preset(5)


func _process(delta: float) -> void:
	_hud_accum += delta
	if _hud_accum < 0.12 or _hud == null or _cam == null or _river == null:
		return
	_hud_accum = 0.0
	var mgr := get_tree().root.get_node_or_null("WaterManager")
	var cp := _cam.global_position
	var s_cam := _river.curve.get_closest_offset(_river.to_local(cp))
	var hw := _half_width_at(s_cam)
	var wy := _water_y_at(s_cam)
	var alt := cp.y - wy
	var fwd := -_cam.global_basis.z
	var look_water := cp + fwd * clampf(absf(alt) * 2.4 + 18.0, 20.0, 140.0)
	look_water.y = wy

	var depth := 0.0
	var speed := 0.0
	if mgr != null:
		var q = mgr.query(cp)
		if q.valid:
			depth = q.depth
			speed = q.flow.length()
		else:
			var ql = mgr.query(look_water)
			if ql.valid:
				depth = ql.depth
				speed = ql.flow.length()
	var var_name := "NEXTGEN"
	if _river.style != null:
		var_name = ["REALISTIC", "STYLIZED", "FLOW_TEXTURES", "NEXTGEN"][_river.style.shader_variant]
	var pol_v := _river.style.nextgen_polarizer if _river.style != null else 0.0
	var lines := PackedStringArray([
		"View: %s" % PRESETS[_active_preset][1],
		"km %.2f / 5.00   width: %.0f m   depth: %.1f m" % [s_cam / 1000.0, hw * 2.0, depth],
		"flow: %.2f m/s   alt: %.1f m   FPS: %d" % [speed, alt, Engine.get_frames_per_second()],
		"variant: %s   polarizer: %.2f" % [var_name, pol_v],
		"F1 shoals  F2 meander  F3 30m gorge  F4 low  F5 reef  F6 aerial",
	])
	_hud.text = "\n".join(lines)
