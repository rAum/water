// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// Sierra-inspired upgraded water module (included only when #define SIERRA is set).
// Adapts the core physical & optical models described in MODEL.md / sierra-water:
//   - 2-band directional spectral wind height & slope field (wind_spectrum.glsl)
//   - 6 staggered finite-duration rolling wave packets & orbital crest lift
//   - 3D Snell-refracted bed ray with 2-sample depth chord intersection
//   - Receiver-space Jacobian caustics driven by the live wave slopes
//   - Two-segment Beer-Lambert optics with Snell emergence & sky return
//   - Submerged aerated bubble layer below the Fresnel interface
//   - Exact s/p dielectric Fresnel with optional polarizing lens analyser
//   - Anisotropic GGX solar disk, micro-facet wind glitter & low-sun arc
//   - Backlit emerald crest translucency & 2-layer close-range parallax foam
//   - Free-surface Euler pressure-balance whirlpool (WaterVortex)

#ifdef SIERRA

// --- globals published by WaterManager -------------------------------------
// Placed in unit-safe order; Compatibility does not use SIERRA full shaders.
global uniform sampler2D flowing_water_wind_map;
global uniform sampler2D flowing_water_wind_height;
global uniform vec3 flowing_water_sun_dir;
global uniform vec3 flowing_water_sun_color;
global uniform vec4 flowing_water_vortex_pos;    // xy = eye xz, z = depth, w = radius
global uniform vec4 flowing_water_vortex_params; // x = strength, y = clock, z = outer_radius, w = spin/draw

// --- per-style Sierra uniforms ---------------------------------------------
uniform float style_sierra_roller = 1.0;
uniform float style_sierra_glitter = 1.0;
uniform float style_sierra_scatter = 1.0;
uniform float style_sierra_polarizer = 0.0;
uniform float style_sierra_swash = 1.0;
uniform float style_sierra_close_foam = 1.0;

uniform float style_b_sierra_roller = 1.0;
uniform float style_b_sierra_glitter = 1.0;
uniform float style_b_sierra_scatter = 1.0;
uniform float style_b_sierra_polarizer = 0.0;
uniform float style_b_sierra_swash = 1.0;
uniform float style_b_sierra_close_foam = 1.0;

// --- varyings --------------------------------------------------------------
// Packed into a single vec4 to stay under Metal/Vulkan's 31-varying limit:
//   x = packet + breaker elevation for crest translucency
//   y = local wave lift for parallax foam thickness
//   z = vortex weight (0..1)
//   w = vortex spiral phase
varying vec4 v_sierra;

// --- deterministic packet hash ---------------------------------------------
vec4 sierra_packet_rand(float id) {
	float s = sin(id * 12.9898 + 78.233) * 43758.5453;
	float r1 = fract(s);
	float r2 = fract(sin(id * 39.3468 + 11.135) * 24634.6345);
	float r3 = fract(sin(id * 73.1560 + 52.235) * 19571.1371);
	float r4 = fract(sin(id * 21.7340 + 91.417) * 31337.9123);
	return vec4(r1, r2, r3, r4);
}

