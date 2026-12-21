# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

@tool
@icon("../editor/icons/water_vortex.svg")
class_name WaterVortex
extends Node3D
## Free-surface whirlpool matching Euler pressure-balance vortex model.
## Depresses the surface with a regularized Euler pressure balance and adds
## swirling inward velocity to WaterManager CPU queries so floating objects
## physically spiral toward the eye and pitch/roll with the funnel walls.

@export_group("Shape")
## Inner eye radius of the whirlpool funnel (metres).
@export_range(0.2, 4.0, 0.05) var radius := 1.0:
	set(v):
		radius = v
		update_gizmos()
		update_configuration_warnings()
## Total outer radius where funnel depression and swirl fade smoothly to zero (metres).
@export_range(2.0, 40.0, 0.25) var outer_radius := 14.0:
	set(v):
		outer_radius = v
		update_gizmos()
		update_configuration_warnings()
## Maximum vertical depression at the vortex eye below the water surface (metres).
@export_range(0.0, 10.4, 0.05) var funnel_depth := 2.4:
	set(v):
		funnel_depth = v
		update_gizmos()
		update_configuration_warnings()

@export_group("Flow")
## Toggle the whirlpool effect without removing the node from the scene.
@export var enabled := true:
	set(v):
		enabled = v
		update_gizmos()
		update_configuration_warnings()
## Overall strength multiplier for both surface depression and current velocity (0..1).
@export_range(0.0, 1.0, 0.01) var strength := 1.0:
	set(v):
		strength = v
		update_gizmos()
		update_configuration_warnings()
## Tangential swirl intensity (m^2/s). Higher = faster circular orbit around the eye.
@export_range(0.0, 60.0, 0.2) var spin := 27.4:
	set(v):
		spin = v
		update_gizmos()
## Radial inward pull toward the eye (m^2/s). Higher = stronger suction.
@export_range(0.0, 30.0, 0.1) var draw := 8.3
## Core softening parameter preventing infinite velocity right at r = 0 (m^2).
@export_range(0.5, 20.0, 0.1) var core := 4.35
## Gentle horizontal wandering amplitude of the vortex eye (metres).
@export_range(0.0, 2.0, 0.05) var wander := 0.25


func _get_configuration_warnings() -> PackedStringArray:
	var out := PackedStringArray()
	if outer_radius <= radius * 1.5:
		out.append("outer_radius should be at least 1.5x radius for a smooth funnel fade.")
	if enabled and strength <= 0.001:
		out.append("Vortex is enabled but strength is 0.")
	return out


func _ready() -> void:
	_register()


func _enter_tree() -> void:
	if is_node_ready():
		_register()


func _exit_tree() -> void:
	var mgr := _manager()
	if mgr != null and mgr.has_method("unregister_vortex"):
		mgr.unregister_vortex(self)


func _register() -> void:
	var mgr := _manager()
	if mgr != null and mgr.has_method("register_vortex"):
		mgr.register_vortex(self)


func _manager() -> Node:
	if not is_inside_tree():
		return null
	return get_tree().root.get_node_or_null("WaterManager")


func effective_strength() -> float:
	return strength if enabled else 0.0


func eye_xz(t: float) -> Vector2:
	var f := effective_strength()
	var w := f * wander
	var base := Vector2(global_position.x, global_position.z)
	return base + Vector2(
		w * (0.29 * sin(1.92 * t) + 0.17 * sin(0.86 * t + 0.37)),
		w * (0.31 * cos(1.92 * t) + 0.13 * cos(0.75 * t))
	)


func sink_height(world_xz: Vector2, t: float) -> float:
	var f := effective_strength()
	if f <= 0.0001:
		return 0.0
	var eye := eye_xz(t)
	var d := world_xz - eye
	var dist := d.length()
	if dist >= outer_radius:
		return 0.0
	var fade_start := outer_radius * 0.55
	var env := 1.0 - smoothstep(fade_start, outer_radius, dist)
	var rad := maxf(radius, 0.2)
	var d2 := (d.x * d.x + d.y * d.y) / (rad * rad)
	var r := sqrt(maxf(0.00001, d2))
	var a := atan2(d.y, d.x + 0.00001 * rad)
	var neck := smoothstep(0.14, 1.5, r)
	var k := a + 2.42 * log(0.65 + r) - 0.75 * t
	var warp := 0.041 * sin(2.0 * k + 0.71 * sin(0.71 * r + t)) \
		+ 0.027 * sin(3.0 * k - 0.41 * r + 0.26 * t) \
		+ 0.023 * sin(5.0 * k - 0.62 * t)
	var rr := d2 * (1.0 + 2.0 * neck * warp)
	var v := rr / 2.43
	var pressure := 0.67 / (1.0 + rr / 12.25) + 0.33 / (1.0 + v * v * v)
	var swell := 0.65 * sin(4.0 * k + 0.36 * r + 0.61 * t) \
		+ 0.35 * sin(7.0 * k - 1.41 * r - 1.22 * t)
	var ridge := sin(3.0 * a + 3.9 * r + 4.8 * t + 1.3 * sin(k - 0.3 * t) + 1.8 * sin(a + 1.5 * r + 0.7 * t))
	return env * (-f * funnel_depth * pressure + f * neck * (0.105 * swell + 0.024 * ridge) / (1.0 + 0.009 * d2))


func velocity_at(world_xz: Vector2, t: float) -> Vector2:
	var f := effective_strength()
	if f <= 0.0001:
		return Vector2.ZERO
	var eye := eye_xz(t)
	var d := world_xz - eye
	var r2 := d.x * d.x + d.y * d.y
	var dist := sqrt(r2)
	if dist >= outer_radius:
		return Vector2.ZERO
	var env := 1.0 - smoothstep(outer_radius * 0.55, outer_radius, dist)
	var coeff := f * env / (r2 + core)
	return Vector2(
		coeff * (-draw * d.x - spin * d.y),
		coeff * (-draw * d.y + spin * d.x)
	)
