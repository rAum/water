# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends CanvasLayer
## On-screen help and hotkeys shared by the example scenes.
##   1-4  debug views (final / flow speed / foam mask / depth)
##   5    cycle the style presets        Q  cycle quality presets
##   R    rain: off / drizzle / shower / downpour (WaterManager.rain_intensity: falling
##        streaks, rain_ripples: drops ringing the water, storm_turbidity: mud)
##   T    raindrop ripples on the water alone, on / off (rain_ripples)
##   6    water detail: FLOW_TEXTURES -> NEXTGEN -> REALISTIC, same style otherwise
##   P    toggle Nextgen polarizing filter (cuts surface glare)
##   M    mud / storm turbidity: 0.0 / 0.20 / 0.45 / 0.75 / 1.0 (independent of rain)
##   L    drop a floating log at the LogSpawn marker (if the scene has one)
##   [ ]  less / more water: scales every river's discharge and re-bakes the
##        flow at runtime (WaterRiver.discharge; junction chains re-solve in order)
##   N    next scene, in the walkable tour (TOUR: the demo and the cascade)
##   H    show / hide the full help

@export var title := "Flowing Water example"
@export_multiline var description := ""
@export var allow_style_cycle := true

const STYLES := ["spring", "clear_mountain", "glacial", "lowland", "peat", "muddy", "rapids", "stylized", "toon"]
const LOG_SCENE := "res://examples/shared/log.tscn"
## Walkable scenes N cycles through (the web demo ships these two).
const TOUR := ["res://examples/demo/demo.tscn", "res://examples/09_cascade.tscn"]
var _style_idx := 0
var _rain_step := 0
var _mud_step := 0
var _label: Label
var _status := ""
var _help := false
var _baking := false
## Discharge multiplier relative to the scene as saved.
var _flow_scale := 1.0
var _base_discharge := {}


func _ready() -> void:
	_label = Label.new()
	_label.position = Vector2(14, 10)
	_label.add_theme_font_size_override("font_size", 14)
	_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.92))
	_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.7))
	_label.add_theme_constant_override("shadow_offset_x", 1)
	_label.add_theme_constant_override("shadow_offset_y", 1)
	add_child(_label, false, Node.INTERNAL_MODE_BACK)
	# clouds, haze and wet ground that follow the rain (key R)
	add_child(WaterRainWeather.new(), false, Node.INTERNAL_MODE_BACK)
	_refresh()


func _refresh() -> void:
	var keys: String
	if _help:
		keys = _full_help()
	else:
		keys = "1-4 debug views   Q quality   R rain   T ripples   M mud   [ ] flow"
		if allow_style_cycle:
			keys += "   5 style   6 variant   P polarizer"
		if _spawn() != null:
			keys += "   L drop a log"
		if get_parent().get_node_or_null("Player") != null:
			keys += "\nWalk into logs to push them   E pick up / drop   F throw"
		else:
			keys += "\nLeft-click a log to shove it"
		if _tour_index() >= 0:
			keys += "   N next scene"
		keys += "   H full help"
	_label.text = "%s\n%s\n%s%s" % [title, description, keys, ("\n" + _status) if _status != "" else ""]


func _full_help() -> String:
	var mgr := get_tree().root.get_node_or_null("WaterManager")
	var q: String = ["Deck", "Low", "Medium", "High"][mgr.quality] if mgr != null else "-"
	var lines := PackedStringArray()
	lines.append("--- help (H to hide) ---")
	if get_parent().get_node_or_null("Player") != null:
		lines.append("WASD walk   Shift run   Space jump   mouse look (click to capture, Esc to release)")
		lines.append("E pick up / drop a log   F throw the held log   walk into logs to shove them")
	else:
		lines.append("WASD fly   Q/E down/up   Shift faster   right mouse look   left-click a log to shove it")
	lines.append("1 final look   2 flow speed (blue slow -> white fast)   3 foam mask   4 depth")
	lines.append("[ less water   ] more water: scales river discharge and re-bakes (now x%.2f)" % _flow_scale)
	lines.append("Q quality preset: Deck / Low / Medium / High (now %s)" % q)
	lines.append("R rain: off / drizzle / shower / downpour - drops ring the water, rivers run muddy")
	lines.append("T raindrop ripples on the water alone, without falling rain")
	lines.append("M mud / storm turbidity: 0.0 / 0.20 / 0.45 / 0.75 / 1.0 (independent of rain)")
	if allow_style_cycle:
		lines.append("5 next style: " + ", ".join(STYLES))
	lines.append("6 water detail: flow textures / nextgen (upgraded) / procedural")
	lines.append("P toggle Nextgen polarizer filter")
	if _spawn() != null:
		lines.append("L drop a floating log upstream")
	lines.append("In the editor: select a river for discharge, widths, waterfall threshold;")
	lines.append("its Style resource for colour, clarity, foam, waves and caustics.")
	return "\n".join(lines)


