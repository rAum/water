// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// NEXTGEN v2 water module (included only when #define NEXTGEN is set).
// Physically grounded alternative to FLOW_TEXTURES designed for all regimes:
// shallow fast streams, boulder rapids, wide meandering/turbid rivers, and lakes.
//   - 2-band directional spectral wind field (32+48 modes, capillary ripples + mipmaps)
//   - Restrained rolling wave packets with correct positive-gradient normals
//   - Shallow-safe 3D Snell-refracted bed ray with 2-sample depth chord
//   - Wave-coupled Jacobian caustics (flow_waves_tex in rivers, wind_map in lakes)
//   - High-contrast two-segment Beer-Lambert optics with dark deep troughs
//   - Subtle, streak-modulated submerged aeration (no milky wash)
//   - Half-res linear-HDR planar reflection + SSR fallback with exact s/p Fresnel
//   - Working polarizer attenuating planar reflection, Sky IBL, and sun specular
//   - Shadow-mapped anisotropic GGX sun disk + micro-facet glitter via void light()
//   - Advected close-range 3D foam bubble relief (zero static world-space swimming)
//   - Free-surface Euler pressure-balance whirlpool (WaterVortex)

#ifdef NEXTGEN

// --- globals published by WaterManager -------------------------------------
#if CURRENT_RENDERER != RENDERER_COMPATIBILITY
global uniform sampler2D flowing_water_wind_map : filter_linear_mipmap, repeat_enable;
global uniform sampler2D flowing_water_wind_height : filter_linear, repeat_enable;
global uniform sampler2D flowing_water_mirror_tex : filter_linear, repeat_disable;
global uniform sampler2D flowing_water_skyline_tops : filter_linear_mipmap, repeat_disable;
global uniform sampler2D flowing_water_skyline_ground : source_color, filter_linear_mipmap, repeat_disable;
global uniform vec4 flowing_water_skyline_rect;   // xy = low corner (m), zw = 1 / size; 0 = off
global uniform vec3 flowing_water_skyline_light;
global uniform vec3 flowing_water_skyline_tree;
#endif
global uniform vec4 flowing_water_mirror_plane;   // y = plane_y, w = active (0/1)
global uniform vec3 flowing_water_mirror_cam_pos;
global uniform vec3 flowing_water_sun_dir;
global uniform vec3 flowing_water_sun_color;
global uniform vec4 flowing_water_vortex_pos;     // xy = eye xz, z = depth, w = radius
global uniform vec4 flowing_water_vortex_params;  // x = strength, y = clock, z = outer_radius, w = spin/draw

// Cross-renderer wind map lookup:
//   Forward+/Mobile: 80-mode GPU compute spectrum (flowing_water_wind_map)
//   WebGL2/Compatibility: animated mipmapped 2-band directional flow_waves_tex (0 extra samplers!)
vec4 nextgen_wind_sample(vec2 world_xz, float tile_m, vec2 wdir, float t) {
#if CURRENT_RENDERER != RENDERER_COMPATIBILITY
	return texture(flowing_water_wind_map, world_xz / tile_m);
#else
	vec2 wd = wdir / max(length(wdir), 1e-3);
	mat2 to_w = mat2(vec2(wd.y, wd.x), vec2(-wd.x, wd.y));
	vec2 pw = (to_w * world_xz) / tile_m;
	float sp0 = sqrt(9.81 / max(tile_m, 1.0)) * 0.22;
	vec2 b0 = texture(flow_waves_tex, pw - vec2(0.0, fract(t * sp0))).ba;
	mat2 rot22 = mat2(vec2(0.927, 0.375), vec2(-0.375, 0.927));
	vec2 b1 = texture(flow_waves_tex, rot22 * pw + vec2(0.19, 0.43) - vec2(0.0, fract(t * sp0 * 1.45))).rg;
	return vec4(b0, b1);
#endif
}

vec4 nextgen_wind_sample_grad(vec2 p, vec2 gx, vec2 gy, vec2 wdir, float t) {
#if CURRENT_RENDERER != RENDERER_COMPATIBILITY
	return textureGrad(flowing_water_wind_map, p, gx, gy);
#else
	vec2 wd = wdir / max(length(wdir), 1e-3);
	return textureGrad(flow_waves_tex, p - wd * (t * 0.22), gx, gy).barg;
#endif
}

vec2 nextgen_wind_caustic_slope(vec2 q, float t) {
#if CURRENT_RENDERER != RENDERER_COMPATIBILITY
	return textureLod(flowing_water_wind_map, q, 0.0).ba - 0.5;
#else
	return textureLod(flow_waves_tex, q - vec2(t * 0.04, t * 0.07), 0.0).rg - 0.5;
#endif
}

// --- per-style Nextgen uniforms ---------------------------------------------
uniform float style_nextgen_roller = 1.0;
uniform float style_nextgen_glitter = 1.0;
uniform float style_nextgen_scatter = 1.0;
uniform float style_nextgen_polarizer = 0.0;
uniform float style_nextgen_swash = 1.0;
uniform float style_nextgen_close_foam = 1.0;

uniform float style_b_nextgen_roller = 1.0;
uniform float style_b_nextgen_glitter = 1.0;
uniform float style_b_nextgen_scatter = 1.0;
uniform float style_b_nextgen_polarizer = 0.0;
uniform float style_b_nextgen_swash = 1.0;
uniform float style_b_nextgen_close_foam = 1.0;

// --- varyings --------------------------------------------------------------
// Packed into a single vec4 to stay under Metal/Vulkan's 31-varying limit:
//   x = packet + breaker elevation for crest translucency
//   y = local wave lift for foam relief
//   z = vortex weight (0..1)
//   w = vortex spiral phase
varying vec4 v_nextgen;

