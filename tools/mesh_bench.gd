# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Times the mesh build of a long river (default 5.4 km x 96 cells, the size a
## game reported ~1.4 s for), and loading the same river from its mesh cache.
## Run: godot --headless --path . res://tools/mesh_bench.tscn [-- km=5.4 cells=96 falls=3 bake=1 disk=1]
## disk=1 also saves the chunks to a file and times loading them back (what a mesh
## cache on disk would cost at load, against building).
## Exit code 1 when the cached mesh differs from the built one.

func _ready() -> void:
	_run.call_deferred()


static func make_river(km: float, cells: int, falls: int) -> WaterRiver:
	var river := WaterRiver.new()
	river.name = "LongRiver"
	river.cells_across = cells
	var c := Curve3D.new()
	var n := int(km * 1000.0 / 60.0)
	var y := 0.0
	var w := PackedFloat32Array()
	for i in n + 1:
		var z := float(i) * 60.0
		var at := Vector3(sin(z * 0.004) * 120.0 + sin(z * 0.013) * 30.0, y, z)
		c.add_point(at)
		w.append(6.0 + 2.0 * sin(z * 0.01))
		y -= 0.5
		if falls > 0 and i % maxi(n / (falls + 1), 1) == n / (falls + 1) / 2:
			# a fall: the next point 4 m on and 5 m lower
			c.add_point(at + Vector3(0.0, -5.0, 4.0))
			w.append(w[w.size() - 1])
			y -= 5.0
	for i in c.point_count:
		var prev := c.get_point_position(maxi(i - 1, 0))
		var next := c.get_point_position(mini(i + 1, c.point_count - 1))
		if (next - prev).length() > 30.0 and absf(next.y - prev.y) < 3.0:
			c.set_point_in(i, (prev - next) * 0.15)
			c.set_point_out(i, (next - prev) * 0.15)
	river.curve = c
	river.widths = w
	return river


