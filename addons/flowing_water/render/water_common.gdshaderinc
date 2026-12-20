// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// Shared helpers and uniforms for all flowing-water shaders.
// The baked textures store real units (see water_data.gd):
//   flow_tex: r = speed across (m/s), g = speed along, b = foam, a = depth (m)
//   aux_tex:  r = surface offset (m), g = aeration, b = wake, a = slope

// --- textures ---------------------------------------------------------------
// The order matters on the Compatibility renderer: textures take units 0, 1,
// 2... as declared. With 16 units the engine uses 7 and 8 for reflection
// probes, 9 and 10 for the depth and screen textures, and 13 and 14 for
// shadows and sky; a surface where two of them meet is not drawn.
// Keep every texture in use within the first seven. flowing_water_ripple
// and, in the flow-texture shaders, travel_tex are moved past the engine's
// units to 11 and 12 there (see there).
// --- baked data -------------------------------------------------------------
uniform sampler2D flow_tex : filter_linear, repeat_disable;
uniform sampler2D aux_tex : filter_linear, repeat_disable;
// Tileable pattern: rg = slopes, b = height, a = ridged foam pattern.
// anisotropic: the surface is almost always seen at a grazing angle
uniform sampler2D noise_tex : filter_linear_mipmap_anisotropic, repeat_enable;

// Waterfall fluid texture: r = slope across, g = curtains, b = density,
// a = fibres. Long along the fall, narrow across it.
uniform sampler2D fall_tex : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;

// Bodies standing in a fall (WaterFallHits): a ring buffer across the
// ribbon (u) by time of flight that rides down with the water.
// r = flux / 2 (0.5 = the undisturbed fall: a gap below a body, more beside
// it), g = aeration, b = sideways velocity.
uniform sampler2D fall_hit_tex : filter_linear, repeat_enable, hint_default_black;

#ifndef FLOW_TEXTURES
// Close-range foam (realistic styles, FOAM_BUBBLES): a tileable raft of
// bubbles. r = survival threshold (mean 0.5), g = shade, ba = dome slopes.
uniform sampler2D foam_tex : filter_linear_mipmap_anisotropic, repeat_enable;
#else
// Painted maps that ride the current (WaterStyle.Variant.FLOW_TEXTURES).
// waves: rg = slopes of the chop, ba = slopes of the swell
// streaks: r = survival threshold (flat histogram), g = shade, ba = relief
uniform sampler2D flow_waves_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D flow_streaks_tex : filter_linear_mipmap_anisotropic, repeat_enable;
// (travel_tex is declared after flowing_water_ripple, for its texture unit)
uniform float travel_step = 1.0;
uniform float travel_speed = 0.0;    // m/s at which the maps keep their painted size; 0 = no river (pond)
// metres per tile and speed relative to the current, per map
uniform float flowtex_chop_tile = 2.2;
uniform float flowtex_swell_tile = 4.7;
uniform float flowtex_foam_tile = 3.0;
uniform float flowtex_chop_speed = 1.0;
uniform float flowtex_swell_speed = 0.6;
uniform float flowtex_whitewater = 1.0;
varying vec2 v_ride;        // ride coordinate (m), bulk speed (m/s)
#endif

// Debug view: 0 final, 1 flow speed, 2 foam mask, 3 depth.
uniform int debug_view = 0;