// --- deterministic packet hash ---------------------------------------------
vec4 nextgen_packet_rand(float id) {
	float s = sin(id * 12.9898 + 78.233) * 43758.5453;
	float r1 = fract(s);
	float r2 = fract(sin(id * 39.3468 + 11.135) * 24634.6345);
	float r3 = fract(sin(id * 73.1560 + 52.235) * 19571.1371);
	float r4 = fract(sin(id * 21.7340 + 91.417) * 31337.9123);
	return vec4(r1, r2, r3, r4);
}

// 6 staggered finite-duration rolling wave packets scaled for 0.25-0.5 m meshes.
// Returns vec3(+dH/du, +dH/dv, height) in metric river coordinates.
vec3 nextgen_train(vec2 st, float swell, float t) {
	const float LIFE = 3.28;
	const float PERIOD = LIFE / 6.0;
	float base_id = floor(t / PERIOD);
	vec3 r = vec3(0.0);
	for (int i = 0; i < 6; i++) {
		float id = base_id - float(i);
		float age = t - id * PERIOD;
		float env = sin(3.14159265 * age / LIFE);
		env *= env;
		vec4 h = nextgen_packet_rand(id);
		float sgn = mod(abs(id), 2.0) < 0.5 ? -1.0 : 1.0;
		float kx = sgn * (0.38 + 1.05 * h.x);
		float kz = 1.38 + 1.92 * h.y;
		float freq = 1.03 + 1.12 * kz + 1.88 * h.z;
		float phase = h.w * 6.28318531 - age * freq;
		float amp = (0.015 + 0.012 * h.x) * sqrt(2.15 / kz) * env;
		vec2 wxy = vec2(kx, kz);
		float q = dot(st, wxy);
		float arc = 0.136 * q + 0.63 * phase;
		float shift = sin(arc);
		float ca = 0.136 * cos(arc);
		float angle = q + phase + 2.15 * swell + 0.71 * shift;
		float sn = sin(angle);
		float wh = sn + 0.109 * (2.0 * sn * sn - 1.0);
		float k = cos(angle) * (1.0 + 0.436 * sn) * (1.0 + 0.71 * ca);
		float a = 0.91 + 0.37 * shift;
		r += amp * vec3(wxy * (k * a + wh * 0.37 * ca), wh * a);
	}
	return r;
}

float nextgen_breaker_head(float crest, float live) {
	return 0.12 * live * smoothstep(0.045, 0.16, crest) * crest * inversesqrt(1.0 + 5.76 * crest * crest);
}

vec2 nextgen_roller_shift(vec2 slope, float live, vec2 flow, float crest) {
	vec2 orbit = 0.045 * live * slope * inversesqrt(1.0 + 3.72 * dot(slope, slope));
	vec2 along = flow * inversesqrt(1.0 + dot(flow, flow));
	float head = live * max(0.0, crest + 0.04);
	float lunge = clamp(1.0 + 0.25 * dot(along, slope), 0.0, 1.45);
	return orbit + 0.08 * lunge * head * inversesqrt(1.0 + 4.84 * head * head) * along;
}

// 2-band spectral swell height and horizontal orbital shift (PERIOD_0 = 24.0 m).
float nextgen_spectral_swell(vec2 world_xz, float wind_strength, float t, vec2 wdir, out vec2 orbit_xz, out vec2 long_slope) {
#if CURRENT_RENDERER != RENDERER_COMPATIBILITY
	float h = textureLod(flowing_water_wind_height, world_xz / 24.0, 0.0).r;
	vec2 tilt = textureLod(flowing_water_wind_map, world_xz / 24.0, 0.0).rg - 0.5;
	orbit_xz = -0.10 * wind_strength * tilt;
	long_slope = tilt * 0.46 * wind_strength;
	return h * 0.78 * wind_strength;
#else
	// Analytical 6-mode directional gravity-wave swell (zero vertex texture units in WebGL2)
	vec2 wd = wdir / max(length(wdir), 1e-3);
	vec2 wp = vec2(-wd.y, wd.x);
	float h = 0.0;
	vec2 grad = vec2(0.0);
	const float k_arr[6] = float[6](0.28, 0.44, 0.68, 0.35, 0.56, 0.88);
	const float a_arr[6] = float[6](0.022, 0.015, 0.009, 0.017, 0.011, 0.006);
	const float ang_arr[6] = float[6](0.12, -0.28, 0.42, -0.16, 0.31, -0.48);
	const float ph_arr[6] = float[6](0.4, 1.9, 3.7, 5.1, 2.6, 4.4);
	for (int i = 0; i < 6; i++) {
		float c = cos(ang_arr[i]);
		float s = sin(ang_arr[i]);
		vec2 dir = wd * c + wp * s;
		float k = k_arr[i];
		float om = sqrt(9.81 * k);
		float ph = dot(world_xz, dir * k) - om * t + ph_arr[i];
		float a = a_arr[i] * wind_strength;
		h += a * sin(ph);
		grad += a * cos(ph) * dir * k;
	}
	orbit_xz = -0.12 * grad;
	long_slope = grad * 0.75;
	return h;
#endif
}

