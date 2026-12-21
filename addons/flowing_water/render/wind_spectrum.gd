# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

@tool
class_name WaterWindSpectrum
extends Node
## Two-band periodic directional wind-wave generator computed on the GPU
## (wind_spectrum.glsl) and exposed as Texture2DRD globals:
##   flowing_water_wind_height (r16f):    long-band swell height (m), L = 24.0 m
##   flowing_water_wind_map    (rgba16f): rg = band 0 slope, ba = band 1 slope (full mip chain)
##
## Uses Grainger (2023) bimodal directional spread, k^-4 tail, and
## gravity-capillary dispersion with stratified capillary modes down to ~17.5 cm
## and compute-generated mipmaps (wind_mipgen.glsl). Safe on headless /
## Compatibility via neutral fallback textures.

const PERIOD_0 := 24.0
const PERIOD_1 := 4.2
const PEAK_0 := 4.6
const PEAK_1 := 0.72
const HEADING_0 := 0.48
const HEADING_1 := 0.26
const SPREAD_0 := 3.9
const SPREAD_1 := 2.25
const RMS_0 := 0.075
const RMS_1 := 0.058
const BAND_0_MODES := 32
const BAND_1_MODES := 48
const TOTAL_MODES := BAND_0_MODES + BAND_1_MODES
const GRAVITY := 9.81
const SURFACE_TENSION := 0.000074

class Gpu extends RefCounted:
	var rd: RenderingDevice
	var shader: RID
	var pipeline: RID
	var mip_shader: RID
	var mip_pipeline: RID
	var height_rid: RID
	var slopes_rid: RID
	var slope_mips: Array[RID] = []
	var spec_uset: RID
	var mip_usets: Array[RID] = []
	var push_buf: PackedByteArray
	var mip_pushes: Array[PackedByteArray] = []
	var modes_buffer: RID
	var height_tex: Texture2DRD
	var slopes_tex: Texture2DRD
	var size := 0
	var mip_count := 1
	var ready := false

var _gpu: Gpu
var _size := 0
var _initialized_rd := false
var _supported := true

# CPU copy of the top 8 band-0 modes for WaterPond.drawn_height() / floaters
var _cpu_modes: Array[Dictionary] = []
var _mode_bytes := PackedByteArray()
var _branch_mass: Array[float] = [1.0, 1.0]

static var _fallback_height: ImageTexture
static var _fallback_slopes: ImageTexture


func _ready() -> void:
	_build_modes()
	_publish_fallbacks()


func configure(tex_size: int) -> void:
	if tex_size == _size:
		return
	_release()
	_size = tex_size
	if _size <= 0:
		_publish_fallbacks()
		return
	if _mode_bytes.is_empty():
		_build_modes()
	if RenderingServer.get_rendering_device() == null:
		if DisplayServer.get_name() == "headless":
			_supported = false
			_publish_fallbacks()
			return
		_supported = false
		_publish_fallbacks()
		return
	var shader_file: RDShaderFile = load("res://addons/flowing_water/render/wind_spectrum.glsl")
	if shader_file == null:
		push_warning("FlowingWater: wind_spectrum.glsl not found")
		_supported = false
		_publish_fallbacks()
		return
	var spirv := shader_file.get_spirv()
	if spirv.compile_error_compute != "":
		push_warning("FlowingWater: wind_spectrum.glsl failed to compile: %s" % spirv.compile_error_compute)
		_supported = false
		_publish_fallbacks()
		return
	var mip_file: RDShaderFile = load("res://addons/flowing_water/render/wind_mipgen.glsl")
	if mip_file == null:
		push_warning("FlowingWater: wind_mipgen.glsl not found")
		_supported = false
		_publish_fallbacks()
		return
	var mip_spirv := mip_file.get_spirv()
	if mip_spirv.compile_error_compute != "":
		push_warning("FlowingWater: wind_mipgen.glsl failed to compile: %s" % mip_spirv.compile_error_compute)
		_supported = false
		_publish_fallbacks()
		return
	_gpu = Gpu.new()
	RenderingServer.call_on_render_thread(
		WaterWindSpectrum._init_rd.bind(_gpu, _size, _mode_bytes, spirv, mip_spirv, _on_rd_init)
	)


