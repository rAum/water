# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node
## Waterfall cost: fixed cameras on 03_waterfall's fall (front, close, in
## the mist at the foot), vsync off. Per view: average and 95th-percentile
## frame time, and the time with the river hidden (water + its particles
## off) - the difference is what the fall costs. Metal has no GPU
## timestamps, so run at a high resolution to make the frame GPU-bound.
## Run: godot --path . res://tools/fall_bench.tscn --resolution 2560x1600 [-- quality=3 secs=4]
##        [scene=res://examples/08_flow_textures.tscn river=River style=rapids]
##        [scene=res://experiments/waterfalls/01_height_x_flow.tscn river=Fall8_20m_3p0m3s_w4p0/River views=gallery off=veil]
## ab=veil [scale=2] [rounds=10] switches one emitter on / off / on within
## the run and prints the median paired difference, with on-on as the noise
## control. scale= supersamples, to get off the display's refresh floor.

var _scene: Node3D
var _cam: Camera3D
var _quality := 3
var _secs := 4.0
var _scene_path := "res://examples/03_waterfall.tscn"
var _river := "Stream"
var _style := ""
var _off: PackedStringArray = []
var _views := ""
var _ab := ""
var _rounds := 10


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("quality="):
			_quality = int(a.substr(8))
		elif a.begins_with("secs="):
			_secs = float(a.substr(5))
		elif a.begins_with("scene="):
			_scene_path = a.substr(6)
		elif a.begins_with("river="):
			_river = a.substr(6)
		elif a.begins_with("style="):
			_style = a.substr(6)
		elif a.begins_with("ab="):
			_ab = a.substr(3)
		elif a.begins_with("rounds="):
			_rounds = int(a.substr(7))
		elif a.begins_with("scale="):
			get_viewport().scaling_3d_scale = float(a.substr(6))
		elif a.begins_with("views="):
			# views=gallery: cameras for a bay of experiments/waterfalls
			_views = a.substr(6)
		elif a.begins_with("off="):
			# switch parts off to see what they cost: churn,burst,mist,veil,fall,spray
			_off = a.substr(4).split(",")
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	# (a covered window is throttled by the system)
	get_window().always_on_top = true
	_scene = load(_scene_path).instantiate()
	add_child(_scene)
	_cam = Camera3D.new()
	add_child(_cam)
	_run.call_deferred()


func _measure(sec: float) -> Array:
	await get_tree().create_timer(1.0).timeout
	var times := PackedFloat32Array()
	var t0 := Time.get_ticks_usec()
	var last := t0
	while Time.get_ticks_usec() - t0 < int(sec * 1e6):
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		times.append(float(now - last) / 1000.0)
		last = now
	times.sort()
	var sum := 0.0
	for t in times:
		sum += t
	return [sum / times.size(), times[int(times.size() * 0.95)]]


func _median(v: Array[float]) -> float:
	v.sort()
	return v[v.size() >> 1]


## Median frame time over sec seconds, after a short settling time.
func _sample(sec: float) -> float:
	await get_tree().create_timer(0.25).timeout
	var times: Array[float] = []
	var t0 := Time.get_ticks_usec()
	var last := t0
	while Time.get_ticks_usec() - t0 < int(sec * 1e6):
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		times.append(float(now - last) / 1000.0)
		last = now
	return _median(times)


func _compare(view: String, em: GPUParticles3D) -> void:
	if em == null:
		print("ab: no such emitter on this river")
		return
	# every emitter has to be running at its full count first
	await get_tree().create_timer(6.0).timeout
	var cost: Array[float] = []
	var noise: Array[float] = []
	var base: Array[float] = []
	for r in _rounds:
		em.visible = true
		var a := await _sample(0.6)
		em.visible = false
		var b := await _sample(0.6)
		em.visible = true
		var c := await _sample(0.6)
		cost.append((a + c) * 0.5 - b)
		noise.append(absf(a - c))
		base.append(b)
	var m := _median(cost)
	print("ab %-6s %s: without %6.2f ms | cost %5.2f ms (rounds %5.2f .. %5.2f) | on-on noise %5.2f ms | emitting %s, %d puffs" % [
		view, _ab, _median(base), m, cost[0], cost[-1], _median(noise), str(em.emitting), em.amount])


func _run() -> void:
	for i in 30:
		await get_tree().process_frame
	var mgr := get_tree().root.get_node_or_null("WaterManager")
	if mgr != null:
		mgr.quality = _quality
	var rv := _scene.get_node(_river) as WaterRiver
	if _style != "":
		rv.style = load("res://addons/flowing_water/styles/%s.tres" % _style)
	if rv._spray != null:
		for part in _off:
			var em = rv._spray.get("_" + part)
			if em != null:
				em.visible = false
				em.emitting = false
				# (forgotten by the factory, which goes on running the others)
				rv._spray.set("_" + part, null)
	var views := {
		"front": [44.0, 0.0, 1.6, 36.0],
		"close": [41.5, -0.6, 1.4, 36.5],
		"foot": [42.0, 1.0, 0.6, 38.0],
	}
	print("fall_bench: %s, quality %d, style %s, window %s, off %s" % [RenderingServer.get_video_adapter_name(), _quality, _style, str(DisplayServer.window_get_size()), str(_off)])
	var fixed := {}
	if _views == "gallery":
		# (as experiments/waterfalls/shots.gd; the other bays are hidden)
		for other in _scene.find_children("*", "Path3D", true, false):
			if other is WaterRiver and other != rv:
				(other.get_parent() as Node3D).visible = false
		var h: float = rv.curve.get_point_position(1).y
		var foot: float = rv.curve.get_point_position(2).z
		var w: float = rv.widths[1] * 2.0
		var size := maxf(h + 1.5, w * 0.7 + 1.5)
		fixed = {
			"front": [Vector3(size * 0.25, h * 0.5 + 0.6, foot + size * 1.15 + 1.0), Vector3(0, h * 0.48, foot * 0.6)],
			"side": [Vector3(size + w * 0.5, h * 0.55 + 0.8, foot + size * 0.45), Vector3(0, h * 0.48, foot * 0.6)],
			"eye": [Vector3(-w * 0.5 - 0.6, 2.2, foot + 5.0), Vector3(0, minf(h * 0.5, 4.0), foot * 0.7)],
			"under": [Vector3(w * 0.5 + 1.5, h * 0.4, foot + 2.5), Vector3(0, h * 0.5, foot * 0.6)],
		}
		views = fixed
	for name: String in views:
		var v: Array = views[name]
		if not fixed.is_empty():
			_cam.global_position = rv.global_transform * (v[0] as Vector3)
			_cam.look_at(rv.global_transform * (v[1] as Vector3))
		else:
			var f := rv.frame_at(v[0])
			var pos: Vector3 = rv.global_transform * (f["pos"] + f["side"] * float(v[1]))
			_cam.global_position = pos + Vector3.UP * float(v[2])
			_cam.look_at(rv.global_transform * (rv.frame_at(v[3])["pos"] as Vector3))
		_cam.make_current()
		rv.visible = true
		if _ab != "":
			await _compare(name, rv._spray.get("_" + _ab))
			continue
		var on := await _measure(_secs)
		rv.visible = false
		var off := await _measure(_secs)
		rv.visible = true
		print("%-6s avg %6.2f ms  p95 %6.2f ms | river hidden %6.2f ms | fall+river cost %5.2f ms" % [name, on[0], on[1], off[0], on[0] - off[0]])
	get_tree().quit()
