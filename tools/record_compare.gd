# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Films the same shots with procedural detail ("old") or with flow textures
## ("new"): same scene, bake, style values, camera path and water clock, only
## WaterStyle.shader_variant differs. One JPEG per frame in
## tools/clips/compare/<side>/<shot>/; tools/make_compare.py joins both sides
## into one split-screen video.
## Run: godot --path . res://tools/record_compare.tscn --resolution 2560x1440 --fixed-fps 60 \
##        -- side=old|new [only=shot,shot] [still=1]

const FPS := 60.0
## Size of the saved frames (YouTube keeps more detail at 1440p than at 1080p).
const OUT := Vector2i(2560, 1440)
const EX := "res://examples/"
## name, scene, river, style, seconds, camera from / to: [metres along, metres
## to the side, metres above the water, metres along it looks at]; options:
## quality, rain, flow (discharge factor, re-baked)
const SHOTS := [
	["rapids", "08_flow_textures", "River", "rapids", 8.0, [63.0, -1.6, 1.7, 50.0], [60.0, -1.2, 1.5, 48.0], {}],
	["narrows", "08_flow_textures", "River", "rapids", 8.0, [27.0, 0.3, 1.9, 38.0], [35.0, -0.6, 1.7, 46.0], {}],
	["boulders", "06_gameplay", "Stream", "clear_mountain", 8.0, [37.5, 0.0, 1.6, 48.0], [38.5, 0.4, 1.4, 48.0], {}],
	["above", "08_flow_textures", "River", "rapids", 7.0, [55.0, 0.0, 6.5, 58.0], [58.0, 0.0, 6.5, 61.0], {}],
	["pool", "08_flow_textures", "River", "rapids", 6.0, [12.0, 2.0, 1.6, 26.0], [15.0, 1.5, 1.5, 29.0], {}],
	["glacial", "08_flow_textures", "River", "glacial", 4.5, [46.5, 1.4, 1.6, 57.0], [47.5, 1.4, 1.6, 58.0], {}],
	["peat", "08_flow_textures", "River", "peat", 4.5, [46.5, 1.4, 1.6, 57.0], [47.5, 1.4, 1.6, 58.0], {}],
	["muddy", "08_flow_textures", "River", "muddy", 4.5, [46.5, 1.4, 1.6, 57.0], [47.5, 1.4, 1.6, 58.0], {}],
	["rain", "08_flow_textures", "River", "rapids", 6.0, [63.0, -1.6, 1.7, 50.0], [62.0, -1.4, 1.7, 49.0], {"rain": 1.0}],
	["fall", "03_waterfall", "Stream", "clear_mountain", 7.0, [46.0, 0.8, 1.6, 36.0], [44.0, 0.4, 1.5, 36.0], {}],
	["deck", "08_flow_textures", "River", "rapids", 4.5, [63.0, -1.6, 1.7, 50.0], [62.0, -1.4, 1.7, 49.0], {"quality": 0}],
	["low", "08_flow_textures", "River", "rapids", 4.5, [63.0, -1.6, 1.7, 50.0], [62.0, -1.4, 1.7, 49.0], {"quality": 1}],
	["flow_half", "08_flow_textures", "River", "rapids", 4.5, [63.0, -1.6, 1.7, 50.0], [62.0, -1.4, 1.7, 49.0], {"flow": 0.5}],
	["flow_more", "08_flow_textures", "River", "rapids", 4.5, [63.0, -1.6, 1.7, 50.0], [62.0, -1.4, 1.7, 49.0], {"flow": 1.6}],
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


func _eye(river: WaterRiver, v: Array) -> Array:
	var f := river.frame_at(v[0])
	var look: Vector3 = river.global_transform * (river.frame_at(v[3])["pos"] as Vector3)
	return [river.global_transform * (f["pos"] + f["side"] * float(v[1])) + Vector3.UP * float(v[2]), look]


func _run() -> void:
	# (macOS may open the window larger than asked for)
	get_window().mode = Window.MODE_WINDOWED
	get_window().size = OUT
	get_window().always_on_top = true    # a covered window stops drawing
	var mgr := get_tree().root.get_node("WaterManager")
	var cam := Camera3D.new()
	cam.fov = 60.0
	add_child(cam)
	for shot: Array in SHOTS:
		if not _only.is_empty() and not _only.has(shot[0]):
			continue
		var opt: Dictionary = shot[7]
		var t_start := Time.get_ticks_msec()
		var scene: Node = load(EX + shot[1] + ".tscn").instantiate()
		add_child(scene)
		for c in scene.get_children():
			if c is CanvasLayer or c is CharacterBody3D or c is RigidBody3D:
				c.visible = false
				c.process_mode = Node.PROCESS_MODE_DISABLED
		var river := scene.get_node(String(shot[2])) as WaterRiver
		var st: WaterStyle = load("res://addons/flowing_water/styles/%s.tres" % shot[3]).duplicate()
		st.shader_variant = WaterStyle.Variant.FLOW_TEXTURES if _side == "new" else WaterStyle.Variant.REALISTIC
		river.style = st
		mgr.quality = opt.get("quality", 3)
		var rain: float = opt.get("rain", 0.0)
		mgr.rain_intensity = rain
		mgr.rain_ripples = rain
		mgr.storm_turbidity = rain * 0.3
		cam.make_current()
		var from := _eye(river, shot[5])
		var to := _eye(river, shot[6])
		cam.global_position = from[0]
		cam.look_at(from[1])
		for i in 20:
			await get_tree().physics_frame
		if opt.has("flow"):
			river.discharge *= float(opt["flow"])
			river.bake_segments_blocking()
		# spray and foam settle in; both sides start on the same water clock
		for i in 120:
			await get_tree().process_frame
		mgr.water_time = 20.0
		var dir := ProjectSettings.globalize_path("res://tools/clips/compare/%s/%s" % [_side, shot[0]])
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
		print("%s %s: %d frames %s in %.1f s" % [_side, shot[0], n, get_viewport().get_texture().get_size(), (Time.get_ticks_msec() - t_start) / 1000.0])
		scene.queue_free()
		for i in 3:
			await get_tree().process_frame
	get_tree().quit()