// --- style (set from WaterStyle.apply_to_material) ---------------------------
uniform vec3 style_absorption = vec3(0.25, 0.06, 0.04);
uniform vec3 style_scatter_color = vec3(0.02, 0.10, 0.09);
uniform vec3 style_sediment_color = vec3(0.36, 0.29, 0.17);
uniform float style_turbidity = 0.0;
uniform float style_turbidity_variation = 0.35;
uniform float style_slicks = 0.0;
uniform float style_caustics = 1.0;
uniform float style_caustics_size = 1.4;
uniform float style_clarity = 0.85;
uniform float style_detail_rest = 0.35;
uniform float style_detail_speed = 1.0;
uniform float style_wave_height = 0.08;
uniform float style_refraction = 1.0;
uniform vec3 style_foam_color = vec3(0.93, 0.93, 0.91);
uniform float style_foam_amount = 1.0;
uniform float style_foam_water_tint = 0.6;
uniform float style_foam_softness = 0.12;
uniform float style_foam_tile = 2.0;
uniform float style_roughness = 0.08;
uniform float style_specular = 0.36;
uniform float style_color_bands = 0.0;
uniform float style_shoreline_width = 0.0;
uniform float style_sharp_highlights = 0.0;
uniform float style_use_depth_gradient = 0.0;
// still water (ponds, lakes): wind wavelets, shore lapping, inflow foam
uniform float style_wind_wave_height = 0.015;
uniform float style_wind_wave_detail = 1.0;
uniform float style_shore_foam = 0.5;
uniform float style_inflow_foam = 0.6;
#ifndef FLOW_TEXTURES
uniform sampler2D style_depth_gradient : filter_linear, repeat_disable, hint_default_black;
#endif

// Second style + blend, used only in junction blend zones. The blend factor
// runs 0 -> 1 over [blend_start_m, blend_start_m + blend_len_m] of the
// downstream metric; blend_len_m == 0 disables it.
uniform float blend_start_m = 0.0;
uniform float blend_len_m = 0.0;
uniform vec3 style_b_absorption = vec3(0.25, 0.06, 0.04);
uniform vec3 style_b_scatter_color = vec3(0.02, 0.10, 0.09);
uniform vec3 style_b_sediment_color = vec3(0.36, 0.29, 0.17);
uniform float style_b_turbidity = 0.0;
uniform float style_b_turbidity_variation = 0.35;
uniform float style_b_slicks = 0.0;
uniform float style_b_caustics = 1.0;
uniform float style_b_caustics_size = 1.4;
uniform float style_b_clarity = 0.85;
uniform float style_b_detail_rest = 0.35;
uniform float style_b_detail_speed = 1.0;
uniform float style_b_wave_height = 0.08;
uniform float style_b_refraction = 1.0;
uniform vec3 style_b_foam_color = vec3(0.93, 0.93, 0.91);
uniform float style_b_foam_amount = 1.0;
uniform float style_b_foam_water_tint = 0.6;
uniform float style_b_foam_softness = 0.12;
uniform float style_b_foam_tile = 2.0;
uniform float style_b_roughness = 0.08;
uniform float style_b_specular = 0.36;
uniform float style_b_color_bands = 0.0;
uniform float style_b_shoreline_width = 0.0;
uniform float style_b_sharp_highlights = 0.0;
uniform float style_b_wind_wave_height = 0.015;
uniform float style_b_wind_wave_detail = 1.0;
uniform float style_b_shore_foam = 0.5;
uniform float style_b_inflow_foam = 0.6;

// --- body parameters ----------------------------------------------------------
// Wind ripples for still water (ponds); strength set by the pond / WindField.
uniform float wind_ripple_strength = 0.0;
uniform vec2 wind_dir = vec2(0.6, 0.8);
// Vertex waves fade out beyond this distance (quality preset).
uniform float vertex_wave_max_dist = 40.0;
// Lift applied in junction blend zones to avoid z-fighting (metres).
uniform float blend_lift = 0.0;
// Fade the whole surface out toward the end of the downstream metric
// (junction extension ribbons): 0 = never.
uniform float fade_out_start_m = 0.0;
uniform float fade_out_len_m = 0.0;
// Fade the surface in over the first metres of the downstream metric
// (rivers leaving a pond): 0 = off.
uniform float fade_in_len_m = 0.0;

