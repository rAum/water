# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Builds and bakes the waterfall gallery scenes, saved as ordinary scenes to
## open and edit. Needs a window (the bake raycasts and uses the GPU):
##   godot --path . res://experiments/waterfalls/build_gallery.tscn [-- only=01]

const DIR := "res://experiments/waterfalls/"
const ALL := 63
const REACH := 0.35      # how far the falls are thrown, unless a bay says otherwise
# bays: [height (m), water width (m), discharge (m3/s), fall_volume, caption, fall_reach]
var scenes := {
	"01_height_x_flow": [
		[2.0, 4.0, 0.3, ALL, ""], [2.0, 4.0, 3.0, ALL, ""], [2.0, 4.0, 16.0, ALL, ""],
		[7.0, 4.0, 0.3, ALL, ""], [7.0, 4.0, 3.0, ALL, ""], [7.0, 4.0, 16.0, ALL, ""],
		[20.0, 4.0, 0.3, ALL, ""], [20.0, 4.0, 3.0, ALL, ""], [20.0, 4.0, 16.0, ALL, ""]],
	"02_same_water_by_width": [
		[9.0, 1.5, 6.0, ALL, "narrow chute"], [9.0, 5.0, 6.0, ALL, "stream"], [9.0, 14.0, 6.0, ALL, "wide curtain"]],
	"03_models_side_by_side": [
		[8.0, 4.0, 6.0, 0, "1 thin sheet (before)", 1.0], [8.0, 4.0, 6.0, 33, "2 break-up by height"],
		[8.0, 4.0, 6.0, 35, "3 + air bulking"], [8.0, 4.0, 6.0, 39, "4 + ropes"],
		[8.0, 4.0, 6.0, 47, "5 + gathering"], [8.0, 4.0, 6.0, 63, "6 + impact"]],
	"04_reach_side_by_side": [
		[8.0, 4.0, 6.0, ALL, "reach 0: down the rock", 0.0], [8.0, 4.0, 6.0, ALL, "reach 0.25", 0.25],
		[8.0, 4.0, 6.0, ALL, "reach 0.5", 0.5], [8.0, 4.0, 6.0, ALL, "reach 0.75", 0.75],
		[8.0, 4.0, 6.0, ALL, "reach 1: the curve's arc", 1.0]],
}
var _noise := FastNoiseLite.new()


func _ready() -> void:
	_noise.frequency = 0.22
	_noise.fractal_octaves = 4
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("only="):
			only = a.substr(5)
	for key: String in scenes:
		if only == "" or key.begins_with(only):
			await _build(key, scenes[key])
	get_tree().quit()


func _build(key: String, bays: Array) -> void:
	var root := Node3D.new()
	root.name = "Waterfalls"
	root.set_script(load(DIR + "gallery.gd"))
	var cam := Camera3D.new()
	cam.name = "Camera"
	cam.fov = 55.0
	_own(root, root, cam)
	_lights(root)
	var rock := _rock_material()
	var total := 0.0
	var tallest := 0.0
	for b in bays:
		total += _bay_width(b)
		tallest = maxf(tallest, b[0])
	var x := -total * 0.5
	var rivers: Array[WaterRiver] = []
	for n in bays.size():
		var b: Array = bays[n]
		var bw := _bay_width(b)
		var bay := Node3D.new()
		bay.name = "Fall%d_%dm_%sm3s_w%s" % [n + 1, int(b[0]), str(b[2]).replace(".", "p"), str(b[1]).replace(".", "p")]
		bay.position = Vector3(x + bw * 0.5, 0, 0)
		x += bw
		_own(root, root, bay)
		rivers.append(_bay(root, bay, b, n, key, rock))
	cam.position = Vector3(0.0, 1.0 + tallest * 0.45, minf(total * 0.75, 60.0) + 4.0)
	cam.rotation.x = -0.05
	add_child(root)
	cam.current = true
	for i in 6:
		await get_tree().physics_frame
	for n in rivers.size():
		var r := rivers[n]
		r.bake_segments_blocking()
		r.save_baked_data(DIR + "data/%s_%d" % [key, n + 1])
		print(key, " ", r.get_parent().name, " baked")
		await get_tree().process_frame
	remove_child(root)
	# (the UI layer is made when the gallery runs: it has no owner, so it is not saved)
	var ps := PackedScene.new()
	var err := ps.pack(root)
	if err == OK:
		err = ResourceSaver.save(ps, DIR + key + ".tscn")
	print("saved ", key, " ", error_string(err))
	root.free()