// Shoaling shoreward waves over shallow margins (depth < 0.85 m).
vec3 nextgen_shore_waves(vec2 world_xz, float depth, float t, vec2 wdir, float strength) {
	float edge = 1.0 - smoothstep(0.18, 0.85, depth);
	float wet = smoothstep(0.015, 0.08, depth);
	if (edge * wet * strength <= 0.001) {
		return vec3(0.0);
	}
	vec2 wd = wdir / max(length(wdir), 1e-3);
	float phase_d = depth * (5.2 + 2.4 / (1.0 + 2.5 * depth));
	float first = 3.57 * t + dot(world_xz, wd * 0.65) + phase_d;
	float second = 4.73 * t - dot(world_xz, vec2(-wd.y, wd.x) * 0.82) + 1.35 * phase_d;
	float env = edge * wet * strength;
	float h = (0.016 * sin(first) + 0.008 * sin(second)) * env;
	vec2 grad = (0.016 * 0.65 * wd * cos(first) + 0.008 * 0.82 * vec2(-wd.y, wd.x) * cos(second)) * env;
	return vec3(grad, h);
}

// Free-surface Euler pressure-balance whirlpool (MODEL.md / vortex-flow.js).
float nextgen_vortex_height_raw(vec2 p, out float out_w, out float out_spiral) {
	float f = flowing_water_vortex_params.x;
	out_w = 0.0;
	out_spiral = 0.0;
	if (f <= 0.0001) {
		return 0.0;
	}
	vec2 eye = flowing_water_vortex_pos.xy;
	float depth = flowing_water_vortex_pos.z;
	float rad = max(flowing_water_vortex_pos.w, 0.2);
	float t = flowing_water_vortex_params.y;
	float outer = max(flowing_water_vortex_params.z, 2.0);
	vec2 d = p - eye;
	float dist = length(d);
	if (dist >= outer) {
		return 0.0;
	}
	float env = 1.0 - smoothstep(outer * 0.55, outer, dist);
	float d2 = dot(d, d) / (rad * rad);
	float r = sqrt(max(0.00001, d2));
	float a = atan(d.y, d.x + 0.00001 * rad);
	float neck = smoothstep(0.14, 1.5, r);
	float k = a + 2.42 * log(0.65 + r) - 0.75 * t;
	float warp = 0.041 * sin(2.0 * k + 0.71 * sin(0.71 * r + t))
		+ 0.027 * sin(3.0 * k - 0.41 * r + 0.26 * t)
		+ 0.023 * sin(5.0 * k - 0.62 * t);
	float rr = d2 * (1.0 + 2.0 * neck * warp);
	float v = rr / 2.43;
	float pressure = 0.67 / (1.0 + rr / 12.25) + 0.33 / (1.0 + v * v * v);
	float swell = 0.65 * sin(4.0 * k + 0.36 * r + 0.61 * t)
		+ 0.35 * sin(7.0 * k - 1.41 * r - 1.22 * t);
	float ridge = sin(3.0 * a + 3.9 * r + 4.8 * t + 1.3 * sin(k - 0.3 * t) + 1.8 * sin(a + 1.5 * r + 0.7 * t));
	out_w = clamp(f * env * (pressure * 1.35 + 0.25 * neck * exp(-r * 0.22)), 0.0, 1.0);
	out_spiral = k;
	return env * (-depth * pressure + f * neck * (0.105 * swell + 0.024 * ridge) / (1.0 + 0.009 * d2));
}

float nextgen_vortex_disp(vec2 p, out vec2 slope, out float out_w, out float out_spiral) {
	slope = vec2(0.0);
	float f = flowing_water_vortex_params.x;
	if (f <= 0.0001) {
		out_w = 0.0;
		out_spiral = 0.0;
		return 0.0;
	}
	float e = 0.14;
	float h = nextgen_vortex_height_raw(p, out_w, out_spiral);
	if (out_w <= 0.0005) {
		return 0.0;
	}
	float dummy_w, dummy_s;
	float hx = nextgen_vortex_height_raw(p + vec2(e, 0.0), dummy_w, dummy_s);
	float hz = nextgen_vortex_height_raw(p + vec2(0.0, e), dummy_w, dummy_s);
	slope = clamp(vec2((hx - h) / e, (hz - h) / e), vec2(-2.2), vec2(2.2));
	return h;
}

// --- fragment optical helpers ----------------------------------------------

// Exact unpolarized s/p dielectric Fresnel for air->water (n=1.333), with
// optional polarizing lens analyser.
float nextgen_film_fresnel(vec3 V, vec3 N, float path, float polarizer, vec3 cam_up) {
	float v = clamp(dot(V, N), 0.0, 1.0);
	float t = sqrt(max(0.0, 0.43722 + 0.56278 * v * v));
	float rs = (v - 1.333 * t) / max(v + 1.333 * t, 1e-4);
	float rp = (t - 1.333 * v) / max(t + 1.333 * v, 1e-4);
	float f = 0.5 * (rs * rs + rp * rp);
	if (polarizer > 0.01) {
		vec3 analyser = cam_up - V * dot(V, cam_up);
		vec3 perp = cross(V, N);
		float denom = max(1e-6, dot(analyser, analyser) * dot(perp, perp));
		float a = dot(analyser, perp);
		float s2 = clamp(a * a / denom, 0.0, 1.0);
		float f_pol = mix(rp * rp, rs * rs, s2);
		f = mix(f, f_pol, polarizer * 0.94);
	}
	return f * (0.45 + 0.55 * smoothstep(0.0, 0.13, path));
}

float nextgen_available_refraction(vec2 uv, vec2 offset) {
	vec2 space = max(vec2(0.0001), 0.5 + (0.5 - uv) * sign(offset));
	vec2 frac = abs(offset) / space;
	float m = max(frac.x, frac.y) / 0.674;
	return inversesqrt(1.0 + m * m);
}

