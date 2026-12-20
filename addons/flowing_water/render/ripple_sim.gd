# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

@tool
class_name RippleSim
extends Node
## Player-centred ripple simulation: a wave equation stepped by a compute
## shader on the main RenderingDevice, ping-ponged between two RGBA16F
## textures (height, previous height, foam) and published to shaders as the
## `flowing_water_ripple` global.
##
## On the Compatibility renderer (no RenderingDevice, e.g. the web) the same
## step runs as a canvas shader (ripples_compat.gdshader) drawn into two
## RGBA16F SubViewports that take turns: one step per frame, with the
## frame's own (clamped) time step.

const GRID_WORLD_SIZE := 24.0
const FIXED_DT := 1.0 / 60.0
const SLEEP_AFTER := 4.0
## Over the last second before the simulation sleeps the waves are damped
## out, so switching it off never makes the surface jump.
const FADE_TIME := 1.0
const DAMP := 0.996
const FADE_DAMP := 0.93
const MAX_INJECTIONS := 64
## Wake: metres of water pushed ahead of a body per metre per second of its
## speed through the water, per second.
const WAKE_RATE := 0.16
## Foam churned up per second at full speed through the water.
const WAKE_FOAM_RATE := 0.55
## A splash's white water (a body dropping in, a jump landing) wells up from
## where it hit and spreads out over this many seconds - the drain from the
## inside out played backwards, but quick; poured in all at once it appeared
## as a finished patch in a single frame.
const FOAM_GROW_TIME := 0.15
## The disc it grows over, from and to (x the radius), and how much more foam
## that takes: many small discs add up to a smaller, fainter patch than one
## poured in whole. Fitted so the grown patch is as big and white as that one.
const FOAM_GROW_FROM := 0.3
const FOAM_GROW_TO := 1.48
const FOAM_GROW_GAIN := 1.18
## A splash's foam spreads in a torn ring from where it hit.
## The simulation only holds how much foam there is, so the surface shader is
## told where the latest splashes were (the `flowing_water_splash_N` globals)
## and lays the foam around them. Their centres drift with the current.
const MAX_SPLASHES := 4
const SPLASH_LIFE := 8.0
## Smaller rings (a running stride) have no such ring.
const SPLASH_MIN_RADIUS := 0.4
const SPLASH_NAMES: Array[StringName] = [&"flowing_water_splash_0", &"flowing_water_splash_1",
	&"flowing_water_splash_2", &"flowing_water_splash_3"]

var focus_position := Vector3.ZERO

var _n := 0
var _steps_per_frame := 1
var _supported := true
var _warned := false

## What the render thread owns. With a render thread of its own
## (rendering/driver/threads/thread_model = 2) the functions handed to
## call_on_render_thread run while the main thread carries on, so they are
## static and get this object and plain values as arguments: they never read
## the node. The main thread makes one per configure(), drops it in
## _release() and in between reads only `tex` and `output_tex` (both final
## once the init has reported back) and `current`.
class Gpu extends RefCounted:
	var rd: RenderingDevice
	var shader: RID
	var pipeline: RID
	var tex: Array[RID] = []
	var sampler: RID
	var inj_buffer: RID
	var current := 0
	var n := 0
	var output_tex: Texture2DRD
	var ready := false

var _gpu: Gpu
var _current := 0                       # Compatibility path only
var _origin := Vector2.ZERO
var _initialized_rd := false            # main thread only: set by _on_rd_init

## Compatibility path: the ping-pong viewports and their step materials.
const COMPAT_MAX_INJECTIONS := 32
var _compat := false
var _vps: Array[SubViewport] = []
var _mats: Array[ShaderMaterial] = []

var _accum := 0.0
var _awake_time := 0.0
var _pending_inj: Array[Vector4] = []   # pairs: (x, z, radius, strength), (foam, kernel, 0, 0)
var _bursts: Array[Vector4] = []        # pairs: (x, z, radius, foam), (age, 0, 0, 0)
var _burst_clock := 0.0                 # time not yet handed to the bursts
var _splash_at: Array[Vector3] = []     # centres, per slot
var _splash_radius := PackedFloat32Array()   # 0 = free slot
var _splash_age := PackedFloat32Array()
var _splash_seed := PackedInt32Array()
var _splash_count := 0
var _splash_query: RefCounted           # the WaterQuery every slot reuses
var _active := false
var _clear_next := false


