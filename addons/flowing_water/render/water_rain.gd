# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

class_name WaterRain
extends Node3D
## The rain around the camera: falling drops and the splashes they throw up
## on the water. Made and freed by WaterManager with its `rain_intensity`
## (the drops) and `rain_ripples` (the splashes).
##
## Both are plain instanced quads whose place is worked out in the vertex
## shader from their number and the time (see water_rain.gdshader): nothing
## is simulated, nothing pops in when the rain starts, and only as many are
## drawn as it rains.

## Wind offsets wrap at a multiple of every box the shader wraps drops in.
const WIND_WRAP := 576.0

var _drops: MultiMeshInstance3D
var _splashes: MultiMeshInstance3D
var _drop_mat: ShaderMaterial
var _splash_mat: ShaderMaterial
var _time := 0.0
var _wind_offset := Vector2.ZERO
var _cam: Camera3D
var _cam_pos := Vector3.ZERO
var _cam_vel := Vector3.ZERO


func _init() -> void:
	_drop_mat = _material("water_rain.gdshader")
	_splash_mat = _material("water_rain_splash.gdshader")
	_drops = _instances(_drop_mat, 40.0)
	_splashes = _instances(_splash_mat, 24.0)


func _material(file: String) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = load("res://addons/flowing_water/render/" + file)
	# after the water, which writes depth: no rain shows through the surface
	m.render_priority = 2
	return m


func _instances(mat: ShaderMaterial, reach: float) -> MultiMeshInstance3D:
	var quad := QuadMesh.new()
	quad.material = mat
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = quad
	var node := MultiMeshInstance3D.new()
	node.multimesh = mm
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	node.custom_aabb = AABB(Vector3.ONE * -reach, Vector3.ONE * reach * 2.0)
	node.visible = false
	add_child(node)
	return node


func set_color(c: Color) -> void:
	_drop_mat.set_shader_parameter("rain_color", c)
	_splash_mat.set_shader_parameter("rain_color", c)


## max_drops / max_splashes: the quality preset's counts at full rain.
func configure(max_drops: int, intensity: float, max_splashes: int, ripples: float) -> void:
	# drizzle is sparse: the count grows faster than the dial
	_set_count(_drops, max_drops, pow(intensity, 1.15))
	_drop_mat.set_shader_parameter("total", float(maxi(max_drops, 1)))
	_drop_mat.set_shader_parameter("intensity", intensity)
	_set_count(_splashes, max_splashes, pow(ripples, 1.5))
	_splash_mat.set_shader_parameter("intensity", ripples)


func _set_count(node: MultiMeshInstance3D, most: int, share: float) -> void:
	var mm := node.multimesh
	if mm.instance_count != most:
		mm.instance_count = most
	mm.visible_instance_count = ceili(most * share)
	node.visible = mm.visible_instance_count > 0


## Once per frame. Hidden while the camera is under water.
func follow(cam: Camera3D, under_water: bool, wind: Vector3, delta: float) -> void:
	visible = cam != null and not under_water
	if cam == null:
		return
	var pos := cam.global_position
	if cam != _cam or pos.distance_to(_cam_pos) > 5.0:
		_cam_vel = Vector3.ZERO    # a cut, not a movement
	elif delta > 0.0:
		_cam_vel = _cam_vel.lerp((pos - _cam_pos) / delta, 1.0 - exp(-delta * 10.0))
	_cam = cam
	_cam_pos = pos
	global_position = pos
	_time = fmod(_time + delta, 1800.0)
	var air := Vector2(wind.x, wind.z)
	_wind_offset += air * delta
	_wind_offset = Vector2(fposmod(_wind_offset.x, WIND_WRAP), fposmod(_wind_offset.y, WIND_WRAP))
	var fwd := -cam.global_basis.z
	for m: ShaderMaterial in [_drop_mat, _splash_mat]:
		m.set_shader_parameter("fall_time", _time)
		m.set_shader_parameter("ahead", Vector2(fwd.x, fwd.z))
	_drop_mat.set_shader_parameter("wind", air)
	_drop_mat.set_shader_parameter("wind_offset", _wind_offset)
	_drop_mat.set_shader_parameter("camera_velocity", _cam_vel.limit_length(12.0))