#ifdef USE_DEPTH_BUFFER
// Shallow-safe 3D Snell-refracted bed ray with 2-sample depth chord.
// Keeps shallow pebbles razor-sharp while bending deep beds physically.
vec4 nextgen_bed_ray(
	vec2 screen_uv,
	vec3 view_pos,
	vec3 view_ray,
	float frag_depth_lin,
	float baked_depth,
	float refr_strength,
	mat4 proj,
	mat4 inv_proj,
	sampler2D dtex
) {
	float d0_raw = texture(dtex, screen_uv).x;
	vec4 s0 = inv_proj * vec4(screen_uv * 2.0 - 1.0, DEPTH_TO_NDC(d0_raw), 1.0);
	float base_z = -s0.z / max(s0.w, 1e-4);
	float base_path = max(0.0, base_z - frag_depth_lin);

	float shallow_guard = smoothstep(0.02, 0.18, baked_depth);
	float travel = clamp(min(base_path, baked_depth * 2.0 + 0.15) * 0.18 * refr_strength * shallow_guard, 0.0, 0.9);
	if (travel <= 0.001) {
		return vec4(screen_uv, base_path, base_path);
	}
	vec3 end_vp = view_pos + view_ray * travel;
	vec4 clip_start = proj * vec4(view_pos, 1.0);
	vec4 clip_end = proj * vec4(end_vp, 1.0);
	if (clip_end.w <= 0.05) {
		return vec4(screen_uv, base_path, base_path);
	}
	vec2 uv_end = clip_end.xy / clip_end.w * 0.5 + 0.5;
	vec2 to_bed = clamp(uv_end - screen_uv, vec2(-0.024), vec2(0.024));
	float edge_mask = nextgen_available_refraction(screen_uv, to_bed);
	vec2 cand_uv = screen_uv + to_bed * edge_mask;

	float d1_raw = texture(dtex, cand_uv).x;
	vec4 s1 = inv_proj * vec4(cand_uv * 2.0 - 1.0, DEPTH_TO_NDC(d1_raw), 1.0);
	float cand_z = -s1.z / max(s1.w, 1e-4);
	float cand_path = cand_z - frag_depth_lin;

	if (cand_path < 0.02) {
		return vec4(screen_uv, base_path, base_path);
	}
	float w = max(clip_start.w, 0.05);
	float dw = clip_end.w - w;
	float top = edge_mask * base_path * (w + cand_path);
	float gap = w * (base_path - cand_path) + edge_mask * dw * (w + base_path) * (w + cand_path) / max(0.05, w + dw);
	float t = clamp(top / max(1e-4, gap), 0.15 * edge_mask, 1.0 * edge_mask);
	vec2 uv_bed = screen_uv + to_bed * t;

	float df_raw = texture(dtex, uv_bed).x;
	vec4 sf = inv_proj * vec4(uv_bed * 2.0 - 1.0, DEPTH_TO_NDC(df_raw), 1.0);
	float final_path = (-sf.z / max(sf.w, 1e-4)) - frag_depth_lin;
	if (final_path < 0.02) {
		uv_bed = screen_uv;
		final_path = base_path;
	}
	return vec4(uv_bed, max(0.0, final_path), base_path);
}
#endif

// Receiver-space Jacobian caustics with subtle chromatic dispersion, driven by
// flow_waves_tex in rivers and the mipmapped spectral wind map in lakes.
vec2 nextgen_focus_proj(vec2 n, vec2 r) {
	return n + r * dot(n, r);
}

