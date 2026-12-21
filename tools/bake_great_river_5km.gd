# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Pre-bakes the 5 x 1 km segments of examples/10_great_river_5km.tscn into
## examples/data/10_great_river_5km_water_0..4.res and verifies exact depth range.
## Run:
##   godot --headless --path . res://tools/bake_great_river_5km.tscn
##   (or via script)

func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var sc: Node = load("res://examples/10_great_river_5km.tscn").instantiate()
	add_child(sc)
	# Wait for physics world to index all 5 ConcavePolygonShape3D chunks
	for i in 6:
		await get_tree().physics_frame

	var river: WaterRiver = sc.call("get_river")
	river.baked_segments.clear()
	print("bake_5km: curve length = %.1f m, segments = %d, row_step = %.2f m, max_depth = %.1f m" % [
		river.curve.get_baked_length(), river.segment_count(), river.bake_row_step, river.max_bake_depth])

	var t0 := Time.get_ticks_msec()
	river.bake_segments_blocking()
	var dt_ms := Time.get_ticks_msec() - t0
	print("bake_5km: baked %d segments in %d ms" % [river.baked_segments.size(), dt_ms])

	var global_min_d := INF
	var global_max_d := 0.0
	for seg in river.baked_segments.size():
		var d: WaterData = river.baked_segments[seg]
		var min_d := INF
		var max_d := 0.0
		for v in d.depth:
			if v > 0.03:
				min_d = minf(min_d, v)
			max_d = maxf(max_d, v)
		global_min_d = minf(global_min_d, min_d)
		global_max_d = maxf(global_max_d, max_d)
		var out_path := "res://examples/data/10_great_river_5km_water_%d.res" % seg
		var err := ResourceSaver.save(d, out_path, ResourceSaver.FLAG_COMPRESS)
		print("  seg %d: %dx%d cells, depth %.2f..%.2f m, max_speed %.2f m/s -> %s (err=%d)" % [
			seg, d.cells_across, d.rows, min_d, max_d, d.max_speed, out_path, err])

	print("bake_5km: GLOBAL DEPTH RANGE = %.2f m .. %.2f m" % [global_min_d, global_max_d])
	get_tree().quit(0 if global_max_d >= 27.0 else 1)
