# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Records interactivity and additional style comparisons for CURRENT (FLOW_TEXTURES)
## vs NEW (NEXTGEN) into tools/clips/nextgen_showcase/<side>/<shot>/ at 1280x720 @ 30 fps.
##
## Usage:
##   godot --path . res://tools/record_nextgen_showcase.tscn --resolution 1280x720 --fixed-fps 30 \
##     -- side=old|new [group=interactivity|styles|all] [only=shot,shot] [still=1]

const FPS := 30.0
const OUT := Vector2i(1280, 720)
const EX := "res://examples/"

const INTERACTIVITY_SHOTS := ["wade", "shove", "carry", "fall", "rain", "polarizer"]
const STYLE_SHOTS := ["spring", "clear_mountain", "lowland", "peat", "muddy", "flow_surge"]

var _side := "new"
var _group := "all"
var _only: PackedStringArray = []
var _still := false

var _demo: Node3D
var _player: CharacterBody3D
var _yaw := 0.0
var _pitch := 0.0
var _view_set := false


func _ready() -> void:
	process_physics_priority = -100
	process_priority = -100
	for a in OS.get_cmdline_user_args():
		if a.begins_with("side="):
			_side = a.substr(5)
		elif a.begins_with("group="):
			_group = a.substr(6)
		elif a.begins_with("only="):
			_only = a.substr(5).split(",")
		elif a == "still=1":
			_still = true
	_run.call_deferred()


func _physics_process(_delta: float) -> void:
	_hold_view()


func _process(_delta: float) -> void:
	_hold_view()


func _hold_view() -> void:
	if not _view_set or _player == null or not is_instance_valid(_player):
		return
	_player.set("_yaw", _yaw)
	_player.set("_pitch", _pitch)
	_player.rotation.y = _yaw
	var piv := _player.get_node_or_null("CameraPivot") as Node3D
	if piv != null:
		piv.rotation.x = _pitch


func _key(code: Key, down: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.physical_keycode = code
	ev.pressed = down
	Input.parse_input_event(ev)


func _tap(code: Key) -> void:
	_key(code, true)
	await get_tree().process_frame
	_key(code, false)


func _save_frame(dir: String, idx: int) -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	if img.get_size() != OUT:
		img.resize(OUT.x, OUT.y, Image.INTERPOLATE_BILINEAR)
	img.save_jpg("%s/f%04d.jpg" % [dir, idx], 0.92)


func _prep_dir(shot: String) -> String:
	var dir := ProjectSettings.globalize_path("res://tools/clips/nextgen_showcase/%s/%s" % [_side, shot])
	DirAccess.make_dir_recursive_absolute(dir)
	for f in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir + "/" + f)
	return dir


func _wait_save(dir: String, frame_ref: Array, sec: float) -> void:
	var count := 1 if _still else int(round(sec * FPS))
	for i in count:
		await _save_frame(dir, frame_ref[0])
		frame_ref[0] += 1
		if _still:
			return


func _wait_frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _place(river_name: String, s: float, side_m: float, yaw_deg: float, pitch: float) -> void:
	var rv := _demo.get_node(river_name) as WaterRiver
	var f := rv.frame_at(s)
	var pos: Vector3 = rv.global_transform * (f["pos"] + f["side"] * side_m)
	var dir: Vector3 = rv.global_transform.basis * (f["dir"] as Vector3)
	var yaw := atan2(-dir.x, -dir.z) + deg_to_rad(yaw_deg)
	_player.global_position = pos + Vector3.UP * 0.4
	_player.velocity = Vector3.ZERO
	_yaw = yaw
	_pitch = pitch
	_view_set = true
	_hold_view()


func _look(dyaw: float, pitch: float) -> void:
	_yaw += dyaw
	_pitch = pitch
	_hold_view()


func _log_ahead(dist: float, across := true, side_off := 0.0) -> RigidBody3D:
	var lg: RigidBody3D = load("res://examples/shared/log.tscn").instantiate()
	_demo.add_child(lg)
	var yaw: float = _player.get("_yaw")
	var fwd := Vector3(-sin(yaw), 0.0, -cos(yaw))
	var at := _player.global_position + fwd * dist + Vector3(-fwd.z, 0.0, fwd.x) * side_off
	var mgr := get_tree().root.get_node("WaterManager")
	var h: float = mgr.get_height(at)
	if is_nan(h):
		h = at.y
	lg.global_transform = Transform3D(Basis(Vector3.UP, yaw + (PI * 0.5 if across else 0.0)),
		Vector3(at.x, h + 0.1, at.z))
	return lg


