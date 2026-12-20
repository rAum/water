# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Renders the gallery to experiments/waterfalls/shots/.
##   godot --path . res://experiments/waterfalls/shots.tscn --resolution 1600x900 -- \
##     scene=01_height_x_flow flags=0 [thickness=1] [reach=0.3] [fill=0] [pool=0] [veil=0] tag=before [bays=1,5] [view=front|side|lip|lip2|eye|behind|top|all]

func _ready() -> void:
	var o := {"scene": "01_height_x_flow", "flags": "-1", "tag": "x", "bays": "", "view": "front", "thickness": "1", "reach": "-1", "fill": "1", "pool": "1", "veil": "1"}
	for a in OS.get_cmdline_user_args():
		var kv := a.split("=")
		o[kv[0]] = kv[1]
	var root: Node3D = load("res://experiments/waterfalls/%s.tscn" % o["scene"]).instantiate()
	add_child(root)
	if int(o["flags"]) >= 0:
		root.set_model(int(o["flags"]))
	if o["pool"] == "0":
		root.set_pool(false)
	if float(o["reach"]) >= 0.0:
		root.set_reach(float(o["reach"]))
	for r in root.rivers():
		r.set("fall_thickness", float(o["thickness"]))
		r.set("fall_fill", float(o["fill"]))
		r.set("fall_veil", float(o["veil"]))
	root.set_process(false)
	root.get_node("UI").visible = false
	var cam := Camera3D.new()
	cam.fov = 50.0
	add_child(cam)
	cam.make_current()
	var n := 0
	for r: WaterRiver in root.rivers():
		n += 1
		if o["bays"] != "" and not (str(n) in o["bays"].split(",")):
			continue
		# the neighbouring bays would stand in the way
		for other in root.rivers():
			other.get_parent().visible = other == r
		var h: float = r.curve.get_point_position(1).y
		var foot: float = r.curve.get_point_position(2).z
		var w: float = r.widths[1] * 2.0
		var size := maxf(h + 1.5, w * 0.7 + 1.5)
		for view: String in (["front", "side", "eye", "behind", "top"] if o["view"] == "all" else [o["view"]]):
			var at := Vector3(0, h * 0.48, foot * 0.6)
			var from := Vector3(size * 0.25, h * 0.5 + 0.6, foot + size * 1.15 + 1.0)
			if view == "side":
				from = Vector3(size * 1.0 + w * 0.5, h * 0.55 + 0.8, foot + size * 0.45)
			elif view == "lip":
				# close beside the brink, where the river turns into the fall
				from = Vector3(w * 0.5 + 2.6, h + 0.5, 3.4)
				at = Vector3(w * 0.3, h - 0.3, 0.6)
			elif view == "lip2":
				from = Vector3(-w * 0.5 - 2.6, h + 0.5, 3.4)
				at = Vector3(-w * 0.3, h - 0.3, 0.6)
			elif view == "eye":
				from = Vector3(-w * 0.5 - 0.6, 2.2, foot + 5.0)
				at = Vector3(0, minf(h * 0.5, 4.0), foot * 0.7)
			elif view == "behind":
				# low beside the fall, looking in behind it
				from = Vector3(w * 0.5 + 2.2, 1.5, foot + 1.0)
				at = Vector3(0, 0.2, foot * 0.35)
			elif view == "top":
				from = Vector3(w * 0.5 + 2.0, 5.0, foot + 5.0)
				at = Vector3(0, 0.0, foot * 0.5)
			cam.global_position = r.global_transform * from
			cam.look_at(r.global_transform * at)
			await get_tree().create_timer(3.0).timeout
			await RenderingServer.frame_post_draw
			var path := "res://experiments/waterfalls/shots/%s_%s_%d_%s.png" % [o["tag"], o["scene"].substr(0, 2), n, view]
			get_viewport().get_texture().get_image().save_png(ProjectSettings.globalize_path(path))
			print("shot ", path)
	get_tree().quit()