func _run() -> void:
	var km := 5.4
	var cells := 96
	var falls := 3
	var bake := false
	for a in OS.get_cmdline_user_args():
		if a.begins_with("km="):
			km = float(a.substr(3))
		elif a.begins_with("cells="):
			cells = int(a.substr(6))
		elif a.begins_with("falls="):
			falls = int(a.substr(6))
		elif a == "bake=1":
			bake = true
	var river := make_river(km, cells, falls)
	var t0 := Time.get_ticks_usec()
	add_child(river)
	var t_ready := Time.get_ticks_usec() - t0
	if bake:
		t0 = Time.get_ticks_usec()
		river.bake_segments_blocking()
		print("bake: %.2f s" % ((Time.get_ticks_usec() - t0) / 1e6))
	# the general path, then the fast one for plain chunks: same mesh?
	WaterRiver.plain_fast_path = false
	var slow := _time_build(river)
	var want := _snapshot(river)
	WaterRiver.plain_fast_path = true
	var fast := _time_build(river)
	var got := _snapshot(river)
	var verts := 0
	var tris := 0
	for ch: Array in got:
		verts += (ch[0][Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		tris += (ch[0][Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3
	print("river %.0f m x %d cells, %d falls: %d chunks, %d vertices, %d triangles" % [
		river.curve.get_baked_length(), cells, river._falls.size(), river._chunks.size(), verts, tris])
	print("first build (in _ready): %.0f ms" % (t_ready / 1000.0))
	print("rebuild_mesh, per-vertex path only, best of 3: %.0f ms" % slow)
	print("rebuild_mesh, best of 3: %.0f ms" % fast)
	# the chunks with falls taken from the mesh cache instead of built
	river.mesh_cache = river.make_mesh_cache()
	if river.mesh_cache != null:
		var cached := _time_build(river)
		print("rebuild_mesh, falls from the mesh cache (%d chunks), best of 3: %.0f ms" % [
			river.mesh_cache.meshes.size(), cached])
		river.mesh_cache = null
	if OS.get_cmdline_user_args().has("disk=1"):
		_disk_round_trip(river)
	var fails := _compare(want, got)
	print("fast path vs per-vertex path: %s" % ("identical" if fails == 0 else "%d differences" % fails))
	get_tree().quit(1 if fails > 0 else 0)


func _disk_round_trip(river: WaterRiver) -> void:
	var holder := ArrayMesh.new()
	var meshes := []
	for ch: MeshInstance3D in river._chunks:
		meshes.append(ch.mesh)
	holder.set_meta("chunks", meshes)
	for path: String in ["user://mesh_bench_plain.res", "user://mesh_bench_zstd.res"]:
		ResourceSaver.save(holder, path, ResourceSaver.FLAG_COMPRESS if path.contains("zstd") else 0)
		var t0 := Time.get_ticks_usec()
		var back: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
		var ms := (Time.get_ticks_usec() - t0) / 1000.0
		print("chunks from disk (%s): %.0f ms to load %d meshes, file %.1f MB" % [
			"compressed" if path.contains("zstd") else "raw", ms, (back.get_meta("chunks") as Array).size(),
			FileAccess.open(path, FileAccess.READ).get_length() / 1048576.0])
		DirAccess.remove_absolute(path)


static func _time_build(river: WaterRiver) -> float:
	var best := 1e9
	for n in 3:
		var t0 := Time.get_ticks_usec()
		river.rebuild_mesh()
		best = minf(best, (Time.get_ticks_usec() - t0) / 1000.0)
	return best


## Per chunk: [arrays, lods, aabb].
static func _snapshot(river: WaterRiver) -> Array:
	var out := []
	for ch: MeshInstance3D in river._chunks:
		out.append([ch.mesh.surface_get_arrays(0), _lods(ch.mesh), ch.custom_aabb])
	return out


## Error -> index bytes of each LOD, as the rendering server holds them.
static func _lods(mesh: ArrayMesh) -> Dictionary:
	var out := {}
	var surf: Dictionary = RenderingServer.mesh_get_surface(mesh.get_rid(), 0)
	for l: Dictionary in surf.get("lods", []):
		out[l["edge_length"]] = l["index_data"]
	return out


static func _compare(want: Array, got: Array) -> int:
	var fails := 0
	if want.size() != got.size():
		print("   FAIL chunks: %d != %d" % [want.size(), got.size()])
		return 1
	for n in want.size():
		var msg := ""
		var a: Array = want[n][0]
		var b: Array = got[n][0]
		for k in Mesh.ARRAY_MAX:
			if (a[k] == null) != (b[k] == null):
				msg = "array %d present in one only" % k
			elif a[k] != null and a[k].size() != b[k].size():
				msg = "array %d: %d != %d elements" % [k, a[k].size(), b[k].size()]
			elif k == Mesh.ARRAY_INDEX:
				if a[k] != b[k]:
					msg = "indices differ"
			elif a[k] != null:
				var worst := 0.0
				for i in a[k].size():
					var d = a[k][i] - b[k][i]
					if d is Color:
						worst = maxf(worst, maxf(maxf(absf(d.r), absf(d.g)), maxf(absf(d.b), absf(d.a))))
					elif d is float:
						worst = maxf(worst, absf(d))
					else:
						worst = maxf(worst, d.length())
				# (normals and tangents are stored packed: ~1e-4)
				if worst > 2e-3:
					msg = "array %d differs by %f" % [k, worst]
			if msg != "":
				break
		var la: Dictionary = want[n][1]
		var lb: Dictionary = got[n][1]
		if msg == "" and la.size() != lb.size():
			msg = "%d != %d lods" % [la.size(), lb.size()]
		if msg == "":
			var ka := la.keys()
			var kb := lb.keys()
			for i in ka.size():
				if absf(ka[i] - kb[i]) > 1e-3 or la[ka[i]] != lb[kb[i]]:
					msg = "lod %d differs (error %f / %f)" % [i, ka[i], kb[i]]
					break
		if msg == "" and not (want[n][2] as AABB).is_equal_approx(got[n][2]):
			msg = "aabb differs"
		if msg != "":
			fails += 1
			if fails <= 8:
				print("   FAIL chunk %d: %s" % [n, msg])
	return fails
