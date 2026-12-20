# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

@tool
class_name WaterSprayFactory
extends Node3D
## Builds and manages the GPUParticles3D emitters for spray (droplets at
## rocks), the drops that fall with a waterfall, and the three layers at its
## foot - churn, burst and mist - and the veil of mist a high fall sheds on its
## way down, from baked emission points. Emits only when
## the camera is near, and scales particle counts with the quality preset.

const NEAR_DISTANCE := 45.0
const SPRAY_BASE_COUNT := 500
const MIST_BASE_COUNT := 420
const CHURN_BASE_COUNT := 1600
const BURST_BASE_COUNT := 2000
const VEIL_PER_METRE := 16.0
const VEIL_MAX_COUNT := 320
const TABLE_SIZE := 256

var _spray: GPUParticles3D
var _mist: GPUParticles3D
var _fall: GPUParticles3D
var _churn: GPUParticles3D
var _burst: GPUParticles3D
var _veil: GPUParticles3D
var _check_accum := 0.0


## foot_pts / foot_dirs: where falls hit their pools (as drawn by the
## river mesh), with the downstream direction and landing speed (in y).
## power: strength of the impact (1 = an ordinary stream's fall).
## over_water: draw the mist after the water too (churn and burst always
## are), so it also shows in front of the sheet (it writes depth: spray behind
## it stays hidden).
## move_fall: moves the baked drops of the falls to where they are drawn.
## layers: amount of churn (x), burst (y) and mist (z) at the feet of the
## falls; 1 = as designed, 0 = none.
## veil: how much fine mist the falling sheet sheds on its way down (0 = none).
## fall_drop: metres each of those drops has fallen below its brink.
static func build_for(owner_node: Node3D, segments: Array[WaterData],
		foot_pts := PackedVector3Array(), foot_dirs := PackedVector3Array(), power := 1.0, over_water := false,
		move_fall := Callable(), layers := Vector3.ONE, veil := 1.0, fall_drop := Callable()) -> WaterSprayFactory:
	var spray_pts := PackedVector3Array()
	var spray_w := PackedFloat32Array()
	var spray_v := PackedVector3Array()
	var mist_pts := PackedVector3Array()
	var mist_vel := PackedVector3Array()
	var fall_pts := PackedVector3Array()
	var fall_vel := PackedVector3Array()
	for data in segments:
		if data == null:
			continue
		fall_pts.append_array(move_fall.call(data.fall_points) if move_fall.is_valid() else data.fall_points)
		fall_vel.append_array(data.fall_velocities)
		spray_pts.append_array(data.spray_points)
		spray_w.append_array(data.spray_weights)
		spray_v.append_array(data.spray_velocities)
		mist_pts.append_array(data.mist_points)
		mist_vel.resize(mist_pts.size())
	if spray_pts.is_empty() and mist_pts.is_empty() and fall_pts.is_empty() and foot_pts.is_empty():
		return null
	# a weak fall throws fewer puffs; a strong one bigger ones, and fewer of
	# them, or they would pile up into a wall (and cost as much)
	power = clampf(power, 0.4, 2.0)
	var share := minf(power, 1.0 / power)
	var node := WaterSprayFactory.new()
	node.name = "Spray"
	if not spray_pts.is_empty():
		node._spray = node._make_emitter(
			_importance_table(spray_pts, spray_w, spray_v), 0.0,
			clampi(spray_pts.size(), 12, SPRAY_BASE_COUNT), 0.6, 0.4)
	if not fall_pts.is_empty():
		var fw := PackedFloat32Array()
		fw.resize(fall_pts.size())
		fw.fill(1.0)
		node._fall = node._make_emitter(
			_importance_table(fall_pts, fw, fall_vel), 2.0,
			clampi(fall_pts.size() * 8, 80, 2400), 0.8, 0.4)
	if not fall_pts.is_empty() and veil > 0.01:
		# the veil: mist comes off water that has fallen a while and broken
		# up, so a point sheds more of it the further it is below the brink
		# (the baked speed levels off, so it cannot tell 5 m from 20 m)
		var drops: PackedFloat32Array = fall_drop.call(fall_pts) if fall_drop.is_valid() else PackedFloat32Array()
		var vw := PackedFloat32Array()
		var deepest := 0.0
		for n in fall_pts.size():
			var d := drops[n] if n < drops.size() else \
					(fall_vel[n].length_squared() / 19.6 if n < fall_vel.size() else 0.0)
			vw.append(smoothstep(1.0, 6.0, d))
			deepest = maxf(deepest, d)
		if deepest > 1.5:
			# as many puffs as there is fall to shed them: a 3 m fall has a
			# wisp, a 20 m one a veil
			var want := VEIL_PER_METRE * (deepest - 1.0) * minf(veil, 2.0)
			node._veil = node._make_emitter(
				_importance_table(fall_pts, vw, fall_vel), 4.0,
				clampi(int(want), 8, VEIL_MAX_COUNT), 4.0, 0.4)
			node._veil.process_material.set_shader_parameter("power", power)
			# always after the water: it hangs in front of the sheet
			(node._veil.draw_pass_1 as QuadMesh).material.render_priority = 1
	if not foot_pts.is_empty():
		var fw := PackedFloat32Array()
		fw.resize(foot_pts.size())
		fw.fill(1.0)
		# the ends of a foot line have half the neighbours of its middle:
		# fewer, smaller puffs there, or they stand out beside the sheet
		var mid := _foot_middle(foot_pts)
		for n in fw.size():
			fw[n] = 0.35 + 0.65 * mid[n]
		var foot_table := _importance_table(foot_pts, fw, foot_dirs, mid)
		# churn: a bank of dense white puffs along the foot. It is what hides
		# the line where the sheet meets the pool, so it stays dense: a
		# stronger fall gets bigger puffs, not more of them
		if layers.x > 0.01:
			node._churn = node._make_emitter(foot_table, 3.0,
				clampi(int(foot_pts.size() * 14 * layers.x), 40, int(CHURN_BASE_COUNT * maxf(layers.x, 1.0))),
				1.1 * sqrt(power), 0.45)
			node._churn.process_material.set_shader_parameter("power", power)
			var cm := (node._churn.draw_pass_1 as QuadMesh).material as ShaderMaterial
			cm.set_shader_parameter("soft_distance", 0.3)
			cm.set_shader_parameter("crisp", 0.5)
			cm.set_shader_parameter("shade", 1.0)
			cm.render_priority = 1
		# burst: drops thrown out of the impact on arcs
		if layers.y > 0.01:
			node._burst = node._make_emitter(foot_table, 5.0,
				clampi(int(foot_pts.size() * 26 * layers.y), 40, int(BURST_BASE_COUNT * maxf(layers.y, 1.0))),
				1.0 * sqrt(power), 0.5)
			node._burst.process_material.set_shader_parameter("power", power)
			((node._burst.draw_pass_1 as QuadMesh).material as ShaderMaterial).render_priority = 1
		# and the mist rises mostly from there, not from the whole pool
		for n in foot_pts.size():
			for rep_n in 3:
				mist_pts.append(foot_pts[n])
				mist_vel.append(foot_dirs[n])
	if not mist_pts.is_empty() and layers.z > 0.01:
		var w := PackedFloat32Array()
		w.resize(mist_pts.size())
		w.fill(1.0)
		node._mist = node._make_emitter(
			_importance_table(mist_pts, w, mist_vel), 1.0,
			clampi(int(minf(mist_pts.size() * 3, MIST_BASE_COUNT) * share * layers.z), 12, int(MIST_BASE_COUNT * maxf(layers.z, 1.0))),
			3.6 * sqrt(power), 0.5)
		node._mist.process_material.set_shader_parameter("power", power)
		if over_water:
			(node._mist.draw_pass_1 as QuadMesh).material.render_priority = 1
	return node


