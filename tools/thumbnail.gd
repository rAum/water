# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node
## Renders stills for a YouTube thumbnail: scripted play in an example (the
## real player wading, logs floating), then a free camera rendered through an
## off-screen SubViewport, so the image can be larger than the screen.
## Run (Forward+, deterministic timing):
##   godot --path . res://tools/thumbnail.tscn --resolution 1280x720 --fixed-fps 30 -- \
##       shot=cascade size=3840x2160 out=/abs/dir
## probe=1 prints the rivers' falls and lengths instead.

const FPS := 30.0

var _scene := "res://examples/09_cascade.tscn"
var _shot := "cascade"
var _size := Vector2i(1280, 720)
var _out := ""
var _probe := false

var _root: Node3D
var _player: CharacterBody3D
var _mgr: Node
var _cam: Camera3D        # main viewport: what the addon sees as "the camera"
var _vp: SubViewport
var _vp_cam: Camera3D
var _yaw := 0.0
var _pitch := -0.1


func _ready() -> void:
	process_physics_priority = -100
	process_priority = -100
	for a in OS.get_cmdline_user_args():
		if a.begins_with("shot="):
			_shot = a.substr(5)
		elif a.begins_with("size="):
			var p := a.substr(5).split("x")
			_size = Vector2i(int(p[0]), int(p[1]))
		elif a.begins_with("out="):
			_out = a.substr(4)
		elif a.begins_with("scene="):
			_scene = a.substr(6)
		elif a == "probe=1":
			_probe = true
	get_window().always_on_top = true
	_root = load(_scene).instantiate()
	add_child(_root)
	var ui := _root.get_node_or_null("UI") as CanvasLayer
	if ui != null:
		ui.visible = false
	_player = _root.get_node("Player") as CharacterBody3D
	_mgr = get_tree().root.get_node("WaterManager")
	_mgr.set("quality", 3)
	_mgr.set("sim_focus", _player)
	var pcam := _player.get_node("CameraPivot/Camera") as Camera3D
	_cam = Camera3D.new()
	_cam.fov = 62.0
	_cam.attributes = pcam.attributes
	_cam.compositor = pcam.compositor
	_cam.far = pcam.far
	_root.add_child(_cam)
	_vp = SubViewport.new()
	_vp.size = _size
	_vp.world_3d = get_viewport().world_3d
	_vp.msaa_3d = Viewport.MSAA_4X
	_vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
	_vp.use_taa = false
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_vp.positional_shadow_atlas_size = 8192
	add_child(_vp)
	_vp_cam = Camera3D.new()
	_vp_cam.fov = _cam.fov
	_vp_cam.attributes = pcam.attributes
	_vp_cam.compositor = pcam.compositor
	_vp_cam.far = pcam.far
	_vp.add_child(_vp_cam)
	_run.call_deferred()


func _physics_process(_delta: float) -> void:
	_hold_view()


func _process(_delta: float) -> void:
	_hold_view()
	_vp_cam.global_transform = _cam.global_transform
	_vp_cam.fov = _cam.fov


func _hold_view() -> void:
	_player.set("_yaw", _yaw)
	_player.set("_pitch", _pitch)
	_player.rotation.y = _yaw