// --- world ripple simulation (player interaction), published by WaterManager --
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
// Never read: unit 7 (where the ripple texture sits on the other renderers,
// over the engine's reflection probes) and 8 to 10, so that travel_tex gets
// 11 and the ripples the next free unit (11, or 12 with flow textures).
// Arrays, because a 2D texture would be bound over the engine's depth and
// screen.
uniform sampler2D compat_unit_7;
uniform sampler2DArray compat_unit_8;
uniform sampler2DArray compat_unit_9;
uniform sampler2DArray compat_unit_10;
#else
global uniform sampler2D flowing_water_ripple;
#endif
#ifdef FLOW_TEXTURES
// One texel per travel_step metres of the river: r = ride coordinate (m),
// g = bulk speed of the current (m/s). See WaterRiver._travel_table().
uniform sampler2D travel_tex : filter_nearest, repeat_disable;
#endif
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
global uniform sampler2D flowing_water_ripple;
#endif
// xy = world origin of the ripple grid (min x, min z), z = world size,
// w = texels per side (0 = off)
global uniform vec4 flowing_water_ripple_rect;
// the latest splashes (RippleSim): xy = centre (world x, z), z = radius of
// the ring (0 = none), w = 16 x a number that tells them apart + age (s)
global uniform vec4 flowing_water_splash_0;
global uniform vec4 flowing_water_splash_1;
global uniform vec4 flowing_water_splash_2;
global uniform vec4 flowing_water_splash_3;
// extra turbidity added to every style at runtime (rain, floods)
global uniform float flowing_water_turbidity;
global uniform vec3 flowing_water_storm_color;

// (bodies standing in a fall: fall_hit_tex, declared with the textures above)
uniform float fall_hit_on = 0.0;
uniform float fall_hit_head = 0.0;
uniform float fall_hit_rows = 64.0;
uniform float fall_hit_dt = 0.025;
uniform vec2 fall_hit_s = vec2(-1.0);

// fall texture units per second of the water's flight
#define FALL_TEX_RATE 0.6

// Volume of the falls (WaterRiver.fall_volume, same bits) and the width of
// the ropes the water gathers into (m)
uniform int fall_volume = 0;
uniform float fall_rope_size = 1.0;
#define FALL_BREAKUP 1
#define FALL_BULKING 2
#define FALL_ROPES 4
#define FALL_IMPACT 16

// --- varyings -----------------------------------------------------------------
varying vec2 v_metric;      // metres: x across (river) / world x (pond), y downstream / world z
varying vec2 v_wave_slope;  // standing-wave slope contribution
varying vec3 v_world;       // world position of the displaced vertex
varying vec3 v_tan;         // world downstream tangent (includes slope)
varying vec3 v_side;        // world across direction (horizontal)
varying vec3 v_norm0;       // base surface normal
varying float v_fade;       // junction extension fade (1 = solid water)
varying float v_fall_t;     // 0 at a waterfall's lip .. 1 at its foot (0 off falls)
varying vec3 v_flight;
varying float v_plunge;
varying float v_wander;    // falls: sideways wander of a column (metres)    // 1 where a fall lands in the pool, fading downstream (CUSTOM0.w)     // falls: seconds since the lip, speed (m/s), metres fallen (CUSTOM0)
varying vec4 v_volume;      // falls with a volume: CUSTOM1 (flow m^2/s, fallen / break-up length, solid, air)
varying vec2 v_rope;        // falls with ropes: height 0..1, slope across
varying float v_shell;      // 1 = upper surface, 0 = lower surface of a falling sheet

const float WPI = 3.14159265;

// A negative blend_len_m reverses the blend (pond -> river junctions:
// style B at the start of the metric, fading out downstream).
float water_blend_w(float along_m) {
	return abs(blend_len_m) > 0.001 ? clamp((along_m - blend_start_m) / blend_len_m, 0.0, 1.0) : 0.0;
}

// Standing-wave height: sampled in metres, drifting at a slow constant speed,
// never with the flow, so humps stay over their rocks.
float wave_h(vec2 m, float t) {
	return textureLod(noise_tex, vec2(m.x * 0.22, m.y * 0.16 - t * 0.02), 0.0).b - 0.5;
}