func _rivers(bodies: Array) -> Array:
	return bodies.filter(func(b): return b is WaterRiver)


## Scales every river's discharge and re-solves the flow. Rivers joined by a
## pond re-bake as one chain (inflow -> pond -> outflow) through their
## junction, so the outlet carries what the pond receives.
func _set_flow_scale(bodies: Array, f: float) -> void:
	if _baking:
		return
	var rivers := _rivers(bodies)
	if rivers.is_empty():
		return
	f = clampf(f, 0.25, 4.0)
	if is_equal_approx(f, _flow_scale):
		return
	_flow_scale = f
	_baking = true
	_status = "re-baking the flow at x%.2f ..." % f
	_refresh()
	# let the status draw before the (blocking) solve
	await get_tree().process_frame
	await get_tree().process_frame
	var t0 := Time.get_ticks_msec()
	for r: WaterRiver in rivers:
		if not _base_discharge.has(r):
			_base_discharge[r] = r.discharge
		r.discharge = _base_discharge[r] * f
	var junctions: Array = []
	_junctions(get_parent(), junctions)
	var done := {}
	for j: WaterJunction in junctions:
		var key: Object = j.get_pond() if j.get_pond() != null else j.get_river()
		if key == null or done.has(key):
			continue
		done[key] = true
		j.bake_all()
		if j.get_pond() != null:
			for jj in j.get_pond()._junctions:
				if jj is WaterJunction:
					done[jj.get_river()] = true
		else:
			done[j.get_river()] = true
	for r: WaterRiver in rivers:
		if not done.has(r):
			r.bake_segments_blocking()
	var top := 0.0
	for r: WaterRiver in rivers:
		for d in r.baked_segments:
			if d != null:
				top = maxf(top, d.max_speed)
	_status = "flow x%.2f (discharge %.1f m3/s): fastest water %.1f m/s, re-baked in %d ms" % [
		f, (rivers[0] as WaterRiver).discharge, top, Time.get_ticks_msec() - t0]
	_baking = false
	_refresh()


func _junctions(n: Node, out: Array) -> void:
	if n is WaterJunction:
		out.append(n)
	for c in n.get_children():
		_junctions(c, out)


func _spawn() -> Node3D:
	return get_parent().get_node_or_null("LogSpawn") as Node3D


func _water_bodies(n: Node, out: Array) -> void:
	if n is WaterRiver or n is WaterPond:
		out.append(n)
	for c in n.get_children():
		_water_bodies(c, out)


## Cycles every realistic river and pond between FLOW_TEXTURES, NEXTGEN, and REALISTIC.
## Works on copies: the saved styles stay as they are.
func _toggle_flow_textures(bodies: Array) -> String:
	var next_v: int = WaterStyle.Variant.FLOW_TEXTURES
	var found := false
	for r in bodies:
		if r.style == null or r.style.shader_variant == WaterStyle.Variant.STYLIZED:
			continue
		if not found:
			var cur: int = r.style.shader_variant
			if cur == WaterStyle.Variant.FLOW_TEXTURES:
				next_v = WaterStyle.Variant.NEXTGEN
			elif cur == WaterStyle.Variant.NEXTGEN:
				next_v = WaterStyle.Variant.REALISTIC
			else:
				next_v = WaterStyle.Variant.FLOW_TEXTURES
			found = true
		var st: WaterStyle = r.style.duplicate()
		st.shader_variant = next_v
		r.style = st
	if not found:
		return "water detail: not for stylized water"
	var label := "painted maps (FLOW_TEXTURES)"
	if next_v == WaterStyle.Variant.NEXTGEN:
		label = "Nextgen upgraded (NEXTGEN)"
	elif next_v == WaterStyle.Variant.REALISTIC:
		label = "procedural (REALISTIC)"
	return "water detail: " + label


