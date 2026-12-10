# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node
## Close-up views of bodies in 03_waterfall's sheet, from eye level in the
## pool, for comparing how the fall parts around them. Touches nothing
## inside the addon, so it runs against any version of it.
## Writes tools/shots/<prefix>_{ledge,post,slab,leaving}.png.
## Run: godot --path . res://tools/fall_flux_shots.tscn --resolution 1280x800 --fixed-fps 60 -- prefix=after


class Blocker extends Node3D:
	var height := 1.8
	var radius := 0.3

	func _ready() -> void:
		add_to_group(&"flowing_water_fall_blockers")
		var mesh := MeshInstance3D.new()
		var cap := CapsuleMesh.new()
		cap.radius = radius
		cap.height = maxf(height, radius * 2.0)
		mesh.mesh = cap
		mesh.position.y = height * 0.5
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(0.75, 0.3, 0.2)
		mesh.material_override = mat
		add_child(mesh)

	func fall_blocker_shapes() -> Array:
		var p := global_position
		return [[p, p.y + height, radius]]


var _scene: Node3D
var _cam: Camera3D
var _prefix := "flux"


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("prefix="):
			_prefix = a.trim_prefix("prefix=")
	_scene = load("res://examples/03_waterfall.tscn").instantiate()
	add_child(_scene)
	var ui := _scene.get_node_or_null("UI")
	if ui != null:
		ui.visible = false
	_cam = Camera3D.new()
	_cam.fov = 60.0
	add_child(_cam)
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _shot(name: String) -> void:
	await _frames(2)
	var img := get_viewport().get_texture().get_image()
	img.save_png("res://tools/shots/%s_%s.png" % [_prefix, name])
	print("shot: tools/shots/%s_%s.png" % [_prefix, name])


func _run() -> void:
	await _frames(60)
	var rv := _scene.get_node("Stream") as WaterRiver
	rv._update_falls()
	var f: Array = rv._falls[0]
	var lip_y: float = f[2]
	var foot_y: float = f[3]
	var drop := lip_y - foot_y
	var line := rv._fall_line(0)
	var dir: Vector3 = line[0][1]
	var side: Vector3 = line[0][2]
	print("fall: drop %.2f m, half width %.2f m" % [drop, line[0][3]])
	var gt := rv.global_transform
	# where the sheet's centre line is `below` metres under the lip
	var at := func(below: float) -> Vector3:
		for e: Array in line:
			if (e[0] as Vector3).y <= lip_y - below:
				return e[0]
		return line[line.size() - 1][0]
	var foot: Vector3 = at.call(drop)
	# eye level in the pool, a few metres out and a little to one side
	var eye := gt * (Vector3(foot.x, foot_y, foot.z) + Vector3(dir.x, 0, dir.z).normalized() * 4.2 + side * 0.9) + Vector3.UP * 1.6
	_cam.global_position = eye
	_cam.look_at(gt * Vector3(foot.x, foot_y + drop * 0.5, foot.z))
	_cam.make_current()

	# someone standing on a ledge behind the sheet: it meets their head
	var c: Vector3 = at.call(drop * 0.3)
	var b := Blocker.new()
	_scene.add_child(b)
	b.global_position = gt * Vector3(c.x, c.y - 1.75, c.z)
	await _frames(150)
	await _shot("ledge")
	b.queue_free()
	await _frames(120)

	# a thin post up through the sheet, off centre
	c = at.call(drop * 0.2)
	b = Blocker.new()
	b.radius = 0.12
	b.height = c.y - foot_y + 0.3
	_scene.add_child(b)
	b.global_position = gt * (Vector3(c.x, foot_y, c.z) - side * 0.5)
	await _frames(150)
	await _shot("post")
	b.queue_free()
	await _frames(120)

	# something wide high in the sheet
	c = at.call(drop * 0.25)
	b = Blocker.new()
	b.radius = 0.55
	b.height = 1.1
	_scene.add_child(b)
	b.global_position = gt * Vector3(c.x, c.y - 1.0, c.z)
	await _frames(150)
	await _shot("slab")
	# it goes: the parted water travels down
	b.visible = false
	b.remove_from_group(&"flowing_water_fall_blockers")
	await _frames(13)
	await _shot("leaving")
	get_tree().quit(0)
