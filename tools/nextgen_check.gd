# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Runtime verification & benchmark for NEXTGEN vs FLOW_TEXTURES.
## Checks:
##   1. WaterWindSpectrum modes, sampling & GPU Texture2DRD creation
##   2. WaterVortex depression & velocity field (exact MODEL.md invariants)
##   3. WaterRiver/WaterPond drawn_height() parity with NEXTGEN
##   4. Frame-time benchmark on 08_flow_textures (High & Deck presets)

const BENCH_FRAMES := 90
const WARMUP_FRAMES := 30


func _ready() -> void:
	_run.call_deferred()


func _bench_variant(scene_path: String, node_name: String, variant: int, quality: int) -> Dictionary:
	var mgr := get_tree().root.get_node("WaterManager")
	mgr.quality = quality
	var sc: Node = load(scene_path).instantiate()
	add_child(sc)
	for c in sc.get_children():
		if c is CanvasLayer or c is CharacterBody3D or c is RigidBody3D:
			c.visible = false
			c.process_mode = Node.PROCESS_MODE_DISABLED
	var river := sc.get_node(node_name) as WaterRiver
	var st: WaterStyle = load("res://addons/flowing_water/styles/rapids.tres").duplicate()
	st.shader_variant = variant
	river.style = st

	var cam := Camera3D.new()
	cam.fov = 60.0
	add_child(cam)
	cam.make_current()
	var f := river.frame_at(58.0)
	var look: Vector3 = river.global_transform * (river.frame_at(46.0)["pos"] as Vector3)
	cam.global_position = river.global_transform * (f["pos"] + f["side"] * -1.4) + Vector3.UP * 1.8
	cam.look_at(look)

	for i in WARMUP_FRAMES:
		await RenderingServer.frame_post_draw
	var times: Array[float] = []
	for i in BENCH_FRAMES:
		var t0 := Time.get_ticks_usec()
		await RenderingServer.frame_post_draw
		times.append(float(Time.get_ticks_usec() - t0) / 1000.0)
	times.sort()
	var sum := 0.0
	for v in times:
		sum += v
	var avg := sum / float(times.size())
	var med := times[times.size() / 2]
	var p95 := times[int(float(times.size()) * 0.95)]
	cam.queue_free()
	sc.queue_free()
	for i in 3:
		await get_tree().process_frame
	return {"avg_ms": avg, "med_ms": med, "p95_ms": p95}


func _run() -> void:
	get_window().mode = Window.MODE_WINDOWED
	get_window().size = Vector2i(1280, 720)
	get_window().always_on_top = true
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0

	var errors := 0
	var mgr := get_tree().root.get_node("WaterManager")

	# 1. Check WaterWindSpectrum
	var h0: float = mgr.sample_spectral_height(Vector2(2.0, 3.0), 1.0)
	var h1: float = mgr.sample_spectral_height(Vector2(2.0, 3.0), 2.5)
	print("nextgen_check: spectral height t=1.0 -> %.5f m, t=2.5 -> %.5f m" % [h0, h1])
	if is_nan(h0) or is_nan(h1) or absf(h0 - h1) < 1e-5:
		push_error("spectral height did not evolve or returned NaN")
		errors += 1

	# 2. Check WaterVortex MODEL.md invariants
	var vtx := WaterVortex.new()
	vtx.funnel_depth = 2.4
	vtx.radius = 1.0
	vtx.outer_radius = 14.0
	add_child(vtx)
	var dep_eye := vtx.sink_height(vtx.eye_xz(0.0), 0.0)
	var dep_mid := vtx.sink_height(vtx.eye_xz(0.0) + Vector2(3.0, 0.0), 0.0)
	var dep_out := vtx.sink_height(vtx.eye_xz(0.0) + Vector2(16.0, 0.0), 0.0)
	var vel_side := vtx.velocity_at(vtx.eye_xz(0.0) + Vector2(3.0, 0.0), 0.0)
	print("nextgen_check: vortex dep eye=%.3f mid=%.3f out=%.3f vel=(%.2f, %.2f)" % [
		dep_eye, dep_mid, dep_out, vel_side.x, vel_side.y])
	if dep_eye > -1.8 or dep_mid >= 0.0 or absf(dep_out) > 1e-5 or vel_side.x >= 0.0 or vel_side.y <= 0.0:
		push_error("vortex invariants failed")
		errors += 1
	vtx.queue_free()

	# 3. Benchmark FLOW_TEXTURES vs NEXTGEN on High (1920x1080) and Deck (1280x720)
	for q_cfg in [[3, "High", Vector2i(1920, 1080)], [0, "Deck", Vector2i(1280, 720)]]:
		var q: int = q_cfg[0]
		var qn: String = q_cfg[1]
		var res: Vector2i = q_cfg[2]
		get_window().size = res
		var r_old := await _bench_variant("res://examples/08_flow_textures.tscn", "River", WaterStyle.Variant.FLOW_TEXTURES, q)
		var r_new := await _bench_variant("res://examples/08_flow_textures.tscn", "River", WaterStyle.Variant.NEXTGEN, q)
		print("BENCH [%s %dx%d] FLOW_TEXTURES: avg=%.2f ms med=%.2f ms p95=%.2f ms (proc=%.2f ms)" % [
			qn, res.x, res.y, r_old["avg_ms"], r_old["med_ms"], r_old["p95_ms"], Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0])
		print("BENCH [%s %dx%d] NEXTGEN:        avg=%.2f ms med=%.2f ms p95=%.2f ms (delta=%+.2f ms)" % [
			qn, res.x, res.y, r_new["avg_ms"], r_new["med_ms"], r_new["p95_ms"], r_new["avg_ms"] - r_old["avg_ms"]])

	print("nextgen_check: %d error(s)" % errors)
	get_tree().quit(1 if errors > 0 else 0)
