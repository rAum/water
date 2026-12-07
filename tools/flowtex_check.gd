# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Does the painted foam move at the speed of the baked current? Looks
## straight down on the river at several places, tracks the drawn pattern
## between two frames and compares its speed with the bake. Then the same in
## the eddies behind rocks, where the water must be seen to run back upstream.
## Exit 1 if not.
##
## Run: godot --path . res://tools/flowtex_check.tscn --resolution 800x800 --fixed-fps 60 \
##        -- [scene=res://...] [river=River] [style=rapids] [save=1]

const VIEW_M := 3.0       ## metres across the view
const STEP_FRAMES := 3    ## frames between the two pictures (1/60 s each)
const PATCH := 48         ## half size of the tracked patch, in reduced pixels
const REDUCE := 400       ## pictures are scaled down to this
const TOLERANCE := 0.25   ## of the baked speed

var _scene_path := "res://examples/08_flow_textures.tscn"
var _river := "River"
var _style := "rapids"
var _shot_time := 0.0
var _save := ""    ## picture name under tools/shots/ (save=1)
var _save_on := false


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("scene="):
			_scene_path = a.substr(6)
		elif a == "save=1":
			_save_on = true
		elif a.begins_with("river="):
			_river = a.substr(6)
		elif a.begins_with("style="):
			_style = a.substr(6)
	_run.call_deferred()


func _grab() -> PackedFloat32Array:
	await RenderingServer.frame_post_draw
	# the clock this very picture was drawn with
	_shot_time = get_tree().root.get_node("WaterManager").water_time
	var img := get_viewport().get_texture().get_image()
	if _save != "":
		img.save_png("res://tools/shots/%s.png" % _save)
	img.resize(REDUCE, REDUCE, Image.INTERPOLATE_BILINEAR)
	img.convert(Image.FORMAT_RF)
	return img.get_data().to_float32_array()


## Normalised correlation of the centre patch of `a` with `b` shifted by (dx, dy).
func _corr(a: PackedFloat32Array, b: PackedFloat32Array, dx: int, dy: int, stride: int) -> float:
	var c := REDUCE / 2
	var sa := 0.0
	var sb := 0.0
	var saa := 0.0
	var sbb := 0.0
	var sab := 0.0
	var n := 0
	for y in range(c - PATCH, c + PATCH, stride):
		for x in range(c - PATCH, c + PATCH, stride):
			var va := a[y * REDUCE + x]
			var vb := b[(y + dy) * REDUCE + x + dx]
			sa += va
			sb += vb
			saa += va * va
			sbb += vb * vb
			sab += va * vb
			n += 1
	var cov := sab - sa * sb / n
	return cov / sqrt(maxf((saa - sa * sa / n) * (sbb - sb * sb / n), 1e-12))


## What does not move in the picture (the speed colours): the mean of pictures
## far apart in time. Left in, the tracker locks onto it in slack water.
func _still() -> PackedFloat32Array:
	var sum := PackedFloat32Array()
	for n in 12:
		for i in 7:
			await get_tree().process_frame
		var g := await _grab()
		if sum.is_empty():
			sum.resize(g.size())
		for k in g.size():
			sum[k] += g[k] / 12.0
	return sum


## The strongest back-currents of the bake, at most one per rock.
func _eddy_spots(data: WaterData) -> Array:
	var spots: Array = []
	var nx := data.cells_across
	var order: Array = []
	for k in range(nx * 4, nx * (data.rows - 4)):
		if data.vel_along[k] < -0.25 and data.depth[k] > 0.12 and data.obstacle[k] == 0:
			order.append(k)
	order.sort_custom(func(a: int, b: int) -> bool: return data.vel_along[a] < data.vel_along[b])
	for k: int in order:
		var pos := WaterBaker._cell_to_world(data, k % nx, k / nx)
		if spots.all(func(q: Array) -> bool: return q[0].distance_to(pos) > 1.6):
			spots.append([pos, k])
	return spots.slice(0, 10)


