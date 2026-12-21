# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

class_name FlowingWaterSplash
extends Node3D
## Splash particles for bodies hitting or running through the water: a
## crown of drops thrown up and out, and for a hard hit a few puffs of fine
## spray. One pair of GPUParticles3D for the whole world, fed from code
## (GPUParticles3D.emit_particle), so nothing is drawn or simulated until
## something splashes. Created by WaterManager on the first splash.
##
## emit_particle needs Forward+ or Mobile: on the Compatibility renderer
## there are no splashes (like ripples).

const DROP_COUNT := 1400
const PUFF_COUNT := 320
const DROP_LIFE := 1.6
const PUFF_LIFE := 1.3
## Splashes further than this from the camera are not emitted.
const NEAR_DISTANCE := 60.0

var _drops: GPUParticles3D
var _puffs: GPUParticles3D
var _rng := RandomNumberGenerator.new()
var _light_accum := 1.0

const _FLAGS := GPUParticles3D.EMIT_FLAG_POSITION | GPUParticles3D.EMIT_FLAG_ROTATION_SCALE \
	| GPUParticles3D.EMIT_FLAG_VELOCITY | GPUParticles3D.EMIT_FLAG_COLOR \
	| GPUParticles3D.EMIT_FLAG_CUSTOM


static func is_supported() -> bool:
	return RenderingServer.get_rendering_device() != null


func _ready() -> void:
	_rng.randomize()
	_drops = _make(0.0, DROP_COUNT, DROP_LIFE, WaterSprayFactory._make_draw_mesh(2.0))
	_drops.transform_align = GPUParticles3D.TRANSFORM_ALIGN_Z_BILLBOARD_Y_TO_VELOCITY
	_puffs = _make(1.0, PUFF_COUNT, PUFF_LIFE, WaterSprayFactory._make_draw_mesh(3.0))


func _make(kind: float, count: int, life: float, mesh: QuadMesh) -> GPUParticles3D:
	var em := GPUParticles3D.new()
	em.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := ShaderMaterial.new()
	mat.shader = load("res://addons/flowing_water/render/water_splash.gdshader")
	mat.set_shader_parameter("kind", kind)
	em.process_material = mat
	em.amount = count
	em.lifetime = life
	em.local_coords = false
	em.draw_pass_1 = mesh
	em.custom_aabb = AABB(Vector3(-4000, -4000, -4000), Vector3(8000, 8000, 8000))
	# not emitting: every particle comes from emit_particle()
	em.emitting = false
	add_child(em)
	return em