## Expands weighted points into a fixed table so the shader can sample
## uniformly (the prototype's cumulative-sum search, done once on the CPU).
## For every foot point: 1 in the middle of its line, towards 0 at the ends
## (by how many other foot points lie within reach of it).
static func _foot_middle(pts: PackedVector3Array) -> PackedFloat32Array:
	const REACH := 0.7
	var counts := PackedFloat32Array()
	counts.resize(pts.size())
	# (sorted along x, so each point only looks at its near ones)
	var order: Array = range(pts.size())
	order.sort_custom(func(a: int, b: int) -> bool: return pts[a].x < pts[b].x)
	for oi in order.size():
		var a: int = order[oi]
		var oj := oi + 1
		while oj < order.size() and pts[order[oj]].x - pts[a].x < REACH:
			var b: int = order[oj]
			if pts[a].distance_squared_to(pts[b]) < REACH * REACH:
				counts[a] += 1.0
				counts[b] += 1.0
			oj += 1
	var sorted := counts.duplicate()
	sorted.sort()
	var full: float = maxf(sorted[int(sorted.size() * 0.8)], 1.0) if not sorted.is_empty() else 1.0
	var out := PackedFloat32Array()
	out.resize(pts.size())
	for n in pts.size():
		out[n] = smoothstep(0.5, 0.85, counts[n] / full)
	return out


