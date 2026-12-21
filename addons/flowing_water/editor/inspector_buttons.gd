# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

@tool
extends EditorInspectorPlugin
## Inspector controls for the water nodes:
##   WaterRiver:    telemetry | Snap/Downhill | Rebuild/Bake | Scale presets | NEXTGEN style presets
##   WaterPond:     Rebuild/Bake | NEXTGEN style presets
##   WaterJunction: Snap to pond level | Bake river + pond
##   WaterVortex:   Snap to water surface
## Every action supports undo/redo; river bakes run on a worker thread with live progress.

const NEXTGEN_PRESETS := [
	["Mountain Stream", "res://addons/flowing_water/styles/nextgen_mountain_stream.tres"],
	["Great River (0.3-30 m)", "res://addons/flowing_water/styles/nextgen_great_river.tres"],
	["Alpine Lake", "res://addons/flowing_water/styles/nextgen_lake.tres"],
	["Lowland River", "res://addons/flowing_water/styles/nextgen_lowland.tres"],
	["Muddy Flood", "res://addons/flowing_water/styles/nextgen_muddy_flood.tres"],
]

var undo_redo: EditorUndoRedoManager


func _can_handle(object: Object) -> bool:
	return object is WaterRiver or object is WaterPond or object is WaterJunction or object is WaterVortex


func _parse_begin(object: Object) -> void:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	var row := HBoxContainer.new()
	box.add_child(row)

	if object is WaterRiver:
		var river := object as WaterRiver
		var info := Label.new()
		info.text = _river_summary(river)
		info.add_theme_font_size_override("font_size", 12)
		info.modulate = Color(0.75, 0.90, 0.96, 0.95)
		box.add_child(info)
		box.move_child(info, 0)

		var snap_btn := _button("Snap to terrain", func(): _with_curve_undo(river, "Snap river to terrain", river.snap_to_terrain))
		snap_btn.tooltip_text = "Project curve points onto terrain surface along the river."
		row.add_child(snap_btn)
		var down_btn := _button("Make downhill", func(): _with_curve_undo(river, "Make river downhill", river.make_downhill))
		down_btn.tooltip_text = "Lower uphill control points so the entire river slopes downward."
		row.add_child(down_btn)

		var row2 := HBoxContainer.new()
		box.add_child(row2)
		var rebuild_btn := _button("Rebuild mesh", river.rebuild_mesh)
		rebuild_btn.tooltip_text = "Rebuild the water ribbon geometry without re-baking flow."
		row2.add_child(rebuild_btn)
		var bake := _button("Bake", Callable())
		bake.tooltip_text = "Bake bathymetry, flow velocity, wakes, and foam on a worker thread."
		bake.pressed.connect(func(): _bake_river(river, bake, info))
		row2.add_child(bake)

		var scale_row := HBoxContainer.new()
		var scale_lbl := Label.new()
		scale_lbl.text = "Scale:"
		scale_lbl.custom_minimum_size.x = 46.0
		scale_row.add_child(scale_lbl)
		for preset in [
			["Stream", 0.25, 40.0, 12.0, "Fine stream preset (step 0.25 m, chunk 40 m, max depth 12 m)"],
			["River", 0.75, 60.0, 25.0, "Medium river preset (step 0.75 m, chunk 60 m, max depth 25 m)"],
			["Great River", 2.0, 100.0, 40.0, "Kilometre-scale river preset (step 2.0 m, chunk 100 m, max depth 40 m)"],
		]:
			var pbtn := _button(preset[0], func(): _apply_scale_preset(river, preset[0], preset[1], preset[2], preset[3]))
			pbtn.tooltip_text = preset[4]
			scale_row.add_child(pbtn)
		box.add_child(scale_row)
		box.add_child(_style_preset_row(river))

	elif object is WaterPond:
		var pond := object as WaterPond
		var rebuild_btn := _button("Rebuild mesh", pond.rebuild_mesh)
		rebuild_btn.tooltip_text = "Rebuild the pond mesh from its outline."
		row.add_child(rebuild_btn)
		var bake := _button("Bake", Callable())
		bake.tooltip_text = "Bake pond depth and inflow currents."
		bake.pressed.connect(func(): _bake_pond(pond, bake))
		row.add_child(bake)
		box.add_child(_style_preset_row(pond))

	elif object is WaterJunction:
		var junction := object as WaterJunction
		var snap_btn := _button("Snap to pond level", func():
			var river := junction.get_river()
			if river != null:
				_with_curve_undo(river, "Snap river to pond level", junction.snap_river_to_pond))
		snap_btn.tooltip_text = "Flatten the river end to match the connected pond water level."
		row.add_child(snap_btn)
		var bake := _button("Bake river + pond", Callable())
		bake.tooltip_text = "Bake river and pond together so inflow transfers seamlessly."
		bake.pressed.connect(func(): _bake_junction(junction, bake))
		row.add_child(bake)

	elif object is WaterVortex:
		var vortex := object as WaterVortex
		var snap_btn := _button("Snap to water surface", func(): _snap_vortex_to_water(vortex))
		snap_btn.tooltip_text = "Move this vortex vertically to sit on the water surface beneath/above it."
		row.add_child(snap_btn)

	add_custom_control(box)