vec3 nextgen_bed_focus(
	vec2 bed_xz,
	float column,
	vec2 flow,
	float speed,
	bool lake,
	float wind_strength,
	vec3 sun_dir,
	float caus_size,
	float t,
	float dist,
	float bed_ny,
	float step_px
) {
	float l_y = max(sun_dir.y, 0.18);
	float inv_cos = 0.7502 * inversesqrt(0.43720 + 0.56280 * l_y * l_y);
	vec2 r = sun_dir.xz * inv_cos;

	float flat_w = smoothstep(0.35, 0.85, bed_ny) * (1.0 - smoothstep(4.0, 12.0, step_px));
	float depth_w = smoothstep(0.02, 0.20, column) * exp(-column * 0.42);
	float dist_w = 1.0 - smoothstep(26.0, 74.0, dist);
	float visible = flat_w * depth_w * dist_w * smoothstep(0.06, 0.26, sun_dir.y);
	if (visible < 0.004) {
		return vec3(1.0);
	}

	float period = max(caus_size, 0.3) * 3.0;
	float inv_p = 1.0 / period;
	vec2 still = bed_xz + r * column;
	float travel = min(column, 1.8) * (1.0 - l_y * inv_cos) * 0.62;
	vec2 adv = still - flow * (t * 0.30);

	float span = 0.055 + 0.020 * min(column, 2.2);
	vec2 gx, gz, n0;

	if (lake) {
		float w_scale = max(wind_strength, 0.42);
		vec2 q = still * inv_p;
		vec2 ep = vec2(span * inv_p, 0.0);
		vec2 s0 = nextgen_wind_caustic_slope(q, t);
		vec2 sl = nextgen_wind_caustic_slope(q - ep, t);
		vec2 sr = nextgen_wind_caustic_slope(q + ep, t);
		vec2 sd = nextgen_wind_caustic_slope(q - ep.yx, t);
		vec2 su = nextgen_wind_caustic_slope(q + ep.yx, t);
		vec2 q2 = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8)) * (still * (inv_p * 1.52)) + vec2(t * 0.045, -t * 0.032);
		vec2 s2l = nextgen_wind_caustic_slope(q2 - ep * 1.52, t);
		vec2 s2r = nextgen_wind_caustic_slope(q2 + ep * 1.52, t);
		vec2 s2d = nextgen_wind_caustic_slope(q2 - ep.yx * 1.52, t);
		vec2 s2u = nextgen_wind_caustic_slope(q2 + ep.yx * 1.52, t);
		n0 = s0 * w_scale * 0.85;
		gx = ((sr - sl) + 0.62 * (s2r - s2l)) * w_scale;
		gz = ((su - sd) + 0.62 * (s2u - s2d)) * w_scale;
	} else {
		float scale = 1.0 / max(caus_size * 1.55, 0.45);
		vec2 q1 = adv * scale;
		vec2 q2 = mat2(vec2(0.84, 0.54), vec2(-0.54, 0.84)) * (still * scale * 1.41) - vec2(t * 0.11, t * 0.17);
		vec2 es = vec2(span * scale, 0.0);
#ifdef FLOW_TEXTURES
		vec2 s0 = textureLod(flow_waves_tex, q1, 0.0).rg - 0.5;
		vec2 sl = textureLod(flow_waves_tex, q1 - es, 0.0).rg - 0.5;
		vec2 sr = textureLod(flow_waves_tex, q1 + es, 0.0).rg - 0.5;
		vec2 sd = textureLod(flow_waves_tex, q1 - es.yx, 0.0).rg - 0.5;
		vec2 su = textureLod(flow_waves_tex, q1 + es.yx, 0.0).rg - 0.5;
		vec2 t_sl = textureLod(flow_waves_tex, q2 - es * 1.41, 0.0).ba - 0.5;
		vec2 t_sr = textureLod(flow_waves_tex, q2 + es * 1.41, 0.0).ba - 0.5;
		vec2 t_sd = textureLod(flow_waves_tex, q2 - es.yx * 1.41, 0.0).ba - 0.5;
		vec2 t_su = textureLod(flow_waves_tex, q2 + es.yx * 1.41, 0.0).ba - 0.5;
#else
		vec2 s0 = textureLod(noise_tex, q1, 0.0).rg - 0.5;
		vec2 sl = textureLod(noise_tex, q1 - es, 0.0).rg - 0.5;
		vec2 sr = textureLod(noise_tex, q1 + es, 0.0).rg - 0.5;
		vec2 sd = textureLod(noise_tex, q1 - es.yx, 0.0).rg - 0.5;
		vec2 su = textureLod(noise_tex, q1 + es.yx, 0.0).rg - 0.5;
		vec2 t_sl = textureLod(noise_tex, q2 - es * 1.41, 0.0).rg - 0.5;
		vec2 t_sr = textureLod(noise_tex, q2 + es * 1.41, 0.0).rg - 0.5;
		vec2 t_sd = textureLod(noise_tex, q2 - es.yx * 1.41, 0.0).rg - 0.5;
		vec2 t_su = textureLod(noise_tex, q2 + es.yx * 1.41, 0.0).rg - 0.5;
#endif
		float sp_k = 0.80 + 0.35 * clamp(speed / 2.0, 0.0, 1.0);
		n0 = s0 * sp_k;
		gx = ((sr - sl) + 0.72 * (t_sr - t_sl)) * sp_k;
		gz = ((su - sd) + 0.72 * (t_su - t_sd)) * sp_k;
	}

	float power = (0.52 * travel + 0.12) / span;
	vec2 a = power * nextgen_focus_proj(gx, r);
	vec2 b = power * nextgen_focus_proj(gz, r);
	vec2 N = 0.44 * n0;
	a -= r * N.x;
	b -= r * N.y;

	float tr = a.x + b.y;
	float J = 1.0 - tr + a.x * b.y - a.y * b.x;
	float strain = dot(a, a) + dot(b, b);
	float stretch = 2.0 - 2.0 * tr + strain;
	float sigma = 0.115 + 0.055 * min(column, 2.5);
	float var = sigma * sigma;
	float opening = (1.0 + var) * inversesqrt(max(1e-4, J * J + var * (stretch + var + 0.35 * strain)));
	float flux = 1.0 + clamp(dot(N, sun_dir.xz) / max(0.28, l_y), -0.35, 0.45);
	float local = clamp(mix(1.0, flux * opening, visible), 0.58, 2.95);
	return clamp(1.0 + (local - 1.0) * vec3(1.03, 1.0, 0.96), vec3(0.55), vec3(3.0));
}