// 6 staggered finite-duration rolling wave packets (sierra-water/src/rollers.js).
// Returns vec3(slope_x, slope_z, height) in metric river coordinates.
vec3 sierra_train(vec2 st, float swell, float t) {
	const float LIFE = 3.28;
	const float PERIOD = LIFE / 6.0;
	float base_id = floor(t / PERIOD);
	vec3 r = vec3(0.0);
	for (int i = 0; i < 6; i++) {
		float id = base_id - float(i);
		float age = t - id * PERIOD;
		float env = sin(3.14159265 * age / LIFE);
		env *= env;
		vec4 h = sierra_packet_rand(id);
		float sgn = mod(abs(id), 2.0) < 0.5 ? -1.0 : 1.0;
		float kx = sgn * (0.38 + 1.05 * h.x);
		float kz = 1.38 + 1.92 * h.y;
		float freq = 1.03 + 1.12 * kz + 1.88 * h.z;
		float phase = h.w * 6.28318531 - age * freq;
		float amp = (0.045 + 0.032 * h.x) * sqrt(2.15 / kz) * env;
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

float sierra_breaker_head(float crest, float live) {
	return 0.38 * live * smoothstep(0.055, 0.20, crest) * crest * inversesqrt(1.0 + 5.76 * crest * crest);
}

vec2 sierra_roller_shift(vec2 slope, float live, vec2 flow, float crest) {
	vec2 orbit = 0.145 * live * slope * inversesqrt(1.0 + 3.72 * dot(slope, slope));
	vec2 along = flow * inversesqrt(1.0 + dot(flow, flow));
	float head = live * max(0.0, crest + 0.06);
	float lunge = clamp(1.0 + 0.28 * dot(along, slope), 0.0, 1.55);
	return orbit + 0.28 * lunge * head * inversesqrt(1.0 + 4.84 * head * head) * along;
}

// 2-band spectral swell height and horizontal orbital shift (for calm ponds / lakes).
float sierra_spectral_swell(vec2 world_xz, float wind_strength, out vec2 orbit_xz, out vec2 long_slope) {
	float h = textureLod(flowing_water_wind_height, world_xz / 26.4, 0.0).r;
	vec2 tilt = textureLod(flowing_water_wind_map, world_xz / 26.4, 0.0).rg - 0.5;
	orbit_xz = -0.135 * wind_strength * tilt;
	long_slope = tilt * 0.52 * wind_strength;
	return h * 0.88 * wind_strength;
}

// Shoaling shoreward waves over shallow margins (depth < 0.85 m).
vec3 sierra_shore_waves(vec2 world_xz, float depth, float t, vec2 wdir, float strength) {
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
	float h = (0.022 * sin(first) + 0.011 * sin(second)) * env;
	vec2 grad = (0.022 * 0.65 * wd * cos(first) + 0.011 * 0.82 * vec2(-wd.y, wd.x) * cos(second)) * env;
	return vec3(grad, h);
}

// Free-surface Euler pressure-balance whirlpool (MODEL.md / vortex-flow.js).
float sierra_vortex_height_raw(vec2 p, out float out_w, out float out_spiral) {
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
	return env * (-depth * pressure + f * neck * (0.117 * swell + 0.029 * ridge) / (1.0 + 0.009 * d2));
}

float sierra_vortex_disp(vec2 p, out vec2 slope, out float out_w, out float out_spiral) {
	slope = vec2(0.0);
	float f = flowing_water_vortex_params.x;
	if (f <= 0.0001) {
		out_w = 0.0;
		out_spiral = 0.0;
		return 0.0;
	}
	float e = 0.14;
	float h = sierra_vortex_height_raw(p, out_w, out_spiral);
	if (out_w <= 0.0005) {
		return 0.0;
	}
	float dummy_w, dummy_s;
	float hx = sierra_vortex_height_raw(p + vec2(e, 0.0), dummy_w, dummy_s);
	float hz = sierra_vortex_height_raw(p + vec2(0.0, e), dummy_w, dummy_s);
	slope = clamp(vec2((hx - h) / e, (hz - h) / e), vec2(-2.2), vec2(2.2));
	return h;
}

// --- fragment optical helpers ----------------------------------------------

// Exact unpolarized s/p dielectric Fresnel for air->water (n=1.333), with
// optional polarizing lens analyser (sierra-water/src/optics.js filmFresnel).
float sierra_film_fresnel(vec3 V, vec3 N, float path, float polarizer, vec3 cam_up) {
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
		f = mix(f, f_pol, polarizer * 0.92);
	}
	return f * (0.45 + 0.55 * smoothstep(0.0, 0.13, path));
}

// Keep refracted UV softly bounded to avoid screen-edge doubling.
float sierra_available_refraction(vec2 uv, vec2 offset) {
	vec2 space = max(vec2(0.0001), 0.5 + (0.5 - uv) * sign(offset));
	vec2 frac = abs(offset) / space;
	float m = max(frac.x, frac.y) / 0.674;
	return inversesqrt(1.0 + m * m);
}

#ifdef USE_DEPTH_BUFFER
// True 3D Snell-refracted bed ray projected into screen space and intersected
// with a 2-sample chord through the depth buffer (sierra-water/src/water.js bedRay).
vec4 sierra_bed_ray(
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

	float travel = clamp(min(base_path, baked_depth * 2.2 + 0.2) * 0.36 * refr_strength, 0.0, 1.6);
	vec3 end_vp = view_pos + view_ray * travel;
	vec4 clip_start = proj * vec4(view_pos, 1.0);
	vec4 clip_end = proj * vec4(end_vp, 1.0);
	if (clip_end.w <= 0.05) {
		return vec4(screen_uv, base_path, base_path);
	}
	vec2 uv_end = clip_end.xy / clip_end.w * 0.5 + 0.5;
	vec2 to_bed = clamp(uv_end - screen_uv, vec2(-0.045), vec2(0.045));
	float edge_mask = sierra_available_refraction(screen_uv, to_bed);
	vec2 cand_uv = screen_uv + to_bed * edge_mask;

	float d1_raw = texture(dtex, cand_uv).x;
	vec4 s1 = inv_proj * vec4(cand_uv * 2.0 - 1.0, DEPTH_TO_NDC(d1_raw), 1.0);
	float cand_z = -s1.z / max(s1.w, 1e-4);
	float cand_path = cand_z - frag_depth_lin;

	// Reject above-water objects (rocks/legs standing in the foreground)
	if (cand_path < 0.02) {
		return vec4(screen_uv, base_path, base_path);
	}
	float w = max(clip_start.w, 0.05);
	float dw = clip_end.w - w;
	float top = edge_mask * base_path * (w + cand_path);
	float gap = w * (base_path - cand_path) + edge_mask * dw * (w + base_path) * (w + cand_path) / max(0.05, w + dw);
	float t = clamp(top / max(1e-4, gap), 0.15 * edge_mask, 1.0 * edge_mask);
	vec2 uv_bed = screen_uv + to_bed * t;

	// Verify hit is genuinely underwater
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

// Receiver-space Jacobian caustics directly from the live animated wave slope
// field (sierra-water/src/caustics.js bedFocus). Produces razor-sharp focused
// filaments in shallows that soften and disperse smoothly with depth & slope.
vec2 sierra_focus_proj(vec2 n, vec2 r) {
	return n + r * dot(n, r);
}

float sierra_bed_focus(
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
	float depth_w = smoothstep(0.025, 0.24, column) * exp(-column * 0.38);
	float dist_w = 1.0 - smoothstep(26.0, 72.0, dist);
	float visible = flat_w * depth_w * dist_w * smoothstep(0.06, 0.28, sun_dir.y);
	if (visible < 0.004) {
		return 1.0;
	}

	float period = max(caus_size, 0.3) * 3.2;
	float inv_p = 1.0 / period;
	vec2 still = bed_xz + r * column;
	float travel = min(column, 1.8) * (1.0 - l_y * inv_cos) * 0.55;
	vec2 adv = still - flow * (t * 0.25);

	float span = 0.065 + 0.022 * min(column, 2.2);
	vec2 e = vec2(span, 0.0);
	vec2 gx, gz, n0;

	if (lake) {
		float w_scale = max(wind_strength, 0.35);
		vec2 q = still * inv_p;
		vec2 ep = vec2(span * inv_p, 0.0);
		vec2 s0 = textureLod(flowing_water_wind_map, q, 0.0).ba - 0.5;
		vec2 sl = textureLod(flowing_water_wind_map, q - ep, 0.0).ba - 0.5;
		vec2 sr = textureLod(flowing_water_wind_map, q + ep, 0.0).ba - 0.5;
		vec2 sd = textureLod(flowing_water_wind_map, q - ep.yx, 0.0).ba - 0.5;
		vec2 su = textureLod(flowing_water_wind_map, q + ep.yx, 0.0).ba - 0.5;
		// Blend in a secondary rotated sample so 16-mode spectrum looks rich everywhere
		vec2 q2 = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8)) * (still * (inv_p * 1.47)) + vec2(t * 0.04, -t * 0.03);
		vec2 s2l = textureLod(flowing_water_wind_map, q2 - ep * 1.47, 0.0).ba - 0.5;
		vec2 s2r = textureLod(flowing_water_wind_map, q2 + ep * 1.47, 0.0).ba - 0.5;
		vec2 s2d = textureLod(flowing_water_wind_map, q2 - ep.yx * 1.47, 0.0).ba - 0.5;
		vec2 s2u = textureLod(flowing_water_wind_map, q2 + ep.yx * 1.47, 0.0).ba - 0.5;
		n0 = s0 * w_scale * 0.8;
		gx = ((sr - sl) + 0.55 * (s2r - s2l)) * w_scale;
		gz = ((su - sd) + 0.55 * (s2u - s2d)) * w_scale;
	} else {
		float scale = 1.0 / max(caus_size * 1.15, 0.35);
		vec2 q1 = adv * scale;
		vec2 q2 = mat2(vec2(0.84, 0.54), vec2(-0.54, 0.84)) * (still * scale * 1.38) - vec2(t * 0.09, t * 0.14);
		vec2 es = vec2(span * scale, 0.0);
		vec2 s0 = textureLod(noise_tex, q1, 0.0).rg - 0.5;
		vec2 sl = textureLod(noise_tex, q1 - es, 0.0).rg - 0.5;
		vec2 sr = textureLod(noise_tex, q1 + es, 0.0).rg - 0.5;
		vec2 sd = textureLod(noise_tex, q1 - es.yx, 0.0).rg - 0.5;
		vec2 su = textureLod(noise_tex, q1 + es.yx, 0.0).rg - 0.5;
		vec2 t_sl = textureLod(noise_tex, q2 - es * 1.38, 0.0).rg - 0.5;
		vec2 t_sr = textureLod(noise_tex, q2 + es * 1.38, 0.0).rg - 0.5;
		vec2 t_sd = textureLod(noise_tex, q2 - es.yx * 1.38, 0.0).rg - 0.5;
		vec2 t_su = textureLod(noise_tex, q2 + es.yx * 1.38, 0.0).rg - 0.5;
		float sp_k = 0.72 + 0.35 * clamp(speed / 2.0, 0.0, 1.0);
		n0 = s0 * sp_k;
		gx = ((sr - sl) + 0.7 * (t_sr - t_sl)) * sp_k;
		gz = ((su - sd) + 0.7 * (t_su - t_sd)) * sp_k;
	}

	float power = (0.42 * travel + 0.09) / span;
	vec2 a = power * sierra_focus_proj(gx, r);
	vec2 b = power * sierra_focus_proj(gz, r);
	vec2 N = 0.42 * n0;
	a -= r * N.x;
	b -= r * N.y;

	float tr = a.x + b.y;
	float J = 1.0 - tr + a.x * b.y - a.y * b.x;
	float strain = dot(a, a) + dot(b, b);
	float stretch = 2.0 - 2.0 * tr + strain;
	float sigma = 0.20 + 0.08 * min(column, 2.5);
	float var = sigma * sigma;
	float opening = (1.0 + var) * inversesqrt(max(1e-4, J * J + var * (stretch + var + 0.35 * strain)));
	float flux = 1.0 + clamp(dot(N, sun_dir.xz) / max(0.28, l_y), -0.35, 0.45);
	float local = clamp(mix(1.0, flux * opening, visible), 0.48, 2.85);
	return local;
}