// Three flow phases, weighted so they always sum to the same total:
// no pulsing, no popping. Never read one phase on its own.
vec4 flow_phases(vec2 uvm, vec2 flow, float scale, float period, float jit, float t) {
	vec4 acc = vec4(0.0);
	for (int k = 0; k < 3; k++) {
		float fk = float(k);
		float ph = fract(t / period + fk / 3.0 + jit);
		vec2 off = flow * (ph - 0.5) * period;
		float w = sin(WPI * ph);
		w *= w;
		acc += w * texture(noise_tex, (uvm - off) * scale + vec2(0.37, 0.11) * fk);
	}
	return acc / 1.5;
}

#ifdef FLOW_TEXTURES
// Half-Life 2 scrolls two copies of a normal map over each other at different
// speeds: their interference never repeats and reads as running water. That
// takes one speed for the whole surface. A river has a speed of its own at
// every point, and scrolling each point at its own speed shears the map apart
// within seconds.
//
// So the maps are not laid out in metres but in travel time: the ride
// coordinate is the integral of (reference speed / bulk speed) down the
// river. Scrolled at ONE rate in that space, the map moves at the bulk speed
// everywhere in metres, with no reset and no shear, and it is stretched where
// the water accelerates and bunched up where it slackens, as foam really is.
// A layer that runs at a fraction of the current uses the same coordinate
// with a slower clock.
//
// What is left is where the water does not run with the bulk: slack water
// and eddies behind a rock, the fast thread beside it. For that there is not
// one scroll but a ladder of them, the carriers: the same map standing still,
// at half the bulk speed, at the bulk speed, one and a half times... (and
// backwards, for eddies). Each is whole and never resets. Every pixel takes
// the carrier nearest to its own speed, with a short cross-fade to the next.
// The remainder (at most about a quarter of the bulk speed, and whatever runs
// across the river) is small enough for two flow phases to carry unsmeared.
//   `vel` = local velocity in ride metres per second, `corr_m` = size of the
//   map's features. travel_speed 0 = no river (a pond): one carrier, at rest.
const float CARRIER_STEP = 0.5;

vec4 ride_carrier(sampler2D tex, vec2 ride, vec2 vel, float c, float tile, float rate, float period, float corr_m, float jit, float t, vec2 gx, vec2 gy) {
	float run = c * travel_speed;
	// (fract: keeps the precision of the uv as the clock runs on)
	vec2 uv = ride / tile - vec2(0.0, fract(t * rate * run / tile));
#if FLOW_TEXTURES >= 2
	vec2 dev = (vel - vec2(0.0, run)) * rate;
	// Off the bulk speed means close to a rock, where the speed changes within
	// a hand's width and shears a pattern apart: there it lives shorter.
	// (one life per carrier, never per pixel: phases must not shear either)
	if (travel_speed > 0.001) {
		period *= c == 1.0 ? 1.0 : (abs(c - 1.0) < 0.6 ? 0.6 : 0.4);
		jit += c * 0.37;
	}
	// past about a metre of drift a phase only smears: let go there
	float reach = length(dev) * period * 0.5;
	dev /= sqrt(1.0 + reach * reach);
	float ph = fract(t / period + jit);
	float ph2 = fract(ph + 0.5);
	float w = 1.0 - abs(2.0 * ph - 1.0);
	vec4 a = textureGrad(tex, uv - dev * (ph - 0.5) * period / tile, gx, gy) - 0.5;
	vec4 b = textureGrad(tex, uv - dev * (ph2 - 0.5) * period / tile, gx, gy) - 0.5;
	// Averaging two unrelated patterns flattens them, and the flattening
	// pulses with the phase. Divide by what the average loses, which depends
	// on how far apart the two reads are (equal reads lose nothing).
	float apart = length(dev) * period * 0.5 / corr_m;
	float corr = exp(-apart * apart);
	float w2 = 1.0 - w;
	return (a * w + b * w2) / sqrt(w * w + w2 * w2 + 2.0 * w * w2 * corr);
#else
	// (no phases: a pond's foam at least drifts with the wind, all as one)
	uv.y -= travel_speed > 0.001 ? 0.0 : fract(t * 0.06 / tile);
	return textureGrad(tex, uv, gx, gy) - 0.5;
#endif
}