func _on_rd_init(gpu: Gpu, ok: bool) -> void:
	if gpu != _gpu:
		return
	if not ok:
		_supported = false
		_publish_fallbacks()
		return
	_initialized_rd = true
	RenderingServer.global_shader_parameter_set("flowing_water_wind_height", gpu.height_tex)
	RenderingServer.global_shader_parameter_set("flowing_water_wind_map", gpu.slopes_tex)


func step(time: float, wind_dir: Vector2 = Vector2(0.46, 0.89), wind_scale: float = 1.0) -> void:
	if not _initialized_rd or not _supported or _gpu == null:
		return
	var d := wind_dir.normalized() if wind_dir.length_squared() > 1e-6 else Vector2(0.46, 0.89)
	RenderingServer.call_on_render_thread(
		WaterWindSpectrum._render_step.bind(_gpu, time, clampf(wind_scale, 0.0, 2.5), d.y, d.x)
	)


func height_texture() -> Texture2D:
	if _initialized_rd and _gpu != null and _gpu.height_tex != null:
		return _gpu.height_tex
	return _get_fallback_height()


func slope_texture() -> Texture2D:
	if _initialized_rd and _gpu != null and _gpu.slopes_tex != null:
		return _gpu.slopes_tex
	return _get_fallback_slopes()


## Fast CPU approximation of band-0 swell height (metres) matching the GPU
## texture closely for WaterPond.drawn_height() and WaterFloater buoyancy.
func sample_height(world_xz: Vector2, t: float, wind_scale: float = 1.0) -> float:
	if _cpu_modes.is_empty():
		_build_modes()
	var h := 0.0
	for m in _cpu_modes:
		var ph: float = m["kx"] * world_xz.x + m["kz"] * world_xz.y - m["omega"] * t + m["phase"]
		h += m["amp"] * sin(ph)
	return h * wind_scale


# ----------------------------------------------------------- mode generation --

static func _dispersion(k: float) -> float:
	return sqrt(GRAVITY * k + SURFACE_TENSION * k * k * k)


func _compute_branch_mass(spread: float) -> float:
	var steps := 256
	var step_ang := PI / float(steps * 2)
	var acc := 0.0
	for i in steps:
		acc += pow(cos((float(i) + 0.5) * step_ang), spread)
	return acc * step_ang / sqrt(TAU)


func _wind_spread(ca: float, k: float, peak_k: float, peak_rate: float, spread: float, bmass: float) -> float:
	var forward := pow(maxf(ca, 0.0), spread)
	var weight := smoothstep(1.15, 2.75, k / peak_k)
	if weight > 0.0:
		var inv := peak_rate / _dispersion(k)
		var angle := minf(PI * 0.25, 2.0 * exp(-2.12 * inv))
		var width := 0.43 - (0.145 / 3.0) * (4.0 * inv * inv - pow(inv, 8.0))
		width = maxf(width, 0.08)
		var theta := acos(clampf(ca, -1.0, 1.0))
		var a := (theta - angle) / width
		var b := (theta + angle) / width
		var c := (theta + angle - TAU) / width
		var pair := (exp(-0.5 * a * a) + exp(-0.5 * b * b) + exp(-0.5 * c * c)) * bmass / width
		forward += weight * (pair - forward)
	return 0.012 + 0.96 * forward + 0.08 * pow(maxf(-ca, 0.0), spread * 0.53)