// Two-segment optical depth: separates lit/shadowed volume scattering (out_albedo)
// from refracted bed radiance (out_emission) so clear ponds stay crystal clear
// and trees/cliffs shade glacial & turbid water naturally.
void sierra_two_segment_optics(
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
	out vec3 out_albedo,
	out vec3 out_emission
) {
	float absorb_scale = mix(3.6, 1.0, clarity);
	float l_y = max(sun_dir.y, 0.2);
	float sun_path = drop * mix(1.193, 1.0 / max(sqrt(1.0 - (1.0 - l_y * l_y) / 1.777), 0.5), 0.65);
	sun_path = min(sun_path, path * 1.9);

	// Small clear-water beam loss so shallow beds and rock shadows remain crisp
	vec3 beam_loss = vec3(0.015);
	vec3 diff_loss = vec3(0.012);
	vec3 tau = absorption * absorb_scale * (path + sun_path * 0.25) + beam_loss * path + diff_loss * drop;
	float bubbles = clamp(aer * 0.85, 0.0, 1.0);
	vec3 transmit = exp(-tau) * t_sed * (1.0 - 0.72 * bubbles * clamp(path * 1.8, 0.0, 1.0));

	// Multiple-reflection bed return in clear shallows (water-air TIR bounce)
	float shallow_w = smoothstep(0.06, 0.3, drop) * (1.0 - smoothstep(2.0, 5.0, drop)) * t_sed;
	vec3 tau_d = drop * (absorption * absorb_scale + diff_loss);
	vec3 poly = 1.0 + tau_d * (5.8254 + tau_d * (2.6168 + 29.6214 * tau_d));
	vec3 bed_boost = poly / max(vec3(0.2), poly - 0.47459 * shallow_w * min(scene_refr, vec3(0.81)));
	vec3 refr_lit = scene_refr * bed_boost;

	// Diffuse skylight scattered upward inside deeper water only (lit via ALBEDO).
	// Uses the style's own scatter_col so peat/muddy water stays true to its hue.
	float aperture = 0.22 + 0.78 * smoothstep(0.08, 0.58, dot(V, N));
	float deep_w = smoothstep(0.55, 2.4, path);
	vec3 sky_return = scatter_col * 0.55 * aperture * sky_scatter_scale;
	vec3 path_col = exp(-absorption * absorb_scale * 0.4);
	vec3 source = mix(scatter_col, sed_col, 1.0 - t_sed);
	source = mix(source, path_col * 0.58, bubbles * 0.65);

	out_albedo = source * (1.0 - transmit) + sky_return * t_sed * deep_w;
	out_emission = refr_lit * vec3(1.00, 1.01, 0.99) * transmit * (1.0 - fresnel);
}

