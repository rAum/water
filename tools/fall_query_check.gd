# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Checks what counts as water around waterfalls: the air in front of, beside
## and behind a fall is not under water, the plunge pool is. Exit code 1 on
## failure. Copy tools/ into a project with the addon enabled, then (it needs
## a window: the bake uses the GPU):
##   godot --path . res://tools/fall_query_check.tscn
## Without arguments it builds and bakes its own 2, 7 and 20 m falls. Options
## after `--`:
##   scene=res://a.tscn[,res://b.tscn]   check the falls of saved scenes instead
##   volume=63 reach=0.3   give every fall this fall_volume and fall_reach
##   dump=/abs/file   write the query answers on ordinary river stretches
##   compare=/abs/file   fail unless they equal an earlier dump (run `dump`
##                       with the old addon, `compare` with the new one)

const WAVES := 0.5         # metres above the mean level that are surely dry
const CLEAR := 3.0         # metres from a fall where a stretch counts as ordinary

var _mgr: Node
var _cam: Camera3D
var _failed := 0
var _volume := -1          # -1 = as the river has it
var _reach := -1.0
var _tri := {}             # water mesh -> TriangleMesh
var _ordinary := PackedFloat64Array()


func _ready() -> void:
	_mgr = get_tree().root.get_node("WaterManager")
	var o := {"scene": "", "dump": "", "compare": "", "volume": "", "reach": ""}
	for a in OS.get_cmdline_user_args():
		var at := a.find("=")
		if at > 0:
			o[a.substr(0, at)] = a.substr(at + 1)
	if o["volume"] != "":
		_volume = int(o["volume"])
	if o["reach"] != "":
		_reach = float(o["reach"])
	if o["scene"] == "":
		await _check("built-in falls", await _build())
	else:
		for path: String in o["scene"].split(","):
			await _check(path.get_file(), load(path).instantiate())
	if o["dump"] != "":
		FileAccess.open(o["dump"], FileAccess.WRITE).store_var(_ordinary)
		print("ordinary stretches: %d points written" % (_ordinary.size() / 9))
	if o["compare"] != "":
		var before: PackedFloat64Array = FileAccess.open(o["compare"], FileAccess.READ).get_var()
		var same := before.to_byte_array() == _ordinary.to_byte_array()
		print("ordinary stretches: %d points, %s" % [_ordinary.size() / 9, "identical" if same else "DIFFERENT"])
		if not same:
			_failed += 1
			var diff := 0
			for i in range(0, mini(before.size(), _ordinary.size()), 9):
				if before.slice(i, i + 9) != _ordinary.slice(i, i + 9):
					diff += 1
					if diff <= 12:
						print("  at %s\n    was %s\n    now %s" % [_ordinary.slice(i, i + 3), before.slice(i + 3, i + 9), _ordinary.slice(i + 3, i + 9)])
			print("  %d of %d points differ" % [diff, before.size() / 9])
	print("PASS" if _failed == 0 else "FAIL (%d)" % _failed)
	get_tree().quit(0 if _failed == 0 else 1)


func _check(title: String, root: Node3D) -> void:
	if root.get_parent() == null:
		add_child(root)
	_mgr.underwater_enabled = true      # (a scene may have turned it off)
	_cam = Camera3D.new()
	add_child(_cam)
	_cam.make_current()
	for i in 10:
		await get_tree().physics_frame
	print("== ", title)
	for r: WaterRiver in root.find_children("*", "WaterRiver", true, false):
		if _volume >= 0:
			r.fall_volume = _volume
		if _reach >= 0.0:
			r.fall_reach = _reach
		for i in 3:
			await get_tree().physics_frame      # the mesh is rebuilt
		r._update_falls()
		_sample_ordinary(r)
		for f: Array in r._falls:
			await _check_fall(r, f)
	_cam.queue_free()
	root.queue_free()
	for i in 3:
		await get_tree().process_frame