// High-contrast two-segment Beer-Lambert optics: keeps clear streams crystal
// clear, deep pools dark and saturated, and separates lit ALBEDO from refracted
// bed EMISSION.
void nextgen_two_segment_optics(
	vec3 absorption,
	vec3 scatter_col,
	vec3 sed_col,
	float clarity,
	float t_sed,
	float path,
	float drop,
	float aer,
	vec3 scene_refr,
	vec3 N,
	vec3 V,
	vec3 sun_dir,
	float sky_scatter_scale,
	float fresnel,
	float dist,
	out vec3 out_albedo,
	out vec3 out_emission
) {
	float absorb_scale = mix(3.8, 1.0, clarity);
	float l_y = max(sun_dir.y, 0.2);
	float sun_path = drop * mix(1.193, 1.0 / max(sqrt(1.0 - (1.0 - l_y * l_y) / 1.777), 0.5), 0.65);
	sun_path = min(sun_path, path * 1.9);

	vec3 beam_loss = vec3(0.002);
	vec3 diff_loss = vec3(0.002);
	vec3 tau = absorption * absorb_scale * (path + sun_path * 0.28) + beam_loss * path + diff_loss * drop;
	float bubbles = clamp(aer * 0.85, 0.0, 1.0);
	vec3 transmit = exp(-tau) * t_sed * (1.0 - 0.55 * bubbles * clamp(path * 1.5, 0.0, 1.0));

	// Multiple-reflection bed return in clear shallows (fades before far LOD switch)
	float shallow_w = smoothstep(0.06, 0.30, drop) * (1.0 - smoothstep(2.0, 5.0, drop))
		* t_sed * (1.0 - smoothstep(65.0, 115.0, dist));
	vec3 tau_d = drop * (absorption * absorb_scale + diff_loss);
	vec3 poly = 1.0 + tau_d * (5.8254 + tau_d * (2.6168 + 29.6214 * tau_d));
	vec3 bed_boost = poly / max(vec3(0.2), poly - 0.47459 * shallow_w * min(scene_refr, vec3(0.81)));
	vec3 refr_lit = scene_refr * bed_boost;

	// Depth-progressive darkening: shallow 0.4-1.5 m bars stay bright and clear,
	// while 10-30 m deep channels darken smoothly into rich abyssal water.
	float deep_abyss = mix(1.0, 0.16, smoothstep(2.0, 22.0, max(drop, path * 0.5)) * t_sed);
	float sed_deep = mix(1.0, 0.45, smoothstep(4.0, 25.0, drop));
	// Subtle upward skylight return strictly in deeper water so troughs stay dark
	float aperture = 0.22 + 0.78 * smoothstep(0.08, 0.58, dot(V, N));
	float deep_w = smoothstep(0.85, 3.0, path);
	vec3 sky_return = scatter_col * deep_abyss * 0.10 * aperture * sky_scatter_scale;
	vec3 path_col = exp(-absorption * absorb_scale * 0.4);
	vec3 source = mix(scatter_col * deep_abyss, sed_col * sed_deep, 1.0 - t_sed);
	source = mix(source, path_col * 0.42, bubbles * 0.45);

	// Energy conservation: subsurface scattered light exiting through the surface
	// is attenuated by (1 - fresnel) just like the refracted bed.
	out_albedo = (source * (1.0 - transmit) + sky_return * t_sed * deep_w) * (1.0 - fresnel);
	out_emission = refr_lit * vec3(1.00, 1.01, 0.99) * transmit * (1.0 - fresnel);
}

// Restrained, streak-modulated submerged aerated bubbles (zero milky wash).
// Active only in dense churning pockets & plunge zones, tinted to the water.
vec4 nextgen_aerated_subsurface(
	float aer,
	float plunge,
	float path,
	vec3 N,
	vec3 sun_dir,
	float pockets,
	float streak_r,
	float scale,
	vec3 path_col,
	vec3 water_hue,
	vec3 sed_col,
	float t_sed
) {
	float depth = clamp(path, 0.0, 0.38);
	float body = clamp(max(aer, plunge * 0.95) + 0.14 * pockets, 0.0, 1.0);
	float thick = max(0.0, body * (0.60 + 0.40 * streak_r) - 0.52);
	float tau = 7.5 * thick * thick * depth * scale;
	float alpha = clamp(tau / (1.0 + tau), 0.0, 0.36);
	if (alpha <= 0.004) {
		return vec4(0.0);
	}
	float face = clamp(0.55 + 0.60 * max(0.0, dot(N, sun_dir)), 0.35, 1.18);
	vec3 base_tint = mix(path_col * 0.22, sed_col * 0.55, 1.0 - t_sed);
	vec3 bright_tint = mix(path_col * 0.36, water_hue * 0.32, 0.42);
	bright_tint = mix(bright_tint, sed_col * 0.92 + vec3(0.04), (1.0 - t_sed) * 0.72);
	vec3 bounce = mix(base_tint, bright_tint, smoothstep(0.50, 0.94, body)) * face;
	return vec4(bounce, alpha);
}

// Forward scattering through thin backlit breaking wave crests (fed into
// BACKLIGHT so Godot automatically applies shadow maps in void light()).
vec3 nextgen_crest_light_through(
	vec3 N,
	vec3 V,
	vec3 sun_dir,
	float roll,
	float mask,
	float fresnel,
	float scale,
	vec3 water_hue,
	float t_sed
) {
	float thin = smoothstep(0.015, 0.065, roll) * smoothstep(0.22, 0.72, mask)
		* (0.35 + 0.65 * smoothstep(0.05, 0.48, dot(N, sun_dir)));
	float through = smoothstep(0.02, 0.92, dot(-V, sun_dir));
	return vec3(0.32) * water_hue * (t_sed * t_sed) * thin * through * (1.0 - fresnel) * scale;
}