// Submerged aerated bubble cloud rendered as lit albedo UNDER Fresnel reflection
// (sierra-water/src/water.js aerated()). Tinted by the water's own path_col,
// water_hue, and suspended sediment so peat/muddy/storm water stays natural.
vec4 sierra_aerated_subsurface(
	float aer,
	float plunge,
	float path,
	vec3 N,
	vec3 sun_dir,
	float pockets,
	float scale,
	vec3 path_col,
	vec3 water_hue,
	vec3 sed_col,
	float t_sed
) {
	float depth = clamp(path, 0.0, 0.38);
	float body = clamp(max(aer, plunge * 0.95) + 0.18 * pockets, 0.0, 1.0);
	float thick = max(0.0, body - 0.30);
	float tau = 42.0 * thick * thick * depth * scale;
	float alpha = clamp(tau / (1.0 + tau), 0.0, 0.82);
	if (alpha <= 0.005) {
		return vec4(0.0);
	}
	float face = clamp(0.58 + 0.65 * max(0.0, dot(N, sun_dir)), 0.35, 1.25);
	vec3 base_tint = mix(path_col * 0.42, sed_col * 0.68, 1.0 - t_sed);
	vec3 bright_tint = mix(vec3(0.42), water_hue * 0.48, 0.45);
	bright_tint = mix(bright_tint, sed_col * 1.05 + vec3(0.10), (1.0 - t_sed) * 0.75);
	vec3 bounce = mix(base_tint, bright_tint, smoothstep(0.42, 0.92, body)) * face;
	return vec4(bounce, alpha);
}

