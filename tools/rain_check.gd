# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node
## Rain behaviour (exit 1 on failure): key R steps through drizzle, shower
## and downpour with more drops each time, the weather follows, and when the
## rain stops the scene's light is exactly what it was and nothing of the
## rain is left; ripples work without falling rain.
## Run: godot --path . res://tools/rain_check.tscn --resolution 1280x800

var _fails := 0


func _expect(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		_fails += 1


func _press(code: Key) -> void:
	for down in [true, false]:
		var ev := InputEventKey.new()
		ev.keycode = code
		ev.physical_keycode = code
		ev.pressed = down
		Input.parse_input_event(ev)
	for i in 3:
		await get_tree().process_frame


func _light(env: Environment, sun: DirectionalLight3D) -> Array:
	var sky := env.sky.sky_material as ProceduralSkyMaterial
	return [env.fog_enabled, env.fog_light_color, env.fog_density, env.fog_sky_affect, env.fog_sun_scatter,
		env.background_energy_multiplier, sky.sky_top_color, sky.sky_horizon_color, sky.sky_curve,
		sky.ground_horizon_color, sky.ground_bottom_color, sun.light_energy, sun.light_color,
		sun.shadow_opacity, sun.sky_mode]


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var scene: Node = load("res://examples/demo/demo.tscn").instantiate()
	add_child(scene)
	for i in 30:
		await get_tree().process_frame
	var mgr := get_tree().root.get_node("WaterManager")
	mgr.quality = 3
	var env := get_viewport().find_world_3d().environment
	var sun := scene.get_node("Sun") as DirectionalLight3D
	var weather: WaterRainWeather = scene.get_node("UI").get_children(true).filter(
		func(c: Node) -> bool: return c is WaterRainWeather)[0]
	var before := _light(env, sun)
	_expect(mgr.rain_intensity == 0.0 and mgr.get_node_or_null("Rain") == null, "no rain at the start")
	var last := 0
	var fog := env.fog_density
	for step: String in ["drizzle", "shower", "downpour"]:
		await _press(KEY_R)
		weather.snap()
		await get_tree().process_frame
		var rain := mgr.get_node_or_null("Rain") as WaterRain
		var drops: int = rain._drops.multimesh.visible_instance_count if rain != null else 0
		_expect(drops > last, "%s: %d drops" % [step, drops])
		_expect(env.fog_density > fog and sun.light_energy < before[11], "%s: more haze, a weaker sun" % step)
		last = drops
		fog = env.fog_density
	_expect(mgr.rain_wetness > 0.99, "a downpour soaks the ground")
	await _press(KEY_R)
	weather.snap()
	for i in 3:
		await get_tree().process_frame
	_expect(mgr.get_node_or_null("Rain") == null, "rain over: freed")
	_expect(mgr.rain_wetness == 0.0, "rain over: dried")
	_expect(_light(env, sun) == before, "rain over: the light is what it was")
	await _press(KEY_T)
	weather.snap()
	var only := mgr.get_node_or_null("Rain") as WaterRain
	_expect(mgr.rain_ripples > 0.0 and only != null and not only._drops.visible and only._splashes.visible,
		"ripples alone: splashes, nothing falling")
	_expect(_light(env, sun) == before, "ripples alone: no weather")
	mgr.rain_ripples = 0.0
	mgr.rain_intensity = 1.0
	weather.snap()
	scene.queue_free()
	for i in 3:
		await get_tree().process_frame
	_expect(env.fog_density == before[2] and mgr.rain_wetness == 0.0, "leaving the scene in the rain puts its light back")
	mgr.rain_intensity = 0.0
	print("rain_check: %d failure(s)" % _fails)
	get_tree().quit(1 if _fails > 0 else 0)
