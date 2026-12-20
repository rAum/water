# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## The mesh cache of rivers with waterfalls, on the example scenes:
## - a river that takes its fall chunks from the cache (written to a file and
##   read back) has the same mesh, LODs and foot points as one that builds them;
## - a cache that no longer matches the river (width, curve, a fall setting,
##   another bake) is not used, and a fall beside a junction is never cached;
## - refresh_mesh_cache() writes the file next to the bake only when needed.
## Run: godot --path . res://tools/mesh_cache_check.tscn  (exit code 1 on failure)
const Bench := preload("res://tools/mesh_bench.gd")
const SCENES := {
	"res://examples/03_waterfall.tscn": "Stream",
	"res://examples/09_cascade.tscn": "Stream",
	# (its fall is within reach of the pond it runs into: built every time)
	"res://examples/demo/demo.tscn": "Stream:none",
}

var _fails := 0


func _ready() -> void:
	_run.call_deferred()


func _fail(msg: String) -> void:
	_fails += 1
	print("   FAIL ", msg)


func _from_cache(river: WaterRiver) -> int:
	var n := 0
	if river.mesh_cache != null:
		for ch: MeshInstance3D in river._chunks:
			if river.mesh_cache.meshes.has(ch.mesh):
				n += 1
	return n


func _run() -> void:
	for path: String in SCENES:
		var scene: Node = load(path).instantiate()
		add_child(scene)
		for n in 20:
			await get_tree().process_frame
		var spec := String(SCENES[path]).split(":")
		var river := scene.get_node(spec[0]) as WaterRiver
		var tag := path.get_file()
		if river.mesh_cache != null:
			# (a cache saved with the scene: start from a river without one)
			river.mesh_cache = null
		var t_build := Bench._time_build(river)
		var want := Bench._snapshot(river)
		var want_feet := river._foot_points.duplicate()
		var want_dirs := river._foot_dirs.duplicate()
		var made := river.make_mesh_cache()
		if spec.size() > 1 or made == null:
			if (made == null) != (spec.size() > 1):
				_fail("%s: %s" % [tag, "no chunk to cache" if made == null else "a chunk beside a junction was cached"])
			else:
				print("%s: nothing to cache, as expected" % tag)
			scene.queue_free()
			await get_tree().process_frame
			continue

		# 1. through a file and back: same river
		var file := "user://mesh_cache_check.res"
		ResourceSaver.save(made, file)
		var size := FileAccess.open(file, FileAccess.READ).get_length()
		var t0 := Time.get_ticks_usec()
		var cache := ResourceLoader.load(file, "", ResourceLoader.CACHE_MODE_IGNORE) as WaterMeshCache
		var t_load := (Time.get_ticks_usec() - t0) / 1000.0
		DirAccess.remove_absolute(file)
		river.mesh_cache = cache
		var t_cached := Bench._time_build(river)
		if _from_cache(river) != cache.meshes.size():
			_fail("%s: %d of %d cached chunks used" % [tag, _from_cache(river), cache.meshes.size()])
		if Bench._compare(want, Bench._snapshot(river)) > 0:
			_fail("%s: the cached river differs from the built one" % tag)
		if river._foot_points.size() != want_feet.size():
			_fail("%s: %d foot points, built %d" % [tag, river._foot_points.size(), want_feet.size()])
		else:
			for k in want_feet.size():
				if river._foot_points[k].distance_to(want_feet[k]) > 1e-3 or river._foot_dirs[k].distance_to(want_dirs[k]) > 1e-3:
					_fail("%s: foot point %d moved" % [tag, k])
					break

		# 2. a river that changed does not take the old chunks
		var stale := []
		var w0 := river.widths[0]
		river.widths[0] = w0 + 0.5
		river.widths = river.widths
		river.rebuild_mesh()
		stale.append(["width", _from_cache(river)])
		river.widths[0] = w0
		river.widths = river.widths
		var p1 := river.curve.get_point_position(1)
		river.curve.set_point_position(1, p1 + Vector3(0.3, 0.0, 0.0))
		river.rebuild_mesh()
		stale.append(["curve", _from_cache(river)])
		river.curve.set_point_position(1, p1)
		var th := river.fall_thickness
		river.fall_thickness = th + 0.5
		river.rebuild_mesh()
		stale.append(["fall_thickness", _from_cache(river)])
		river.fall_thickness = th
		var stamp := river.baked_segments[0].baked_at
		river.baked_segments[0].baked_at = "another bake"
		river.rebuild_mesh()
		stale.append(["bake", _from_cache(river)])
		river.baked_segments[0].baked_at = stamp
		for st: Array in stale:
			if st[1] != 0:
				_fail("%s: stale cache used after a change of %s" % [tag, st[0]])
		# (and with everything back as it was, it is taken again)
		river.rebuild_mesh()
		if _from_cache(river) != cache.meshes.size():
			_fail("%s: cache not used again after the changes were undone" % tag)

		# 3. the file next to the bake: written once, then left alone
		river.mesh_cache = null
		var cache_path := river._mesh_cache_path()
		var existed := FileAccess.file_exists(cache_path)
		if not cache_path.ends_with("_water_mesh.res"):
			_fail("%s: cache path '%s'" % [tag, cache_path])
		elif not existed:
			river.refresh_mesh_cache()
			if river.mesh_cache == null or not FileAccess.file_exists(cache_path):
				_fail("%s: refresh_mesh_cache wrote nothing" % tag)
			else:
				var kept := river.mesh_cache
				var stamp_file := FileAccess.get_modified_time(cache_path)
				river.refresh_mesh_cache()
				if river.mesh_cache != kept or FileAccess.get_modified_time(cache_path) != stamp_file:
					_fail("%s: an up-to-date cache was written again" % tag)
				river.rebuild_mesh()
				if _from_cache(river) != kept.meshes.size():
					_fail("%s: the saved cache is not used" % tag)
			river.mesh_cache = null
			DirAccess.remove_absolute(ProjectSettings.globalize_path(cache_path))
		print("%s: %d of %d chunks cached, %.0f kB; build %.1f ms, with cache %.1f ms (+%.1f ms to load the file)" % [
			tag, cache.meshes.size(), river._chunks.size(), size / 1024.0, t_build, t_cached, t_load])
		scene.queue_free()
		await get_tree().process_frame
	print("mesh_cache_check: %d failure(s)" % _fails)
	get_tree().quit(1 if _fails > 0 else 0)
