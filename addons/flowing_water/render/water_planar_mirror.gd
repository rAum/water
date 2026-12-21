# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

@tool
class_name WaterPlanarMirror
extends Node
## Half-resolution linear-HDR planar reflection pass for NEXTGEN water.
## Active ONLY when at least one visible registered body uses Variant.NEXTGEN,
## quality >= MEDIUM, the camera is above water, and a flat pond/lake or gentle
## river plane lies within range. Zero GPU cost for non-NEXTGEN scenes.

const MIRROR_WATER_LAYER := 1 << 19 # layer 20: visible to main_cam, hidden from mirror_cam
const MIRROR_SKIP_LAYER := 1 << 18  # layer 19: small shore details skipped in reflection pass
const MIN_WIDTH := 256
const MAX_POND_DIST := 120.0
const MAX_RIVER_DIST := 240.0
const MAX_RIVER_SLOPE := 0.30 # max |dy| over 6 m sample span (gentle meandering rivers only)
const TAG_REFRESH_INTERVAL := 0.5

var _vp: SubViewport
var _cam: Camera3D
var _mirror_env: Environment
var _src_env: Environment
var _mirror_env_dirty := true
var _active := false
var _published_inactive := false
var _bound_vp_tex := false
var _last_plane_y := 0.0
var _water_meshes: Array[MeshInstance3D] = []
var _last_registry_count := -1
var _tag_accum := 0.0
var _cfg_bodies: Array[Node3D] = []
var _cfg_junctions: Array[Node3D] = []
var _cfg_quality := 0
var _cfg_camera_under := false
var _cfg_ready := false
var _cached_body: Node3D
var _body_scan_accum := 0.0
var _last_scan_cam := Vector3.INF
var editor_preview := true

static var _fallback_tex: ImageTexture


func _ready() -> void:
	# Run strictly after FlyCamera / gameplay camera scripts to eliminate 1-frame mirror lag.
	process_priority = 4096
	_publish_inactive()


func configure(
	bodies: Array[Node3D],
	junctions: Array[Node3D],
	quality: int,
	camera_under: bool
) -> void:
	_cfg_bodies = bodies
	_cfg_junctions = junctions
	_cfg_quality = quality
	_cfg_camera_under = camera_under
	_cfg_ready = true


func _process(_delta: float) -> void:
	if not _cfg_ready:
		return
	var main_cam: Camera3D = null
	if Engine.is_editor_hint():
		if not editor_preview:
			deactivate()
			return
		var ei: Object = Engine.get_singleton("EditorInterface")
		var vp: Viewport = ei.get_editor_viewport_3d(0) if ei != null else null
		main_cam = vp.get_camera_3d() if vp != null else null
	else:
		main_cam = get_viewport().get_camera_3d() if get_viewport() != null else null
	update_mirror(main_cam, _cfg_bodies, _cfg_junctions, _cfg_quality, _cfg_camera_under)


func _ensure_viewport() -> void:
	if _vp != null:
		return
	_vp = SubViewport.new()
	_vp.name = "NextgenMirrorViewport"
	_vp.use_hdr_2d = true
	_vp.use_debanding = false
	_vp.scaling_3d_scale = 1.0
	_vp.msaa_3d = Viewport.MSAA_DISABLED
	_vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	_vp.positional_shadow_atlas_size = 0
	_vp.mesh_lod_threshold = 4.0
	_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_vp.size = Vector2i(480, 270)
	_bound_vp_tex = false
	add_child(_vp)

	_cam = Camera3D.new()
	_cam.name = "NextgenMirrorCamera"
	_cam.current = true
	_vp.add_child(_cam)