func _own(root: Node, parent: Node, child: Node) -> void:
	parent.add_child(child)
	child.owner = root


func _bay_width(b: Array) -> float:
	return float(b[1]) + 7.0


func _lights(root: Node) -> void:
	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation = Vector3(-0.85, 0.75, 0.0)
	sun.light_color = Color(1.0, 0.96, 0.89)
	sun.light_energy = 1.25
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 120.0
	_own(root, root, sun)
	var we := WorldEnvironment.new()
	we.name = "Environment"
	var env := Environment.new()
	var sky := Sky.new()
	var sm := ProceduralSkyMaterial.new()
	sm.sky_top_color = Color(0.2, 0.4, 0.74)
	sm.sky_horizon_color = Color(0.66, 0.77, 0.88)
	sm.ground_horizon_color = Color(0.64, 0.74, 0.82)
	sm.ground_bottom_color = Color(0.5, 0.58, 0.62)
	sky.sky_material = sm
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 0.8
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.tonemap_white = 5.0
	env.ssao_enabled = true
	we.environment = env
	_own(root, root, we)


func _rock_material() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	var tex: Array[NoiseTexture2D] = []
	for k in 2:
		var t := NoiseTexture2D.new()
		var n := FastNoiseLite.new()
		n.frequency = 0.012
		n.fractal_octaves = 6
		n.fractal_gain = 0.62
		t.width = 512
		t.height = 512
		t.seamless = true
		t.generate_mipmaps = true
		t.noise = n
		tex.append(t)
	var ramp := Gradient.new()
	ramp.set_color(0, Color(0.42, 0.41, 0.40))
	ramp.set_color(1, Color(1.0, 0.98, 0.94))
	tex[0].color_ramp = ramp
	tex[1].as_normal_map = true
	tex[1].bump_strength = 10.0
	m.albedo_texture = tex[0]
	m.normal_enabled = true
	m.normal_texture = tex[1]
	m.normal_scale = 1.2
	m.vertex_color_use_as_albedo = true
	m.uv1_triplanar = true
	m.uv1_world_triplanar = true
	m.uv1_scale = Vector3.ONE * 0.3
	m.roughness = 0.8
	return m


## Depth of water the channel is cut for: what this much water needs.
func _depth_for(q: float) -> float:
	return clampf(1.25 * pow(q * q / 9.81, 1.0 / 3.0), 0.12, 1.6)


func _throw_for(q: float, h: float) -> float:
	return 1.4 * pow(9.81 * q, 1.0 / 3.0) * sqrt(2.0 * h / 9.81)