static func _importance_table(pts: PackedVector3Array, w: PackedFloat32Array,
		vel: PackedVector3Array, extra := PackedFloat32Array()) -> ImageTexture:
	var total := 0.0
	var cum := PackedFloat32Array()
	for n in pts.size():
		total += maxf(w[n], 0.001)
		cum.append(total)
	var data := PackedFloat32Array()
	data.resize(TABLE_SIZE * 2 * 4)
	for t in TABLE_SIZE:
		var r := (float(t) + 0.5) / float(TABLE_SIZE) * total
		var lo := 0
		var hi := cum.size() - 1
		while lo < hi:
			var mid := (lo + hi) >> 1
			if cum[mid] < r:
				lo = mid + 1
			else:
				hi = mid
		var o := t * 4
		data[o] = pts[lo].x
		data[o + 1] = pts[lo].y
		data[o + 2] = pts[lo].z
		data[o + 3] = 1.0
		var o2 := (TABLE_SIZE + t) * 4
		var v := vel[lo] if lo < vel.size() else Vector3.ZERO
		data[o2] = v.x
		data[o2 + 1] = v.y
		data[o2 + 2] = v.z
		data[o2 + 3] = extra[lo] if lo < extra.size() else 1.0
	var img := Image.create_from_data(TABLE_SIZE, 2, false, Image.FORMAT_RGBAF, data.to_byte_array())
	return ImageTexture.create_from_image(img)


func _make_emitter(table: ImageTexture, kind: float, count: int,
		lifetime: float, lifetime_rand: float) -> GPUParticles3D:
	var em := GPUParticles3D.new()
	# spray is too fine to throw shadows: as casters, thousands of sprites
	# speckle the falling sheet behind them
	em.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := ShaderMaterial.new()
	mat.shader = load("res://addons/flowing_water/render/water_spray.gdshader")
	mat.set_shader_parameter("points_tex", table)
	mat.set_shader_parameter("point_count", TABLE_SIZE)
	mat.set_shader_parameter("kind", kind)
	mat.set_shader_parameter("life_rand", lifetime_rand)
	em.process_material = mat
	em.amount = count
	em.lifetime = lifetime
	em.local_coords = false
	em.draw_pass_1 = _make_draw_mesh(kind)
	if _is_drop(kind):
		# falling drops are streaks: the quad's Y axis follows the velocity
		em.transform_align = GPUParticles3D.TRANSFORM_ALIGN_Z_BILLBOARD_Y_TO_VELOCITY
	em.custom_aabb = AABB(Vector3(-2000, -2000, -2000), Vector3(4000, 4000, 4000))
	em.emitting = false
	add_child(em)
	return em


## Kinds drawn as streaks along their velocity (see water_spray.gdshader).
static func _is_drop(kind: float) -> bool:
	return (kind > 1.5 and kind < 2.5) or kind > 4.5


static var _soft_tex: Texture2D

## Ragged puff sprite (generated once by WaterNoise.generate_puff).
static func _soft_circle() -> Texture2D:
	if _soft_tex != null:
		return _soft_tex
	var path := "res://addons/flowing_water/render/water_puff.res"
	if ResourceLoader.exists(path):
		_soft_tex = load(path)
	else:
		_soft_tex = WaterNoise.generate_puff(128)
	return _soft_tex