func update_mirror(
	main_cam: Camera3D,
	bodies: Array[Node3D],
	junctions: Array[Node3D],
	quality: int,
	camera_under: bool
) -> void:
	if (Engine.is_editor_hint() and not editor_preview) or main_cam == null or not is_instance_valid(main_cam) \
			or camera_under or quality < 2 \
			or (main_cam.cull_mask & MIRROR_WATER_LAYER) == 0 \
			or RenderingServer.get_current_rendering_method() == "gl_compatibility" \
			or DisplayServer.get_name() == "headless":
		deactivate()
		return

	var dt := get_process_delta_time()
	_body_scan_accum += dt
	var need_scan := _cached_body == null or not is_instance_valid(_cached_body) \
		or not _cached_body.is_visible_in_tree() or _body_scan_accum >= 0.25 \
		or main_cam.global_position.distance_squared_to(_last_scan_cam) > 900.0
	if need_scan:
		_body_scan_accum = 0.0
		_last_scan_cam = main_cam.global_position
		_cached_body = _pick_reflection_body(main_cam, bodies)
	if _cached_body == null:
		deactivate()
		return
	var plane_info := _eval_plane_y(main_cam, _cached_body)
	if not bool(plane_info["valid"]):
		_cached_body = null
		deactivate()
		return

	var plane_y: float = float(plane_info["y"])
	if main_cam.global_position.y <= plane_y + 0.08:
		deactivate()
		return

	var was_inactive := not _active
	_ensure_viewport()
	_active = true
	_last_plane_y = plane_y

	# Hide water meshes from mirror_cam in O(N), refreshed periodically or on registry change
	_tag_accum += dt
	var reg_count := bodies.size() + junctions.size()
	if was_inactive or reg_count != _last_registry_count or _tag_accum >= TAG_REFRESH_INTERVAL:
		_tag_accum = 0.0
		_last_registry_count = reg_count
		_tag_water_meshes(bodies, junctions)

	# Scale mirror viewport resolution cleanly by quality for crisp Retina/fullscreen reflections
	var main_vp := main_cam.get_viewport()
	var win_sz := Vector2i(1280, 720)
	if main_vp != null:
		var r := main_vp.get_visible_rect().size
		if r.x > 8.0 and r.y > 8.0:
			win_sz = Vector2i(int(r.x), int(r.y))
	var scale_f := 0.35 if Engine.is_editor_hint() else (0.45 if quality >= 3 else 0.35)
	var max_w := 480 if Engine.is_editor_hint() else (600 if quality >= 3 else 448)
	var min_w := 320 if quality >= 3 else MIN_WIDTH
	var mw := clampi(int(round(float(win_sz.x) * scale_f)), min_w, max_w)
	var mh := maxi(180, int(round(float(mw) * float(win_sz.y) / maxf(float(win_sz.x), 1.0))))
	if _vp.size != Vector2i(mw, mh):
		_vp.size = Vector2i(mw, mh)

	# Build exact +1 determinant mirrored camera transform across y = plane_y
	var xf := main_cam.global_transform
	var pos_m := Vector3(xf.origin.x, 2.0 * plane_y - xf.origin.y, xf.origin.z)
	var bx := Vector3(xf.basis.x.x, -xf.basis.x.y, xf.basis.x.z)
	var by := Vector3(-xf.basis.y.x, xf.basis.y.y, -xf.basis.y.z)
	var bz := Vector3(xf.basis.z.x, -xf.basis.z.y, xf.basis.z.z)
	_cam.global_transform = Transform3D(Basis(bx, by, bz).orthonormalized(), pos_m)

	_cam.fov = main_cam.fov
	_cam.near = main_cam.near
	_cam.far = minf(main_cam.far, 900.0)
	_cam.keep_aspect = main_cam.keep_aspect
	_cam.projection = main_cam.projection
	if _cam.projection == Camera3D.PROJECTION_ORTHOGONAL:
		_cam.size = main_cam.size
	_cam.cull_mask = main_cam.cull_mask & ~(MIRROR_WATER_LAYER | MIRROR_SKIP_LAYER)

	# Clone environment without tonemapping / expensive screen-space FX so the
	# HDR reflection viewport outputs clean linear HDR light.
	var world := main_cam.get_world_3d()
	if world != null and world.environment != null:
		if _src_env != world.environment:
			_disconnect_src_env()
			_src_env = world.environment
			if not _src_env.changed.is_connected(_on_src_env_changed):
				_src_env.changed.connect(_on_src_env_changed)
			_mirror_env_dirty = true
		if _mirror_env == null or _mirror_env_dirty:
			_mirror_env_dirty = false
			_mirror_env = _src_env.duplicate() as Environment
			_mirror_env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
			_mirror_env.glow_enabled = false
			_mirror_env.ssao_enabled = false
			_mirror_env.ssil_enabled = false
			_mirror_env.sdfgi_enabled = false
			_mirror_env.volumetric_fog_enabled = false
		_cam.environment = _mirror_env
	else:
		_disconnect_src_env()
		_mirror_env = null
		_cam.environment = null

	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	if not _bound_vp_tex or was_inactive:
		RenderingServer.global_shader_parameter_set("flowing_water_mirror_tex", _vp.get_texture())
		_bound_vp_tex = true
	_published_inactive = false
	RenderingServer.global_shader_parameter_set("flowing_water_mirror_plane", Vector4(0.0, plane_y, 0.0, 1.0))
	RenderingServer.global_shader_parameter_set("flowing_water_mirror_cam_pos", pos_m)


