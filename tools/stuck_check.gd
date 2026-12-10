# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node
## Tries to get the example player stuck on rocks. For every rock it walks
## the player in from 8 sides, and drops it onto the rock's top, holding W
## and pressing Space; then it turns round and tries to walk away (still
## jumping). A run where the player cannot get 1.5 m away is stuck.
## Exit 1 when any run is stuck.
## Run: godot --headless --path . res://tools/stuck_check.tscn --fixed-fps 60
##      [-- scene=res://... rocks=Rock3,Rock7 verbose=1]

var _player: CharacterBody3D
var _rng := RandomNumberGenerator.new()


func _key(code: Key, pressed: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.physical_keycode = code
	ev.pressed = pressed
	Input.parse_input_event(ev)


func _face(dir: Vector3) -> void:
	var yaw := atan2(-dir.x, -dir.z)
	_player.set("_yaw", yaw)
	_player.rotation.y = yaw


## Holds W for `secs`, pressing Space every 0.4 s when `jump`.
func _walk(secs: float, jump: bool = true) -> void:
	_key(KEY_W, true)
	var t := 0.0
	var next_jump := 0.2
	while t < secs:
		await get_tree().physics_frame
		t += 1.0 / Engine.physics_ticks_per_second
		if jump and t > next_jump:
			_key(KEY_SPACE, true)
			await get_tree().physics_frame
			_key(KEY_SPACE, false)
			next_jump += 0.4
	_key(KEY_W, false)


func _place(pos: Vector3) -> void:
	_player.global_position = pos
	_player.velocity = Vector3.ZERO
	for i in 20:
		await get_tree().physics_frame


## One run: start at `start`, walk along `toward` for `secs`, then away.
## Returns how far the player got from the point where the first leg ended.
func _run(start: Vector3, toward: Vector3, secs: float) -> Dictionary:
	await _place(start)
	_face(toward)
	await _walk(secs)
	var mid := _player.global_position
	var mid_floor := _player.is_on_floor()
	var escaped := 0.0
	var walked := 0.0
	# 8 directions walking, then 8 jumping: stuck only if none of them
	# gets away. Each attempt starts again from where the first leg ended.
	for jump: bool in [false, true]:
		for k in 8:
			var a := TAU * k / 8.0
			await _place(mid + Vector3.UP * 0.02)
			_face(Vector3(cos(a), 0.0, sin(a)))
			await _walk(1.5, jump)
			var p := _player.global_position
			var d := Vector2(p.x - mid.x, p.z - mid.z).length()
			escaped = maxf(escaped, d)
			if not jump:
				walked = maxf(walked, d)
			if escaped > 1.5:
				break
		if escaped > 1.5:
			break
	return {"mid": mid, "escaped": escaped, "walked": walked, "floor": mid_floor}


func _ready() -> void:
	var path := "res://examples/demo/demo.tscn"
	var only := PackedStringArray()
	var verbose := false
	for a in OS.get_cmdline_user_args():
		if a.begins_with("scene="):
			path = a.substr(6)
		elif a.begins_with("rocks="):
			only = a.substr(6).split(",")
		elif a == "verbose=1":
			verbose = true
	var scene: Node = load(path).instantiate()
	add_child(scene)
	_player = scene.get_node("Player")
	for i in 5:
		await get_tree().physics_frame
	var space := _player.get_world_3d().direct_space_state
	var runs := 0
	var stuck := 0
	var trapped := 0
	_rng.seed = 7
	for rock: Node3D in scene.get_node("Rocks").get_children():
		if not only.is_empty() and not only.has(rock.name):
			continue
		var mi := rock.get_node("Mesh") as MeshInstance3D
		var box: AABB = rock.global_transform * (mi.transform * mi.mesh.get_aabb())
		var c := box.get_center()
		var r := maxf(box.size.x, box.size.z) * 0.5
		var starts: Array = []
		for k in 8:
			var a := TAU * k / 8.0
			var off := Vector3(cos(a), 0.0, sin(a)) * (r + 1.2)
			starts.append([c + off, -off.normalized(), 2.5])
		# glancing approaches: aim past the centre, so the body scrapes
		# along the rock or into the gap next to it
		for k in 8:
			var a := _rng.randf() * TAU
			var off := Vector3(cos(a), 0.0, sin(a)) * (r + 0.6 + _rng.randf() * 2.5)
			var aim := (-off).rotated(Vector3.UP, _rng.randf_range(-0.9, 0.9)).normalized()
			starts.append([c + off, aim, 1.0 + _rng.randf() * 3.0])
		starts.append([Vector3(c.x, box.end.y + 0.2, c.z), Vector3(1, 0, 0.3).normalized(), 0.3])
		for s: Array in starts:
			var p: Vector3 = s[0]
			# stand the start on whatever is below it
			var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 4.0, p - Vector3.UP * 30.0, 1)
			var hit := space.intersect_ray(q)
			if hit.is_empty():
				continue
			p.y = hit.position.y + 0.05
			runs += 1
			var res: Dictionary = await _run(p, s[1], s[2])
			if res.escaped < 1.5:
				stuck += 1
				print("STUCK %s at %s (escaped %.2f m, on floor %s)" % [rock.name,
					(res.mid as Vector3).snapped(Vector3.ONE * 0.01), res.escaped, res.floor])
			elif res.walked < 1.5:
				trapped += 1
				print("JUMP-ONLY %s at %s (walking got %.2f m, on floor %s)" % [rock.name,
					(res.mid as Vector3).snapped(Vector3.ONE * 0.01), res.walked, res.floor])
			elif verbose:
				print("ok    %s escaped %.2f m" % [rock.name, res.escaped])
	print("stuck_check: %d of %d runs stuck, %d more only escaped by jumping" % [stuck, runs, trapped])
	get_tree().quit(1 if stuck > 0 else 0)