func _ready() -> void:
	set_process(true)
	_splash_at.resize(MAX_SPLASHES)
	_splash_radius.resize(MAX_SPLASHES)
	_splash_age.resize(MAX_SPLASHES)
	_splash_seed.resize(MAX_SPLASHES)
	RenderingServer.global_shader_parameter_set("flowing_water_ripple", _placeholder_tex())


func configure(grid: int, steps: int) -> void:
	_steps_per_frame = steps
	if grid == _n:
		return
	_release()
	_n = grid
	if _n <= 0:
		_publish_inactive()
		return
	if RenderingServer.get_rendering_device() == null:
		# (a headless run has no renderer at all: nothing to simulate)
		if DisplayServer.get_name() == "headless":
			_supported = false
			_publish_inactive()
			return
		_init_compat()
		return
	_gpu = Gpu.new()
	RenderingServer.call_on_render_thread(RippleSim._init_rd.bind(_gpu, _n, _on_rd_init))


## The render thread's answer to configure(), back on the main thread.
func _on_rd_init(gpu: Gpu, ok: bool) -> void:
	if gpu != _gpu:
		return  # released or configured again meanwhile
	if not ok:
		_supported = false
		return
	_initialized_rd = true
	RenderingServer.global_shader_parameter_set("flowing_water_ripple", gpu.output_tex)


func add_ripple(pos: Vector3, strength: float, radius: float = 0.4, foam: float = 0.0) -> void:
	_inject(pos.x, pos.z, radius, strength, 0.0, 0.0)
	if foam > 0.0 and _n > 0 and _supported:
		_bursts.append(Vector4(pos.x, pos.z, radius, foam))
		_bursts.append(Vector4.ZERO)
		_awake_time = SLEEP_AFTER
		if radius >= SPLASH_MIN_RADIUS:
			_add_splash(pos, radius)


func _add_splash(pos: Vector3, radius: float) -> void:
	# a free slot, or the one whose foam is the oldest
	var slot := 0
	for i in MAX_SPLASHES:
		if _splash_radius[i] <= 0.0:
			slot = i
			break
		if _splash_age[i] > _splash_age[slot]:
			slot = i
	_splash_at[slot] = pos
	_splash_radius[slot] = radius
	_splash_age[slot] = 0.0
	_splash_count += 1
	_splash_seed[slot] = _splash_count % 64
	_publish_splash(slot)


func _publish_splash(i: int) -> void:
	# w: a number that tells the splashes apart x 16, plus the age (s)
	RenderingServer.global_shader_parameter_set(SPLASH_NAMES[i], Vector4(_splash_at[i].x,
		_splash_at[i].z, _splash_radius[i], float(_splash_seed[i]) * 16.0 + _splash_age[i]))


func _update_splashes(mgr: Node, delta: float) -> void:
	for i in MAX_SPLASHES:
		if _splash_radius[i] <= 0.0:
			continue
		_splash_age[i] += delta
		if _splash_age[i] >= SPLASH_LIFE:
			_splash_radius[i] = 0.0
		else:
			_splash_query = mgr.query(_splash_at[i], _splash_query)
			if _splash_query.valid:
				var flow: Vector3 = _splash_query.flow
				_splash_at[i] += Vector3(flow.x, 0.0, flow.z) * delta
		_publish_splash(i)


## Feeds the growing foam patches the time since the last step: each pours in
## the share of its foam due in that span over a disc that widens as it goes,
## eased in, so the white shows first and thickest where it hit and creeps
## outwards.
func _feed_bursts() -> void:
	var span := _burst_clock
	_burst_clock = 0.0
	var i := 0
	while i < _bursts.size():
		var b := _bursts[i]
		var t0: float = _bursts[i + 1].x / FOAM_GROW_TIME
		var t1 := minf(t0 + span / FOAM_GROW_TIME, 1.0)
		var share := smoothstep(0.0, 1.0, t1) - smoothstep(0.0, 1.0, t0)
		var r := b.z * lerpf(FOAM_GROW_FROM, FOAM_GROW_TO, smoothstep(0.0, 1.0, 0.5 * (t0 + t1)))
		_inject(b.x, b.y, r, 0.0, b.w * share * FOAM_GROW_GAIN, 0.0)
		if t1 >= 1.0:
			_bursts.remove_at(i)
			_bursts.remove_at(i)
		else:
			_bursts[i + 1] = Vector4(t1 * FOAM_GROW_TIME, 0.0, 0.0, 0.0)
			i += 2


