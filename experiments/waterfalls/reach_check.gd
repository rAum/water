# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Checks fall_reach, the pool behind the falls, the void filled behind heavy
## ones and that water fills its bed (exit 1 on failure):
##   godot --path . res://experiments/waterfalls/reach_check.tscn

var _bad := 0
var _voids := 0


func _expect(ok: bool, what: String) -> void:
	if not ok:
		_bad += 1
		print("FAIL ", what)


func _ready() -> void:
	var root: Node3D = load("res://experiments/waterfalls/01_height_x_flow.tscn").instantiate()
	add_child(root)
	var rivers: Array = root.rivers()
	var on_load := []
	for r: WaterRiver in rivers:
		on_load.append(r._fall_path(r._fall_flow(r._falls[0])).duplicate())
	for i in 4:
		await get_tree().physics_frame
	for n in rivers.size():
		var r: WaterRiver = rivers[n]
		var id := "fall %d " % (n + 1)
		r.fall_reach = r.fall_reach
		var now := r._fall_path(r._fall_flow(r._falls[0]))
		var diff := 0.0
		for k in now.size():
			diff = maxf(diff, absf(now[k] - on_load[n][k]))
		_expect(diff < 0.01, id + "found other rock when loaded than later: %.2f m" % diff)
		var f: Array = r._falls[0]
		# the pool lies level out to its banks
		var data := r.baked_segments[0]
		for j in range(int(float(f[1]) / WaterRiver.ROW_STEP) + 2, data.rows - 2):
			for i: int in [0, 3, data.cells_across - 4, data.cells_across - 1]:
				_expect(data.surface_offset[j * data.cells_across + i] > -0.3, id + "surface bends down at the bank, row %d" % j)
		var run: float = f[5]
		var before := -1.0
		for reach: float in [0.0, 0.5, 1.0]:
			r.fall_reach = reach
			var land := r.fall_landing(0)
			_expect(land > before, id + "lands no further at reach %.1f" % reach)
			_expect(land <= run + 0.01, id + "lands past its curve at reach %.1f" % reach)
			before = land
			# the pool answers between the rock and the foot, at its own level
			for x: float in [0.4 * run, 0.8 * run]:
				var at := r.to_global(Vector3(f[4].x, float(f[3]) - 0.2, f[4].y + x))
				var q := r.query_water(at)
				_expect(not q.is_empty() and absf(q[0] - r.to_global(Vector3(0, f[3], 0)).y) < 0.4,
					id + "no pool at %.1f m, reach %.1f: %s" % [x, reach, q])
			# a body on the sheet's line parts it, one out in front does not
			var line: Array = r._fall_line(0)
			var mid := (line[line.size() / 2][0] as Vector3)
			_expect(not r._fall_contact(0, mid + Vector3.DOWN * 0.5, mid.y + 0.5, 0.3).is_empty(), id + "body in the sheet missed")
			_expect(r._fall_contact(0, mid + Vector3(0, -0.5, 1.5 + run), mid.y + 0.5, 0.3).is_empty(), id + "body in the open hit")
		_expect(absf(before - run) < 0.05, id + "does not land on its curve at reach 1: %.2f of %.2f" % [before, run])
		# heavy water fills the void back to the rock, a trickle hangs free
		r.fall_reach = 0.35
		var heavy: bool = r.discharge > 10.0
		for t: float in [0.5, 0.7, 0.85]:
			for fill: float in [0.0, 1.0]:
				r.fall_fill = fill
				var fl := r._fall_flow(f)
				var mid := r.cells_across / 2
				var y := float(f[2]) - (float(f[2]) - float(f[3])) * t * t
				var z := r._sheet_front(fl, mid, t) - (fl["lead"][mid] as float)
				var front := r.to_global(Vector3(f[4].x, y, f[4].y + z))
				var rock := r._cast(front, front - r.global_basis.z * 12.0)
				if rock.is_empty():
					continue
				var depth: float = front.distance_to(rock["position"])
				# (halfway into the void, and not under the bed's own lip)
				var into := (r._fall_back(fl, mid, t) + depth) * 0.5
				if depth < r._fall_back(fl, mid, t) + 0.5 or z - into < 0.1 - (fl["lead"][mid] as float):
					continue
				var q := r.query_water(front - r.global_basis.z * into)
				var wet: bool = not q.is_empty() and q[0] > front.y
				_expect(wet == (heavy and fill > 0.0), id + "void %s at %.2f, fill %.0f (%.2f m of water, rock at %.2f)" % ["filled" if wet else "open", t, fill, r._fall_back(fl, mid, t), depth])
				_voids += 1
		r.fall_fill = 1.0
	_expect(_voids > 20, "only %d voids found to look into" % _voids)
	print("reach_check: %d failures" % _bad)
	get_tree().quit(1 if _bad > 0 else 0)