func _river_summary(river: WaterRiver) -> String:
	var len_m := river.curve.get_baked_length() if river.curve != null else 0.0
	var segs := river.baked_segments.size()
	if segs == 0:
		return "Length: %.0f m  |  not baked yet" % len_m
	var max_sp := 0.0
	var max_d := 0.0
	for seg in river.baked_segments:
		if seg is WaterData:
			max_sp = maxf(max_sp, (seg as WaterData).max_speed)
			max_d = maxf(max_d, (seg as WaterData).max_depth)
	return "Length: %.0f m  |  %d seg(s)  |  max %.1f m/s, %.1f m deep" % [len_m, segs, max_sp, max_d]


func _style_preset_row(body: Node3D) -> HBoxContainer:
	var srow := HBoxContainer.new()
	var slbl := Label.new()
	slbl.text = "Style:"
	slbl.custom_minimum_size.x = 46.0
	srow.add_child(slbl)
	var opt := OptionButton.new()
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	opt.tooltip_text = "Apply a ready-made NEXTGEN WaterStyle preset (no re-bake required)."
	opt.add_item("Apply NEXTGEN preset...", 0)
	for i in NEXTGEN_PRESETS.size():
		opt.add_item(NEXTGEN_PRESETS[i][0], i + 1)
	opt.item_selected.connect(func(idx: int):
		if idx <= 0:
			return
		var path: String = NEXTGEN_PRESETS[idx - 1][1]
		var res := load(path) as WaterStyle
		if res == null:
			return
		var old_style = body.get("style")
		var new_style := res.duplicate() as WaterStyle
		if undo_redo != null:
			undo_redo.create_action("Apply NEXTGEN style: " + NEXTGEN_PRESETS[idx - 1][0])
			undo_redo.add_do_property(body, "style", new_style)
			undo_redo.add_undo_property(body, "style", old_style)
			undo_redo.commit_action()
		else:
			body.set("style", new_style)
		opt.select(0)
	)
	srow.add_child(opt)
	return srow


func _apply_scale_preset(river: WaterRiver, label: String, row_step: float, chunk_len: float, max_depth: float) -> void:
	if undo_redo != null:
		undo_redo.create_action("River scale preset: " + label)
		undo_redo.add_do_property(river, "bake_row_step", row_step)
		undo_redo.add_do_property(river, "chunk_length", chunk_len)
		undo_redo.add_do_property(river, "max_bake_depth", max_depth)
		undo_redo.add_undo_property(river, "bake_row_step", river.bake_row_step)
		undo_redo.add_undo_property(river, "chunk_length", river.chunk_length)
		undo_redo.add_undo_property(river, "max_bake_depth", river.max_bake_depth)
		undo_redo.add_do_method(river, "rebuild_mesh")
		undo_redo.add_undo_method(river, "rebuild_mesh")
		undo_redo.commit_action()
	else:
		river.bake_row_step = row_step
		river.chunk_length = chunk_len
		river.max_bake_depth = max_depth
		river.rebuild_mesh()


func _snap_vortex_to_water(vortex: WaterVortex) -> void:
	if vortex == null or not vortex.is_inside_tree():
		return
	var target_y := NAN
	var mgr := vortex.get_tree().root.get_node_or_null("WaterManager")
	if mgr != null and mgr.has_method("query"):
		var q = mgr.query(vortex.global_position)
		if q != null and q.valid:
			target_y = q.height
	if is_nan(target_y):
		# Fallback: scan current edited scene root for nearest WaterRiver/WaterPond
		var root := vortex.get_tree().edited_scene_root
		if root != null:
			var best_d2 := INF
			var stack: Array[Node] = [root]
			while not stack.is_empty():
				var n: Node = stack.pop_back()
				if n is WaterPond:
					var p := n as WaterPond
					var d2 := Vector2(p.global_position.x - vortex.global_position.x, p.global_position.z - vortex.global_position.z).length_squared()
					if d2 < best_d2:
						best_d2 = d2
						target_y = p.water_level()
				elif n is WaterRiver and (n as WaterRiver).curve != null:
					var rv := n as WaterRiver
					var s := rv.curve.get_closest_offset(rv.to_local(vortex.global_position))
					var wp: Vector3 = rv.global_transform * (rv.frame_at(s)["pos"] as Vector3)
					var d2 := Vector2(wp.x - vortex.global_position.x, wp.z - vortex.global_position.z).length_squared()
					if d2 < best_d2:
						best_d2 = d2
						target_y = wp.y
				for c in n.get_children():
					stack.append(c)
	if is_nan(target_y):
		return
	var old_pos := vortex.global_position
	var new_pos := Vector3(old_pos.x, target_y, old_pos.z)
	if undo_redo != null:
		undo_redo.create_action("Snap vortex to water surface")
		undo_redo.add_do_property(vortex, "global_position", new_pos)
		undo_redo.add_undo_property(vortex, "global_position", old_pos)
		undo_redo.commit_action()
	else:
		vortex.global_position = new_pos


