# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Films identical comparison shots with current default ("old": FLOW_TEXTURES)
## vs the new alternative ("new": NEXTGEN).
## Run:
##   godot --path . res://tools/record_nextgen_compare.tscn --resolution 1280x720 --fixed-fps 30 \
##     -- side=old|new [only=shot,shot] [still=1]

const FPS := 30.0
const OUT := Vector2i(1280, 720)
const EX := "res://examples/"

## Each entry:
## [name, scene, body_name, style, seconds, cam_spec_from, cam_spec_to, options]
## For rivers, cam_spec = [s_along, across, height_above, look_s_along]
## For ponds,  cam_spec = [x, y, z, lx, ly, lz] (world coords)
const SHOTS := [
	["rapids", "08_flow_textures", "River", "rapids", 5.0, [63.0, -1.6, 1.7, 50.0], [59.5, -1.0, 1.5, 47.0], {}],
	["narrows", "08_flow_textures", "River", "rapids", 5.0, [28.0, 0.4, 2.1, 39.0], [34.5, -0.5, 1.7, 46.0], {}],
	["boulders", "06_gameplay", "Stream", "clear_mountain", 5.0, [37.5, 0.0, 1.6, 48.0], [39.0, 0.5, 1.4, 49.0], {}],
	["pond", "02_pond", "Pond", "clear_mountain", 5.0, [11.5, 2.6, 8.5, -2.0, 0.0, -2.0], [9.5, 2.2, 7.0, -1.5, 0.0, -1.5], {"pond": true, "wind": 0.65}],
	["waterfall", "03_waterfall", "Stream", "clear_mountain", 5.0, [43.5, -0.4, 1.8, 36.0], [41.8, -0.2, 1.6, 36.0], {}],
	["glacial", "08_flow_textures", "River", "glacial", 4.5, [47.0, 1.4, 1.7, 57.0], [48.5, 1.2, 1.6, 58.5], {}],
	["vortex", "02_pond", "Pond", "clear_mountain", 5.5, [9.2, 4.4, 8.2, -1.8, -0.6, 0.2], [7.8, 3.8, 6.8, -1.5, -0.6, 0.2], {"pond": true, "wind": 0.5, "vortex": true}],
]

var _side := "new"
var _only: PackedStringArray = []
var _still := false


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("side="):
			_side = a.substr(5)
		elif a.begins_with("only="):
			_only = a.substr(5).split(",")
		elif a == "still=1":
			_still = true
	_run.call_deferred()


func _river_eye(river: WaterRiver, v: Array) -> Array:
	var f := river.frame_at(v[0])
	var look: Vector3 = river.global_transform * (river.frame_at(v[3])["pos"] as Vector3)
	return [river.global_transform * (f["pos"] + f["side"] * float(v[1])) + Vector3.UP * float(v[2]), look]


func _run() -> void:
	get_window().mode = Window.MODE_WINDOWED
	get_window().size = OUT
	get_window().always_on_top = true
	var mgr := get_tree().root.get_node("WaterManager")
	var cam := Camera3D.new()
	cam.fov = 60.0
	add_child(cam)
	for shot: Array in SHOTS:
		if not _only.is_empty() and not _only.has(shot[0]):
			continue
		var opt: Dictionary = shot[7]
		var is_pond: bool = opt.get("pond", false)
		var use_vortex: bool = opt.get("vortex", false)
		var t_start := Time.get_ticks_msec()
		var scene: Node = load(EX + shot[1] + ".tscn").instantiate()
		add_child(scene)
		for c in scene.get_children():
			if c is CanvasLayer or c is CharacterBody3D:
				c.visible = false
				c.process_mode = Node.PROCESS_MODE_DISABLED
			elif c is RigidBody3D and not use_vortex:
				c.visible = false
				c.process_mode = Node.PROCESS_MODE_DISABLED
		var body: Node3D = scene.get_node(String(shot[2]))
		var st: WaterStyle = load("res://addons/flowing_water/styles/%s.tres" % shot[3]).duplicate()
		st.shader_variant = WaterStyle.Variant.NEXTGEN if _side == "new" else WaterStyle.Variant.FLOW_TEXTURES
		body.set("style", st)
		if is_pond and opt.has("wind"):
			body.set("wind_ripples", float(opt["wind"]))
		var vtx: WaterVortex = null
		if use_vortex and _side == "new":
			vtx = WaterVortex.new()
			vtx.position = Vector3(0.0, 0.0, 0.0)
			vtx.funnel_depth = 2.3
			vtx.radius = 0.78
			vtx.outer_radius = 12.0
			vtx.strength = 1.0
			scene.add_child(vtx)
			# Position logs around the vortex rim so they visibly spiral in
			var log_offsets := [Vector3(-4.2, 0.25, -2.0), Vector3(3.8, 0.25, -3.0), Vector3(0.8, 0.25, 4.4)]
			var li := 0
			for c in scene.get_children():
				if c is RigidBody3D and li < log_offsets.size():
					c.global_position = log_offsets[li]
					c.linear_velocity = Vector3.ZERO
					c.angular_velocity = Vector3.ZERO
					li += 1
		mgr.quality = opt.get("quality", 3)
		mgr.rain_intensity = 0.0
		mgr.rain_ripples = 0.0
		mgr.storm_turbidity = 0.0
		cam.make_current()
		var from: Array
		var to: Array
		if is_pond:
			var a: Array = shot[5]
			var b: Array = shot[6]
			from = [Vector3(a[0], a[1], a[2]), Vector3(a[3], a[4], a[5])]
			to = [Vector3(b[0], b[1], b[2]), Vector3(b[3], b[4], b[5])]
		else:
			from = _river_eye(body as WaterRiver, shot[5])
			to = _river_eye(body as WaterRiver, shot[6])
		cam.global_position = from[0]
		cam.look_at(from[1])
		# Warm up physics, spray, foam and spectral wind texture
		for i in 15:
			await get_tree().physics_frame
		for i in 45:
			await get_tree().process_frame
		mgr.water_time = 20.0
		var dir := ProjectSettings.globalize_path("res://tools/clips/nextgen_compare/%s/%s" % [_side, shot[0]])
		DirAccess.make_dir_recursive_absolute(dir)
		for f in DirAccess.get_files_at(dir):
			DirAccess.remove_absolute(dir + "/" + f)
		var n := 1 if _still else int(float(shot[4]) * FPS)
		for k in n:
			var t := smoothstep(0.0, 1.0, float(k) / maxf(n - 1, 1))
			cam.global_position = (from[0] as Vector3).lerp(to[0], t)
			cam.look_at((from[1] as Vector3).lerp(to[1], t))
			await RenderingServer.frame_post_draw
			var img := get_viewport().get_texture().get_image()
			if img.get_size() != OUT:
				img.resize(OUT.x, OUT.y, Image.INTERPOLATE_BILINEAR)
			img.save_jpg("%s/f%04d.jpg" % [dir, k], 0.92)
		print("%s %s: %d frames in %.1f s" % [_side, shot[0], n, (Time.get_ticks_msec() - t_start) / 1000.0])
		if vtx != null:
			vtx.queue_free()
		scene.queue_free()
		for i in 3:
			await get_tree().process_frame
	get_tree().quit()