// Shadow-mapped anisotropic GGX solar disk + mipmapped wind micro-facet glitter
// flashes + subtle warm low-sun horizon arc, called from void light().
// Returns radiance factor to multiply by ATTENUATION * LIGHT_COLOR.
vec3 nextgen_direct_sun_light(
	vec3 V,
	vec3 N,
	vec3 L,
	vec2 world_xz,
	float rough,
	float dist,
	bool lake,
	float wind_strength,
	float glitter_scale,
	float polarizer,
	vec3 cam_up,
	vec3 n_var_v,
	vec2 px_x,
	vec2 px_z,
	vec2 wdir,
	float t
) {
	if (L.y <= 0.01) {
		return vec3(0.0);
	}
	float nv = clamp(dot(N, V), 0.0, 1.0);
	float nl = clamp(dot(N, L), 0.0, 1.0);
	if (nl <= 0.001 || nv <= 0.001) {
		return vec3(0.0);
	}
	vec3 R = 2.0 * nv * N - V;
	float ldotr = clamp(dot(R, L), 0.0, 1.0);
	vec3 to_ray = R - L * ldotr;
	float sun_r = 0.00465;
	vec3 closest = normalize(L + to_ray * min(1.0, sun_r * inversesqrt(max(1e-6, dot(to_ray, to_ray)))));
	vec3 H = normalize(V + closest);
	float nh = clamp(dot(N, H), 0.0, 1.0);
	float hv = clamp(dot(H, V), 0.0, 1.0);
	float f_hv = 0.0204 + 0.9796 * pow(1.0 - hv, 5.0);

	float variance = (lake ? 0.04 : 0.075) * (n_var_v.x + n_var_v.y);
	float a = 0.0055 + 0.017 * rough + 0.010 * smoothstep(15.0, 90.0, dist);
	float aa = a * a + min(0.004, variance);

	float ratio = 1.0 + (lake ? 0.30 : 0.14) * min(1.0, wind_strength) * (1.0 - rough);
	vec3 t_raw = vec3(0.257, 0.0, 0.966) - N * dot(vec3(0.257, 0.0, 0.966), N);
	if (dot(t_raw, t_raw) < 1e-6) {
		t_raw = vec3(1.0, 0.0, 0.0) - N * N.x;
	}
	vec3 tangent = normalize(t_raw);
	float along = dot(tangent, H);
	float residual = max(0.0, 1.0 - nh * nh);
	float along2 = min(residual, along * along);
	float dn = along2 / ratio + (residual - along2) * ratio + nh * nh * aa;
	float D = aa / max(1e-5, 3.14159265 * dn * dn);
	float mask = smoothstep(0.001, 0.09, nl) * smoothstep(0.0, 0.047, nv);
	float spec_disk = min(2.2, D * f_hv * (lake ? 0.16 : 0.17) / max(0.26, nv)) * mask;

	// Mipmapped capillary micro-facet wind glitter flashes (early-out outside sun reflection cone)
	float flashes = 0.0;
	float activity = (lake ? 1.0 : 0.60) * min(1.25, max(0.35, wind_strength)) * (1.0 - smoothstep(0.18, 0.62, rough));
	if (nh > 0.76 && activity > 0.01 && V.y > 0.04 && V.y < 0.80 && glitter_scale > 0.001) {
		const mat2 coord = mat2(vec2(0.894, -0.826), vec2(0.677, 0.732));
		float tile_s = lake ? 1.65 : 1.35;
		vec4 fac = nextgen_wind_sample_grad(coord * world_xz / tile_s,
			coord * px_x / tile_s, coord * px_z / tile_s, wdir, t) - 0.5;
		vec2 slope = fac.ba * (2.8 * min(max(wind_strength, 0.5), 1.3));
		vec3 facet = normalize(N + vec3(slope.x, 0.0, slope.y));
		float align = clamp(dot(facet, H), 0.0, 1.0);
		float area = abs(px_x.x * px_z.y - px_x.y * px_z.x);
		float fvar = 0.00055;
		float aa2 = fvar * 1.65 + min(0.008, area * 0.75);
		float spot = aa2 / (aa2 + max(0.0, 1.0 - align * align));
		float exposed = smoothstep(0.02, 0.16, dot(facet, L)) * smoothstep(0.04, 0.18, dot(facet, V));
		float energy = fvar * 1.10 * min(7.5, 58.0 * f_hv);
		float dist_w = 1.0 - smoothstep(120.0, 800.0, dist);
		float glint = smoothstep(0.28, 1.0, spot * spot * spot);
		flashes = min(2.8, activity * exposed * (energy / aa2 * glint) * dist_w * 0.55);
	}

	// Low-sun warm horizon arc reflection
	float spread = 1.0 - smoothstep(0.24, 0.55, L.y);
	float haze = 0.0;
	if (spread > 0.005) {
		vec2 r_xz = R.xz * inversesqrt(max(1e-8, dot(R.xz, R.xz)));
		vec2 l_xz = L.xz * inversesqrt(max(1e-8, dot(L.xz, L.xz)));
		float phi = clamp(dot(r_xz, l_xz), 0.0, 1.0);
		float elev = R.y - 0.61 * L.y;
		float arc = exp2(log2(max(1e-5, phi)) * 22.0 - 1.4427 * elev * elev * 38.0);
		haze = arc * (0.12 + 0.45 * f_hv) * spread * smoothstep(-0.05, 0.18, R.y) * 0.16;
	}

	float total = spec_disk * 0.32 + flashes * glitter_scale + haze * glitter_scale * 0.28;
	if (polarizer > 0.01) {
		vec3 up = cam_up;
		float up_view = dot(V, up);
		float up_cross = dot(up, cross(V, H));
		float hh = hv * sqrt(0.776889 + hv * hv);
		float zz = 1.0 - hv * hv;
		float proj = clamp(up_cross * up_cross / max(1e-6, 1.0 - up_view * up_view), 0.0, zz);
		float pol_mul = 1.0 + (2.0 * polarizer * 0.94) * hh * (2.0 * proj - zz) / max(1e-4, hh * hh + zz * zz);
		total *= max(0.06, pol_mul);
	}
	return vec3(total);
}

