# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Prints the mesh vertices of a river's centre column around the foot of its
## last fall: where they are, and what the shader gets there.
## Run: godot --path . res://tools/dump_fall_foot.tscn -- scene=res://examples/09_cascade.tscn [river=Stream] [flow=0.36] [fall=-1]


func _ready() -> void:
	var scene_path := "res://examples/09_cascade.tscn"
	var river_name := "Stream"
	var flow := 1.0
	var which := -1
	for a in OS.get_cmdline_user_args():
		if a.begins_with("scene="):
			scene_path = a.substr(6)
		elif a.begins_with("river="):
			river_name = a.substr(6)
		elif a.begins_with("flow="):
			flow = float(a.substr(5))
		elif a.begins_with("fall="):
			which = int(a.substr(5))
	var scene: Node = load(scene_path).instantiate()
	add_child(scene)
	var rv := scene.find_child(river_name, true, false) as WaterRiver
	if not is_equal_approx(flow, 1.0):
		rv.discharge *= flow
		rv.bake_segments_blocking()
	for i in 30:
		await get_tree().process_frame
	rv._update_falls()
	var f: Array = rv._falls[which]
	print("fall: s %.2f..%.2f  y %.2f -> %.2f" % [f[0], f[1], f[2], f[3]])
	var rows := []
	for mi in rv.find_children("*", "MeshInstance3D", true, false):
		var mesh := (mi as MeshInstance3D).mesh as ArrayMesh
		if mesh == null:
			continue
		for si in mesh.get_surface_count():
			var arr := mesh.surface_get_arrays(si)
			var pos: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var uv2 = arr[Mesh.ARRAY_TEX_UV2]
			var col = arr[Mesh.ARRAY_COLOR]
			var c0 = arr[Mesh.ARRAY_CUSTOM0]
			if uv2 == null or col == null:
				continue
			# the column nearest the centre line
			var best := 1e9
			for v in pos.size():
				best = minf(best, absf(uv2[v].x))
			for v in pos.size():
				if absf(uv2[v].x) > best + 0.01:
					continue
				if uv2[v].y < float(f[1]) - 1.2 or uv2[v].y > float(f[1]) + 1.5:
					continue
				var w := 0.0 if c0 == null else float(c0[v * 4 + 3])
				var fz := 0.0 if c0 == null else float(c0[v * 4 + 2])
				rows.append([v, "%s/%d v%4d  s %.3f  pos (%.2f, %.3f, %.2f)  r %.2f b %.2f a %.2f  fallen %.2f plunge %.2f" % [
					mi.name, si, v, uv2[v].y, pos[v].x, pos[v].y, pos[v].z, col[v].r, col[v].b, col[v].a, fz, w]])
	for r in rows:
		print(r[1])
	get_tree().quit()