## A splash at `pos` (on the water surface). `vel`: the velocity of what
## hit the water (drops are thrown along with it); `strength` about 0-1.5:
## 0.1 a running stride, 0.5 jumping in, 1+ a hard fall; `radius` the size
## of what hit it. `amount` scales the particle counts (quality preset).
func splash(pos: Vector3, vel: Vector3, strength: float, radius: float, amount: float = 1.0) -> void:
	if strength <= 0.01 or amount <= 0.01:
		return
	var cam := get_viewport().get_camera_3d() if get_viewport() != null else null
	if cam != null and cam.global_position.distance_to(pos) > NEAR_DISTANCE:
		return
	var s := clampf(strength, 0.0, 1.5)
	var carry := Vector3(vel.x, 0.0, vel.z) * 0.3
	var n_drops := int(round(lerpf(8.0, 160.0, minf(s, 1.0)) * (1.0 + maxf(s - 1.0, 0.0)) * amount))
	for i in n_drops:
		# a crown: drops leave the rim of the hole the body punches, thrown
		# up and outward; most are fine and low, a few heavy and high
		var ang := _rng.randf() * TAU
		var out := Vector3(cos(ang), 0.0, sin(ang))
		var r := _rng.randf()
		var up := (0.9 + (1.4 + 4.0 * s) * r * r) * _rng.randf_range(0.7, 1.0)
		var side := out * _rng.randf_range(0.3, 0.9 + 1.4 * s)
		var v := side + Vector3.UP * up + carry * _rng.randf_range(0.4, 1.2)
		var p := pos + out * radius * _rng.randf_range(0.6, 1.1) + Vector3.UP * 0.02
		var w := 0.009 + pow(_rng.randf(), 3.0) * (0.025 + 0.02 * s)
		var life := minf((up + sqrt(up * up + 2.0 * 9.8 * 0.02)) / 9.8, DROP_LIFE)
		var xf := Transform3D(Basis().scaled(Vector3.ONE * w), p)
		_drops.emit_particle(xf, v,
			Color(_rng.randf_range(0.6, 1.0), 0.96, 0.98, 0.0),
			Color(_rng.randf(), 0.0, life, w), _FLAGS)
	if s < 0.3:
		return
	# the spray: a low skirt of many overlapping, faint puffs around the
	# rim (one or two big ones read as smoke), a few thrown higher
	var n_puffs := int(round((s - 0.2) * 22.0 * amount))
	for i in n_puffs:
		var ang := _rng.randf() * TAU
		var out := Vector3(cos(ang), 0.0, sin(ang))
		var hi := _rng.randf()
		var v := out * _rng.randf_range(0.5, 1.4) * s \
			+ Vector3.UP * _rng.randf_range(0.4, 0.9 + 2.2 * s * hi * hi) + carry
		var p := pos + out * radius * _rng.randf_range(0.7, 1.2) + Vector3.UP * 0.04
		var sz := _rng.randf_range(0.1, 0.2) * (0.7 + 0.4 * s)
		var xf := Transform3D(Basis().scaled(Vector3.ONE * sz), p)
		_puffs.emit_particle(xf, v, Color(0.97, 0.98, 0.99, 0.0),
			Color(_rng.randf(), 0.0, PUFF_LIFE * _rng.randf_range(0.4, 0.8), _rng.randf_range(0.25, 0.6)), _FLAGS)


func _process(delta: float) -> void:
	# the puff shader is unlit: hand it the sun and the wind now and then
	_light_accum += delta
	if _light_accum < 0.5:
		return
	_light_accum = 0.0
	var mgr := get_parent()
	if mgr == null:
		return
	var sun: DirectionalLight3D = mgr._find_sun(0.5) if mgr.has_method("_find_sun") else null
	var dir := Vector3(0.3, 0.8, 0.2)
	var col := Color(1.0, 0.97, 0.9)
	if sun != null and is_instance_valid(sun) and sun.is_inside_tree():
		dir = sun.global_transform.basis.z.normalized()
		col = sun.light_color * minf(sun.light_energy, 2.0)
	# the hour's sky light (WaterManager.sky_light): without it drops and spray
	# stay daytime white at night (as in WaterSprayFactory._update_light)
	var sky: Color = mgr.sky_light if "sky_light" in mgr else Color(0.365, 0.38, 0.395)
	var lit := Vector3(minf((sky.r + col.r * 0.34) * 1.08, 1.0), minf((sky.g + col.g * 0.34) * 1.08, 1.0),
			minf((sky.b + col.b * 0.34) * 1.08, 1.0))
	var dm := (_drops.draw_pass_1 as QuadMesh).material
	if dm is ShaderMaterial:
		(dm as ShaderMaterial).set_shader_parameter("light", lit)
	var m := (_puffs.draw_pass_1 as QuadMesh).material as ShaderMaterial
	m.set_shader_parameter("sun_dir", dir)
	m.set_shader_parameter("sun_color", Vector3(col.r, col.g, col.b) * 0.75)
	m.set_shader_parameter("sky_color", Vector3(sky.r, sky.g, sky.b))
	var cloud: Texture2D = mgr.mist_texture if "mist_texture" in mgr else null
	m.set_shader_parameter("cloud_tex", cloud)
	m.set_shader_parameter("clouds", cloud != null)
	if mgr.has_method("get_wind"):
		var wind: Vector3 = mgr.get_wind(global_position)
		(_puffs.process_material as ShaderMaterial).set_shader_parameter("wind", wind)