func _key(code: Key, down: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.physical_keycode = code
	ev.pressed = down
	Input.parse_input_event(ev)


func _wait(sec: float) -> void:
	for i in maxi(int(sec * FPS), 1):
		await get_tree().process_frame


func _river(name: String) -> WaterRiver:
	return _root.get_node(name) as WaterRiver


## World position s metres along a river, side metres across (+ = right
## looking downstream), at the water's drawn height.
func _at(river: String, s: float, side: float, up := 0.0) -> Vector3:
	var rv := _river(river)
	var f := rv.frame_at(s)
	var p: Vector3 = rv.global_transform * (f["pos"] + f["side"] * side)
	var h: float = _mgr.call("get_height", p)
	if not is_nan(h):
		p.y = h
	return p + Vector3.UP * up


func _downstream(river: String, s: float) -> Vector3:
	var rv := _river(river)
	return (rv.global_transform.basis * (rv.frame_at(s)["dir"] as Vector3)).normalized()


## Puts the player at a point, facing towards a world point.
func _place(pos: Vector3, face: Vector3) -> void:
	_player.global_position = pos + Vector3.UP * 0.4
	_player.velocity = Vector3.ZERO
	var d := face - pos
	_yaw = atan2(-d.x, -d.z)
	_hold_view()


func _log_at(pos: Vector3, yaw: float) -> void:
	var lg: RigidBody3D = load("res://examples/shared/log.tscn").instantiate()
	_root.add_child(lg)
	lg.global_transform = Transform3D(Basis(Vector3.UP, yaw), pos + Vector3.UP * 0.1)


func _aim(from: Vector3, to: Vector3, fov := 62.0) -> void:
	_cam.global_position = from
	_cam.look_at(to, Vector3.UP)
	_cam.fov = fov
	_cam.make_current()


func _grab(name: String) -> void:
	# two frames: the camera move lands, then a frame is drawn with it
	await get_tree().process_frame
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var img := _vp.get_texture().get_image()
	var path := "%s/%s.png" % [_out, name]
	img.save_png(path)
	print("saved ", path, " ", img.get_size())


func _probe_rivers() -> void:
	for n in _root.get_children():
		if n is WaterRiver:
			var rv := n as WaterRiver
			rv.frame_at(0.0)
			print("river %s length %.1f" % [rv.name, rv.curve.get_baked_length()])
			for f: Array in rv.get("_falls"):
				print("  fall s %.1f..%.1f drop %.2f" % [f[0], f[1], f[2] - f[3]])
			var s := float(_arg("from", "0"))
			while s < minf(rv.curve.get_baked_length(), float(_arg("to", "999"))):
				var line := "  s %5.1f half_w %.1f depth:" % [s, rv.width_at_offset(s)]
				for sd in [-2.5, -1.5, -0.5, 0.5, 1.5, 2.5]:
					line += " %5.2f" % float(_mgr.call("get_depth", _at(rv.name, s, sd)))
				print(line)
				s += float(_arg("step", "4"))
	print("player at ", _player.global_position)
	get_tree().quit()


func _run() -> void:
	await _wait(1.5)
	if _probe:
		_probe_rivers()
		return
	DirAccess.make_dir_recursive_absolute(_out)
	match _shot:
		"cascade":
			await _shot_cascade()
		"jump":
			await _shot_jump()
		_:
			print("unknown shot ", _shot)
	get_tree().quit()


## The cascade's lowest pool: the player wades up towards the falls, a log
## floats beside, and the camera is placed around it at heights above the water.
func _shot_cascade() -> void:
	var rv := "Stream"
	var s0 := float(_arg("s", "58"))
	var side := float(_arg("side", "0.5"))
	var target := _at(rv, 40.0, 0.0)
	_place(_at(rv, s0, side), target)
	_cam.make_current()
	await _wait(1.0)
	if _arg("log", "1") == "1":
		_log_at(_at(rv, float(_arg("log_s", "52.5")), float(_arg("log_side", "-1.4"))), _yaw + 0.7)
	_key(KEY_SHIFT, _arg("run", "1") == "1")
	_key(KEY_W, true)
	var walk := float(_arg("walk", "1.0"))
	for k in int(walk * FPS):
		var p := _player.global_position
		var back := Vector3(sin(_yaw), 0.0, cos(_yaw))
		_aim(p + back * 3.0 + Vector3.UP * 2.0, p + Vector3.UP * 0.8)
		await get_tree().process_frame
	var p := _player.global_position
	var wl: float = _mgr.call("get_height", p)
	if is_nan(wl):
		wl = p.y
	var fwd := Vector3(-sin(_yaw), 0.0, -cos(_yaw))
	var right := Vector3(-fwd.z, 0.0, fwd.x)
	var base := Vector3(p.x, wl, p.z)
	print("player s? pos %s water %.2f feet %.2f" % [p, wl, p.y])
	# [name, camera offset (from the player at water level), look offset, fov]
	var poses := [
		["a_back_left", right * -1.6 - fwd * 3.6 + Vector3.UP * 0.9, fwd * 7.0 + Vector3.UP * 1.3, 62.0],
		["b_back_right", right * 1.8 - fwd * 3.6 + Vector3.UP * 0.9, fwd * 7.0 + Vector3.UP * 1.3, 62.0],
		["c_low_back", right * -0.9 - fwd * 2.6 + Vector3.UP * 0.35, fwd * 7.0 + Vector3.UP * 1.5, 68.0],
		["d_high_back", right * -1.0 - fwd * 5.0 + Vector3.UP * 2.6, fwd * 8.0 + Vector3.UP * 0.6, 56.0],
		["e_front_left", right * -2.0 + fwd * 3.0 + Vector3.UP * 0.6, -fwd * 1.0 + Vector3.UP * 0.7, 66.0],
		["f_side_left", right * -3.6 - fwd * 0.6 + Vector3.UP * 0.8, fwd * 4.0 + Vector3.UP * 1.0, 64.0],
	]
	var only := _arg("pose", "")
	for pose: Array in poses:
		if only != "" and not (pose[0] as String).begins_with(only):
			continue
		_aim(base + pose[1], base + pose[2], pose[3])
		await _grab("%s_%s" % [pose[0], _arg("tag", "x")])
	_key(KEY_W, false)


## The cascade's lowest pool, from downstream: the player runs up the pool
## and jumps, logs drop in beside it, and a burst of frames from a fixed
## camera catches the splashes. Camera and look points are in the river's
## frame: s along, side across, height above the water.
func _shot_jump() -> void:
	var rv := "Stream"
	var s_land := float(_arg("s", "53"))
	var side := float(_arg("side", "0.6"))
	var cam_p := _at(rv, s_land + float(_arg("cs", "5.5")), float(_arg("cside", "-1.6")), float(_arg("ch", "1.5")))
	var look_p := _at(rv, s_land - float(_arg("ls", "9")), float(_arg("lside", "0.4")), float(_arg("lh", "1.2")))
	var fov := float(_arg("fov", "60"))
	if _arg("ps", "") != "":
		_place(_at(rv, float(_arg("ps", "0")), float(_arg("pside", "0"))),
			_at(rv, float(_arg("ts", "0")), float(_arg("tside", "0"))))
	else:
		_place(_at(rv, s_land + float(_arg("run_in", "2.5")), side), _at(rv, 40.0, side * 0.5))
	_sun()
	for n in _player.find_children("*", "WaterInteractor", true, false):
		n.set("splash_strength", float(_arg("splash", "1")))
		n.set("wake_strength", float(_arg("wake", "1")))
		n.set("foam_strength", float(_arg("foam", "1")))
	_aim(cam_p, look_p, fov)
	await _wait(1.2)
	_key(KEY_SHIFT, _arg("run", "0") == "1")
	_key(KEY_W, true)
	await _wait(float(_arg("before_jump", "1.2")))
	if _arg("stop", "1") == "1":
		_key(KEY_W, false)
	var drop := float(_arg("drop", "0"))
	if drop > 0.0:
		# off a rock, as it were: lifted above the water, then let fall
		_player.global_position += Vector3.UP * drop
		_player.velocity = Vector3.ZERO
	elif _arg("jump", "1") == "1":
		_key(KEY_SPACE, true)
	var logs := int(_arg("logs", "2"))
	for i in logs:
		var sd := -1.5 if i == 0 else 1.6
		_log_at(_at(rv, s_land - 0.8 - i * 1.3, sd, float(_arg("log_h", "1.8"))), randf() * TAU)
	# logs=: floating already, placed as ls_side pairs "s:side,s:side"
	for spec in _arg("float", "").split(",", false):
		var q := spec.split(":")
		_log_at(_at(rv, float(q[0]), float(q[1])), float(q[2]) if q.size() > 2 else randf() * TAU)
	await get_tree().process_frame
	_key(KEY_SPACE, false)
	var frames := int(float(_arg("burst", "1.4")) * FPS)
	var every := int(_arg("every", "2"))
	await _wait(float(_arg("skip", "0")))
	for k in frames:
		if k % every == 0:
			await _grab("%s_%02d" % [_arg("tag", "j"), k])
		else:
			await get_tree().process_frame
	_key(KEY_W, false)
	_key(KEY_SHIFT, false)


## sun=<yaw deg>,<elevation deg>: turns the scene's sun (yaw 0 = the light
## travels towards -Z). Leaves it alone without the argument.
func _sun() -> void:
	var a := _arg("sun", "")
	if a == "":
		return
	var p := a.split(",")
	for n in _root.find_children("*", "DirectionalLight3D", true, false):
		var l := n as DirectionalLight3D
		l.rotation = Vector3(deg_to_rad(-float(p[1])), deg_to_rad(float(p[0])), 0.0)
		if p.size() > 2:
			l.light_energy *= float(p[2])
		print("sun ", l.name, " ", l.rotation_degrees, " energy ", l.light_energy)
		break


func _arg(key: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with(key + "="):
			return a.substr(key.length() + 1)
	return def