func _under(p: Vector3) -> bool:
	var q = _mgr.query(p)
	return q.valid and p.y < q.height


func _check_fall(r: WaterRiver, f: Array) -> void:
	var gt := r.global_transform
	var lip := r.curve.sample_baked(f[0], true)
	var foot := r.curve.sample_baked(f[1], true)
	var drop: float = lip.y - foot.y
	var run: float = f[5]
	if drop < 1.5 or drop < run * 0.6:
		return      # water running down a ramp: there is no air behind it
	var dir := Vector3(foot.x - lip.x, 0.0, foot.z - lip.z).normalized()
	var side := Vector3(dir.z, 0.0, -dir.x)
	var hw: float = r.width_at_offset(f[0]) + WaterRiver.MARGIN
	var space := get_world_3d().direct_space_state
	# the water is this deep where it goes over the brink; falling, it stays
	# about as thick measured straight down (it thins as it steepens)
	var brink := 0.0
	for across: float in [-0.6, -0.3, 0.0, 0.3, 0.6]:
		var above := gt * _at(lip, dir, side, -1.0, across * hw, lip.y + 1.0)
		var bed := space.intersect_ray(PhysicsRayQueryParameters3D.create(above, above + Vector3.DOWN * 5.0, r.collision_mask))
		if not bed.is_empty():
			brink = maxf(brink, above.y - 1.0 - bed["position"].y)
	var zones := {"front": [], "beside": [], "behind": [], "cave": [], "sheet": [], "pool": []}
	var shaped := r.fall_volume != 0 or r.fall_reach < 0.999
	for yi in 12:
		var y := lerpf(foot.y + WAVES, lip.y - 0.1, yi / 11.0)
		var arc := run * sqrt(clampf((lip.y - y) / drop, 0.0, 1.0))
		for across: float in [-0.8, -0.4, 0.0, 0.4, 0.8]:
			for d: float in [0.4, 1.0, 2.0, 3.5, 5.0]:
				zones["front"].append(_at(lip, dir, side, run + d, across * hw, y))
			if shaped:
				# the sheet is not on the curve's arc: where the mesh has it
				var hits := _drawn_along(r, gt * _at(lip, dir, side, -0.5, across * hw, y), gt.basis * dir, run + 3.0)
				if hits.size() >= 2 and y < lip.y - brink - 0.35:
					var rear: float = hits[0] - 0.5
					var front: float = hits[-1] - 0.5
					zones["front"].append(_at(lip, dir, side, front + 0.6, across * hw, y))
					if rear > 0.5:
						zones["behind"].append(_at(lip, dir, side, rear - 0.4, across * hw, y))
					if front - rear > 0.3 and absf(across) < 0.5 and y > foot.y + 1.0:
						zones["sheet"].append(_at(lip, dir, side, (front + rear) * 0.5, across * hw, y))
				if absf(across) < 0.5 and y < lip.y - brink - 1.0 and _open(gt * _at(lip, dir, side, 0.05, across * hw, y),
						gt * _at(lip, dir, side, -0.6, across * hw, y), r.collision_mask):
					zones["cave"].append(_at(lip, dir, side, -0.6, across * hw, y))
				continue
			# well behind the sheet, and in a hollow of the cliff under the lip
			if absf(across) < 0.5:
				var inner := lip.y - drop * pow(arc * 0.35 / run, 2.0) - brink - 0.35
				if y < inner and _open(gt * _at(lip, dir, side, arc * 0.35, across * hw, inner),
						gt * _at(lip, dir, side, arc * 0.35, across * hw, y), r.collision_mask):
					zones["behind"].append(_at(lip, dir, side, arc * 0.35, across * hw, y))
				# (reached from behind the sheet)
				if y < lip.y - brink - 1.0 and _open(gt * _at(lip, dir, side, arc * 0.35, across * hw, y),
						gt * _at(lip, dir, side, -0.6, across * hw, y), r.collision_mask):
					zones["cave"].append(_at(lip, dir, side, -0.6, across * hw, y))
		for d: float in [0.3, 1.0, 2.5]:
			for u: float in [0.0, 0.5, 1.0]:
				for sgn: float in [-1.0, 1.0]:
					# (only over open ground: beside the lip is the bank)
					var b := _at(lip, dir, side, run * u, sgn * (hw + d), y)
					if _open(gt * Vector3(b.x, lip.y + 3.0, b.z), gt * b, r.collision_mask):
						zones["beside"].append(b)
	for across: float in [-0.5, 0.0, 0.5]:
		for d: float in [0.3, 1.0, 2.0, 3.0]:
			zones["pool"].append(_at(lip, dir, side, run + d, across * hw, foot.y - 0.35))
	var line := "  %s %.1f m:" % [r.get_parent().name, drop]
	for z: String in zones:
		var want: bool = z in ["pool", "sheet"]
		var bad := 0
		var n := 0
		var worst := Vector3.ZERO
		for local: Vector3 in zones[z]:
			var p := gt * local
			# not within a hand of the sheet as it is drawn
			if z == "behind" and not shaped and _drawn_above(r, p) < 0.35:
				continue
			if z in ["behind", "cave"] and _in_rock(p, r.collision_mask):
				continue
			# only where there is room to dive
			if z == "pool" and not _open(p + Vector3.UP * 0.3, p + Vector3.DOWN * 0.1, r.collision_mask):
				continue
			n += 1
			if _under(p) != want:
				bad += 1
				worst = p
			elif bad == 0 and (n == 1 or n % 7 == 0):
				worst = p
		# and what the camera itself is told, from one spot of the zone
		# (a failed one if there is any)
		var cam_bad := false
		if n > 0:
			_cam.global_position = worst
			await get_tree().process_frame
			await get_tree().process_frame
			cam_bad = _mgr.is_camera_underwater() != want
		line += "  %s %d/%d%s" % [z, n - bad, n, " CAMERA" if cam_bad else ""]
		if bad > 0:
			line += " (e.g. %s water %.2f)" % [worst, _mgr.query(worst).height]
		_failed += bad + int(cam_bad)
	print(line)