func _toggle_polarizer(bodies: Array) -> String:
	var found := false
	var on := false
	for r in bodies:
		if r.style == null or r.style.shader_variant != WaterStyle.Variant.NEXTGEN:
			continue
		if not found:
			on = r.style.nextgen_polarizer < 0.2
			found = true
		var st: WaterStyle = r.style.duplicate()
		st.nextgen_polarizer = 0.85 if on else 0.0
		r.style = st
	if not found:
		return "polarizer: switch to NEXTGEN (key 6) first"
	return "Nextgen polarizer: " + ("ON (0.85)" if on else "OFF (0.0)")


## This scene's place in TOUR, or -1.
func _tour_index() -> int:
	# (the UI sits on the scene's root; current_scene is not set yet when
	# a changed-to scene's _ready runs)
	return TOUR.find(get_parent().scene_file_path)


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	var bodies: Array = []
	_water_bodies(get_parent(), bodies)
	match (event as InputEventKey).keycode:
		KEY_1, KEY_2, KEY_3, KEY_4:
			var view: int = (event as InputEventKey).keycode - KEY_1
			for b in bodies:
				b.debug_view = view
			_status = "view: " + ["final", "flow speed", "foam mask", "depth"][view]
		KEY_5:
			if allow_style_cycle:
				var cur_variant := -1
				var cur_polarizer := 0.0
				for b in bodies:
					if b.style != null and b.style.shader_variant != WaterStyle.Variant.STYLIZED:
						cur_variant = b.style.shader_variant
						cur_polarizer = b.style.nextgen_polarizer
						break
				_style_idx = (_style_idx + 1) % STYLES.size()
				var src_st: WaterStyle = load("res://addons/flowing_water/styles/%s.tres" % STYLES[_style_idx])
				var st: WaterStyle = src_st.duplicate() if src_st != null else null
				if st != null and cur_variant >= 0 and st.shader_variant != WaterStyle.Variant.STYLIZED:
					st.shader_variant = cur_variant
					st.nextgen_polarizer = cur_polarizer
				for b in bodies:
					b.style = st
				_status = "style: " + STYLES[_style_idx]
		KEY_6:
			_status = _toggle_flow_textures(bodies)
		KEY_P:
			_status = _toggle_polarizer(bodies)
		KEY_M:
			var mgr_m := get_tree().root.get_node_or_null("WaterManager")
			if mgr_m != null:
				_mud_step = (_mud_step + 1) % 5
				var mud: float = [0.0, 0.2, 0.45, 0.75, 1.0][_mud_step]
				mgr_m.storm_turbidity = mud
				_status = "mud / storm_turbidity: %.2f" % mud
		KEY_Q:
			var mgr := get_tree().root.get_node_or_null("WaterManager")
			if mgr != null:
				mgr.quality = (mgr.quality + 1) % 4
				_status = "quality: " + ["Deck", "Low", "Medium", "High"][mgr.quality]
		KEY_R:
			var mgr2 := get_tree().root.get_node_or_null("WaterManager")
			if mgr2 != null:
				# off -> drizzle -> shower -> downpour -> off; runoff muddies the water
				_rain_step = (_rain_step + 1) % 4
				var rain: float = [0.0, 0.2, 0.55, 1.0][_rain_step]
				mgr2.rain_intensity = rain
				mgr2.rain_ripples = rain
				mgr2.storm_turbidity = rain * rain * 0.5
				_status = "rain: %s (rain_intensity %.2f, storm_turbidity %.2f)" % [
					["off", "drizzle", "shower", "downpour"][_rain_step], rain, mgr2.storm_turbidity]
		KEY_T:
			var mgr3 := get_tree().root.get_node_or_null("WaterManager")
			if mgr3 != null:
				mgr3.rain_ripples = 0.0 if mgr3.rain_ripples > 0.01 else 0.7
				_status = "raindrop ripples: %.1f (falling rain %.1f)" % [mgr3.rain_ripples, mgr3.rain_intensity]
		KEY_BRACKETLEFT:
			_set_flow_scale(bodies, _flow_scale / 1.4)
			return
		KEY_BRACKETRIGHT:
			_set_flow_scale(bodies, _flow_scale * 1.4)
			return
		KEY_H:
			_help = not _help
		KEY_N:
			var i := _tour_index()
			if i >= 0:
				get_tree().change_scene_to_file.call_deferred(TOUR[(i + 1) % TOUR.size()])
				_status = "loading..."
		KEY_L:
			var spawn := _spawn()
			if spawn != null:
				var lg: RigidBody3D = load(LOG_SCENE).instantiate()
				get_parent().add_child(lg)
				lg.global_position = spawn.global_position + Vector3(randf() - 0.5, 0.0, randf() - 0.5)
				lg.rotation.y = randf() * TAU
	_refresh()
