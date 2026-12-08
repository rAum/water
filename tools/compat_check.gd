# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Compiles and draws every spatial shader of the addon and the examples on
## its own, under each kind of light that costs the Compatibility renderer
## texture units, and fails on any engine error or on a shader that draws
## nothing. OpenGL guarantees 16 samplers per fragment shader, the engine's
## own included, and a program over the limit only fails when it is drawn.
## The engine also takes its units from the top (14 sky, 13 shadow, 8 and 7
## reflection probes) while a material's textures count up from 0 in the order
## they are declared: where a texture in use meets one of those, the surface
## silently does not draw.
## Run (windowed):
##   godot --path . --rendering-method gl_compatibility res://tools/compat_check.tscn --resolution 320x200 [-- only=NAME] [save=1]
## Exit code 1 on failure. It also runs on Forward+ and Mobile.

const DIRS := ["res://addons/flowing_water/render", "res://examples/shared"]
const SETUPS := ["sun", "omni+spot", "probes", "area", "all"]
# only visible where its particle system feeds it
const SKIP := ["water_rain", "water_rain_splash"]


class ErrorLog extends Logger:
	var lines: PackedStringArray = []
	var lock := Mutex.new()

	func _log_error(function: String, file: String, line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		if error_type == ERROR_TYPE_WARNING and not rationale.contains("shader"):
			return
		lock.lock()
		lines.append("%s %s (%s:%d %s)" % [code.strip_edges(), rationale.strip_edges(), file.get_file(), line, function])
		lock.unlock()

	func take() -> PackedStringArray:
		lock.lock()
		var l := lines
		lines = PackedStringArray()
		lock.unlock()
		return l


var _log := ErrorLog.new()
var _quad: MeshInstance3D
var _patch := _surface_mesh()
var _card := _card_mesh()
var _rigs := {}
var _only := ""
var _save := false


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("only="):
			_only = a.substr(5)
		elif a.begins_with("save="):
			_save = a.substr(5) != "0"
	OS.add_logger(_log)
	# a covered window stops drawing on macOS, and the run with it
	get_window().always_on_top = true
	_build()
	_run.call_deferred()


func _build() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = Sky.new()
	env.sky.sky_material = ProceduralSkyMaterial.new()
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)
	var cam := Camera3D.new()
	add_child(cam)
	cam.look_at_from_position(Vector3(0, 2.2, 3), Vector3.ZERO)
	cam.make_current()

	# a bed under the surface, so water has something to refract
	var bed := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(12, 12)
	bed.mesh = pm
	# dark, under weak lamps: clear water over a bed lit to pure white is white
	# too, and would count as not drawn
	var bm := StandardMaterial3D.new()
	bm.albedo_color = Color(0.45, 0.35, 0.25)
	bed.material_override = bm
	bed.position.y = -0.8
	add_child(bed)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	sun.shadow_enabled = true
	add_child(sun)
	var omni := OmniLight3D.new()
	omni.position = Vector3(1, 1.5, 0)
	omni.light_energy = 0.2
	omni.shadow_enabled = true
	var spot := SpotLight3D.new()
	spot.position = Vector3(-1, 2, 0)
	spot.rotation_degrees.x = -90
	spot.light_energy = 0.2
	spot.shadow_enabled = true
	_rigs["omni+spot"] = [omni, spot]
	var probes := []
	for x in [-0.5, 0.5]:
		var p := ReflectionProbe.new()
		p.position = Vector3(x, 0, 0)
		p.size = Vector3(8, 8, 8)
		probes.append(p)
	_rigs["probes"] = probes
	_rigs["area"] = []
	if ClassDB.class_exists("AreaLight3D"):
		var al: Node3D = ClassDB.instantiate("AreaLight3D")
		al.position = Vector3(0, 1.5, 0)
		al.rotation_degrees.x = -90
		al.set("light_energy", 0.2)
		_rigs["area"].append(al)
	for k: String in _rigs:
		for n: Node3D in _rigs[k]:
			n.visible = false
			add_child(n)

	_quad = MeshInstance3D.new()
	# only the surface itself counts as drawn, not its shadow on the bed
	_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_quad)