func _on_src_env_changed() -> void:
	_mirror_env_dirty = true


func _disconnect_src_env() -> void:
	if _src_env != null and is_instance_valid(_src_env) and _src_env.changed.is_connected(_on_src_env_changed):
		_src_env.changed.disconnect(_on_src_env_changed)
	_src_env = null


func deactivate() -> void:
	if _vp != null and _vp.render_target_update_mode != SubViewport.UPDATE_DISABLED:
		_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_cached_body = null
	if _active or not _water_meshes.is_empty():
		_restore_water_meshes()
		_active = false
	if not _published_inactive:
		_publish_inactive()


func restore_body(body: Node3D) -> void:
	if body == null or not is_instance_valid(body):
		return
	for ch in body.get_children(true):
		if ch is MeshInstance3D:
			var mi := ch as MeshInstance3D
			if mi.layers == MIRROR_WATER_LAYER:
				mi.layers = 1
			_water_meshes.erase(mi)


func _tag_water_meshes(bodies: Array[Node3D], junctions: Array[Node3D]) -> void:
	var kept: Array[MeshInstance3D] = []
	var new_ids: Dictionary = {}
	for group in [bodies, junctions]:
		for body in group:
			if body == null or not is_instance_valid(body):
				continue
			for ch in body.get_children(true):
				if ch is MeshInstance3D:
					var mi := ch as MeshInstance3D
					# In the editor, only tag internal generated meshes so we never dirty saved .tscn files
					if Engine.is_editor_hint() and mi.owner != null:
						continue
					if mi.layers != MIRROR_WATER_LAYER:
						mi.layers = MIRROR_WATER_LAYER
					kept.append(mi)
					new_ids[mi.get_instance_id()] = true
	for old in _water_meshes:
		if is_instance_valid(old) and not new_ids.has(old.get_instance_id()) and old.layers == MIRROR_WATER_LAYER:
			old.layers = 1
	_water_meshes = kept


func _restore_water_meshes() -> void:
	for mi in _water_meshes:
		if is_instance_valid(mi) and mi.layers == MIRROR_WATER_LAYER:
			mi.layers = 1
	_water_meshes.clear()
	_last_registry_count = -1


func _pick_reflection_body(main_cam: Camera3D, bodies: Array[Node3D]) -> Node3D:
	var cam_pos := main_cam.global_position
	var cam_fwd := -main_cam.global_basis.z
	var cam_fwd_xz := Vector3(cam_fwd.x, 0.0, cam_fwd.z)
	if cam_fwd_xz.length_squared() < 1e-4:
		cam_fwd_xz = Vector3(0.0, 0.0, -1.0)
	else:
		cam_fwd_xz = cam_fwd_xz.normalized()
	var look_ahead := clampf(absf(cam_pos.y) * 1.5 + 12.0, 10.0, 90.0)
	var look_pt := cam_pos + cam_fwd_xz * look_ahead

	var best_pond: Node3D
	var best_pond_d2 := MAX_POND_DIST * MAX_POND_DIST

	for b in bodies:
		if not is_instance_valid(b) or not b.is_visible_in_tree():
			continue
		if not (b is WaterPond):
			continue
		var st: WaterStyle = b.get("style")
		if st == null or st.shader_variant != WaterStyle.Variant.NEXTGEN:
			continue
		var pond := b as WaterPond
		var box := pond.get_water_aabb()
		var d2 := cam_pos.clamp(box.position, box.end).distance_squared_to(cam_pos)
		if d2 < best_pond_d2:
			best_pond_d2 = d2
			best_pond = b

	if best_pond != null:
		return best_pond

	# Otherwise pick nearest gentle meandering NEXTGEN river near the camera's view point
	var best_river: Node3D
	var best_river_d2 := MAX_RIVER_DIST * MAX_RIVER_DIST

	for b in bodies:
		if not is_instance_valid(b) or not b.is_visible_in_tree():
			continue
		if not (b is WaterRiver):
			continue
		var st: WaterStyle = b.get("style")
		if st == null or st.shader_variant != WaterStyle.Variant.NEXTGEN:
			continue
		var rv := b as WaterRiver
		if rv.curve == null or rv.curve.get_baked_length() < 1.0:
			continue
		var local_look := rv.to_local(look_pt)
		var local_cam := rv.to_local(cam_pos)
		var s_look := rv.curve.get_closest_offset(local_look)
		var s_cam := rv.curve.get_closest_offset(local_cam)
		var total_len := rv.curve.get_baked_length()
		var p_look: Vector3 = rv.global_transform * rv.curve.sample_baked(s_look, true)
		var p_cam: Vector3 = rv.global_transform * rv.curve.sample_baked(s_cam, true)
		var d2_look := Vector2(p_look.x - look_pt.x, p_look.z - look_pt.z).length_squared()
		var d2_cam := Vector2(p_cam.x - cam_pos.x, p_cam.z - cam_pos.z).length_squared()
		var s := s_look if d2_look <= d2_cam else s_cam
		var d2 := minf(d2_look, d2_cam)
		if d2 > best_river_d2:
			continue
		var pa: Vector3 = rv.global_transform * rv.curve.sample_baked(clampf(s - 3.0, 0.0, total_len), true)
		var pb: Vector3 = rv.global_transform * rv.curve.sample_baked(clampf(s + 3.0, 0.0, total_len), true)
		if absf(pa.y - pb.y) <= MAX_RIVER_SLOPE:
			best_river_d2 = d2
			best_river = rv

	return best_river