vec4 ride_sample(sampler2D tex, vec2 ride, vec2 vel, float tile, float rate, float period, float corr_m, float jit, float t) {
	// (explicit gradients: the carrier changes between neighbouring pixels)
	vec2 gx = dFdx(ride) / tile;
	vec2 gy = dFdy(ride) / tile;
#ifdef FLOW_TEXTURES_FAR
	return 0.5 + ride_carrier(tex, ride, vel, 1.0, tile, rate, period, corr_m, jit, t, gx, gy);
#else
	float rung = travel_speed > 0.001 ? clamp(vel.y / travel_speed, -1.0, 3.0) / CARRIER_STEP : 0.0;
	float lo = floor(rung);
	float f = smoothstep(0.3, 0.7, rung - lo);
	if (f < 0.004 || f > 0.996) {
		return 0.5 + ride_carrier(tex, ride, vel, (lo + step(0.5, f)) * CARRIER_STEP, tile, rate, period, corr_m, jit, t, gx, gy);
	}
	vec4 a = ride_carrier(tex, ride, vel, lo * CARRIER_STEP, tile, rate, period, corr_m, jit, t, gx, gy);
	vec4 b = ride_carrier(tex, ride, vel, (lo + 1.0) * CARRIER_STEP, tile, rate, period, corr_m, jit, t, gx, gy);
	return 0.5 + (a * (1.0 - f) + b * f) / sqrt(f * f + (1.0 - f) * (1.0 - f));
#endif
}
#endif

#ifdef FOAM_BUBBLES
// The bubble texture rides the current like the other detail layers, but
// its three phases are not cross-faded: each is thresholded on its own and
// as a phase ages its bubbles pop one by one (the threshold rises with its
// age, so the weakest go first) until it is gone before it jumps back.
// A patch never fades like a dissolving decal - on still water that reads
// badly - it thins out bubble by bubble, the way real foam does.
struct FoamBubbles {
	vec4 s[3];
	float life[3];   // 0 at birth/death, 1 in the middle of a phase
};
FoamBubbles foam_bubbles(vec2 uvm, vec2 flow, float scale, float period, float jit, float t) {
	FoamBubbles fb;
	for (int k = 0; k < 3; k++) {
		float fk = float(k);
		float ph = fract(t / period + fk / 3.0 + jit);
		vec2 off = flow * (ph - 0.5) * period;
		float w = sin(WPI * ph);
		fb.life[k] = w * w;
		fb.s[k] = texture(foam_tex, (uvm - off) * scale + vec2(0.53, 0.29) * fk);
	}
	return fb;
}
// The bubbles mostly carve into the lace (BUB_MID above the texture's mean
// of 0.5): they break up the edges and open pores in a patch, but never
// sprinkle stray specks over water the lace leaves clear.
const float BUB_MID = 0.72;
// how far an ageing phase's threshold rises: enough to pop every bubble by
// the end of the phase, yet barely touching the phase in its prime
const float BUB_POP = 1.4;
// how far bubble k stands above the threshold (> 0: foam)
float foam_bubble_lift(FoamBubbles fb, int k, float base, float cover, float amt) {
	return base + (fb.s[k].r - BUB_MID) * amt - (1.0 - cover) - (1.0 - fb.life[k]) * (1.0 - fb.life[k]) * BUB_POP;
}
// coverage of foam whose lace value is `base`: the union of the phases
float foam_bubbles_cover(FoamBubbles fb, float base, float cover, float soft, float amt) {
	float f = 0.0;
	for (int k = 0; k < 3; k++) {
		f = max(f, smoothstep(-soft, soft, foam_bubble_lift(fb, k, base, cover, amt)));
	}
	return f;
}
#endif