## A body moving through the water (rel_vel: its velocity relative to the
## current) for `dt` seconds: water heaps up ahead of it and drops behind it,
## and above a walking pace it churns up foam. `amount` scales both (how deep
## it is in the water, and the interactor's own strength).
func add_wake(pos: Vector3, rel_vel: Vector3, radius: float, amount: float, dt: float,
		foam_scale: float = 1.0) -> void:
	var v := Vector2(rel_vel.x, rel_vel.z)
	var speed := v.length()
	if speed < 0.08 or amount <= 0.0:
		return
	var dir := v / speed
	var a := WAKE_RATE * minf(speed, 5.0) * amount * dt
	var off := dir * radius * 0.9
	var r := radius * 1.15
	_inject(pos.x + off.x, pos.z + off.y, r, -a, 0.0, 1.0)
	var foam := WAKE_FOAM_RATE * smoothstep(0.9, 3.5, speed) * amount * foam_scale * dt
	_inject(pos.x - off.x, pos.z - off.y, r, a, foam, 1.0)


func _inject(x: float, z: float, radius: float, strength: float, foam: float, kernel: float) -> void:
	if _n <= 0 or not _supported:
		return
	if _pending_inj.size() < (COMPAT_MAX_INJECTIONS if _compat else MAX_INJECTIONS) * 2:
		_pending_inj.append(Vector4(x, z, radius, strength))
		_pending_inj.append(Vector4(foam, kernel, 0.0, 0.0))
	_awake_time = SLEEP_AFTER


func _process(delta: float) -> void:
	if _n <= 0 or not _supported or not (_initialized_rd or _compat):
		return
	var mgr := _manager()
	if mgr == null:
		return
	_update_splashes(mgr, minf(delta, 0.1))
	var rect: Vector4 = mgr.map_rect()
	if rect.w < 0.5:
		_publish_inactive()
		return
	_awake_time -= delta
	if _awake_time <= 0.0 and _pending_inj.is_empty():
		if _active:
			_active = false
			_publish_inactive()
		return
	if not _active:
		# waking up: start from calm water, never from the waves that were
		# left when it went to sleep (they would pop back in)
		_clear_next = true
	_active = true
	var damp := DAMP if _awake_time > FADE_TIME else FADE_DAMP
	# fixed timestep; the frame delta is clamped so a hitch never blows it up
	_accum += minf(delta, 0.1)
	var steps := 0
	while _accum >= FIXED_DT and steps < _steps_per_frame:
		_accum -= FIXED_DT
		steps += 1
	if _accum >= FIXED_DT:
		_accum = fmod(_accum, FIXED_DT)
	_burst_clock += minf(delta, 0.1)
	if steps == 0:
		return
	_feed_bursts()
	var texel := GRID_WORLD_SIZE / float(_n)
	var new_origin := Vector2(
		snappedf(focus_position.x - GRID_WORLD_SIZE * 0.5, texel),
		snappedf(focus_position.z - GRID_WORLD_SIZE * 0.5, texel))
	var inj := _pending_inj.duplicate()
	_pending_inj.clear()
	var map_tex: ImageTexture = mgr.map_texture()
	if map_tex == null:
		return
	var clear := _clear_next
	_clear_next = false
	if _compat:
		_compat_step(new_origin, inj, rect, map_tex, damp, clear, clampf(delta, FIXED_DT * 0.5, FIXED_DT * 2.0))
	else:
		RenderingServer.call_on_render_thread(RippleSim._render_steps.bind(
			_gpu, steps, _origin, new_origin, inj, rect, map_tex.get_rid(), damp, clear))
	_origin = new_origin
	RenderingServer.global_shader_parameter_set("flowing_water_ripple_rect",
		Vector4(new_origin.x, new_origin.y, GRID_WORLD_SIZE, float(_n)))


## The RenderingDevice texture holding the current ripple heights (r) and
## foam (b), or an invalid RID while the simulation is asleep or unsupported.
func output_rd_texture() -> RID:
	if not _active or not _initialized_rd:
		return RID()
	return _gpu.tex[_gpu.current]


## World rect of the ripple grid: xy = origin (min x, min z), z = size,
## w = texels per side (0 = off). Same as the `flowing_water_ripple_rect` global.
func world_rect() -> Vector4:
	if not _active or not (_initialized_rd or _compat):
		return Vector4(0, 0, 1, 0)
	return Vector4(_origin.x, _origin.y, GRID_WORLD_SIZE, float(_n))