// Forward scattering through thin backlit breaking wave crests, tinted by the
// water's own hue and suppressed in opaque turbid/muddy floods.
vec3 sierra_crest_light_through(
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
	float thin = smoothstep(0.025, 0.14, roll) * smoothstep(0.15, 0.68, mask)
		* (0.35 + 0.65 * smoothstep(0.05, 0.48, dot(N, sun_dir)));
	float through = smoothstep(0.02, 0.92, dot(-V, sun_dir));
	return vec3(0.24) * water_hue * (t_sed * t_sed) * thin * through * (1.0 - fresnel) * scale;
}

// Anisotropic GGX solar disk + wind-aligned micro-facet glitter flashes +
// warm low-sun horizon arc (sierra-water/src/optics.js directSun).
vec3 sierra_direct_sun(
	vec3 V,
	vec3 N,
	vec2 long_slope,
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
	vec2 px_z
) {
	vec3 L = normalize(flowing_water_sun_dir);
	if (L.y <= 0.01) {
		return vec3(0.0);
	}
	float nv = clamp(dot(N, V), 0.0, 1.0);
	float nl = clamp(dot(N, L), 0.0, 1.0);
	vec3 R = 2.0 * nv * N - V;
	float ldotr = clamp(dot(R, L), 0.0, 1.0);
	vec3 to_ray = R - L * ldotr;
	float sun_r = 0.00465;
	vec3 closest = normalize(L + to_ray * min(1.0, sun_r * inversesqrt(max(1e-6, dot(to_ray, to_ray)))));
	vec3 H = normalize(V + closest);
	float nh = clamp(dot(N, H), 0.0, 1.0);
	float hv = clamp(dot(H, V), 0.0, 1.0);
	float f_hv = 0.0204 + 0.9796 * pow(1.0 - hv, 5.0);

	float variance = (lake ? 0.045 : 0.088) * (n_var_v.x + n_var_v.y);
	float a = 0.011 + 0.018 * rough + 0.026 * smoothstep(8.0, 50.0, dist);
	float aa = a * a + min(0.004, variance);

	float ratio = 1.0 + (lake ? 0.28 : 0.12) * min(1.0, wind_strength) * (1.0 - rough);
	vec3 tangent = normalize(vec3(0.257, 0.0, 0.966) - N * dot(vec3(0.257, 0.0, 0.966), N));
	float along = dot(tangent, H);
	float residual = max(0.0, 1.0 - nh * nh);
	float along2 = min(residual, along * along);
	float dn = along2 / ratio + (residual - along2) * ratio + nh * nh * aa;
	float D = aa / max(1e-5, 3.14159265 * dn * dn);
	float mask = smoothstep(0.001, 0.09, nl) * smoothstep(0.0, 0.047, nv);
	float spec_disk = min(14.0, D * f_hv * (lake ? 0.19 : 0.21) / max(0.22, nv)) * mask;

	// Micro-facet wind glitter flashes across sunlit water
	float flashes = 0.0;
	float activity = (lake ? 1.0 : 0.55) * min(1.2, max(0.4, wind_strength)) * (1.0 - smoothstep(0.18, 0.65, rough));
	if (activity > 0.01 && V.y > 0.05 && V.y < 0.78 && glitter_scale > 0.001) {
		const mat2 coord = mat2(vec2(0.894, -0.826), vec2(0.677, 0.732));
		float tile_s = lake ? 2.15 : 1.75;
		vec4 fac = textureGrad(flowing_water_wind_map, coord * world_xz / tile_s,
			coord * px_x / tile_s, coord * px_z / tile_s) - 0.5;
		vec2 slope = fac.ba * (2.6 * min(max(wind_strength, 0.5), 1.25));
		vec3 facet = normalize(N + vec3(slope.x, 0.0, slope.y));
		float align = clamp(dot(facet, H), 0.0, 1.0);
		float area = abs(px_x.x * px_z.y - px_x.y * px_z.x);
		float fvar = 0.00125;
		float aa2 = fvar * 1.65 + min(0.008, area * 0.65);
		float spot = aa2 / (aa2 + max(0.0, 1.0 - align * align));
		float exposed = smoothstep(0.02, 0.16, dot(facet, L)) * smoothstep(0.04, 0.18, dot(facet, V));
		float energy = fvar * 0.85 * min(12.0, 88.0 * f_hv);
		float dist_w = 1.0 - smoothstep(45.0, 110.0, dist);
		flashes = activity * exposed * (energy / aa2 * spot * spot) * dist_w * 0.85;
	}

	// Low-sun warm horizon arc reflection
	float spread = 1.0 - smoothstep(0.24, 0.55, L.y);
	float haze = 0.0;
	if (spread > 0.005) {
		float phi = clamp(dot(normalize(R.xz + vec2(1e-5)), normalize(L.xz + vec2(1e-5))), 0.0, 1.0);
		float elev = R.y - 0.61 * L.y;
		float arc = exp2(log2(max(1e-5, phi)) * 22.0 - 1.4427 * elev * elev * 38.0);
		haze = arc * (0.14 + 0.55 * f_hv) * spread * smoothstep(-0.05, 0.18, R.y) * 0.75;
	}

	float total = (spec_disk * 0.35 + flashes * glitter_scale + haze * glitter_scale * 0.65);
	if (polarizer > 0.01) {
		vec3 up = cam_up;
		float up_view = dot(V, up);
		float up_cross = dot(up, cross(V, H));
		float hh = hv * sqrt(0.776889 + hv * hv);
		float zz = 1.0 - hv * hv;
		float proj = clamp(up_cross * up_cross / max(1e-6, 1.0 - up_view * up_view), 0.0, zz);
		float pol_mul = 1.0 + (2.0 * polarizer * 0.92) * hh * (2.0 * proj - zz) / max(1e-4, hh * hh + zz * zz);
		total *= max(0.08, pol_mul);
	}
	return flowing_water_sun_color * total;
}