// Advected close-range 3D foam bubble relief (uses ONLY advected streaks,
// zero static world-space reads so foam stays crisp and locked to flow).
vec3 nextgen_close_foam_stack(
	vec3 foam_col,
	float cover,
	float foam_thick,
	vec4 streaks,
	vec3 N,
	vec3 side,
	vec3 tan_dir,
	vec3 sun_dir,
	float dist,
	float scale
) {
	float close_w = (1.0 - smoothstep(6.0, 16.0, dist)) * smoothstep(0.08, 0.35, cover) * clamp(scale, 0.0, 1.5);
	if (close_w <= 0.01) {
		return foam_col;
	}
	vec2 b_sl = (streaks.ba - 0.5) * mix(0.65, 1.35, foam_thick);
	vec3 bub_n = normalize(N - side * b_sl.x - tan_dir * b_sl.y);
	float relief = clamp(dot(bub_n, sun_dir) * 0.65 + 0.50, 0.45, 1.22);
	float walls = smoothstep(0.38, 0.88, streaks.g);
	// Wet, translucent dark fringe where foam is thin; crisp bright caps on thick mats
	float wet_to_dry = mix(0.78, 1.08, smoothstep(0.18, 0.82, foam_thick)) * mix(0.84, 1.12, walls);
	vec3 shaded = foam_col * relief * wet_to_dry;
	return mix(foam_col, shaded, close_w);
}

#if CURRENT_RENDERER != RENDERER_COMPATIBILITY
// Banks and woods off a map of heights (WaterManager.set_skyline): the mirrored ray is walked
// outward in growing steps, each reading the mip its own length calls for, so a far wood is a
// soft hedge and never flickers. Returns what it meets (rgb) and how surely (a).
#ifdef FLOW_TEXTURES_FAR
#define SKYLINE_STEPS 10
#define SKYLINE_GROW 1.6
#else
#define SKYLINE_STEPS 17
#define SKYLINE_GROW 1.29
#endif
vec4 water_skyline(vec3 from, vec3 dir, float jitter) {
	float run = length(dir.xz);
	if (run < 0.25) {
		return vec4(0.0);      // straight up: only sky there
	}
	vec2 along = dir.xz / run;
	float climb = max(dir.y, 0.015) / run;
	float len = 1.5;
	// texels per metre: the mips below are chosen in metres
	float fine = float(textureSize(flowing_water_skyline_tops, 0).x) * flowing_water_skyline_rect.z;
	float s = 0.4 - len * jitter;
	float open = 1.0;
	float met = 0.0;
	float wood = 0.0;
	for (int i = 0; i < SKYLINE_STEPS; i++) {
		s += len;
		vec2 uv = (from.xz + along * s - flowing_water_skyline_rect.xy) * flowing_water_skyline_rect.zw;
		if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) {
			break;
		}
		vec2 t = textureLod(flowing_water_skyline_tops, uv, max(log2(len * 0.2 * fine), 0.0)).rg;
		float a = smoothstep(0.0, 0.3 + len * 0.05, t.r - from.y - climb * s) * mix(1.0, 0.85, t.g);
		met += open * a * s;
		wood += open * a * t.g;
		open *= 1.0 - a;
		if (open < 0.04 || climb * s > 110.0) {
			break;
		}
		len *= SKYLINE_GROW;
	}
	float hit = 1.0 - open;
	if (hit < 0.01) {
		return vec4(0.0);
	}
	met /= hit;
	wood /= hit;
	vec2 at = (from.xz + along * met - flowing_water_skyline_rect.xy) * flowing_water_skyline_rect.zw;
	vec3 ground = textureLod(flowing_water_skyline_ground, at,
		max(log2((2.0 + met * 0.1) * float(textureSize(flowing_water_skyline_ground, 0).x) * flowing_water_skyline_rect.z), 0.0)).rgb;
	vec3 col = mix(ground, flowing_water_skyline_tree, wood);
	// we see the side that faces the water
	vec3 n = normalize(vec3(-along.x, 0.7, -along.y));
	vec3 light = flowing_water_skyline_light * 0.9
		+ flowing_water_sun_color * max(dot(n, flowing_water_sun_dir), 0.0) * 0.9;
	return vec4(col * light, hit);
}
#endif

// Soft 5-tap planar mirror lookup for rough water; cheap 2-tap anti-shimmer at distance
vec3 nextgen_sample_mirror(vec2 uv, float rough, float dist) {
#if CURRENT_RENDERER != RENDERER_COMPATIBILITY
	vec2 c_uv = clamp(uv, vec2(0.002), vec2(0.998));
	vec3 col = texture(flowing_water_mirror_tex, c_uv).rgb;
	if (rough > 0.14) {
		float b = clamp((rough - 0.14) * 0.018, 0.0, 0.008);
		col = col * 0.40
			+ texture(flowing_water_mirror_tex, clamp(c_uv + vec2(b, 0.0), vec2(0.002), vec2(0.998))).rgb * 0.15
			+ texture(flowing_water_mirror_tex, clamp(c_uv - vec2(b, 0.0), vec2(0.002), vec2(0.998))).rgb * 0.15
			+ texture(flowing_water_mirror_tex, clamp(c_uv + vec2(0.0, b * 1.4), vec2(0.002), vec2(0.998))).rgb * 0.15
			+ texture(flowing_water_mirror_tex, clamp(c_uv - vec2(0.0, b * 1.4), vec2(0.002), vec2(0.998))).rgb * 0.15;
	} else if (dist > 45.0) {
		float b = smoothstep(45.0, 150.0, dist) * 0.0014;
		col = col * 0.5 + texture(flowing_water_mirror_tex, clamp(c_uv + vec2(b, b * 1.3), vec2(0.002), vec2(0.998))).rgb * 0.5;
	}
	return col;
#else
	return vec3(0.0);
#endif
}

#endif