func _publish_inactive() -> void:
	RenderingServer.global_shader_parameter_set("flowing_water_ripple_rect", Vector4(0, 0, 1, 0))


func _manager() -> Node:
	return get_parent()


# --------------------------------------------------------- render thread side --

static func _init_rd(gpu: Gpu, n: int, done: Callable) -> void:
	var rd := RenderingServer.get_rendering_device()
	gpu.rd = rd
	gpu.n = n
	var shader_file: RDShaderFile = load("res://addons/flowing_water/render/ripples.glsl")
	var spirv := shader_file.get_spirv()
	if spirv.compile_error_compute != "":
		push_warning("FlowingWater: ripple shader failed to compile: %s" % spirv.compile_error_compute)
		done.call_deferred(gpu, false)
		return
	gpu.shader = rd.shader_create_from_spirv(spirv)
	gpu.pipeline = rd.compute_pipeline_create(gpu.shader)
	var fmt := RDTextureFormat.new()
	fmt.width = n
	fmt.height = n
	fmt.format = RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT \
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	var zero := PackedByteArray()
	zero.resize(n * n * 8)
	for i in 2:
		gpu.tex.append(rd.texture_create(fmt, RDTextureView.new(), [zero]))
	var ss := RDSamplerState.new()
	ss.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	ss.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	ss.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	ss.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
	gpu.sampler = rd.sampler_create(ss)
	var inj_bytes := PackedByteArray()
	inj_bytes.resize(MAX_INJECTIONS * 32)
	gpu.inj_buffer = rd.storage_buffer_create(inj_bytes.size(), inj_bytes)
	gpu.output_tex = Texture2DRD.new()
	gpu.output_tex.texture_rd_rid = gpu.tex[0]
	gpu.ready = true
	done.call_deferred(gpu, true)


static func _render_steps(gpu: Gpu, steps: int, origin_old: Vector2, new_origin: Vector2,
		inj: Array[Vector4], map_rect: Vector4, map_tex_rid: RID, damp: float, clear: bool) -> void:
	if not gpu.ready:
		return
	var rd := gpu.rd
	var n := gpu.n
	var map_rd_tex := RenderingServer.texture_get_rd_texture(map_tex_rid)
	if not map_rd_tex.is_valid():
		return
	if clear:
		for t in gpu.tex:
			rd.texture_clear(t, Color(0, 0, 0, 0), 0, 1, 0, 1)
	# upload injections (applied only on the first step this frame)
	var inj_f := PackedFloat32Array()
	inj_f.resize(MAX_INJECTIONS * 8)
	for i in inj.size():
		inj_f[i * 4] = inj[i].x
		inj_f[i * 4 + 1] = inj[i].y
		inj_f[i * 4 + 2] = inj[i].z
		inj_f[i * 4 + 3] = inj[i].w
	rd.buffer_update(gpu.inj_buffer, 0, MAX_INJECTIONS * 32, inj_f.to_byte_array())

	var texel := GRID_WORLD_SIZE / float(n)
	var groups := (n + 7) / 8
	for s in steps:
		var src := gpu.tex[gpu.current]
		var dst := gpu.tex[1 - gpu.current]
		var uniforms: Array[RDUniform] = []
		var u0 := RDUniform.new()
		u0.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		u0.binding = 0
		u0.add_id(gpu.sampler)
		u0.add_id(src)
		uniforms.append(u0)
		var u1 := RDUniform.new()
		u1.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		u1.binding = 1
		u1.add_id(dst)
		uniforms.append(u1)
		var u2 := RDUniform.new()
		u2.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		u2.binding = 2
		u2.add_id(gpu.sampler)
		u2.add_id(map_rd_tex)
		uniforms.append(u2)
		var u3 := RDUniform.new()
		u3.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		u3.binding = 3
		u3.add_id(gpu.inj_buffer)
		uniforms.append(u3)
		var uset := rd.uniform_set_create(uniforms, gpu.shader, 0)

		var push := PackedFloat32Array([
			origin_old.x, origin_old.y, new_origin.x, new_origin.y,
			map_rect.x, map_rect.y, map_rect.z, map_rect.w,
			GRID_WORLD_SIZE, texel, FIXED_DT, damp,
		]).to_byte_array()
		push.append_array(PackedInt32Array([n, (inj.size() >> 1) if s == 0 else 0]).to_byte_array())
		push.append_array(PackedFloat32Array([0.0, 0.0]).to_byte_array())

		var cl := rd.compute_list_begin()
		rd.compute_list_bind_compute_pipeline(cl, gpu.pipeline)
		rd.compute_list_bind_uniform_set(cl, uset, 0)
		rd.compute_list_set_push_constant(cl, push, push.size())
		rd.compute_list_dispatch(cl, groups, groups, 1)
		rd.compute_list_end()
		gpu.current = 1 - gpu.current
		origin_old = new_origin
	gpu.output_tex.texture_rd_rid = gpu.tex[gpu.current]