// 2-layer close-range porous foam cap with view-ray parallax over a wetter base.
// Shades foam_col directly (never mixes dark water back on top of crisp whitewater).
vec3 sierra_close_foam_stack(
	vec3 foam_col,
	float cover,
	float pattern,
	vec4 streaks,
	vec3 N,
	vec3 V,
	vec2 world_xz,
	float lift,
	float dist,
	float scale
) {
	float close_w = (1.0 - smoothstep(5.5, 14.0, dist)) * smoothstep(0.10, 0.40, cover) * clamp(scale, 0.0, 1.5);
	if (close_w <= 0.01) {
		return foam_col;
	}
	float pile = min(0.055, 0.012 + max(lift, 0.0) * 0.55 + cover * 0.022);
	float mu = clamp(dot(N, V), 0.32, 1.0);
	vec2 offset_uv = (V.xz / mu - N.xz) * pile * 1.4;
	vec2 uv_p = world_xz * 0.85 + offset_uv;
	float pores = textureLod(flow_streaks_tex, uv_p * 1.9, 0.0).r;
	float dry_cap = smoothstep(0.32, 0.72, pores + 0.22 * (streaks.g - 0.5));
	vec3 wet_col = foam_col * 0.82;
	vec3 dry_col = foam_col * 1.12;
	vec3 stacked = mix(wet_col, dry_col, dry_cap);
	return mix(foam_col, stacked, close_w);
}

#endif