func _apply_demo_variant(variant: int) -> void:
	for body_name in ["Stream", "Outlet", "Pond"]:
		var b := _demo.get_node_or_null(body_name)
		if b == null:
			continue
		var cur: WaterStyle = b.get("style")
		var st: WaterStyle = cur.duplicate() if cur != null else load("res://addons/flowing_water/styles/clear_mountain.tres").duplicate()
		st.shader_variant = variant
		b.set("style", st)


func _reset_env(mgr: Node) -> void:
	mgr.quality = 3
	mgr.rain_intensity = 0.0
	mgr.rain_ripples = 0.0
	mgr.storm_turbidity = 0.0
	mgr.water_time = 20.0


func _record_demo_shot(shot: String) -> void:
	var t_start := Time.get_ticks_msec()
	var mgr := get_tree().root.get_node("WaterManager")
	_reset_env(mgr)
	_demo = load(EX + "demo/demo.tscn").instantiate()
	add_child(_demo)
	var ui := _demo.get_node_or_null("UI") as CanvasLayer
	if ui != null:
		ui.visible = false
	_player = _demo.get_node("Player") as CharacterBody3D
	var variant := WaterStyle.Variant.NEXTGEN if _side == "new" else WaterStyle.Variant.FLOW_TEXTURES
	_apply_demo_variant(variant)

	await _wait_frames(30)
	mgr.water_time = 20.0
	var dir := _prep_dir(shot)
	var fr := [0]

	match shot:
		"wade":
			_place("Stream", 50.0, 0.3, 180.0, -0.15)
			await _wait_frames(20)
			_key(KEY_W, true)
			await _wait_save(dir, fr, 4.5)
			_key(KEY_W, false)
		"shove":
			_place("Stream", 47.0, 0.0, 0.0, -0.5)
			await _wait_frames(10)
			_log_ahead(2.6, true, 0.15)
			await _wait_frames(20)
			await _wait_save(dir, fr, 0.5)
			if not _still:
				_key(KEY_SHIFT, true)
				_key(KEY_W, true)
				await _wait_save(dir, fr, 1.0)
				_key(KEY_W, false)
				_key(KEY_SHIFT, false)
				await _wait_save(dir, fr, 3.0)
		"carry":
			_place("Outlet", 6.0, -0.4, 0.0, -0.7)
			await _wait_frames(10)
			_log_ahead(1.7, false, 0.55)
			await _wait_frames(20)
			await _wait_save(dir, fr, 0.5)
			if not _still:
				await _tap(KEY_E)
				await _wait_save(dir, fr, 0.45)
				for k in 12:
					_look(0.0, lerpf(-0.7, -0.42, float(k + 1) / 12.0))
					await _save_frame(dir, fr[0])
					fr[0] += 1
				await _wait_save(dir, fr, 0.4)
				await _tap(KEY_F)
				await _wait_save(dir, fr, 2.75)
		"fall":
			_place("Stream", 37.0, 0.0, 180.0, -0.12)
			await _wait_frames(20)
			if _still:
				_key(KEY_W, true)
				await _wait_frames(22)
				_key(KEY_W, false)
				await _wait_frames(8)
				_look(0.65, -0.12)
				await _wait_save(dir, fr, 0.1)
			else:
				_key(KEY_W, true)
				await _wait_save(dir, fr, 0.75)
				_key(KEY_W, false)
				await _wait_save(dir, fr, 0.3)
				for k in 45:
					_look(0.9 / 45.0, -0.12)
					await _save_frame(dir, fr[0])
					fr[0] += 1
				await _wait_save(dir, fr, 1.0)
				_key(KEY_S, true)
				await _wait_save(dir, fr, 0.5)
				_key(KEY_S, false)
				await _wait_save(dir, fr, 0.95)

	_view_set = false
	_player = null
	_demo.queue_free()
	_demo = null
	print("%s %s: %d frames in %.1f s" % [_side, shot, fr[0], (Time.get_ticks_msec() - t_start) / 1000.0])
	await _wait_frames(4)


func _river_eye(river: WaterRiver, v: Array) -> Array:
	var f := river.frame_at(v[0])
	var look: Vector3 = river.global_transform * (river.frame_at(v[3])["pos"] as Vector3)
	return [river.global_transform * (f["pos"] + f["side"] * float(v[1])) + Vector3.UP * float(v[2]), look]