## Metres from a point straight up to the drawn water, INF if there is none.
func _drawn_above(r: WaterRiver, p: Vector3) -> float:
	var best := INF
	for c in r._chunks:
		if not _tri.has(c.mesh):
			_tri[c.mesh] = c.mesh.generate_triangle_mesh()
		var hit: Dictionary = _tri[c.mesh].intersect_ray(c.to_local(p), Vector3.UP)
		if not hit.is_empty():
			best = minf(best, c.to_global(hit["position"]).y - p.y)
	return best


## Metres along a level line at which it crosses the drawn water, in order.
func _drawn_along(r: WaterRiver, from: Vector3, dir: Vector3, reach: float) -> Array:
	var out := []
	for c in r._chunks:
		if not _tri.has(c.mesh):
			_tri[c.mesh] = c.mesh.generate_triangle_mesh()
		var at := 0.0
		while at < reach:
			var hit: Dictionary = _tri[c.mesh].intersect_ray(c.to_local(from + dir * at), c.global_basis.inverse() * dir)
			if hit.is_empty():
				break
			at = from.distance_to(c.to_global(hit["position"])) + 0.002
			if at < reach:
				out.append(at)
	out.sort()
	return out


func _open(from: Vector3, to: Vector3, mask: int) -> bool:
	return get_world_3d().direct_space_state.intersect_ray(
		PhysicsRayQueryParameters3D.create(from, to, mask)).is_empty()


## Below the ground: no floor underneath, or only the back of one.
func _in_rock(p: Vector3, mask: int) -> bool:
	var space := get_world_3d().direct_space_state
	var ray := PhysicsRayQueryParameters3D.create(p, p + Vector3.DOWN * 60.0, mask)
	var any := space.intersect_ray(ray)
	ray.hit_back_faces = false
	var front := space.intersect_ray(ray)
	return any.is_empty() or front.is_empty() or not any["position"].is_equal_approx(front["position"])


