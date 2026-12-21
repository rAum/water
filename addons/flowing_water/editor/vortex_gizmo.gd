# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

@tool
extends EditorNode3DGizmoPlugin
## Interactive 3D gizmo for WaterVortex:
##   - Core & outer radius rings
##   - 4 radial funnel cross-section profiles matching sink_height()
##   - Swirl direction arrows around the core ring
##   - Draggable handles for core radius (0), outer radius (1), and funnel depth (2) with undo/redo.

const RING_SEGS := 32
const PROFILE_STEPS := 14


func _init() -> void:
	create_handle_material("handles")
	create_material("core", Color(0.31, 0.76, 0.87, 0.95))
	create_material("outer", Color(0.25, 0.58, 0.82, 0.55))
	create_material("funnel", Color(0.55, 0.90, 1.0, 0.78))


func _get_gizmo_name() -> String:
	return "WaterVortex"


func _has_gizmo(node: Node3D) -> bool:
	return node is WaterVortex


func _redraw(gizmo: EditorNode3DGizmo) -> void:
	gizmo.clear()
	var vortex := gizmo.get_node_3d() as WaterVortex
	if vortex == null:
		return

	var r_core := maxf(vortex.radius, 0.2)
	var r_out := maxf(vortex.outer_radius, 0.5)

	# 1. Core and outer horizontal rings
	var core_lines := PackedVector3Array()
	var outer_lines := PackedVector3Array()
	for i in RING_SEGS:
		var a0 := TAU * float(i) / float(RING_SEGS)
		var a1 := TAU * float(i + 1) / float(RING_SEGS)
		core_lines.append(Vector3(cos(a0) * r_core, 0.0, sin(a0) * r_core))
		core_lines.append(Vector3(cos(a1) * r_core, 0.0, sin(a1) * r_core))
		outer_lines.append(Vector3(cos(a0) * r_out, 0.0, sin(a0) * r_out))
		outer_lines.append(Vector3(cos(a1) * r_out, 0.0, sin(a1) * r_out))
	gizmo.add_lines(core_lines, get_material("core", gizmo))
	gizmo.add_lines(outer_lines, get_material("outer", gizmo))

	# 2. 4 radial funnel cross-section profiles + swirl direction arrows
	var funnel_lines := PackedVector3Array()
	var vx := vortex.global_position.x
	var vz := vortex.global_position.z
	var s_sgn := 1.0 if vortex.spin >= 0.0 else -1.0
	var arrow_len := clampf(r_core * 0.48, 0.25, 1.1)
	var head_len := arrow_len * 0.35

	for q in 4:
		var ang := PI * 0.5 * float(q)
		var c := cos(ang)
		var s := sin(ang)
		var prev := Vector3.ZERO
		for j in PROFILE_STEPS + 1:
			var t := float(j) / float(PROFILE_STEPS)
			var r := t * t * r_out # denser sampling near the steep funnel throat
			var y := vortex.sink_height(Vector2(vx + r * c, vz + r * s), 0.0)
			var pt := Vector3(r * c, y, r * s)
			if j > 0:
				funnel_lines.append(prev)
				funnel_lines.append(pt)
			prev = pt

		# Tangential swirl arrow on the core ring
		var p_base := Vector3(c * r_core, 0.02, s * r_core)
		var tang := Vector3(-s * s_sgn, 0.0, c * s_sgn)
		var rad := Vector3(c, 0.0, s)
		var p_tip := p_base + tang * arrow_len
		funnel_lines.append(p_base)
		funnel_lines.append(p_tip)
		funnel_lines.append(p_tip)
		funnel_lines.append(p_tip - tang * head_len + rad * (head_len * 0.55))
		funnel_lines.append(p_tip)
		funnel_lines.append(p_tip - tang * head_len - rad * (head_len * 0.55))

	gizmo.add_lines(funnel_lines, get_material("funnel", gizmo))

	# 3. Draggable handles: 0 = core radius, 1 = outer radius, 2 = funnel depth
	var handles := PackedVector3Array([
		Vector3(r_core, 0.0, 0.0),
		Vector3(0.0, 0.0, r_out),
		Vector3(0.0, -vortex.funnel_depth, 0.0),
	])
	var ids := PackedInt32Array([0, 1, 2])
	gizmo.add_handles(handles, get_material("handles", gizmo), ids)


func _get_handle_name(_gizmo: EditorNode3DGizmo, handle_id: int, _secondary: bool) -> String:
	match handle_id:
		0: return "Core radius"
		1: return "Outer radius"
		2: return "Funnel depth"
	return ""


func _get_handle_value(gizmo: EditorNode3DGizmo, handle_id: int, _secondary: bool) -> Variant:
	var vortex := gizmo.get_node_3d() as WaterVortex
	if vortex == null:
		return 0.0
	match handle_id:
		0: return vortex.radius
		1: return vortex.outer_radius
		2: return vortex.funnel_depth
	return 0.0


func _set_handle(gizmo: EditorNode3DGizmo, handle_id: int, _secondary: bool,
		camera: Camera3D, screen_pos: Vector2) -> void:
	var vortex := gizmo.get_node_3d() as WaterVortex
	if vortex == null:
		return
	var from := camera.project_ray_origin(screen_pos)
	var dir := camera.project_ray_normal(screen_pos)

	if handle_id == 0 or handle_id == 1:
		if absf(dir.y) < 1e-4:
			return
		var t := (vortex.global_position.y - from.y) / dir.y
		if t < 0.0:
			return
		var local := vortex.to_local(from + dir * t)
		var dist_xz := Vector2(local.x, local.z).length()
		if handle_id == 0:
			vortex.radius = clampf(dist_xz, 0.2, 4.0)
		else:
			vortex.outer_radius = clampf(dist_xz, 2.0, 40.0)
	elif handle_id == 2:
		# Closest point along vortex local Y axis to the cursor ray
		var axis_o := vortex.global_position
		var axis_d := vortex.global_basis.y.normalized()
		var w0 := axis_o - from
		var b := axis_d.dot(dir)
		var denom := 1.0 - b * b
		if absf(denom) < 1e-4:
			return
		var s := (b * dir.dot(w0) - axis_d.dot(w0)) / denom
		vortex.funnel_depth = clampf(-s, 0.0, 10.4)


func _commit_handle(gizmo: EditorNode3DGizmo, handle_id: int, _secondary: bool,
		restore: Variant, cancel: bool) -> void:
	var vortex := gizmo.get_node_3d() as WaterVortex
	if vortex == null:
		return
	var prop := ""
	var cur := 0.0
	match handle_id:
		0:
			prop = "radius"
			cur = vortex.radius
		1:
			prop = "outer_radius"
			cur = vortex.outer_radius
		2:
			prop = "funnel_depth"
			cur = vortex.funnel_depth
	if prop == "":
		return
	if cancel:
		vortex.set(prop, restore)
		return
	var undo := EditorInterface.get_editor_undo_redo()
	undo.create_action("Adjust vortex " + prop)
	undo.add_do_property(vortex, prop, cur)
	undo.add_undo_property(vortex, prop, restore)
	undo.commit_action()