func _build_modes() -> void:
	_branch_mass = [_compute_branch_mass(SPREAD_0), _compute_branch_mass(SPREAD_1)]
	var rng := RandomNumberGenerator.new()
	rng.seed = 3847103
	var peak_k0 := TAU / PEAK_0
	var peak_rate0 := _dispersion(peak_k0)
	var floats := PackedFloat32Array()
	floats.resize(TOTAL_MODES * 8)
	_cpu_modes.clear()

	var band_defs := [
		{"period": PERIOD_0, "peak": PEAK_0, "heading": HEADING_0, "spread": SPREAD_0, "rms": RMS_0, "bmass": _branch_mass[0], "max_ij": 12, "count": BAND_0_MODES, "offset": 0, "capillary": false},
		{"period": PERIOD_1, "peak": PEAK_1, "heading": HEADING_1, "spread": SPREAD_1, "rms": RMS_1, "bmass": _branch_mass[1], "max_ij": 24, "count": BAND_1_MODES, "offset": BAND_0_MODES, "capillary": true},
	]

	for band in 2:
		var def: Dictionary = band_defs[band]
		var period: float = def["period"]
		var freq := TAU / period
		var kp := TAU / float(def["peak"])
		var heading: float = def["heading"]
		var spread: float = def["spread"]
		var target_rms: float = def["rms"]
		var bmass: float = def["bmass"]
		var max_ij: int = def["max_ij"]
		var target_count: int = def["count"]
		var buf_offset: int = def["offset"]
		var stratify_capillary: bool = def["capillary"]

		var candidates: Array[Dictionary] = []
		for j in range(-max_ij, max_ij + 1):
			for i in range(-max_ij, max_ij + 1):
				if j < 0 or (j == 0 and i <= 0):
					continue # conjugate half-plane only (distinct standing directions)
				var m := sqrt(float(i * i + j * j))
				if m < 1.0 or m > float(max_ij) * 1.1:
					continue
				var k := freq * m
				var ca := (cos(heading) * float(j) + sin(heading) * float(i)) / m
				var directional := _wind_spread(ca, k, peak_k0, peak_rate0, spread, bmass)
				var taper := 1.0 - smoothstep(float(max_ij) * 0.78, float(max_ij) * 1.1, m)
				var density := directional * taper * taper * exp(-1.28 * pow(kp / k, 2.0)) / pow(k, 4.0)
				if density <= 1e-12:
					continue
				var rayleigh := sqrt(-2.0 * log(maxf(1e-5, rng.randf())))
				var amp := lerpf(0.65, 1.35, minf(rayleigh / 2.2, 1.0)) * sqrt(density)
				candidates.append({
					"kx": freq * float(i),
					"kz": freq * float(j),
					"k": k,
					"m": m,
					"omega": _dispersion(k),
					"phase": rng.randf() * TAU,
					"amp": amp,
					"power": amp * amp * k * k,
					"band": band,
				})
		candidates.sort_custom(func(a, b): return a["power"] > b["power"])
		var picked: Array[Dictionary] = []
		if stratify_capillary:
			# Reserve slots across peak, mid-chop (m 9..16), and fine capillary (m 16..24, down to ~17.5 cm)
			var low_c: Array[Dictionary] = []
			var mid_c: Array[Dictionary] = []
			var hi_c: Array[Dictionary] = []
			for c in candidates:
				var mv: float = c["m"]
				if mv < 9.0:
					low_c.append(c)
				elif mv < 16.0:
					mid_c.append(c)
				else:
					hi_c.append(c)
			for idx in mini(24, low_c.size()):
				picked.append(low_c[idx])
			for idx in mini(12, mid_c.size()):
				# Boost capillary shelf slightly so fine ripples survive normalization visibly
				mid_c[idx]["amp"] = float(mid_c[idx]["amp"]) * 1.45
				picked.append(mid_c[idx])
			for idx in mini(12, hi_c.size()):
				hi_c[idx]["amp"] = float(hi_c[idx]["amp"]) * 2.15
				picked.append(hi_c[idx])
			# Top up if any stratum was short
			for c in candidates:
				if picked.size() >= target_count:
					break
				if not picked.has(c):
					picked.append(c)
		else:
			for idx in mini(target_count, candidates.size()):
				picked.append(candidates[idx])
		var slope_var := 0.0
		for c in picked:
			slope_var += 0.5 * float(c["amp"]) * float(c["amp"]) * float(c["k"]) * float(c["k"])
		var norm := target_rms / sqrt(maxf(slope_var, 1e-8))
		for idx in picked.size():
			var c: Dictionary = picked[idx]
			c["amp"] = float(c["amp"]) * norm
			var off := (buf_offset + idx) * 8
			floats[off + 0] = c["kx"]
			floats[off + 1] = c["kz"]
			floats[off + 2] = c["omega"]
			floats[off + 3] = c["phase"]
			floats[off + 4] = c["amp"]
			floats[off + 5] = float(band)
			floats[off + 6] = 0.0
			floats[off + 7] = 0.0
			if band == 0 and idx < 8:
				_cpu_modes.append(c)

	_mode_bytes = floats.to_byte_array()