// Wind-driven wavelets on still water. Returns vec3(height, d/dx, d/dz) in
// world metres for a world (x, z) position. Short gravity waves travel at
// their own speed (deep-water dispersion), spread around the wind direction,
// with a warped phase so no wave train reads as a regular sine. `count`
// picks how many trains are summed (the swell first, then shorter ones):
// vertices take only the swell, which the pond mesh can resolve.
// Unscaled the trains have a wind-sea steepness (~0.1, swell about 0.1 m
// high); callers scale height and slope separately (WIND_WAVE_REF_H).
const float WIND_WAVE_REF_H = 0.096;
vec3 wind_waves(vec2 p, float t, vec2 wdir, int count) {
	vec2 d0 = normalize(wdir + vec2(1e-4, 0.0));
	// phase warp: slow, large-scale, so trains bend and break up
	vec2 warp = textureLod(noise_tex, p * 0.045 + t * d0 * 0.004, 0.0).rg - 0.5;
	vec3 acc = vec3(0.0);
	for (int i = 0; i < 4; i++) {
		if (i >= count) {
			break;
		}
		float fi = float(i);
		// wavelength (m), angle off the wind, steepness (amplitude * k)
		float lambda = 5.5 * pow(0.47, fi);
		float ang = (fi - 1.4) * 0.42;
		float steep = 0.11 - fi * 0.012;
		vec2 dir = vec2(d0.x * cos(ang) - d0.y * sin(ang), d0.x * sin(ang) + d0.y * cos(ang));
		float k = 2.0 * WPI / lambda;
		float omega = sqrt(9.81 * k);
		float a = steep / k;
		float ph = dot(dir, p) * k - omega * t + warp.x * (6.0 + fi * 3.0) + warp.y * 4.0 * fi;
		acc += vec3(a * sin(ph), a * k * cos(ph) * dir);
	}
	return acc;
}

vec3 speed_ramp(float t) {
	vec3 c = mix(vec3(0.05, 0.10, 0.35), vec3(0.05, 0.55, 0.60), smoothstep(0.0, 0.35, t));
	c = mix(c, vec3(0.95, 0.85, 0.25), smoothstep(0.35, 0.7, t));
	return mix(c, vec3(1.0, 0.98, 0.95), smoothstep(0.7, 1.0, t));
}

// Ripple height + slope from the player-centred simulation; returns
// vec3(height, slope_x, slope_z) in world axes, zero outside the grid.
// flowing_water_ripple_rect: xy = world origin, z = world size, w = texels
// per side (0 = simulation off).
vec3 ripple_sample(vec2 world_xz) {
	if (flowing_water_ripple_rect.w < 0.5) {
		return vec3(0.0);
	}
	vec2 uv = (world_xz - flowing_water_ripple_rect.xy) / flowing_water_ripple_rect.z;
	if (uv.x <= 0.01 || uv.y <= 0.01 || uv.x >= 0.99 || uv.y >= 0.99) {
		return vec3(0.0);
	}
	float e = 1.0 / flowing_water_ripple_rect.w;
	float texel_m = flowing_water_ripple_rect.z * e;
	float h = textureLod(flowing_water_ripple, uv, 0.0).r;
	float hx = textureLod(flowing_water_ripple, uv + vec2(e, 0.0), 0.0).r;
	float hz = textureLod(flowing_water_ripple, uv + vec2(0.0, e), 0.0).r;
	// fade toward the grid border so the hand-off is invisible
	float border = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
	float fade = smoothstep(0.01, 0.1, border);
	return vec3(h, (hx - h) / texel_m, (hz - h) / texel_m) * fade;
}

// Foam (0-1) churned up by bodies moving through the water, from the same
// simulation (its b channel); zero outside the grid.
float ripple_foam(vec2 world_xz) {
	if (flowing_water_ripple_rect.w < 0.5) {
		return 0.0;
	}
	vec2 uv = (world_xz - flowing_water_ripple_rect.xy) / flowing_water_ripple_rect.z;
	if (uv.x <= 0.01 || uv.y <= 0.01 || uv.x >= 0.99 || uv.y >= 0.99) {
		return 0.0;
	}
	float border = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
	return textureLod(flowing_water_ripple, uv, 0.0).b * smoothstep(0.01, 0.1, border);
}

