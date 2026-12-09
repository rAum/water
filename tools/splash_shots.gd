# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node
## Splash look-dev through the demo's own player camera: drops the player
## into the water from a height, or runs them through it, and saves frames
## right after the splash. Writes tools/shots/<name>_<k>.png.
## Run: godot --path . res://tools/splash_shots.tscn --resolution 1280x800 -- \
##        drop=name:x,y,z:yaw_deg:pitch:height   (fall into the water)
##        run=name:River:s:side:yaw_deg:pitch:secs (hold Shift+W)
## [frames=4] [gap=0.1]

var _demo: Node


func _ready() -> void:
	_demo = load("res://examples/demo/demo.tscn").instantiate()
	add_child(_demo)
	var jobs: Array = []
	var frames := 4
	var gap := 0.1
	for a in OS.get_cmdline_user_args():
		if a.begins_with("drop=") or a.begins_with("run="):
			jobs.append(a)
		elif a.begins_with("frames="):
			frames = int(a.substr(7))
		elif a.begins_with("gap="):
			gap = float(a.substr(4))
	_run.call_deferred(jobs, frames, gap)


func _key(code: Key, down: bool) -> void:
	var ev := InputEventKey.new()
	ev.physical_keycode = code
	ev.keycode = code
	ev.pressed = down
	Input.parse_input_event(ev)


func _shoot(name: String, frames: int, gap: float) -> void:
	for k in frames:
		await get_tree().process_frame
		var img := get_viewport().get_texture().get_image()
		var path := "res://tools/shots/%s_%d.png" % [name, k]
		img.save_png(path)
		print("shot: ", path)
		await get_tree().create_timer(gap).timeout


func _run(jobs: Array, frames: int, gap: float) -> void:
	for i in 60:
		await get_tree().process_frame
	var p := _demo.get_node("Player") as CharacterBody3D
	var pivot := p.get_node("CameraPivot") as Node3D
	var inter: WaterInteractor = null
	for c in p.find_children("*", "WaterInteractor", true, false):
		inter = c
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://tools/shots"))
	for job: String in jobs:
		var kind := job.split("=")[0]
		var parts := job.split("=")[1].split(":")
		var yaw: float
		var pos: Vector3
		var pitch: float
		if kind == "drop":
			var c := parts[1].split(",")
			pos = Vector3(float(c[0]), float(c[1]), float(c[2]))
			yaw = deg_to_rad(float(parts[2]))
			pitch = float(parts[3])
		else:
			var rv := _demo.get_node(String(parts[1])) as WaterRiver
			var f := rv.frame_at(float(parts[2]))
			pos = rv.global_transform * (f["pos"] + f["side"] * float(parts[3]))
			var dir: Vector3 = rv.global_transform.basis * (f["dir"] as Vector3)
			yaw = atan2(-dir.x, -dir.z) + deg_to_rad(float(parts[4]))
			pitch = float(parts[5])
		p.global_position = pos + Vector3.UP * 0.4
		p.velocity = Vector3.ZERO
		p.rotation.y = yaw
		p.set("_yaw", yaw)
		pivot.rotation.x = pitch
		p.set("_pitch", pitch)
		await get_tree().create_timer(1.5).timeout
		if kind == "drop":
			# lift the player out of the water and let them fall in
			var mgr := get_tree().root.get_node("WaterManager")
			var q = mgr.query(p.global_position)
			p.global_position.y = q.height + float(parts[4])
			p.velocity = Vector3.ZERO
			# (let the interactor notice it is out of the water first)
			for i in 3:
				await get_tree().physics_frame
			var t := 0.0
			while (inter == null or not inter.in_water) and t < 4.0:
				await get_tree().physics_frame
				t += get_physics_process_delta_time()
			print("%s: in water=%s after %.2f s, speed %.1f m/s" % [parts[0], inter != null and inter.in_water, t, p.velocity.length()])
			await get_tree().create_timer(0.05).timeout
		else:
			_key(KEY_SHIFT, true)
			_key(KEY_W, true)
			await get_tree().create_timer(float(parts[6])).timeout
		await _shoot(parts[0], frames, gap)
		_key(KEY_W, false)
		_key(KEY_SHIFT, false)
	get_tree().quit()