# --------------------------------------------------------- render thread side --

static func _init_rd(gpu: Gpu, tex_size: int, mode_bytes: PackedByteArray,
		spirv: RDShaderSPIRV, mip_spirv: RDShaderSPIRV, done: Callable) -> void:
	var rd := RenderingServer.get_rendering_device()
	gpu.rd = rd
	gpu.size = tex_size
	gpu.shader = rd.shader_create_from_spirv(spirv)
	gpu.pipeline = rd.compute_pipeline_create(gpu.shader)
	gpu.mip_shader = rd.shader_create_from_spirv(mip_spirv)
	gpu.mip_pipeline = rd.compute_pipeline_create(gpu.mip_shader)

	var usage := RenderingDevice.TEXTURE_USAGE_STORAGE_BIT \
		| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT \
		| RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT

	var hfmt := RDTextureFormat.new()
	hfmt.width = tex_size
	hfmt.height = tex_size
	hfmt.format = RenderingDevice.DATA_FORMAT_R16_SFLOAT
	hfmt.usage_bits = usage
	var hzero := PackedByteArray()
	hzero.resize(tex_size * tex_size * 2)
	gpu.height_rid = rd.texture_create(hfmt, RDTextureView.new(), [hzero])

	var mip_count := int(floor(log(float(tex_size)) / log(2.0))) + 1
	gpu.mip_count = mip_count
	var sfmt := RDTextureFormat.new()
	sfmt.width = tex_size
	sfmt.height = tex_size
	sfmt.mipmaps = mip_count
	sfmt.format = RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
	sfmt.usage_bits = usage
	var total_bytes := 0
	for m in mip_count:
		total_bytes += maxi(1, tex_size >> m) * maxi(1, tex_size >> m) * 8
	var szero := PackedByteArray()
	szero.resize(total_bytes)
	gpu.slopes_rid = rd.texture_create(sfmt, RDTextureView.new(), [szero])

	gpu.slope_mips.clear()
	for m in mip_count:
		gpu.slope_mips.append(
			rd.texture_create_shared_from_slice(
				RDTextureView.new(), gpu.slopes_rid, 0, m, 1, RenderingDevice.TEXTURE_SLICE_2D
			)
		)

	gpu.modes_buffer = rd.storage_buffer_create(mode_bytes.size(), mode_bytes)

	var spec_uniforms: Array[RDUniform] = []
	var u0 := RDUniform.new()
	u0.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	u0.binding = 0
	u0.add_id(gpu.height_rid)
	spec_uniforms.append(u0)
	var u1 := RDUniform.new()
	u1.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	u1.binding = 1
	u1.add_id(gpu.slope_mips[0])
	spec_uniforms.append(u1)
	var u2 := RDUniform.new()
	u2.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	u2.binding = 2
	u2.add_id(gpu.modes_buffer)
	spec_uniforms.append(u2)
	gpu.spec_uset = rd.uniform_set_create(spec_uniforms, gpu.shader, 0)

	gpu.push_buf = PackedByteArray()
	gpu.push_buf.resize(32)
	gpu.push_buf.encode_s32(16, tex_size)
	gpu.push_buf.encode_s32(20, TOTAL_MODES)
	gpu.push_buf.encode_float(24, PERIOD_0)
	gpu.push_buf.encode_float(28, PERIOD_1)

	gpu.mip_usets.clear()
	gpu.mip_pushes.clear()
	for m in range(1, mip_count):
		var mu: Array[RDUniform] = []
		var src_u := RDUniform.new()
		src_u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		src_u.binding = 0
		src_u.add_id(gpu.slope_mips[m - 1])
		mu.append(src_u)
		var dst_u := RDUniform.new()
		dst_u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		dst_u.binding = 1
		dst_u.add_id(gpu.slope_mips[m])
		mu.append(dst_u)
		gpu.mip_usets.append(rd.uniform_set_create(mu, gpu.mip_shader, 0))
		var mp := PackedByteArray()
		mp.resize(16)
		mp.encode_s32(0, maxi(1, tex_size >> m))
		mp.encode_s32(4, maxi(1, tex_size >> m))
		gpu.mip_pushes.append(mp)

	gpu.height_tex = Texture2DRD.new()
	gpu.height_tex.texture_rd_rid = gpu.height_rid
	gpu.slopes_tex = Texture2DRD.new()
	gpu.slopes_tex.texture_rd_rid = gpu.slopes_rid
	gpu.ready = true
	done.call_deferred(gpu, true)