func _bay(root: Node, bay: Node3D, b: Array, n: int, key: String, rock: Material) -> WaterRiver:
	var h: float = b[0]
	var w: float = b[1]
	var q: float = float(b[2]) / w
	var depth := _depth_for(q)
	var throw := _throw_for(q, h)
	var bw := _bay_width(b)
	# --- rock: a profile (plateau, cliff, pool, valley) swept across the bay
	var pool_end := throw + 4.0 + sqrt(h)
	var z_end := pool_end + 9.0
	var prof := PackedVector2Array()      # (z, y) of the ground beside the water
	var z := -10.0
	while z < -0.01:
		prof.append(Vector2(z, h))
		z += 0.4
	var y := h
	while y > 0.01:
		prof.append(Vector2(0.0, y))
		y -= minf(0.35, h / 8.0)
	z = 0.0
	while z <= z_end + 0.01:
		prof.append(Vector2(z, 0.0))
		z += 0.4
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var nx := int(bw / 0.3)
	for p in prof.size():
		var cliff := absf(prof[p].x) < 0.001 and prof[p].y > 0.01
		for i in nx + 1:
			var x := -bw * 0.5 + bw * float(i) / float(nx)
			var nv := Vector3(x + bay.position.x, prof[p].y, prof[p].x)
			var bump := _noise.get_noise_3dv(nv)
			var pos := Vector3(x, prof[p].y, prof[p].x)
			var side := absf(x) - w * 0.5
			var bank := smoothstep(-0.25, 0.7, side)
			if cliff:
				# the wall stands back from the lip and is broken into ledges
				var down := smoothstep(0.0, 1.2, h - pos.y)
				pos.z += (-0.35 + bump * 1.1) * down + 0.9 * smoothstep(0.4, 3.0, side) * down
				pos.y = minf(pos.y, h - depth * (1.0 - bank)) + 0.35 * bank * (1.0 - down)
			elif prof[p].x < 0.0:
				pos.y = lerpf(h - depth + bump * 0.08 * depth, h + 0.35 + bump * 0.5, bank)
			else:
				var out := smoothstep(pool_end - 3.0, pool_end, pos.z)
				var bed := lerpf(-1.1 - 0.4 * depth, -depth * 0.9, out)
				var sp := absf(x) - lerpf(w * 0.5 + 1.1, w * 0.5, out)
				pos.y = lerpf(bed + bump * 0.25, 0.45 + bump * 0.6, smoothstep(-0.4, 0.9, sp))
			var green := 0.0 if cliff else smoothstep(0.1, 0.5, pos.y - (h if prof[p].x < 0.0 else 0.0) + bump * 0.3)
			st.set_color(Color(0.36, 0.34, 0.31).lerp(Color(0.2, 0.27, 0.1), green))
			st.add_vertex(pos)
	for p in prof.size() - 1:
		for i in nx:
			var a := p * (nx + 1) + i
			for v: int in [a, a + 1, a + nx + 1, a + 1, a + nx + 2, a + nx + 1]:
				st.add_index(v)
	st.generate_normals()
	st.set_material(rock)
	var mesh := st.commit()
	var mesh_path := DIR + "data/%s_rock_%d.res" % [key, n + 1]
	mesh.surface_set_material(0, null)
	ResourceSaver.save(mesh, mesh_path, ResourceSaver.FLAG_COMPRESS)
	mesh = load(mesh_path)
	var mi := MeshInstance3D.new()
	mi.name = "Rock"
	mi.mesh = mesh
	mi.material_override = rock
	_own(root, bay, mi)
	var body := StaticBody3D.new()
	body.name = "Body"
	_own(root, bay, body)
	var shape := CollisionShape3D.new()
	shape.name = "Shape"
	var tri := mesh.create_trimesh_shape()
	tri.backface_collision = true
	var shape_path := DIR + "data/%s_shape_%d.res" % [key, n + 1]
	ResourceSaver.save(tri, shape_path, ResourceSaver.FLAG_COMPRESS)
	shape.shape = load(shape_path)
	_own(root, body, shape)
	# --- water
	var river := WaterRiver.new()
	river.name = "River"
	var c := Curve3D.new()
	for p: Vector3 in [Vector3(0, h + 0.02, -9.6), Vector3(0, h, 0.0), Vector3(0, 0.0, throw),
			Vector3(0, -0.01, pool_end), Vector3(0, -0.03, z_end - 0.4)]:
		c.add_point(p)
	river.curve = c
	river.widths = PackedFloat32Array([w * 0.5, w * 0.5, w * 0.5 + 0.2, w * 0.5 + 0.8, w * 0.5])
	river.discharge = b[2]
	river.style = load("res://addons/flowing_water/styles/clear_mountain.tres")
	river.fall_volume = b[3]
	river.fall_reach = b[5] if b.size() > 5 else REACH
	_own(root, bay, river)
	var sign := Label3D.new()
	sign.name = "Sign"
	sign.text = "%s%d m drop, %s m wide\n%s m³/s" % [(b[4] + "\n") if b[4] != "" else "", int(h), str(w), str(b[2])]
	sign.font_size = 96
	sign.outline_size = 24
	sign.pixel_size = 0.005
	sign.position = Vector3(0, 1.3, z_end - 1.0)
	sign.position.x = -bw * 0.5 + 1.8
	_own(root, bay, sign)
	return river