func _button(text: String, on_pressed: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if on_pressed.is_valid():
		b.pressed.connect(on_pressed)
	return b


# runs an action that edits the curve/widths, wrapped in one undo step
func _with_curve_undo(river: WaterRiver, action_name: String, action: Callable) -> void:
	if river == null or river.curve == null:
		return
	var before_pts := _curve_points(river)
	var before_widths := river.widths.duplicate()
	action.call()
	var after_pts := _curve_points(river)
	var after_widths := river.widths.duplicate()
	if undo_redo == null:
		return
	undo_redo.create_action(action_name)
	undo_redo.add_do_method(self, "_apply_curve_points", river, after_pts, after_widths)
	undo_redo.add_undo_method(self, "_apply_curve_points", river, before_pts, before_widths)
	undo_redo.commit_action(false)   # already executed


static func _curve_points(river: WaterRiver) -> Array:
	var pts := []
	if river == null or river.curve == null:
		return pts
	for p in river.curve.point_count:
		pts.append([
			river.curve.get_point_position(p),
			river.curve.get_point_in(p),
			river.curve.get_point_out(p),
		])
	return pts


func _apply_curve_points(river: WaterRiver, pts: Array, widths: PackedFloat32Array) -> void:
	if not is_instance_valid(river) or river.curve == null:
		return
	for p in mini(pts.size(), river.curve.point_count):
		river.curve.set_point_position(p, pts[p][0])
		river.curve.set_point_in(p, pts[p][1])
		river.curve.set_point_out(p, pts[p][2])
	river.widths = widths
	river.rebuild_mesh()


# ------------------------------------------------------------------- baking --

func _bake_river(river: WaterRiver, button: Button, info: Label) -> void:
	if button.disabled:
		return
	button.disabled = true
	var old_segments := river.baked_segments.duplicate()
	var prep: Array = river.prepare_all_bakes()
	var progress := {"frac": 0.0, "phase": "starting"}
	var datas: Array = prep[0]
	var inlet: Array = prep[1]
	var task := WorkerThreadPool.add_task(
		func() -> void:
			river.solve_prepared(datas, inlet,
				func(f: float, phase: String) -> void:
					progress["frac"] = f
					progress["phase"] = phase),
		true, "FlowingWater bake: " + String(river.name))
	while not WorkerThreadPool.is_task_completed(task):
		button.text = "Baking %d%% - %s" % [int(progress["frac"] * 100.0), progress["phase"]]
		await Engine.get_main_loop().process_frame
		if not is_instance_valid(button) or not is_instance_valid(river):
			WorkerThreadPool.wait_for_task_completion(task)
			return
	WorkerThreadPool.wait_for_task_completion(task)
	river.finalize_bake(datas)
	river.save_baked_data()
	if undo_redo != null:
		undo_redo.create_action("Bake river")
		undo_redo.add_do_property(river, "baked_segments", river.baked_segments.duplicate())
		undo_redo.add_undo_property(river, "baked_segments", old_segments)
		undo_redo.commit_action(false)
	if not river.baked_segments.is_empty() and river.baked_segments[0] is WaterData:
		var data: WaterData = river.baked_segments[0]
		button.text = "Bake  (%.1f s, max %.1f m/s)" % [data.bake_ms / 1000.0, data.max_speed]
	else:
		button.text = "Bake"
	if is_instance_valid(info):
		info.text = _river_summary(river)
	button.disabled = false


func _bake_pond(pond: WaterPond, button: Button) -> void:
	if button.disabled:
		return
	button.disabled = true
	button.text = "Baking..."
	await Engine.get_main_loop().process_frame
	var old := pond.baked_data
	pond.bake_blocking()
	pond.save_baked_data()
	if undo_redo != null:
		undo_redo.create_action("Bake pond")
		undo_redo.add_do_property(pond, "baked_data", pond.baked_data)
		undo_redo.add_undo_property(pond, "baked_data", old)
		undo_redo.commit_action(false)
	button.text = "Bake"
	button.disabled = false


func _bake_junction(junction: WaterJunction, button: Button) -> void:
	if button.disabled:
		return
	button.disabled = true
	button.text = "Baking river + pond..."
	await Engine.get_main_loop().process_frame
	junction.bake_all()
	var river := junction.get_river()
	var pond := junction.get_pond()
	if river != null:
		river.save_baked_data()
	if pond != null:
		pond.save_baked_data()
	button.text = "Bake river + pond"
	button.disabled = false