func _check_eddies(river: WaterRiver, cam: Camera3D) -> bool:
	var data := river.baked_segments[0]
	var nx := data.cells_across
	var spots := _eddy_spots(data)
	cam.size = 1.0
	var px_m := 1.0 / float(REDUCE)
	var right := 0
	var places := 0
	for sp: Array in spots:
		var k: int = sp[1]
		var dir: Vector3 = data.row_dir[k / nx]
		dir = Vector3(dir.x, 0.0, dir.z).normalized()
		cam.global_position = sp[0] + Vector3.UP * 3.0
		cam.look_at(sp[0], -dir)
		var still := await _still()
		# the flow phases fade in and out: several pairs, take the middle one
		var got: Array[float] = []
		for n in 17:
			for i in 9:
				await get_tree().process_frame
			var a := await _grab()
			var t0 := _shot_time
			for i in 2:
				await RenderingServer.frame_post_draw
			var b := await _grab()
			var dt := _shot_time - t0
			for c in a.size():
				a[c] -= still[c]
				b[c] -= still[c]
			var best := -2.0
			var at := 0
			for dy in range(-64, 65, 2):
				for dx in range(-24, 25, 4):
					var c := _corr(a, b, dx, dy, 4)
					if c > best:
						best = c
						at = dy
			if best > 0.5:
				got.append(float(at) * px_m / dt)
		got.sort()
		var drawn := got[got.size() / 2] if got.size() >= 5 else 99.0
		# the bake over the tracked patch (0.24 m)
		var want := 0.0
		for ix in range(-1, 2):
			for iz in range(-1, 2):
				var o := (dir.cross(Vector3.UP) * ix + dir * iz) * float(PATCH) * px_m * 0.8
				want += (river.query_water(sp[0] + o)[1] as Vector3).dot(dir) / 9.0
		# (eddies no wider than the patch average out to nothing: no verdict)
		if want > -0.2:
			continue
		places += 1
		var ok := drawn < 0.0 and absf(drawn - want) < maxf(0.35 * absf(want), 0.2)
		right += int(ok)
		print("eddy at s %5.1f m  baked %.2f m/s  drawn %.2f m/s  %s" % [float(k / nx) * data.cell_length, want, drawn, "" if ok else "<- off"])
	print("eddies run back upstream as baked at %d of %d places" % [right, places])
	return places >= 4 and float(right) >= 0.75 * float(places)


func _run() -> void:
	var scene: Node = load(_scene_path).instantiate()
	add_child(scene)
	for c in scene.get_children():
		# (no rocks, logs or player in the picture: they do not flow)
		if c is CanvasLayer or c.name == "Rocks" or c is RigidBody3D or c is CharacterBody3D:
			c.visible = false
	var river := scene.get_node(_river) as WaterRiver
	river.style = load("res://addons/flowing_water/styles/%s.tres" % _style)
	river.debug_view = 1    # unlit: speed colour times the foam pattern
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = VIEW_M
	add_child(cam)
	cam.make_current()
	for i in 30:
		await get_tree().process_frame
	var eddies_ok := await _check_eddies(river, cam)
	cam.size = VIEW_M
	var length := river.curve.get_baked_length()
	var places := 0
	var right := 0
	var px_m := VIEW_M / float(REDUCE)
	for n in 14:
		var s := lerpf(6.0, length - 6.0, (float(n) + 0.5) / 14.0)
		var f := river.frame_at(s)
		var pos: Vector3 = river.global_transform * (f["pos"] as Vector3)
		var dir: Vector3 = f["dir"]
		dir = Vector3(dir.x, 0.0, dir.z).normalized()
		cam.global_position = pos + Vector3.UP * 3.0
		cam.look_at(pos, -dir)    # downstream = down the picture
		for i in 6:
			await get_tree().process_frame
		var still := await _still()
		_save = "flowtex_%02d" % n if _save_on else ""
		var a := await _grab()
		_save = ""
		var t0 := _shot_time
		for i in STEP_FRAMES - 1:
			await RenderingServer.frame_post_draw
		var b := await _grab()
		var dt := _shot_time - t0
		for k in a.size():
			a[k] -= still[k]
			b[k] -= still[k]
		# the baked speed over the same patch
		var want := 0.0
		var cnt := 0
		for ix in range(-1, 2):
			for iz in range(-1, 2):
				var side := dir.cross(Vector3.UP)
				var q: Array = river.query_water(pos + (side * ix + dir * iz) * float(PATCH) * px_m * 0.7)
				if not q.is_empty():
					want += (q[1] as Vector3).dot(dir)
					cnt += 1
		want /= maxf(cnt, 1)
		var best := -2.0
		var at := Vector2i.ZERO
		var reach := mini(int(9.0 * dt / px_m), REDUCE / 2 - PATCH - 8)
		for dy in range(-8, reach, 2):
			for dx in range(-24, 25, 4):
				var c := _corr(a, b, dx, dy, 4)
				if c > best:
					best = c
					at = Vector2i(dx, dy)
		var coarse := at
		for dy in range(coarse.y - 2, coarse.y + 3):
			for dx in range(coarse.x - 4, coarse.x + 5):
				var c := _corr(a, b, dx, dy, 3)
				if c > best:
					best = c
					at = Vector2i(dx, dy)
		var got := float(at.y) * px_m / dt
		print("s %5.1f m  baked %.2f m/s  drawn %.2f m/s  (match %.2f, dt %.3f)" % [s, want, got, best, dt])
		if want > 0.2:
			places += 1
			if best > 0.6 and absf(got / want - 1.0) < TOLERANCE:
				right += 1
	var ok := eddies_ok and places >= 10 and float(right) >= 0.85 * float(places)
	print("the pattern rides the current (within %d %%) at %d of %d places" % [TOLERANCE * 100.0, right, places])
	print("flowtex_check: ", "ok" if ok else "FAILED")
	get_tree().quit(0 if ok else 1)