static var _placeholder: ImageTexture

static func _placeholder_tex() -> ImageTexture:
	if _placeholder == null:
		var img := Image.create_empty(4, 4, false, Image.FORMAT_RGBAH)
		_placeholder = ImageTexture.create_from_image(img)
	return _placeholder


# ------------------------------------------------------ Compatibility path --

func _init_compat() -> void:
	_compat = true
	var shader: Shader = load("res://addons/flowing_water/render/ripples_compat.gdshader")
	for i in 2:
		var vp := SubViewport.new()
		vp.name = "RippleStep%d" % i
		vp.size = Vector2i(_n, _n)
		vp.use_hdr_2d = true
		vp.disable_3d = true
		# alpha carries state (the recent peak foam), not coverage
		vp.transparent_bg = true
		vp.render_target_clear_mode = SubViewport.CLEAR_MODE_NEVER
		vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
		var rect := ColorRect.new()
		rect.size = Vector2(_n, _n)
		var mat := ShaderMaterial.new()
		mat.shader = shader
		rect.material = mat
		vp.add_child(rect)
		add_child(vp)
		_vps.append(vp)
		_mats.append(mat)
	for i in 2:
		_mats[i].set_shader_parameter("prev_tex", _vps[1 - i].get_texture())
	_current = 0


## One step: the viewport that was not drawn last reads the other one.
func _compat_step(new_origin: Vector2, inj: Array, map_rect: Vector4, map_tex: Texture2D,
		damp: float, clear: bool, dt: float) -> void:
	var dst := 1 - _current
	var mat := _mats[dst]
	var flat := PackedVector4Array()
	flat.resize(COMPAT_MAX_INJECTIONS * 2)
	for i in mini(inj.size(), flat.size()):
		flat[i] = inj[i]
	mat.set_shader_parameter("map_tex", map_tex)
	mat.set_shader_parameter("origin_old", _origin)
	mat.set_shader_parameter("origin_new", new_origin)
	mat.set_shader_parameter("map_rect", map_rect)
	mat.set_shader_parameter("grid_size", GRID_WORLD_SIZE)
	mat.set_shader_parameter("texel", GRID_WORLD_SIZE / float(_n))
	mat.set_shader_parameter("dt", dt)
	mat.set_shader_parameter("damp", damp)
	mat.set_shader_parameter("n", float(_n))
	mat.set_shader_parameter("inj_count", mini(inj.size(), flat.size()) >> 1)
	mat.set_shader_parameter("clear_state", clear)
	mat.set_shader_parameter("inj", flat)
	_vps[dst].render_target_update_mode = SubViewport.UPDATE_ONCE
	_current = dst
	RenderingServer.global_shader_parameter_set("flowing_water_ripple", _vps[dst].get_texture())


func _release() -> void:
	for vp in _vps:
		vp.queue_free()
	_vps.clear()
	_mats.clear()
	_compat = false
	# unhook the global before freeing the RD textures, so no material is
	# left sampling a dead RID
	RenderingServer.global_shader_parameter_set("flowing_water_ripple", _placeholder_tex())
	_publish_inactive()
	# queued behind the init and any steps still waiting, whether or not the
	# init has reported back yet; static, so it still runs when this node is
	# gone by the time the render thread gets to it
	if _gpu != null:
		RenderingServer.call_on_render_thread(RippleSim._release_rd.bind(_gpu))
		_gpu = null
	_initialized_rd = false


static func _release_rd(gpu: Gpu) -> void:
	gpu.ready = false
	if gpu.rd == null:
		return
	if gpu.output_tex != null:
		gpu.output_tex.texture_rd_rid = RID()
	for rid: RID in gpu.tex + [gpu.sampler, gpu.inj_buffer, gpu.pipeline, gpu.shader]:
		if rid.is_valid():
			gpu.rd.free_rid(rid)


func _exit_tree() -> void:
	_release()