static func _make_draw_mesh(kind: float) -> QuadMesh:
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	if _is_drop(kind):
		var dm := ShaderMaterial.new()
		dm.shader = load("res://addons/flowing_water/render/water_droplet.gdshader")
		quad.material = dm
		return quad
	if kind > 0.5:
		# mist and impact spray: big, stacked many deep - a cheap shader
		# lit from the sun's direction (see water_mist.gdshader)
		var mm := ShaderMaterial.new()
		mm.shader = load("res://addons/flowing_water/render/water_mist.gdshader")
		mm.set_shader_parameter("puff_tex", _soft_circle())
		mm.set_shader_parameter("soft_distance", 0.5)
		quad.material = mm
		return quad
	var m := StandardMaterial3D.new()
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	# without this the particle's own scale is dropped and every droplet
	# is drawn as a 1 m quad
	m.billboard_keep_scale = true
	m.vertex_color_use_as_albedo = true
	m.albedo_texture = _soft_circle()
	m.no_depth_test = false
	# soft particles: fade where the sprite meets water, rocks or banks
	m.proximity_fade_enabled = true
	m.proximity_fade_distance = 0.08
	m.disable_receive_shadows = true
	quad.material = m
	return quad


## Spray and mist are unlit: hand them the sun's direction and colour and the sky's light.
func _update_light(mgr: Node) -> void:
	var sun: DirectionalLight3D = mgr._find_sun(0.4) if mgr != null and mgr.has_method("_find_sun") else null
	var dir := Vector3(0.3, 0.8, 0.2)
	var col := Color(1.0, 0.97, 0.9)
	if sun != null:
		dir = sun.global_transform.basis.z.normalized()
		col = sun.light_color * minf(sun.light_energy, 2.0)
	var sky: Color = mgr.sky_light if mgr != null and "sky_light" in mgr else Color(0.365, 0.38, 0.395)
	# drops have no side to the sun: one light for all of them, about white on a clear day
	var lit := Color(minf((sky.r + col.r * 0.34) * 1.08, 1.0), minf((sky.g + col.g * 0.34) * 1.08, 1.0),
			minf((sky.b + col.b * 0.34) * 1.08, 1.0))
	for em: GPUParticles3D in [_fall, _burst]:
		if em != null:
			((em.draw_pass_1 as QuadMesh).material as ShaderMaterial).set_shader_parameter("light", Vector3(lit.r, lit.g, lit.b))
	if _spray != null:
		((_spray.draw_pass_1 as QuadMesh).material as StandardMaterial3D).albedo_color = lit.linear_to_srgb()
	var cloud: Texture2D = mgr.mist_texture if mgr != null and "mist_texture" in mgr else null
	for em: GPUParticles3D in [_mist, _churn, _veil]:
		if em == null or not ((em.draw_pass_1 as QuadMesh).material is ShaderMaterial):
			continue
		var m := (em.draw_pass_1 as QuadMesh).material as ShaderMaterial
		m.set_shader_parameter("cloud_tex", cloud)
		m.set_shader_parameter("clouds", cloud != null)
		m.set_shader_parameter("sun_dir", dir)
		m.set_shader_parameter("sun_color", Vector3(col.r, col.g, col.b) * 0.75)
		m.set_shader_parameter("sky_color", Vector3(sky.r, sky.g, sky.b))


func _process(delta: float) -> void:
	_check_accum += delta
	if _check_accum < 0.4:
		return
	_check_accum = 0.0
	var cam := get_viewport().get_camera_3d() if get_viewport() != null else null
	if cam == null:
		return
	var mgr := get_tree().root.get_node_or_null("WaterManager")
	var amount: float = mgr.spray_amount() if mgr != null else 1.0
	var wind: Vector3 = mgr.get_wind(global_position) if mgr != null else Vector3(0.4, 0, 0.3)
	_update_light(mgr)
	for em: GPUParticles3D in [_spray, _mist, _fall, _churn, _burst, _veil]:
		if em == null:
			continue
		var near := false
		if em.process_material is ShaderMaterial:
			# near check against the emission table's rough bounds via parent
			near = cam.global_position.distance_to(global_position) < NEAR_DISTANCE * 3.0
			var parent := get_parent()
			if parent != null and parent.has_method("get_water_aabb"):
				var aabb: AABB = parent.get_water_aabb()
				near = aabb.grow(NEAR_DISTANCE).has_point(cam.global_position)
			em.process_material.set_shader_parameter("wind", wind)
		em.emitting = near and amount > 0.01
		# (the churn hides the foot of the fall: a low preset thins it less)
		em.amount_ratio = lerpf(0.55, 1.0, amount) if em == _churn else amount