func _record_cam_shot(shot: String) -> void:
	var t_start := Time.get_ticks_msec()
	var mgr := get_tree().root.get_node("WaterManager")
	_reset_env(mgr)

	var scene_name := "08_flow_textures"
	var body_name := "River"
	var style_name := "clear_mountain"
	var sec := 4.0
	var is_pond := false
	var from_spec := [47.0, 1.4, 1.7, 57.0]
	var to_spec := [48.5, 1.2, 1.6, 58.5]
	var rain := 0.0
	var wind := 0.65
	var flow_mul := 1.0
	var force_nextgen := false
	var polarizer := 0.0

	match shot:
		"rain":
			style_name = "rapids"
			sec = 4.5
			from_spec = [62.0, -1.5, 1.7, 50.0]
			to_spec = [59.5, -1.1, 1.5, 48.0]
			rain = 1.0
		"polarizer":
			scene_name = "02_pond"
			body_name = "Pond"
			style_name = "clear_mountain"
			is_pond = true
			sec = 4.5
			from_spec = [10.5, 2.2, 8.0, -1.5, 0.0, -1.5]
			to_spec = [8.5, 1.9, 6.5, -1.5, 0.0, -1.5]
			force_nextgen = true
			polarizer = 0.90 if _side == "new" else 0.0
		"spring":
			style_name = "spring"
			sec = 4.0
		"clear_mountain":
			style_name = "clear_mountain"
			sec = 4.0
		"lowland":
			scene_name = "07_lowland_river"
			body_name = "River"
			style_name = "lowland"
			sec = 4.5
			from_spec = [35.0, 2.2, 2.2, 52.0]
			to_spec = [40.0, 1.8, 2.0, 57.0]
		"peat":
			style_name = "peat"
			sec = 4.0
		"muddy":
			style_name = "muddy"
			sec = 4.0
		"flow_surge":
			style_name = "rapids"
			sec = 4.5
			from_spec = [62.5, -1.5, 1.7, 50.0]
			to_spec = [59.5, -1.0, 1.5, 48.0]
			flow_mul = 1.6

	var scene: Node = load(EX + scene_name + ".tscn").instantiate()
	add_child(scene)
	for c in scene.get_children():
		if c is CanvasLayer or c is CharacterBody3D or c is RigidBody3D:
			c.visible = false
			c.process_mode = Node.PROCESS_MODE_DISABLED

	var body: Node3D = scene.get_node(body_name)
	var st: WaterStyle = load("res://addons/flowing_water/styles/%s.tres" % style_name).duplicate()
	if force_nextgen:
		st.shader_variant = WaterStyle.Variant.NEXTGEN
		st.nextgen_polarizer = polarizer
	else:
		st.shader_variant = WaterStyle.Variant.NEXTGEN if _side == "new" else WaterStyle.Variant.FLOW_TEXTURES
	body.set("style", st)
	if is_pond:
		body.set("wind_ripples", wind)

	if rain > 0.0:
		mgr.rain_intensity = rain
		mgr.rain_ripples = rain
		mgr.storm_turbidity = 0.45

	var cam := Camera3D.new()
	cam.fov = 60.0
	add_child(cam)
	cam.make_current()

	var from: Array
	var to: Array
	if is_pond:
		from = [Vector3(from_spec[0], from_spec[1], from_spec[2]), Vector3(from_spec[3], from_spec[4], from_spec[5])]
		to = [Vector3(to_spec[0], to_spec[1], to_spec[2]), Vector3(to_spec[3], to_spec[4], to_spec[5])]
	else:
		from = _river_eye(body as WaterRiver, from_spec)
		to = _river_eye(body as WaterRiver, to_spec)
	cam.global_position = from[0]
	cam.look_at(from[1])

	for i in 15:
		await get_tree().physics_frame
	if flow_mul != 1.0 and body is WaterRiver:
		var rv := body as WaterRiver
		rv.discharge *= flow_mul
		rv.bake_segments_blocking()
	await _wait_frames(45)
	mgr.water_time = 20.0

	var dir := _prep_dir(shot)
	var n := 1 if _still else int(round(sec * FPS))
	for k in n:
		var t := smoothstep(0.0, 1.0, float(k) / maxf(n - 1, 1))
		cam.global_position = (from[0] as Vector3).lerp(to[0], t)
		cam.look_at((from[1] as Vector3).lerp(to[1], t))
		await _save_frame(dir, k)

	print("%s %s: %d frames in %.1f s" % [_side, shot, n, (Time.get_ticks_msec() - t_start) / 1000.0])
	cam.queue_free()
	scene.queue_free()
	await _wait_frames(4)


func _run() -> void:
	get_window().mode = Window.MODE_WINDOWED
	get_window().size = OUT
	get_window().always_on_top = true

	var list: Array = []
	if _group == "interactivity":
		list = INTERACTIVITY_SHOTS
	elif _group == "styles":
		list = STYLE_SHOTS
	else:
		list = INTERACTIVITY_SHOTS + STYLE_SHOTS

	for shot in list:
		if not _only.is_empty() and not _only.has(shot):
			continue
		if shot in ["wade", "shove", "carry", "fall"]:
			await _record_demo_shot(shot)
		else:
			await _record_cam_shot(shot)

	get_tree().quit()