func _at(lip: Vector3, dir: Vector3, side: Vector3, u: float, across: float, y: float) -> Vector3:
	var p := lip + dir * u + side * across
	return Vector3(p.x, y, p.z)


## Every river away from its falls, from below the bed to above head height.
func _sample_ordinary(r: WaterRiver) -> void:
	var s := 0.0
	var length := r.curve.get_baked_length()
	while s <= length:
		var ordinary := true
		for f: Array in r._falls:
			ordinary = ordinary and (s < f[0] - CLEAR or s > f[1] + CLEAR)
		if ordinary:
			var fr := r.frame_at(s)
			for across: float in [-1.1, -0.7, -0.3, 0.0, 0.3, 0.7, 1.1]:
				for dy: float in [-0.8, -0.3, 0.0, 0.3, 1.8]:
					var p: Vector3 = r.global_transform * (fr["pos"] + fr["side"] * (across * fr["half_width"]) + Vector3.UP * dy)
					var q = _mgr.query(p)
					_ordinary.append_array([p.x, p.y, p.z, float(q.valid), q.height if q.valid else 0.0,
						q.flow.x, q.flow.y, q.flow.z, q.depth])
		s += 0.37


# ------------------------------------------------------------ built-in falls --

func _build() -> Node3D:
	var root := Node3D.new()
	add_child(root)
	var x := 0.0
	# [height, discharge, metres the cliff is hollowed out behind the fall]
	for b: Array in [[2.0, 3.0, 0.0], [7.0, 0.3, 2.0], [7.0, 16.0, 0.0], [20.0, 3.0, 4.0]]:
		var h: float = b[0]
		var bay := Node3D.new()
		bay.name = "Fall%dm_%d" % [int(h), root.get_child_count()]
		bay.position.x = x
		root.add_child(bay)
		x += 14.0
		var q: float = b[1] / 4.0
		var depth := clampf(1.25 * pow(q * q / 9.81, 1.0 / 3.0), 0.12, 1.6)
		var throw := 1.4 * pow(9.81 * q, 1.0 / 3.0) * sqrt(2.0 * h / 9.81)
		var end := throw + 16.0
		var body := StaticBody3D.new()
		bay.add_child(body)
		_box(body, Vector3(-6, h - depth - 0.5, -12), Vector3(6, h - depth, 0))           # river bed, lip
		_box(body, Vector3(-6, -3, -12), Vector3(6, h - depth - 0.5, -b[2]))              # cliff
		_box(body, Vector3(-6, -3, -12), Vector3(6, -1.6, end))                           # pool bed
		for sgn: float in [-1.0, 1.0]:
			_box(body, Vector3(sgn * 4 - 2, h - depth, -12), Vector3(sgn * 4 + 2, h + 0.4, 0))  # banks above
		var river := WaterRiver.new()
		river.name = "River"
		var c := Curve3D.new()
		for p: Vector3 in [Vector3(0, h + 0.02, -11.5), Vector3(0, h, 0), Vector3(0, 0, throw),
				Vector3(0, -0.01, throw + 8.0), Vector3(0, -0.03, end - 0.5)]:
			c.add_point(p)
		river.curve = c
		river.widths = PackedFloat32Array([2.0, 2.0, 2.2, 2.8, 2.8])
		river.discharge = b[1]
		river.style = load("res://addons/flowing_water/styles/clear_mountain.tres")
		bay.add_child(river)
	for i in 4:
		await get_tree().physics_frame
	for r: WaterRiver in root.find_children("*", "WaterRiver", true, false):
		r.bake_segments_blocking()
	return root


func _box(body: StaticBody3D, a: Vector3, b: Vector3) -> void:
	var shape := BoxShape3D.new()
	shape.size = b - a
	var cs := CollisionShape3D.new()
	cs.shape = shape
	cs.position = (a + b) * 0.5
	body.add_child(cs)