## A 3 x 3 m patch carrying every attribute the water mesh contract names.
func _surface_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_custom_format(0, SurfaceTool.CUSTOM_RGBA_FLOAT)
	for c: Vector2 in [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 0), Vector2(1, 1), Vector2(0, 1)]:
		st.set_normal(Vector3.UP)
		st.set_tangent(Plane(0, 0, 1, 1))
		st.set_color(Color(1, 0, 0, 1))
		st.set_uv(c)
		st.set_uv2(c * 3.0)
		st.set_custom(0, Color(0, 0, 0, 0))
		st.add_vertex(Vector3(c.x * 3.0 - 1.5, 0, c.y * 3.0 - 1.5))
	return st.commit()


func _card_mesh() -> QuadMesh:
	var q := QuadMesh.new()
	q.size = Vector2(3, 3)
	return q


func _flat(c: Color, format := Image.FORMAT_RGBA8) -> ImageTexture:
	var img := Image.create_empty(16, 16, false, format)
	img.fill(c)
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


func _material(sh: Shader) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = sh
	var mgr := get_node("/root/WaterManager")
	var known := {
		"flow_tex": _flat(Color(0.1, 1.0, 0.5, 0.6), Image.FORMAT_RGBAH),
		"aux_tex": _flat(Color(0, 0.1, 0, 0.02), Image.FORMAT_RGBAH),
		"noise_tex": mgr.noise_texture, "fall_tex": mgr.fall_texture, "foam_tex": mgr.foam_texture,
	}
	for u in sh.get_shader_uniform_list():
		if u["hint_string"] == "Texture2D":
			m.set_shader_parameter(u["name"], known.get(u["name"], _flat(Color(0.9, 0.3, 0.2))))
	return m


func _grab() -> Image:
	for i in 4:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	return get_viewport().get_texture().get_image()


## Share of the patch's pixels (the middle of the view) that differ.
func _changed(a: Image, b: Image) -> float:
	var n := 0
	var hit := 0
	var s := a.get_size()
	for y in range(s.y * 2 / 5, s.y * 3 / 5, 2):
		for x in range(s.x * 2 / 5, s.x * 3 / 5, 2):
			var d := a.get_pixel(x, y) - b.get_pixel(x, y)
			n += 1
			hit += int(absf(d.r) + absf(d.g) + absf(d.b) > 0.02)
	return float(hit) / n


func _run() -> void:
	var paths: PackedStringArray = []
	for d: String in DIRS:
		for f in ResourceLoader.list_directory(d):
			var base := f.get_basename()
			if f.get_extension() == "gdshader" and not SKIP.has(base) and (_only == "" or base == _only):
				paths.append(d + "/" + f)
	await _grab()
	_log.take()
	var failures := 0
	for setup: String in SETUPS:
		for k: String in _rigs:
			for n: Node3D in _rigs[k]:
				n.visible = setup == k or setup == "all"
		_quad.visible = false
		# (reflection probes take a while to render, one face a frame)
		for i in 60:
			await get_tree().process_frame
		var empty := await _grab()
		_quad.visible = true
		for path in paths:
			var sh: Shader = load(path)
			if sh.get_mode() != Shader.MODE_SPATIAL:
				continue
			# (mist turns its quads to the camera itself, from the xy plane)
			_quad.mesh = _card if path.ends_with("water_mist.gdshader") else _patch
			_quad.material_override = _material(sh)
			var img := await _grab()
			var errs := _log.take()
			var drawn := _changed(empty, img)
			var ok := errs.is_empty() and drawn > 0.5
			print("%s  %-10s %-24s drawn %3d%%" % ["ok  " if ok else "FAIL", setup, path.get_file().get_basename(), roundi(drawn * 100.0)])
			for e in errs:
				print("        ", e)
			failures += int(not ok)
			if _save:
				DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://tools/shots"))
				img.save_png("res://tools/shots/compat_%s_%s.png" % [setup, path.get_file().get_basename()])
	print("compat_check (%s): %d failure(s)" % [RenderingServer.get_current_rendering_method(), failures])
	get_tree().quit(1 if failures > 0 else 0)