// What a splash makes of its foam. Where the body went in the water boils
// for a moment and then opens up; the foam it throws out gathers in a torn
// ring that runs outwards and falls apart. The lace in it has no direction
// of its own, it is only drawn out as it spreads, a little more at the rim.
// Returns (pattern, density, 1) x the weight of this splash here.
// gx, gy: the screen derivatives of the world position; n: two slow noises.
vec3 splash_lace(vec4 s, vec2 world_xz, vec2 n, vec2 gx, vec2 gy) {
	vec2 p = world_xz - s.xy;
	float r = length(p);
	if (s.z <= 0.0 || r > s.z * 3.2) {
		return vec3(0.0);
	}
	float id = floor(s.w / 16.0);
	float age = s.w - id * 16.0;
	float w = (1.0 - smoothstep(2.2, 3.2, r / s.z)) * (1.0 - smoothstep(5.0, 8.0, age));
	// distance from the middle in radii, the circle pushed well out of round
	float q = r / s.z * (1.0 + n.x * 0.9) + n.y * 0.5;
	float out_k = 1.0 - exp(-age * 2.6);
	// the lace spreads with the water: what is drawn at p started nearer in
	float spread = 1.0 + 0.75 * out_k;
	vec2 dir = p / max(r, 0.05);
	float pull = 0.25 * smoothstep(0.5, 1.6, q);
	vec2 at = (p - dir * r * pull) / spread + n * 0.15 + vec2(id * 0.37, id * 0.61);
	// two reads across each other: clumps and holes rather than streaks
#ifdef FLOW_TEXTURES
	vec4 t1 = textureGrad(flow_streaks_tex, at * 0.5, gx * 0.5 / spread, gy * 0.5 / spread);
	vec4 t2 = textureGrad(flow_streaks_tex, at.yx * 0.83 + 0.3, gx.yx * 0.83 / spread, gy.yx * 0.83 / spread);
	float lace = (t1.r + t2.r) * 0.5;
#else
	vec4 t1 = textureGrad(noise_tex, at * 0.8, gx * 0.8 / spread, gy * 0.8 / spread);
	vec4 t2 = textureGrad(noise_tex, at.yx * 1.9 + 0.3, gx.yx * 1.9 / spread, gy.yx * 1.9 / spread);
	float lace = t1.a * 0.4 + t2.a * 0.25 + t1.b * 0.35;
#endif
	// (averaging flattens the contrast: restore it)
	lace = clamp((lace - 0.5) * 1.35 + 0.5, 0.0, 1.0);
	float boil = (1.0 - smoothstep(0.25, 1.0, q)) * exp(-age * 1.8);
	float ring = (q - mix(0.35, 1.45, out_k)) / mix(0.3, 0.55, out_k);
	float dens = 0.6 + 0.8 * boil + 0.7 * exp(-ring * ring) * exp(-age * 0.45);
	return vec3(lace, dens, 1.0) * w;
}

// The foam of the latest splashes: (pattern, density, weight 0-1).
vec3 splash_foam(vec2 world_xz, vec2 gx, vec2 gy) {
	vec2 n = textureLod(noise_tex, world_xz * 0.16, 4.0).ba - 0.5;
	vec3 sum = splash_lace(flowing_water_splash_0, world_xz, n, gx, gy)
		+ splash_lace(flowing_water_splash_1, world_xz, n, gx, gy)
		+ splash_lace(flowing_water_splash_2, world_xz, n, gx, gy)
		+ splash_lace(flowing_water_splash_3, world_xz, n, gx, gy);
	return vec3(sum.xy / max(sum.z, 1e-3), min(sum.z, 1.0));
}