static func _render_step(gpu: Gpu, time: float, wind_scale: float, cos_ang: float, sin_ang: float) -> void:
	if not gpu.ready or gpu.rd == null:
		return
	var rd := gpu.rd
	gpu.push_buf.encode_float(0, time)
	gpu.push_buf.encode_float(4, wind_scale)
	gpu.push_buf.encode_float(8, cos_ang)
	gpu.push_buf.encode_float(12, sin_ang)

	var groups := (gpu.size + 7) / 8
	var cl := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(cl, gpu.pipeline)
	rd.compute_list_bind_uniform_set(cl, gpu.spec_uset, 0)
	rd.compute_list_set_push_constant(cl, gpu.push_buf, 32)
	rd.compute_list_dispatch(cl, groups, groups, 1)
	rd.compute_list_end()

	# Generate full mipmap chain for flowing_water_wind_map with 2x2 box filter
	if gpu.mip_count > 1 and gpu.mip_pipeline.is_valid():
		for m in range(1, gpu.mip_count):
			var mw := maxi(1, gpu.size >> m)
			var mh := maxi(1, gpu.size >> m)
			var mcl := rd.compute_list_begin()
			rd.compute_list_bind_compute_pipeline(mcl, gpu.mip_pipeline)
			rd.compute_list_bind_uniform_set(mcl, gpu.mip_usets[m - 1], 0)
			rd.compute_list_set_push_constant(mcl, gpu.mip_pushes[m - 1], 16)
			rd.compute_list_dispatch(mcl, (mw + 7) / 8, (mh + 7) / 8, 1)
			rd.compute_list_end()


static func _get_fallback_height() -> ImageTexture:
	if _fallback_height == null:
		var img := Image.create_empty(4, 4, false, Image.FORMAT_RH)
		img.fill(Color(0.0, 0.0, 0.0, 1.0))
		_fallback_height = ImageTexture.create_from_image(img)
	return _fallback_height


static func _get_fallback_slopes() -> ImageTexture:
	if _fallback_slopes == null:
		var img := Image.create_empty(4, 4, false, Image.FORMAT_RGBAH)
		img.fill(Color(0.5, 0.5, 0.5, 0.5))
		_fallback_slopes = ImageTexture.create_from_image(img)
	return _fallback_slopes


func _publish_fallbacks() -> void:
	RenderingServer.global_shader_parameter_set("flowing_water_wind_height", _get_fallback_height())
	RenderingServer.global_shader_parameter_set("flowing_water_wind_map", _get_fallback_slopes())


func _release() -> void:
	_publish_fallbacks()
	if _gpu != null:
		RenderingServer.call_on_render_thread(WaterWindSpectrum._release_rd.bind(_gpu))
		_gpu = null
	_initialized_rd = false


static func _release_rd(gpu: Gpu) -> void:
	gpu.ready = false
	if gpu.rd == null:
		return
	if gpu.height_tex != null:
		gpu.height_tex.texture_rd_rid = RID()
	if gpu.slopes_tex != null:
		gpu.slopes_tex.texture_rd_rid = RID()
	for rid: RID in gpu.slope_mips:
		if rid.is_valid():
			gpu.rd.free_rid(rid)
	gpu.slope_mips.clear()
	gpu.mip_usets.clear()
	gpu.spec_uset = RID()
	for rid: RID in [gpu.height_rid, gpu.slopes_rid, gpu.modes_buffer, gpu.pipeline, gpu.shader, gpu.mip_pipeline, gpu.mip_shader]:
		if rid.is_valid():
			gpu.rd.free_rid(rid)


func _exit_tree() -> void:
	_release()