func _eval_plane_y(main_cam: Camera3D, body: Node3D) -> Dictionary:
	if body == null or not is_instance_valid(body) or not body.is_visible_in_tree():
		return {"valid": false, "y": 0.0}
	var st: WaterStyle = body.get("style")
	if st == null or st.shader_variant != WaterStyle.Variant.NEXTGEN:
		return {"valid": false, "y": 0.0}
	var cam_pos := main_cam.global_position
	if body is WaterPond:
		var pond := body as WaterPond
		var box := pond.get_water_aabb()
		if cam_pos.clamp(box.position, box.end).distance_squared_to(cam_pos) > MAX_POND_DIST * MAX_POND_DIST:
			return {"valid": false, "y": 0.0}
		return {"valid": true, "y": pond.water_level()}
	if body is WaterRiver:
		var rv := body as WaterRiver
		if rv.curve == null:
			return {"valid": false, "y": 0.0}
		var total_len := rv.curve.get_baked_length()
		if total_len < 1.0:
			return {"valid": false, "y": 0.0}
		var s_cam := rv.curve.get_closest_offset(rv.to_local(cam_pos))
		var p_cam: Vector3 = rv.global_transform * rv.curve.sample_baked(s_cam, true)
		var d2_xz := Vector2(p_cam.x - cam_pos.x, p_cam.z - cam_pos.z).length_squared()
		if d2_xz > MAX_RIVER_DIST * MAX_RIVER_DIST:
			return {"valid": false, "y": 0.0}
		var p_prev := rv.curve.sample_baked(maxf(s_cam - 0.5, 0.0), true)
		var p_next := rv.curve.sample_baked(minf(s_cam + 0.5, total_len), true)
		var tan_w := rv.global_transform.basis * (p_next - p_prev)
		tan_w = tan_w.normalized() if tan_w.length_squared() > 1e-6 else Vector3.FORWARD
		var fwd := -main_cam.global_basis.z
		var s_focus := clampf(s_cam + clampf(fwd.dot(tan_w) * 28.0, -8.0, 42.0), 0.0, total_len)
		var pa: Vector3 = rv.global_transform * rv.curve.sample_baked(clampf(s_focus - 3.0, 0.0, total_len), true)
		var pb: Vector3 = rv.global_transform * rv.curve.sample_baked(clampf(s_focus + 3.0, 0.0, total_len), true)
		if absf(pa.y - pb.y) > MAX_RIVER_SLOPE:
			return {"valid": false, "y": 0.0}
		var py: float = (rv.global_transform * rv.curve.sample_baked(s_focus, true)).y
		return {"valid": true, "y": py}
	return {"valid": false, "y": 0.0}


static func _get_fallback_tex() -> ImageTexture:
	if _fallback_tex == null:
		var img := Image.create_empty(4, 4, false, Image.FORMAT_RGBAH)
		img.fill(Color(0.0, 0.0, 0.0, 0.0))
		_fallback_tex = ImageTexture.create_from_image(img)
	return _fallback_tex


func _publish_inactive() -> void:
	_bound_vp_tex = false
	_published_inactive = true
	RenderingServer.global_shader_parameter_set("flowing_water_mirror_tex", _get_fallback_tex())
	RenderingServer.global_shader_parameter_set("flowing_water_mirror_plane", Vector4(0.0, 0.0, 0.0, 0.0))
	RenderingServer.global_shader_parameter_set("flowing_water_mirror_cam_pos", Vector3(0.0, -1e5, 0.0))


func _exit_tree() -> void:
	_disconnect_src_env()
	deactivate()
