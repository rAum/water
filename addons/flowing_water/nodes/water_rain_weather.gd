# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

class_name WaterRainWeather
extends Node
## Optional: the weather that goes with `WaterManager.rain_intensity`. Rain
## under a blue sky and a hard sun never looks right, however good the drops
## are. Put this node in a scene and, as it rains, its sky clouds over, the
## sun fades into flat grey light, the distance drowns in haze and the ground
## gets wet (`WaterManager.rain_wetness`), then dries after the rain.
##
## It works on the scene's own Environment and sun and puts back what it
## found when the rain is over or the node leaves the tree. If your game has
## a weather system of its own, leave this node out and drive the same
## settings from there. A ProceduralSkyMaterial turns grey; any other sky is
## only dimmed.

## The sun to dim; empty = the brightest DirectionalLight3D in the scene.
@export var sun: DirectionalLight3D
## Seconds for the sky to cloud over or clear.
@export_range(0.0, 60.0) var cloud_time := 4.0
## Seconds a downpour takes to soak the ground, and the ground to dry.
@export_range(0.0, 120.0) var soak_time := 8.0
@export_range(0.0, 600.0) var dry_time := 40.0
## Fog density added by a downpour (exponential fog, per metre).
@export_range(0.0, 0.1, 0.001) var haze := 0.011
@export var cloud_color := Color(0.7, 0.73, 0.76)

var _env: Environment
var _sky: ProceduralSkyMaterial
var _base := {}
var _clouds := 0.0
var _rain := 0.0
var _applied := Vector2(-1.0, -1.0)


func _exit_tree() -> void:
	_restore()
	var mgr := _manager()
	if mgr != null:
		mgr.rain_wetness = 0.0


func _manager() -> Node:
	return get_tree().root.get_node_or_null("WaterManager")


func _process(delta: float) -> void:
	_step(delta)


## Skips the transitions: the weather of the current rain, at once.
func snap() -> void:
	_step(1e6)


func _step(delta: float) -> void:
	var mgr := _manager()
	if mgr == null:
		return
	var rain: float = mgr.rain_intensity
	# even a drizzle needs a closed sky; haze grows with the rain itself
	var clouds := smoothstep(0.0, 0.25, rain)
	_clouds = move_toward(_clouds, clouds, delta / maxf(cloud_time, 0.001))
	_rain = move_toward(_rain, rain, delta / maxf(cloud_time, 0.001))
	var soaked := smoothstep(0.0, 0.5, rain)
	var pace := soak_time / maxf(rain, 0.1) if soaked > mgr.rain_wetness else dry_time
	var wet := move_toward(mgr.rain_wetness, soaked, delta / maxf(pace, 0.001))
	if wet != mgr.rain_wetness:
		mgr.rain_wetness = wet
	# the underwater view owns the fog while the camera is in it
	if mgr.is_camera_underwater():
		return
	var now := Vector2(_clouds, _rain)
	if now == _applied:
		return
	if _clouds <= 0.0 and _rain <= 0.0:
		_restore()
	else:
		if _base.is_empty() and not _remember():
			return
		_apply()
	_applied = now


func _remember() -> bool:
	var world := get_viewport().find_world_3d()
	_env = world.environment if world != null else null
	if _env == null:
		return false
	if sun == null:
		for l: DirectionalLight3D in get_tree().root.find_children("*", "DirectionalLight3D", true, false):
			if l.visible and (sun == null or l.light_energy > sun.light_energy):
				sun = l
	_base = {
		"fog": _env.fog_enabled, "fog_color": _env.fog_light_color, "fog_density": _env.fog_density,
		"fog_sky": _env.fog_sky_affect, "fog_sun": _env.fog_sun_scatter,
		"sky_energy": _env.background_energy_multiplier,
	}
	_sky = _env.sky.sky_material as ProceduralSkyMaterial if _env.sky != null else null
	if _sky != null:
		_base.merge({"top": _sky.sky_top_color, "horizon": _sky.sky_horizon_color, "curve": _sky.sky_curve,
			"ground": _sky.ground_horizon_color, "bottom": _sky.ground_bottom_color})
	if sun != null:
		_base.merge({"sun_energy": sun.light_energy, "sun_color": sun.light_color,
			"shadow": sun.shadow_opacity, "sun_sky": sun.sky_mode})
	return true


func _apply() -> void:
	var k := _clouds
	# the light that gets through: a bright overcast to a dark downpour
	var light := lerpf(1.0, 0.74, _rain)
	var grey := cloud_color * light
	_env.fog_enabled = true
	_env.fog_light_color = (_base["fog_color"] as Color).lerp(grey * 0.98, k)
	_env.fog_density = (_base["fog_density"] if _base["fog"] else 0.0) + haze * pow(_rain, 1.4)
	_env.fog_sky_affect = lerpf(_base["fog_sky"], 0.6, _rain)
	_env.fog_sun_scatter = lerpf(_base["fog_sun"], 0.0, k)
	if _sky != null:
		_sky.sky_top_color = (_base["top"] as Color).lerp(grey * 0.88, k)
		_sky.sky_horizon_color = (_base["horizon"] as Color).lerp(grey * 1.13, k)
		_sky.sky_curve = lerpf(_base["curve"], 0.25, k)
		_sky.ground_horizon_color = (_base["ground"] as Color).lerp(grey * 1.1, k)
		_sky.ground_bottom_color = (_base["bottom"] as Color).lerp(grey, k)
	else:
		_env.background_energy_multiplier = _base["sky_energy"] * lerpf(1.0, 0.6 * light, k)
	if sun != null:
		sun.light_energy = _base["sun_energy"] * lerpf(1.0, 0.25 * light, k)
		sun.light_color = (_base["sun_color"] as Color).lerp(Color(0.88, 0.94, 1.0), k)
		sun.shadow_opacity = lerpf(_base["shadow"], 0.45, k)
		# no sun disc behind the clouds
		if k > 0.5:
			sun.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
		else:
			sun.sky_mode = _base["sun_sky"]


func _restore() -> void:
	if _base.is_empty():
		return
	_env.fog_enabled = _base["fog"]
	_env.fog_light_color = _base["fog_color"]
	_env.fog_density = _base["fog_density"]
	_env.fog_sky_affect = _base["fog_sky"]
	_env.fog_sun_scatter = _base["fog_sun"]
	_env.background_energy_multiplier = _base["sky_energy"]
	if _sky != null:
		_sky.sky_top_color = _base["top"]
		_sky.sky_horizon_color = _base["horizon"]
		_sky.sky_curve = _base["curve"]
		_sky.ground_horizon_color = _base["ground"]
		_sky.ground_bottom_color = _base["bottom"]
	if is_instance_valid(sun):
		sun.light_energy = _base["sun_energy"]
		sun.light_color = _base["sun_color"]
		sun.shadow_opacity = _base["shadow"]
		sun.sky_mode = _base["sun_sky"]
	_base.clear()
	_applied = Vector2(-1.0, -1.0)
