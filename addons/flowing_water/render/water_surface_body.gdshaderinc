// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// The one surface shader body for every water body: rivers, streams,
// waterfalls and ponds. Variant .gdshader files #define the feature set and
// include this file, so each quality level compiles only what it uses:
//
//   DETAIL_LAYERS 1|2      detail/foam noise layers (3 texture reads each)
//   USE_SCREEN_TEXTURE     transmitted scene colour (refraction target)
//   REFRACTION_FULL        screen-UV offset + depth check against smearing
//   REFRACTION_SIMPLE      screen-UV offset, no depth check
//   USE_DEPTH_BUFFER       water thickness from the depth buffer
//   STYLIZED               banded colour, hard foam, shoreline lines
//   FOAM_BUBBLES           realistic foam breaks up bubble by bubble (foam_tex)
//   VERTEX_WAVES           standing waves + ripples displace vertices
//   SSR                    screen-space reflections of banks, rocks, trees
//   FLOW_TEXTURES 1..3     painted wave and foam maps riding the current in
//                          place of the noise layers (1: no flow phases,
//                          2: two phases, 3: plus close-range foam)
//   RAIN_LAYERS 1..4       layers of raindrop rings (rain_ripples > 0)
//
// Mesh contract (built by water_river.gd / water_pond.gd):
//   UV      = baked-grid uv for flow_tex / aux_tex
//   UV2     = metres: (across, downstream) for rivers, world (x, z) for ponds
//   NORMAL  = base surface normal, TANGENT = downstream direction
//   COLOR.r = junction fade (1 = solid), COLOR.g = blend-lift mask,
//   COLOR.b = waterfall progress (0 lip .. 1 foot),
//   COLOR.a = 1 on the upper surface, 0 on the lower surface of a fall
//   CUSTOM0 = falls only: (seconds since the lip, speed m/s, metres fallen,
//             plunge: 1 where the fall lands, fading downstream)
//   CUSTOM1 = falls with fall_volume only: (flow per metre of width, metres
//             fallen / break-up length, solid thickness, widening by air)

#include "water_common.gdshaderinc"
#include "water_compat.gdshaderinc"
#include "water_nextgen_inc.gdshaderinc"

// Every animation of the surface runs on the manager's clock, not on the
// engine's TIME: the CPU then knows exactly which wave is under the camera
// (WaterRiver/WaterPond.drawn_height), and the underwater view switches on
// at the surface as drawn, waves and all, not at the baked mean level.
global uniform float flowing_water_time;
#define TIME flowing_water_time

// Rain on the water, 0..1 (WaterManager.rain_ripples). Every variant
// roughens the surface with it; RAIN_LAYERS (1-4, not on the far shaders)
// also draws the rings the drops leave: procedural, no texture and no
// simulation. At 0 the whole block is skipped by one uniform branch.
global uniform float flowing_water_rain;

#ifdef RAIN_LAYERS
vec3 rain_hash3(vec2 p) {
	vec3 q = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
	q += dot(q, q.yzx + 33.33);
	return fract((q.xxy + q.yzz) * q.zyx);
}

// Half of a layer of drops: at most one per cell (m) and period (s), at a
// random place and moment, with its own size. Each layer's grid is turned and
// scaled differently, so no row or rhythm shows. The grid drifts with the
// current during a period, so the rings ride the water; it jumps back only
// when the period starts over and every ring of it has died. `px` is the size of a
// pixel on the water: ripples finer than that are faded, not left to flicker.
// Returns the slope (metric frame).
vec2 rain_drops(vec2 p, vec2 flow, vec2 turn, float cell, float period, float seed, float density, float px) {
	float cyc = TIME / period + seed;
	float a = fract(cyc);
	float n = mod(floor(cyc), 289.0);
	vec2 q = p - flow * ((a - 0.5) * period);
	q = vec2(turn.x * q.x - turn.y * q.y, turn.y * q.x + turn.x * q.y) / cell;
	vec2 id = floor(q);
	vec3 h = rain_hash3(id * 1.37 + vec2(n * 17.13 + seed * 31.0, n * 7.71 - seed * 5.3));
	if (h.z > density) {
		return vec2(0.0);
	}
	vec3 g = rain_hash3(id.yx * 2.13 + vec2(n * 3.17 + seed * 11.0, n * 13.9));
	float size = mix(0.4, 1.0, g.x);
	// how far the ring gets (it has to end inside its cell) and how long that
	// takes: ripples this short travel at about a quarter of a metre a second
	float reach = 0.46 * size;
	vec2 c = vec2(reach + 0.02) + h.xy * (0.96 - 2.0 * reach);
	vec2 d = (q - id - c) * cell;
	reach *= cell;
	float life = reach * 3.4 / period;
	float t = (a - g.y * (1.0 - life)) / life;
	float r = length(d);
	if (t <= 0.0 || t >= 1.0 || r > reach) {
		return vec2(0.0);
	}
	// a short train of ripples behind a sharp front, shortest for small drops
	float wave = 0.013 + 0.075 * reach;
	float front = reach * t * (1.35 - 0.35 * t);
	float x = (r - front) / wave;
	float env = x > 0.0 ? max(1.0 - x * 1.6, 0.0) : exp(x * 0.85);
	// a ring thins out as its energy spreads round a longer circle
	float amp = (1.0 - t) * smoothstep(0.0, 0.06, t) * 1.7 / (0.6 + front * 9.0);
	amp *= mix(0.5, 1.15, g.z) * smoothstep(0.0, wave * 0.7, r) * (1.0 - smoothstep(0.22, 0.6, px / wave));
	d = d / max(r, 1e-4) * sin(x * 6.2832) * env * amp;
	return vec2(turn.x * d.x + turn.y * d.y, turn.x * d.y - turn.y * d.x);
}

// A whole layer: two halves half a period apart. No ring lives longer than
// half a period, so one half fills while the other empties and the number of
// rings on the water stays the same: one alone would come and go in pulses.
vec2 rain_layer(vec2 p, vec2 flow, vec2 turn, float cell, float seed, float density, float px) {
	if (density <= 0.0) {
		return vec2(0.0);
	}
	float period = 0.46 * cell * 3.4 / 0.5;
	return rain_drops(p, flow, turn, cell, period, seed, density, px)
		+ rain_drops(p + vec2(0.37, 0.61), flow, vec2(-turn.y, turn.x), cell, period, seed + 0.5, density, px);
}
#endif

#ifdef USE_SCREEN_TEXTURE
uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap, repeat_disable;
#endif
#ifdef USE_DEPTH_BUFFER
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest, repeat_disable;
#endif

#ifdef SSR
// Screen-space reflection: march the reflected ray through the depth buffer
// and return the scene colour it hits (a = hit strength). Cheap and short:
// it mirrors banks, rocks and trees in calm water; the sky comes from the
// engine's own reflection.
vec4 water_ssr(vec3 view_pos, vec3 view_normal, vec3 geo_normal, mat4 proj, mat4 inv_proj) {
	vec3 dir = reflect(normalize(view_pos), view_normal);
	// seen at a grazing angle, a rippled normal can send the reflected ray
	// under the water, where it would find the bed: light cannot go there
	float up = dot(dir, geo_normal);
	if (up < 0.03) {
		dir = normalize(dir + geo_normal * (0.03 - up));
	}
	if (dir.z > -0.02 && dir.y < 0.0) {
		return vec4(0.0);
	}
	float step_len = 0.35;
	vec3 p = view_pos + dir * 0.15;
	int shortened = 0;
	int refines = 0;
	for (int i = 0; i < 23; i++) {
		vec3 prev = p;
		vec3 q = p + dir * step_len;
		vec4 clip = proj * vec4(q, 1.0);
		vec2 uv = clip.xy / max(clip.w, 1e-5) * 0.5 + 0.5;
		if (clip.w <= 0.0 || uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
			// The steps grow fast: one can leap from below a far bank or
			// rock straight off the screen and skip it. Then the pixel next
			// to one that hit the bank showed the sky, and the mirror image
			// ended in a hard edge that slid across the water as the camera
			// moved. Shorten the step and follow the ray up to the edge.
			if (shortened < 5) {
				shortened++;
				step_len *= 0.5;
				continue;
			}
			break;
		}
		p = q;
		step_len *= 1.32;
		float raw = texture(depth_tex, uv).x;
		vec4 sp = inv_proj * vec4(uv * 2.0 - 1.0, DEPTH_TO_NDC(raw), 1.0);
		float scene_z = -sp.z / sp.w;
		float ray_z = -p.z;
		if (ray_z > scene_z && refines < 3) {
			refines++;
			// the steps are long: close in on the crossing, or a ray that
			// skims the surface lands a step late and smears its image
			// into streaks
			vec3 lo = prev;
			vec3 hi = p;
			for (int r = 0; r < 5; r++) {
				vec3 mid = (lo + hi) * 0.5;
				vec4 mc = proj * vec4(mid, 1.0);
				vec2 muv = mc.xy / mc.w * 0.5 + 0.5;
				vec4 ms = inv_proj * vec4(muv * 2.0 - 1.0, DEPTH_TO_NDC(texture(depth_tex, muv).x), 1.0);
				if (-mid.z > -ms.z / ms.w) {
					hi = mid;
				} else {
					lo = mid;
				}
			}
			vec4 hc = proj * vec4(hi, 1.0);
			uv = hc.xy / hc.w * 0.5 + 0.5;
			// A ray that really meets a surface ends just behind it once
			// refined; one that passes behind a rock or bank stays far
			// behind it (the depth jumps at the silhouette). Those used to
			// count as hits (the tolerance grew with the step, to metres)
			// and painted grey blobs of the rock where the sky belongs.
			vec4 hs = inv_proj * vec4(uv * 2.0 - 1.0, DEPTH_TO_NDC(texture(depth_tex, uv).x), 1.0);
			float behind = -hi.z - (-hs.z / hs.w);
			float tol = length(hi - lo) * 2.0 + 0.15 + 0.01 * -hi.z;
			float solid = 1.0 - smoothstep(tol, tol * 2.0, behind);
			if (solid > 0.0) {
				vec2 e = smoothstep(vec2(0.0), vec2(0.08), uv) * (1.0 - smoothstep(vec2(0.92), vec2(1.0), uv));
				return vec4(SCREEN_TO_LINEAR(textureLod(screen_tex, uv, 0.0).rgb), e.x * e.y * solid);
			}
		}
	}
	return vec4(0.0);
}

// The mirror seen from under water (total internal reflection): the same
// march with short, fine steps and a refinement, because the bed is close
// and its image fills the view. Slightly blurred: the surface is never flat.
vec4 water_mirror_below(vec3 view_pos, vec3 view_normal, mat4 proj, mat4 inv_proj, float jitter) {
	vec3 dir = reflect(normalize(view_pos), view_normal);
	float step_len = 0.12;
	vec3 p = view_pos + dir * (0.04 + step_len * jitter);
	for (int i = 0; i < 20; i++) {
		vec3 prev = p;
		p += dir * step_len;
		vec4 clip = proj * vec4(p, 1.0);
		if (clip.w <= 0.0) {
			break;
		}
		vec2 uv = clip.xy / clip.w * 0.5 + 0.5;
		if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
			break;
		}
		vec4 sp = inv_proj * vec4(uv * 2.0 - 1.0, DEPTH_TO_NDC(texture(depth_tex, uv).x), 1.0);
		float scene_z = -sp.z / sp.w;
		if (-p.z > scene_z) {
			if (-p.z > scene_z + step_len * 2.0 + 0.3) {
				return vec4(0.0);    // passed behind something: no image
			}
			vec3 a = prev;
			vec3 b = p;
			for (int k = 0; k < 4; k++) {
				vec3 m = (a + b) * 0.5;
				vec4 mc = proj * vec4(m, 1.0);
				vec2 muv = mc.xy / mc.w * 0.5 + 0.5;
				vec4 ms = inv_proj * vec4(muv * 2.0 - 1.0, DEPTH_TO_NDC(texture(depth_tex, muv).x), 1.0);
				if (-m.z > -ms.z / ms.w) {
					b = m;
				} else {
					a = m;
				}
			}
			vec4 bc = proj * vec4(b, 1.0);
			vec2 buv = bc.xy / bc.w * 0.5 + 0.5;
			vec2 e = smoothstep(vec2(0.0), vec2(0.06), buv) * (1.0 - smoothstep(vec2(0.94), vec2(1.0), buv));
			return vec4(SCREEN_TO_LINEAR(textureLod(screen_tex, buv, 1.5).rgb), e.x * e.y);
		}
		step_len *= 1.2;
	}
	return vec4(0.0);
}
#endif

void vertex() {
	v_metric = UV2;
	v_fade = COLOR.r;
	v_fall_t = COLOR.b;
	v_shell = COLOR.a;
	v_flight = CUSTOM0.xyz;
	v_plunge = CUSTOM0.w;
	v_volume = fall_volume != 0 ? CUSTOM1 : vec4(0.0);
	v_rope = vec2(0.5, 0.0);
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_tan = normalize((MODEL_MATRIX * vec4(TANGENT, 0.0)).xyz);
	v_norm0 = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	v_side = normalize(cross(v_tan, v_norm0));

#ifdef FLOW_TEXTURES
	v_ride = vec2(UV2.y, 0.0);
	if (travel_speed > 0.001) {
		// (by hand: 32-bit float textures do not filter on every GPU)
		float row = max(UV2.y, 0.0) / travel_step;
		int last = textureSize(travel_tex, 0).x - 1;
		int r0 = clamp(int(row), 0, max(last - 1, 0));
		vec2 t0 = texelFetch(travel_tex, ivec2(r0, 0), 0).rg;
		vec2 t1 = texelFetch(travel_tex, ivec2(min(r0 + 1, last), 0), 0).rg;
		// (not clamped for x: a junction ribbon runs on past the last row)
		v_ride = vec2(mix(t0.x, t1.x, row - float(r0)), mix(t0.y, t1.y, clamp(row - float(r0), 0.0, 1.0)));
	}
#endif
	vec4 fl = textureLod(flow_tex, UV, 0.0);
	vec4 ax = textureLod(aux_tex, UV, 0.0);
	float speed = length(fl.rg);
	float depth = fl.a;
	float fall = smoothstep(0.3, 0.7, ax.a);
	float shore = smoothstep(0.02, 0.2, depth);
	float blend_w = water_blend_w(v_metric.y);
	float wave_amp_style = mix(style_wave_height, style_b_wave_height, blend_w);
#ifdef NEXTGEN
	float s_roller = mix(style_nextgen_roller, style_b_nextgen_roller, blend_w);
	float s_swash = mix(style_nextgen_swash, style_b_nextgen_swash, blend_w);
	v_nextgen = vec4(0.0);
	vec2 nextgen_orbit_xz = vec2(0.0);
#endif

	v_wave_slope = vec2(0.0);
	float dist = length(wp - CAMERA_POSITION_WORLD);
	float dist_fade = 1.0 - smoothstep(vertex_wave_max_dist * 0.6, vertex_wave_max_dist, dist);
#ifdef VERTEX_WAVES
	// Standing waves: big shapes that stay over their rocks. They drift at a
	// slow constant speed, not with the flow.
	float amp = wave_amp_style * (0.3 + 1.2 * fl.b) * clamp(speed / 2.0, 0.0, 1.3) * (1.0 - fall) * shore;
	amp *= (0.85 + 0.15 * sin(TIME * 1.7 + v_metric.y * 2.0)) * dist_fade;
	float h0 = wave_h(v_metric, TIME);
	float e = 0.15;
	v_wave_slope = vec2(
		wave_h(v_metric + vec2(e, 0.0), TIME) - h0,
		wave_h(v_metric + vec2(0.0, e), TIME) - h0) / e * 2.0 * amp;
	// (COLOR.g: a river over a pond junction rides at the pond's level, so
	// its own offset and waves give way there - see water_junction.gd)
	float lift = (ax.r * (1.0 - fall) + h0 * 2.0 * amp + 0.02 * fl.b) * shore * (1.0 - COLOR.g);
	// player ripples displace vertices near the camera (a ripple never
	// opens the water down to the bed: at most a third of the depth)
	vec3 rip = ripple_sample(wp.xz);
	lift += clamp(rip.x, -depth * 0.33, depth * 0.33) * shore * dist_fade;
	// still water: the wind's swell rocks the surface (only the longest
	// train - the pond mesh is about a metre between vertices)
	if (wind_ripple_strength > 0.001) {
		float ww_h = mix(style_wind_wave_height, style_b_wind_wave_height, blend_w);
		float calm = 1.0 - clamp(speed / 0.6, 0.0, 1.0);
#ifdef NEXTGEN
		vec2 s_orb, s_ls;
		float sw_scale = (ww_h / 0.015) * (wind_ripple_strength / 0.4) * calm * shore * dist_fade * smoothstep(0.1, 0.5, depth);
		lift += nextgen_spectral_swell(wp.xz, sw_scale, TIME, wind_dir, s_orb, s_ls);
		nextgen_orbit_xz += s_orb;
		v_wave_slope += vec2(dot(vec3(s_ls.x, 0.0, s_ls.y), v_side), dot(vec3(s_ls.x, 0.0, s_ls.y), v_tan));
		vec3 swash = nextgen_shore_waves(wp.xz, depth, TIME, wind_dir, s_swash * calm * dist_fade * (wind_ripple_strength / 0.4));
		lift += swash.z;
		v_wave_slope += vec2(dot(vec3(swash.x, 0.0, swash.y), v_side), dot(vec3(swash.x, 0.0, swash.y), v_tan));
#else
		float wh = wind_waves(wp.xz, TIME, wind_dir, 1).x / WIND_WAVE_REF_H;
		lift += wh * ww_h * (wind_ripple_strength / 0.4) * calm * shore * dist_fade
			* smoothstep(0.1, 0.5, depth);
#endif
	}
#ifdef NEXTGEN
	// Gentle 3D spectral breathing on wide calm rivers so they never feel like a rigid slab
	if (wind_ripple_strength <= 0.001 && speed < 1.8 && depth > 0.35) {
		float r_sw = 0.42 * smoothstep(1.8, 0.25, speed) * smoothstep(0.35, 3.0, depth)
			* shore * dist_fade * (1.0 - fall) * (1.0 - COLOR.g);
		if (r_sw > 0.005) {
			vec2 r_orb, r_ls;
			lift += nextgen_spectral_swell(wp.xz, r_sw, TIME, wind_dir, r_orb, r_ls);
			nextgen_orbit_xz += r_orb * 0.65;
			v_wave_slope += vec2(dot(vec3(r_ls.x, 0.0, r_ls.y), v_side), dot(vec3(r_ls.x, 0.0, r_ls.y), v_tan));
		}
	}
#endif
#ifdef NEXTGEN
	// 6 staggered finite-duration rolling wave packets & subtle orbital lift in deeper rapids
	float s_energy = shore * dist_fade * (1.0 - fall) * smoothstep(0.17, 0.65, fl.b)
		* smoothstep(0.48, 3.1, speed) * s_roller * (1.0 - COLOR.g) * smoothstep(0.14, 0.45, depth);
	if (s_energy > 0.001) {
		float swell_n = textureLod(noise_tex, v_metric * vec2(0.08, 0.05) - vec2(0.0, TIME * 0.03), 1.0).b;
		vec3 pkt = nextgen_train(v_metric, swell_n, TIME) * s_energy;
		float b_head = nextgen_breaker_head(ax.r + pkt.z, s_energy);
		lift += pkt.z + b_head;
		v_nextgen.x = pkt.z + b_head;
		v_nextgen.y = max(lift, 0.0);
		v_wave_slope += pkt.xy * 0.90;
		nextgen_orbit_xz += nextgen_roller_shift(pkt.xy, s_energy, fl.rg, ax.r + pkt.z);
	}
	// Free-surface whirlpool depression (WaterVortex)
	vec2 v_sl;
	float v_wt, v_sp;
	float v_h = nextgen_vortex_disp(wp.xz, v_sl, v_wt, v_sp);
	if (v_wt > 0.0005) {
		lift += v_h * (1.0 - fall);
		v_wave_slope += vec2(dot(vec3(v_sl.x, 0.0, v_sl.y), v_side), dot(vec3(v_sl.x, 0.0, v_sl.y), v_tan));
		v_nextgen.zw = vec2(v_wt, v_sp);
	}
#endif
#else
	float lift = ax.r * (1.0 - fall) * shore * (1.0 - COLOR.g);
#ifdef NEXTGEN
	vec2 v_sl;
	float v_wt, v_sp;
	float v_h = nextgen_vortex_disp(wp.xz, v_sl, v_wt, v_sp);
	if (v_wt > 0.0005) {
		lift += v_h * (1.0 - fall);
		v_nextgen.zw = vec2(v_wt, v_sp);
	}
#endif
#endif
	// (the pool's waves and ripples stay in the pool: under the foot of a
	// fall the bake already holds pool water, whose waves would push the
	// sheet hanging above it sideways)
	if (fall_volume != 0) {
		lift *= 1.0 - smoothstep(0.02, 0.15, COLOR.b);
	}
	// a falling sheet is never still: it billows, more the further it has
	// fallen, and its two surfaces move independently so its thickness varies
	if (COLOR.b > 0.001) {
		float ft_v = (CUSTOM0.x - TIME) * FALL_TEX_RATE;
		float wob = textureLod(fall_tex, vec2(UV2.x * 0.21 + (1.0 - COLOR.a) * 0.41, ft_v * 0.3), 0.0).g - 0.5;
		float wob_amp = 0.2 * pow(COLOR.b, 1.3);
		if (fall_volume != 0) {
			// a thin film cannot billow further than a thick one is thick
			wob_amp = min(wob_amp, 0.03 + 0.6 * (CUSTOM1.z + CUSTOM1.w));
		}
		// Ropes: the water gathers into thick ropes that ride down with it,
		// and the front of the sheet stands out where they are.
		if ((fall_volume & FALL_ROPES) != 0 && COLOR.b < 0.999) {
			float body = CUSTOM1.z + CUSTOM1.w;
			float fr = 0.12 / fall_rope_size;
			float rt = ft_v * 0.35 + (1.0 - COLOR.a) * 0.37;
			float e = 0.2 * fall_rope_size;
			float r0 = textureLod(fall_tex, vec2(UV2.x * fr + 0.17, rt), 1.0).g;
			float ra = textureLod(fall_tex, vec2((UV2.x - e) * fr + 0.17, rt), 1.0).g;
			float rb = textureLod(fall_tex, vec2((UV2.x + e) * fr + 0.17, rt), 1.0).g;
			float h_rope = smoothstep(0.2, 0.8, r0 * 0.5 + (ra + rb) * 0.25);
			float amp_r = min(body * 0.8, fall_rope_size * 0.35);
			// (they form on the way down - the brink is still smooth - and
			// end in the boil, where the sheet must meet the pool)
			float above_v = CUSTOM0.z * (1.0 / max(COLOR.b * COLOR.b, 0.01) - 1.0);
			amp_r *= smoothstep(0.1, 1.0 + fall_rope_size, CUSTOM0.z) * smoothstep(0.1, 0.5 + body, above_v);
			lift += (h_rope - 0.5) * amp_r;
			v_rope = vec2(h_rope, (rb - ra) / (2.0 * e) * 1.6 * amp_r);
			wob_amp *= 0.5;
		}
		lift += wob * wob_amp;
	}
	// columns of a falling sheet wander apart the longer they fly (low
	// frequency: read once per vertex, not per pixel)
	v_wander = 0.0;
	if (CUSTOM0.x > 0.0) {
		float ft_w = (CUSTOM0.x - TIME * (1.0 - 0.08 * (1.0 - COLOR.a))) * FALL_TEX_RATE;
		float drift = textureLod(fall_tex, vec2(UV2.x * 0.07 + 0.31, ft_w * 0.21), 0.0).g - 0.5;
		// (with a volume they stop drifting apart after the first metres: on
		// a high fall the drift would fold the pattern into rings)
		float wander_t = CUSTOM0.x * CUSTOM0.x;
		v_wander = drift * 1.1 * (fall_volume != 0 ? 0.4 * (1.0 - exp(-wander_t / 0.4)) : wander_t);
	}
	// the pool heaves where a fall lands in it
	if (CUSTOM0.w > 0.001 && COLOR.b < 0.001) {
		float hv = textureLod(fall_tex, UV2 * vec2(0.23, 0.19) + vec2(0.0, -TIME * 0.13), 0.0).g - 0.5;
		lift += hv * 0.08 * CUSTOM0.w;
	}
	// a body in the fall (WaterFallHits): where its water runs off beside
	// it the sheet is thicker - both surfaces move apart
	float swell = 0.0;
	if (fall_hit_on > 0.5 && CUSTOM0.x > 0.0 && UV2.y > fall_hit_s.x && UV2.y < fall_hit_s.y
			&& CUSTOM0.x / fall_hit_dt < fall_hit_rows - 2.0) {
		float hq = textureLod(fall_hit_tex, vec2(UV.x, (fall_hit_head + CUSTOM0.x / fall_hit_dt + 0.5) / fall_hit_rows), 0.0).r * (255.0 / 128.0);
		swell = 0.09 * clamp(hq - 1.0, 0.0, 2.0);
	}
	// world-space displacement back to object space: water nodes are rigid
	// (never non-uniformly scaled), so the inverse rotation is the transpose
	// (the lower surface of a falling sheet carries the opposite normal but
	// must move the same way as the upper one, or it would rise through it
	// wherever the surface is drawn down)
	vec3 disp = v_norm0 * ((COLOR.a > 0.5 ? lift : -lift) + swell) + vec3(0.0, blend_lift * COLOR.g, 0.0);
#ifdef NEXTGEN
	disp.xz += nextgen_orbit_xz * (COLOR.a > 0.5 ? 1.0 : 0.0) * (1.0 - fall);
#endif
	v_world = wp + disp;
	VERTEX += transpose(mat3(MODEL_MATRIX)) * disp;
}

void fragment() {
	vec4 fl = texture(flow_tex, UV);
	vec4 ax = texture(aux_tex, UV);
	vec2 flow = fl.rg;
	float speed = length(flow);
	float mask = fl.b;
	float baked_depth = fl.a;
	// Falls that carry a volume: the thickness is what the mesh was built
	// with, and how far the sheet has broken up (1 = right through) is a
	// matter of height against the amount of water, not of the share of the
	// drop - a torrent over a weir lands whole, a trickle is drops half way.
	// (the back of a body belongs to the fall from its very top: there it
	// closes the gap between the surface and the rock the water leaves)
	bool has_volume = v_volume.x > 0.0001 && (v_fall_t > 0.001 || v_shell < 0.5);
	float broken = v_fall_t;
	if (has_volume) {
		baked_depth = v_volume.z + v_volume.w * 0.3;
		if ((fall_volume & FALL_BREAKUP) != 0) {
			broken = clamp(sqrt(v_volume.y) * 0.75, 0.0, 1.0);
		}
	}
	float aer = ax.g;
	float fall = smoothstep(0.3, 0.7, ax.a);

	float blend_w = water_blend_w(v_metric.y);
	vec3 s_absorption = mix(style_absorption, style_b_absorption, blend_w);
	vec3 s_scatter = mix(style_scatter_color, style_b_scatter_color, blend_w);
	vec3 s_sediment = mix(style_sediment_color, style_b_sediment_color, blend_w);
	float s_turbidity = mix(style_turbidity, style_b_turbidity, blend_w);
	float s_turb_var = mix(style_turbidity_variation, style_b_turbidity_variation, blend_w);
	float s_slicks = mix(style_slicks, style_b_slicks, blend_w);
	float s_caustics = mix(style_caustics, style_b_caustics, blend_w);
	float s_caustics_size = mix(style_caustics_size, style_b_caustics_size, blend_w);
	float s_clarity = mix(style_clarity, style_b_clarity, blend_w);
	float s_detail_rest = mix(style_detail_rest, style_b_detail_rest, blend_w);
	float s_detail_speed = mix(style_detail_speed, style_b_detail_speed, blend_w);
	float s_refraction = mix(style_refraction, style_b_refraction, blend_w);
	vec3 s_foam_color = mix(style_foam_color, style_b_foam_color, blend_w);
	float s_foam_amount = mix(style_foam_amount, style_b_foam_amount, blend_w);
	float s_foam_soft = mix(style_foam_softness, style_b_foam_softness, blend_w);
	float s_foam_tile = mix(style_foam_tile, style_b_foam_tile, blend_w);
	float s_roughness = mix(style_roughness, style_b_roughness, blend_w);
	float s_specular = mix(style_specular, style_b_specular, blend_w);
	float s_bands = mix(style_color_bands, style_b_color_bands, blend_w);
	float s_shoreline = mix(style_shoreline_width, style_b_shoreline_width, blend_w);
	float s_sharp = mix(style_sharp_highlights, style_b_sharp_highlights, blend_w);
	float s_foam_tint = mix(style_foam_water_tint, style_b_foam_water_tint, blend_w);
	float s_ww_detail = mix(style_wind_wave_detail, style_b_wind_wave_detail, blend_w);
	float s_shore_foam = mix(style_shore_foam, style_b_shore_foam, blend_w);
	float s_inflow_foam = mix(style_inflow_foam, style_b_inflow_foam, blend_w);
#ifdef NEXTGEN
	float s_glitter = mix(style_nextgen_glitter, style_b_nextgen_glitter, blend_w);
	float s_nextgen_scatter = mix(style_nextgen_scatter, style_b_nextgen_scatter, blend_w);
	float s_polarizer = mix(style_nextgen_polarizer, style_b_nextgen_polarizer, blend_w);
	float s_close_foam = mix(style_nextgen_close_foam, style_b_nextgen_close_foam, blend_w);
#endif
	// still water (a pond or lake: a body with wind ripples), and how calm it is here
	bool lake = wind_ripple_strength > 0.001;
	float still = 1.0 - clamp(speed / 0.5, 0.0, 1.0);
	vec3 cam_pos = CAMERA_POSITION_WORLD;
	vec3 to_cam = cam_pos - v_world;
	float dist = max(length(to_cam), 1e-4);
	vec3 view_dir = to_cam / dist;
#ifdef NEXTGEN
	vec3 s_sun_l = normalize(flowing_water_sun_dir);
#endif

	// --- detail noise: three-phase flow sampling, per-pixel phase jitter ------
	float tile = 2.0 / max(s_foam_tile, 0.25);
	// phase jitter must vary slowly: fine variation would shear the pattern
	// along the flow and smear fast water into streaks
	float jit = textureLod(noise_tex, v_metric * 0.031, 4.0).b * 2.0;
	// fast water stretches along the flow (the downstream metric axis)
	vec2 st = vec2(1.0, mix(1.0, 0.6, clamp(abs(flow.y) / 4.0, 0.0, 1.0)) * mix(1.0, 0.6, clamp((abs(flow.y) - 4.0) / 3.0, 0.0, 1.0)));
	vec2 uvm = v_metric * st;
	vec2 flow_m = flow * st;
	// on still water the wind drives a slow surface drift (a few percent of
	// the wind speed): the lace and the ripples are never frozen in place
	if (lake) {
		flow_m += wind_dir * 0.06 * still;
	}
	// still water: foam drifts and lingers instead of churning - the lace
	// re-forms slowly (one slow cycle for the whole body, so no shear)
	float per = lake ? 4.0 : 1.0;
#ifdef FLOW_TEXTURES
	// --- painted maps: chop, swell and foam, each at its own share of the speed
	bool ridden = travel_speed > 0.001;     // a river (a pond has no travel table)
	// ride metres per metre downstream
	float squeeze = ridden ? travel_speed / max(v_ride.y, 0.05) : 1.0;
	vec2 ride = vec2(v_metric.x, v_ride.x);
	vec2 vel = flow * vec2(1.0, squeeze);
	if (!ridden) {
		// Still water: the maps lie along the wind, which draws foam out into
		// lines, and what moves them is the little current there is plus the
		// drift of the surface under the wind.
		mat2 to_wind = mat2(vec2(wind_dir.y, wind_dir.x), vec2(-wind_dir.x, wind_dir.y)) / max(length(wind_dir), 1e-3);
		ride = to_wind * ride;
		vel = to_wind * flow_m;
	}
	// a slow meander that travels with the water: streaks wander instead of
	// keeping to straight lanes; the same read is the drifting cloud (d1.b)
	vec4 cloud = textureLod(noise_tex, ride * vec2(0.09, 0.05) - vec2(0.0, fract(TIME * max(travel_speed, 0.06) * 0.05)), 1.0);
	vec2 wander = vec2((cloud.b - 0.5) * 1.1, 0.0);
#ifdef NEXTGEN
	float s_flow_w = lake ? 1.0 : smoothstep(0.14, 0.65, speed + mask * 2.0);
	vec2 chop = vec2(0.0);
	vec2 swell = vec2(0.0);
	if (s_flow_w > 0.01) {
#ifdef FLOW_TEXTURES_FAR
		if (lake || speed >= 1.8 || mask >= 0.05) {
			chop = ride_sample(flow_waves_tex, ride, vel, flowtex_chop_tile, flowtex_chop_speed, 0.9 * per, 0.05, jit, TIME).rg - 0.5;
		}
#else
		chop = ride_sample(flow_waves_tex, ride, vel, flowtex_chop_tile, flowtex_chop_speed, 0.9 * per, 0.05, jit, TIME).rg - 0.5;
#endif
		swell = ride_sample(flow_waves_tex, ride + wander * 0.7, vel, flowtex_swell_tile, flowtex_swell_speed, 1.3 * per, 0.16, jit + 0.37, TIME).ba - 0.5;
		chop *= s_flow_w;
		swell *= s_flow_w;
	}
#else
	vec2 chop = ride_sample(flow_waves_tex, ride, vel, flowtex_chop_tile, flowtex_chop_speed, 0.9 * per, 0.05, jit, TIME).rg - 0.5;
	vec2 swell = ride_sample(flow_waves_tex, ride + wander * 0.7, vel, flowtex_swell_tile, flowtex_swell_speed, 1.3 * per, 0.16, jit + 0.37, TIME).ba - 0.5;
#endif
	// slopes are per ride metre: a stretched wave is a flatter one
	vec2 unsqueeze = vec2(1.0, clamp(squeeze, 0.5, 1.6));
	chop *= unsqueeze;
	swell *= unsqueeze;
	// the faster the water the more the long waves take over from the chop
	float swift = clamp(speed / 3.0, 0.0, 1.0);
	vec2 detail_slope = chop * mix(0.75, 0.6, swift) + swell * mix(0.35, 1.0, swift);
#ifdef NEXTGEN
	bool s_need_streaks = (mask > 0.005 || lake || fall > 0.005 || v_fall_t > 0.001
		|| baked_depth < 0.70 || fade_out_len_m > 0.001 || dist < 24.0 || speed > 1.6);
	vec4 streaks = s_need_streaks
		? ride_sample(flow_streaks_tex, ride + wander, vel, flowtex_foam_tile, 1.0, 1.1 * per, 0.12, jit + 0.11, TIME)
		: vec4(0.5);
#else
	vec4 streaks = ride_sample(flow_streaks_tex, ride + wander, vel, flowtex_foam_tile, 1.0, 1.1 * per, 0.12, jit + 0.11, TIME);
#endif
	float fine = streaks.g;
#if FLOW_TEXTURES >= 3
	// up close: the same map again, smaller and turned over
	float near_w = 1.0 - smoothstep(5.0, 14.0, dist);
	if (near_w > 0.01 && (mask > 0.1 || lake)) {
		vec4 s2 = ride_sample(flow_streaks_tex, (ride + wander) * vec2(-1.0, 1.0) + vec2(0.7, 0.0), vel * vec2(-1.0, 1.0), flowtex_foam_tile * 0.37, 1.0, 0.7 * per, 0.05, jit + 0.63, TIME);
		s2.b = 1.0 - s2.b;
		streaks.r = mix(streaks.r, streaks.r * 0.74 + s2.r * 0.26, near_w);
		streaks.gba = mix(streaks.gba, streaks.gba * 0.5 + s2.gba * 0.5, near_w);
		fine = mix(fine, s2.g, near_w * 0.6);
	}
#endif
	// the swell lifts foam onto its backs and opens it in the troughs; it
	// runs slower than the foam, so streaks keep tearing and closing
	float pattern = clamp(streaks.r + swell.y * 0.35 * swift, 0.0, 1.0);
	if (!ridden) {
		// back from the wind's axes to the pond's
		vec2 wd = wind_dir / max(length(wind_dir), 1e-3);
		detail_slope = mat2(vec2(wd.y, -wd.x), wd) * detail_slope;
		streaks.ba = 0.5 + mat2(vec2(wd.y, -wd.x), wd) * (streaks.ba - 0.5);
	}
	vec4 d1 = vec4(detail_slope + 0.5, cloud.b, pattern);
#else
#if DETAIL_LAYERS >= 2
	vec4 d1 = flow_phases(uvm, flow_m, 0.5 * tile, 1.2 * per, jit, TIME);
	vec4 d2 = flow_phases(uvm, flow_m, 2.3 * tile, 0.45 * per, jit + 0.5, TIME);
	float pattern = d1.a * 0.62 + d2.a * 0.38;
	vec2 detail_slope = (d1.rg - 0.5) * 0.7 + (d2.rg - 0.5) * 0.5;
#else
	vec4 d1 = flow_phases(uvm, flow_m, 0.9 * tile, 0.8 * per, jit, TIME);
	float pattern = d1.a;
	vec2 detail_slope = (d1.rg - 0.5) * 1.0;
#endif
#ifdef FOAM_DETAIL
	// close-range bubble structure: a third, fine layer that only exists
	// where it can be seen
	float near_w = 1.0 - smoothstep(6.0, 14.0, dist);
	float fine = 0.5;
	if (near_w > 0.01 && mask > 0.1) {
		vec4 d3 = flow_phases(uvm, flow_m, 4.7 * tile, 0.3 * per, jit + 0.25, TIME);
		// blending three phases flattens contrast: restore it
		fine = mix(0.5, clamp((d3.a - 0.4) * 3.2 + 0.5, 0.0, 1.0), near_w);
		pattern = mix(pattern, pattern * 0.72 + d3.a * 0.28, near_w);
		detail_slope += (d3.rg - 0.5) * 0.35 * near_w;
	}
#else
	float fine = 0.5;
#endif
#endif
	// --- bubbles: up close, foam is a raft of bubbles, not a smooth blob ------
	// The bubble texture's survival is added to the lace before it is
	// thresholded, so a patch thins and breaks up bubble by bubble and a
	// dense mat keeps darker pores between them. Its mipmaps average it out
	// with distance, and past ~20 m it is not read at all.
	// foam churned up by bodies moving through the water (ripple simulation)
	float rip_foam = ripple_foam(v_world.xz);
	float foam_soft = s_foam_soft;
	float bub_w = 0.0;
#if defined(FOAM_BUBBLES) && !defined(STYLIZED)
	const float BUB_AMT = 0.7;
	// the bubbles carve into the lace and the crisp edge loses the faint
	// film of partial foam a soft threshold leaves around a patch: it takes
	// more coverage to keep the same amount of white on the water
#define BUB_COVER(cv) min((cv) * 1.45, 1.0)
	FoamBubbles fbub;
	bub_w = 1.0 - smoothstep(16.0, 32.0, dist);
	// three more reads: only where foam can show (white water, the plunge,
	// a pond's shore and drifting inflow foam, a river running into still water)
	bool can_foam = mask > 0.03 || v_plunge > 0.001
		|| (lake && (baked_depth < 0.3 || speed > 0.03))
		|| (fade_out_len_m > 0.001 && v_metric.y > fade_out_start_m - 7.0);
	// a wake's bubbles fade out with it: switched off in one step they took
	// the last of the wake with them in a single frame
	bub_w *= max(float(can_foam), smoothstep(0.0, 0.02, rip_foam));
	// fast water: the foam is torn into streaks and blurred by its own
	// speed, single bubbles do not read - leave it to the streaky lace
	bub_w *= 1.0 - smoothstep(1.2, 3.0, speed);
	if (bub_w > 0.01) {
		// on still water foam lives long and drifts slowly: a slow cycle
		// (one period for the whole body, so phases never shear apart)
		float bub_period = lake ? 4.0 : 0.9;
		fbub = foam_bubbles(v_metric, flow_m / st, 1.0 / (2.0 * max(s_foam_tile, 0.25)), bub_period, jit + 0.15, TIME);
		// the bubbles draw the edge now: keep it crisp
		foam_soft = mix(s_foam_soft, 0.04, bub_w);
	}
#define FOAM_COVER(base, cv) (bub_w > 0.01 ? mix(smoothstep(1.0 - (cv) - s_foam_soft, 1.0 - (cv) + s_foam_soft, base), foam_bubbles_cover(fbub, base, BUB_COVER(cv), foam_soft, BUB_AMT), bub_w) : smoothstep(1.0 - (cv) - s_foam_soft, 1.0 - (cv) + s_foam_soft, base))
#else
#ifdef FLOW_TEXTURES
	// the map draws its own edges: keep them crisp up close; with distance
	// its mipmaps average out and the threshold has to soften with them
	foam_soft = s_foam_soft * mix(0.55, 1.8, smoothstep(6.0, 60.0, dist));
#endif
#define FOAM_COVER(base, cv) smoothstep(1.0 - (cv) - foam_soft, 1.0 - (cv) + foam_soft, base)
#endif

	// --- white water: the baked mask is a threshold on the moving lace -------
	// coverage curve: thin lace at low mask, closed white only near 1
	float cover = clamp(pow(max(mask - 0.16, 0.0) / 0.84, 2.1) * s_foam_amount, 0.0, 1.0);
#ifdef NEXTGEN
	// Restrained spilling breaker accents on steep rolling crests in deeper rapids
	cover = clamp(cover + smoothstep(0.012, 0.055, v_nextgen.x) * 0.12 * smoothstep(0.32, 0.72, mask) * smoothstep(0.14, 0.38, baked_depth), 0.0, 1.0);
#endif
#ifdef FLOW_TEXTURES
	// The speed itself decides how broken the water is. Faster than its own
	// waves can run (Froude number above 1) a stream cannot smooth itself out
	// and tears into white water; a deep pool at the same speed stays whole.
	float froude = speed / sqrt(9.81 * max(baked_depth, 0.06));
	float torn = smoothstep(0.75, 2.3, froude) * smoothstep(0.9, 3.4, speed) * flowtex_whitewater;
	cover = max(cover, clamp(pow(max(mask - 0.1, 0.0) / 0.9, 1.35) * s_foam_amount, 0.0, 1.0));
	cover = 1.0 - (1.0 - cover) * (1.0 - clamp(torn * 0.62, 0.0, 0.8));
	// bubbles that outlive the rapid that made them drift on as thin lines
	cover = max(cover, smoothstep(0.05, 0.6, aer) * 0.22 * flowtex_whitewater);
	// rapids come in trains of breaking waves, not as an even sheet
	cover *= mix(1.0, 0.45 + 1.1 * smoothstep(0.25, 0.75, cloud.b), 0.6);
	cover = clamp(cover, 0.0, 1.0);
#endif
	// only the very whitest water (falls, plunge pools) closes completely;
	// streaks and wakes always keep gaps where the water shows through
	cover *= mix(0.74, 1.0, smoothstep(0.9, 1.0, mask));
	// The tongue: where the bed steepens toward a lip the water accelerates
	// and smooths out into a clear, glassy sheet - it does not break into
	// white until it is in the air (the fall itself whitens it below). The
	// bake marks the approach as white water; only a few torn streaks of
	// that survive on the tongue.
	// (it carries on over the brink: the first stretch of the drop is still
	// the clear tongue, the sheet whitens as it takes in air further down)
	float tongue = v_fall_t > 0.001
		? 1.0 - smoothstep(0.04, 0.5, broken)
		: smoothstep(0.07, 0.22, ax.a) * (1.0 - smoothstep(0.3, 0.6, ax.a));
	cover *= mix(1.0, 0.12, tongue);
	// and no bubbles in it yet: the glassy tongue is see-through
	aer *= 1.0 - 0.85 * tongue;
	// Plunge pool: where a fall lands the water is beaten into a boiling
	// mat of white that breaks into lace as it drifts away - the bake's
	// foam only starts downstream, but the churn is right under the sheet.
	if (v_plunge > 0.001) {
		float boil_n = texture(fall_tex, v_metric * vec2(0.31, 0.27) + vec2(0.0, -TIME * 0.17)).g;
		cover = max(cover, clamp(v_plunge * (0.75 + 0.6 * boil_n), 0.0, 1.0));
		aer = max(aer, v_plunge);
#ifdef FLOW_TEXTURES
		// The streak map keeps its gaps however much foam there is: right
		// under the fall they are beaten full. Lumps that well up and roll
		// outward close them, and tear open again as the churn dies away.
		float lump_n = texture(fall_tex, v_metric.yx * vec2(0.73, 0.61) + vec2(-TIME * 0.31, 0.37)).g;
		float lumps = boil_n * 0.6 + lump_n * 0.4;
		float churn = smoothstep(0.06, 0.55, v_plunge + (lumps - 0.5) * 0.5) * smoothstep(0.018, 0.06, v_plunge);
		cover = max(cover, churn * 0.96);
		pattern = mix(pattern, max(pattern, 0.3 + 0.7 * lumps), churn);
#endif
	}
	float foam = FOAM_COVER(pattern, cover) * step(0.001, cover);
	// no painted line along the banks: foam needs a little water under it
	foam *= smoothstep(0.03, 0.14, baked_depth);
	// --- a wake: white water churned up by a wading body or a shoved log.
	// Dense right behind it, it drifts off with the current and breaks up
	// into lace as the simulation thins it out.
	// It is never a solid sheet: a wake is a few torn streaks and a fizz of
	// bubbles, mostly see-through, that closes up only right at the body.
	// As the simulation thins it the wake fades and shrinks together: the
	// lace's whitest knots pass the threshold at any coverage, so the
	// coverage alone left a full-strength patch that sat on still water
	// (nothing carries it away there) and then vanished at once.
	// (a walking wake leaves 0.05-0.4 behind the body, its fringe less)
	vec2 splash_gx = dFdx(v_world.xz);
	vec2 splash_gy = dFdy(v_world.xz);
	if (rip_foam > 0.002) {
		// (a splash spreads its foam its own way)
		vec3 sp = splash_foam(v_world.xz, splash_gx, splash_gy);
		pattern = mix(pattern, sp.x, sp.z * smoothstep(0.002, 0.05, rip_foam));
		float wake_n = clamp(rip_foam * 5.0, 0.0, 1.0);
		float wake_cover = sqrt(wake_n) * 0.6 * mix(1.0, sp.y, sp.z);
		float wake_lace = clamp((pattern - 0.5) * 2.4 + 0.5, 0.0, 1.0) * mix(0.82, 1.0, smoothstep(0.15, 0.6, wake_n));
		float wake_fade = smoothstep(0.0, 0.2, wake_n);
		// a thinning wake dissolves softly: a crisp threshold sweeping through
		// the lace flickers knot by knot
		float keep_soft = foam_soft;
		foam_soft = mix(max(foam_soft, 0.14), foam_soft, smoothstep(0.15, 0.6, wake_n));
		foam = max(foam, FOAM_COVER(wake_lace, wake_cover) * wake_fade * smoothstep(0.02, 0.08, baked_depth));
		foam_soft = keep_soft;
		cover = max(cover, wake_cover * 0.7);
		aer = max(aer, rip_foam * 0.6);
	}
	// --- still water: foam lapping at the shore, foam carried in by a river ---
	if (lake) {
		// small waves run up the shore and leave a fringe of lace at the
		// waterline that swells and recedes as each one arrives; the phase
		// wanders along the shore so the whole edge never pulses together
		float lap_ph = textureLod(noise_tex, v_world.xz * 0.09 + TIME * wind_dir * 0.01, 0.0).b;
		float lap = 0.5 + 0.5 * sin(TIME * 1.1 + lap_ph * 14.0);
		float reach = mix(0.07, 0.2, lap * lap);
		float fringe = (1.0 - smoothstep(reach * 0.3, reach, baked_depth)) * mix(0.6, 1.0, lap);
		// a second, older line left further out by the wave before, breaking up
		float trail = (1.0 - smoothstep(0.03, 0.06, abs(baked_depth - reach * 1.6))) * 0.55 * (1.0 - lap);
		float lake_cover = max(fringe, trail) * s_shore_foam * 1.25 * mix(0.4, 1.0, still);
		// foam a river brings in drifts out with its current in loose rafts
		// and streaks, thinning as the water slows
		float drift = smoothstep(0.01, 0.2, speed + ax.g * 0.3) * smoothstep(0.3, 0.7, d1.b + 0.12);
		lake_cover = max(lake_cover, (drift * 0.7 + mask * 0.5) * s_inflow_foam);
		// still water does not stretch the lace: the blended phases are flat,
		// so restore contrast (and the fine bubble grain where there is one)
#ifdef FLOW_TEXTURES
		float lace = pattern;    // (the map has its full contrast everywhere)
#else
		float lace = clamp((pattern - 0.5) * 2.4 + 0.5, 0.0, 1.0);
		lace = mix(lace, fine, 0.3);
#endif
		float lake_foam = FOAM_COVER(lace, lake_cover)
			* step(0.001, lake_cover) * smoothstep(0.004, 0.03, baked_depth);
		foam = max(foam, lake_foam);
		cover = max(cover, lake_cover * 0.8);
	} else if (fade_out_len_m > 0.001 && s_inflow_foam > 0.001) {
		// a river running out into still water (its junction ribbon over a
		// pond): the current slackens and the foam it carries bunches up into
		// loose rafts and lines that drift out with it
		float into = smoothstep(fade_out_start_m - 7.0, fade_out_start_m + fade_out_len_m * 0.6, v_metric.y);
		float rafts = smoothstep(0.35, 0.72, d1.b);
		float in_cover = into * rafts * s_inflow_foam * 0.75;
		float lace = clamp((pattern - 0.5) * 2.0 + 0.5, 0.0, 1.0);
		float in_foam = FOAM_COVER(lace, in_cover)
			* step(0.001, in_cover) * smoothstep(0.03, 0.14, baked_depth);
		foam = max(foam, in_foam);
		cover = max(cover, in_cover * 0.8);
	}
#ifdef NEXTGEN
	// Gentle lapping waterline fringe along wide calm riverbanks
	if (!lake && speed < 1.45 && baked_depth < 0.55 && s_shore_foam > 0.01) {
		float r_lap_ph = textureLod(noise_tex, v_world.xz * 0.10 + TIME * wind_dir * 0.015, 0.0).b;
		float r_lap = 0.5 + 0.5 * sin(TIME * 1.25 + r_lap_ph * 13.0);
		float r_reach = mix(0.10, 0.40, r_lap * r_lap);
		float r_fringe = (1.0 - smoothstep(r_reach * 0.25, r_reach, baked_depth)) * mix(0.55, 1.0, r_lap);
		float r_trail = (1.0 - smoothstep(0.04, 0.09, abs(baked_depth - r_reach * 1.42))) * 0.48 * (1.0 - r_lap);
		float r_shore_cv = max(r_fringe, r_trail) * s_shore_foam * 0.72 * smoothstep(1.45, 0.20, speed) * (1.0 - fall);
		float r_lace = clamp((pattern - 0.5) * 2.2 + 0.5, 0.0, 1.0);
		float r_shore_f = FOAM_COVER(r_lace, r_shore_cv) * step(0.001, r_shore_cv) * smoothstep(0.012, 0.055, baked_depth);
		foam = max(foam, r_shore_f);
		cover = max(cover, r_shore_cv * 0.72);
	}
#endif
#ifdef STYLIZED
	// foam line along shores and around rocks
	if (s_shoreline > 0.001) {
		float line = 1.0 - smoothstep(s_shoreline * 0.5, s_shoreline, baked_depth);
		line *= step(0.3, pattern + 0.25);
		foam = max(foam, line);
	}
#endif

	// the look of the bubbles that are actually showing: each phase weighted by
	// its fade and how much of its foam survives the threshold here
	vec4 bub = vec4(0.5, 0.88, 0.5, 0.5);
	// Thickness: how far the foam stands above its threshold. A patch is a
	// thin, see-through veil at its edges (and on light lace) and a thick
	// white mass only in its core - foam has volume, it is not a decal.
	float foam_thick = smoothstep(0.0, 0.16, pattern - (1.0 - cover)) * 0.8 + cover * 0.2;
#if defined(FOAM_BUBBLES) && !defined(STYLIZED)
	if (bub_w > 0.01) {
		vec4 acc = vec4(0.0);
		float wsum = 0.0;
		float th = 0.0;
		for (int k = 0; k < 3; k++) {
			float lift = foam_bubble_lift(fbub, k, pattern, BUB_COVER(cover), BUB_AMT);
			th = max(th, smoothstep(0.0, 0.16, lift));
			float vis = fbub.life[k] * (0.05 + smoothstep(-foam_soft, foam_soft, lift));
			// lean on the strongest phase: an even mix of three greys out a
			// dense mat (a short cross-fade when the lead changes is fine)
			vis *= vis * vis;
			acc += fbub.s[k] * vis;
			wsum += vis;
		}
		bub = acc / max(wsum, 1e-4);
		foam_thick = mix(foam_thick, th * 0.8 + cover * 0.2, bub_w);
	}
#endif
#ifdef FLOW_TEXTURES
	bub = streaks;
	bub_w = 1.0 - smoothstep(12.0, 40.0, dist);
#endif
	// --- surface normal: add slopes, then build the normal in the river frame -
	float rough_amp = clamp(mix(s_detail_rest, s_detail_speed, clamp(speed / 3.0, 0.0, 1.0))
		+ mask * 0.5, 0.0, 1.6) * (1.0 - fall * 0.6) * mix(1.0, 0.35, tongue);
	// slicks: glassy patches drifting with the current (boils of a slow river)
	rough_amp *= mix(1.0, mix(0.12, 1.0, smoothstep(0.38, 0.62, d1.b)), s_slicks);
	vec2 sl = v_wave_slope + detail_slope * rough_amp;
#ifdef FLOW_TEXTURES
	vec2 wind_sl = vec2(0.0);    // the long wind waves alone: they bend the mirror image
#endif
#ifdef NEXTGEN
	float s_wind_rough = 0.0;
#endif
	// --- wind on still water: wave trains plus short ripples riding on them
	if (lake && still > 0.01) {
		float wind = min(wind_ripple_strength / 0.4, 2.5);
		// gusts: cat's-paws of rougher water sweeping across with the wind
		float gust = textureLod(noise_tex, v_world.xz * 0.022 - TIME * wind_dir * 0.035, 0.0).b;
		gust = mix(0.4, 1.4, smoothstep(0.32, 0.68, gust));
#if DETAIL_LAYERS >= 2
		vec3 ww = wind_waves(v_world.xz, TIME, wind_dir, 4);
#else
		vec3 ww = wind_waves(v_world.xz, TIME, wind_dir, 3);
#endif
		vec2 g = ww.yz * 0.6 * mix(0.8, 1.15, gust);
#ifdef FLOW_TEXTURES
		vec3 gl = vec3(g.x, 0.0, g.y) * s_ww_detail * wind * still;
		wind_sl = vec2(dot(gl, v_side), dot(gl, v_tan));
#endif
#ifdef FLOW_TEXTURES
		// Source's recipe, with the wind in place of the fixed scroll: the two
		// wave maps run over each other, a little either side of the wind, each
		// at the speed waves of its length really have (sqrt(g L / 2 pi)).
		vec2 wn = wind_dir / max(length(wind_dir), 1e-3);
		vec2 wa = vec2(wn.x * 0.955 - wn.y * 0.296, wn.x * 0.296 + wn.y * 0.955);
		vec2 wb = vec2(wn.x * 0.921 + wn.y * 0.389, wn.y * 0.921 - wn.x * 0.389);
		// (matrices: pond axes -> map axes, v along the wave's travel)
		mat2 ma = mat2(vec2(wa.y, wa.x), vec2(-wa.x, wa.y));
		mat2 mb = mat2(vec2(wb.y, wb.x), vec2(-wb.x, wb.y));
		vec2 pw = texture(flow_waves_tex, (ma * v_world.xz) / flowtex_swell_tile
			- vec2(0.0, fract(TIME * 0.85 / flowtex_swell_tile))).ba - 0.5;
		g += transpose(ma) * pw * 0.42 * gust;
#if FLOW_TEXTURES >= 2
		pw = texture(flow_waves_tex, (mb * v_world.xz) / flowtex_chop_tile + vec2(0.31, 0.17)
			- vec2(0.0, fract(TIME * 0.36 / flowtex_chop_tile))).rg - 0.5;
		g += transpose(mb) * pw * 0.3 * gust;
#endif
#ifdef NEXTGEN
		// Anti-tiled 3-scale mipmapped spectral wind slopes + macro cat's-paws on ponds/lakes
		float macro_gust = mix(0.28, 1.45, smoothstep(0.28, 0.72,
			textureLod(noise_tex, v_world.xz * 0.009 - TIME * wind_dir * 0.015, 1.0).b));
		float swell_fetch = smoothstep(1.2, 10.0, baked_depth);
		float dist_n = 1.0 - 0.30 * smoothstep(120.0, 700.0, dist);
		vec2 sp0 = (nextgen_wind_sample(v_world.xz, 24.0, wind_dir, TIME).rg - 0.5) * swell_fetch * 0.42;
		float sp_macro_far = swell_fetch * smoothstep(25.0, 140.0, dist);
		vec2 sp_macro = vec2(0.0);
		if (sp_macro_far > 0.01) {
			mat2 sp_r23 = mat2(vec2(0.9205, 0.3907), vec2(-0.3907, 0.9205));
			sp_macro = transpose(sp_r23) * (nextgen_wind_sample(sp_r23 * v_world.xz + vec2(0.37, 0.19) * 54.0, 54.0, wind_dir, TIME).rg - 0.5)
				* sp_macro_far * 0.65;
		}
		vec2 sp1 = nextgen_wind_sample(v_world.xz, 4.2, wind_dir, TIME).ba - 0.5;
		mat2 sp_r37 = mat2(vec2(0.799, 0.602), vec2(-0.602, 0.799));
		vec2 sp1b = transpose(sp_r37) * (nextgen_wind_sample(sp_r37 * v_world.xz + vec2(0.17, 0.61) * 7.3, 7.3, wind_dir, TIME).ba - 0.5);
		float cap_w = 1.0 - smoothstep(14.0, 38.0, dist);
		vec2 sp2 = vec2(0.0);
		if (cap_w > 0.01) {
			mat2 sp_r52 = mat2(vec2(0.616, 0.788), vec2(-0.788, 0.616));
			sp2 = transpose(sp_r52) * (nextgen_wind_sample(sp_r52 * v_world.xz + vec2(0.27, 0.43) * 1.15, 1.15, wind_dir, TIME).ba - 0.5) * cap_w;
		}
		g += (sp0 + sp_macro + (sp1 * 0.36 + sp1b * 0.28 + sp2 * 0.30) * dist_n) * mix(0.65, 1.35, gust) * macro_gust;
		s_wind_rough = clamp(macro_gust * gust * still * wind * 0.65, 0.0, 1.5);
#endif
#else
		vec2 w1 = texture(noise_tex, v_world.xz * 0.85 - TIME * wind_dir * 0.3).rg - 0.5;
		g += w1 * 0.36 * gust;
#if DETAIL_LAYERS >= 2
		vec2 w2 = texture(noise_tex, v_world.xz * 2.1 + vec2(0.31, 0.17) - TIME * wind_dir * 0.5).rg - 0.5;
		g += w2 * 0.24 * gust;
#endif
#endif
		g *= s_ww_detail * wind * still;
		// world-axis slopes, handed over in the surface frame
		vec3 gw = vec3(g.x, 0.0, g.y);
		sl += vec2(dot(gw, v_side), dot(gw, v_tan));
	}
#ifdef NEXTGEN
	// Anti-tiled wind cat's-paws, depth-scaled swells & capillary ripples on wide calm rivers
	if (!lake && speed < 2.2) {
		float r_wind = smoothstep(2.2, 0.25, speed) * (1.0 - mask) * (1.0 - fall) * smoothstep(0.10, 0.45, baked_depth);
		if (r_wind > 0.01) {
			float r_macro = mix(0.20, 1.55, smoothstep(0.28, 0.72,
				textureLod(noise_tex, v_world.xz * 0.009 - TIME * wind_dir * 0.015, 1.0).b));
			float r_gust = textureLod(noise_tex, v_world.xz * 0.025 - TIME * wind_dir * 0.032, 0.0).b;
			r_gust = mix(0.35, 1.35, smoothstep(0.30, 0.70, r_gust));
			float r_fetch = smoothstep(1.2, 10.0, baked_depth);
			float r_dist_n = 1.0 - 0.30 * smoothstep(120.0, 700.0, dist);
			vec2 rsp0 = (nextgen_wind_sample(v_world.xz, 24.0, wind_dir, TIME).rg - 0.5) * r_fetch * 0.45;
			float r_macro_far = r_fetch * smoothstep(25.0, 140.0, dist);
			vec2 rsp_macro = vec2(0.0);
			if (r_macro_far > 0.01) {
				mat2 rsp_r23 = mat2(vec2(0.9205, 0.3907), vec2(-0.3907, 0.9205));
				rsp_macro = transpose(rsp_r23) * (nextgen_wind_sample(rsp_r23 * v_world.xz + vec2(0.41, 0.23) * 54.0, 54.0, wind_dir, TIME).rg - 0.5)
					* r_macro_far * 0.85;
			}
			vec2 rsp1 = nextgen_wind_sample(v_world.xz, 4.2, wind_dir, TIME).ba - 0.5;
#ifdef FLOW_TEXTURES_FAR
			vec2 rsp1b = vec2(0.0);
#else
			mat2 rsp_r37 = mat2(vec2(0.799, 0.602), vec2(-0.602, 0.799));
			vec2 rsp1b = transpose(rsp_r37) * (nextgen_wind_sample(rsp_r37 * v_world.xz + vec2(0.17, 0.61) * 7.3, 7.3, wind_dir, TIME).ba - 0.5);
#endif
			float rcap_w = 1.0 - smoothstep(14.0, 38.0, dist);
			vec2 rsp2 = vec2(0.0);
			if (rcap_w > 0.01) {
				mat2 rsp_r52 = mat2(vec2(0.616, 0.788), vec2(-0.788, 0.616));
				rsp2 = transpose(rsp_r52) * (nextgen_wind_sample(rsp_r52 * v_world.xz + vec2(0.19, 0.53) * 1.15, 1.15, wind_dir, TIME).ba - 0.5) * rcap_w;
			}
			vec2 rg = (rsp0 + rsp_macro + (rsp1 * 0.44 + rsp1b * 0.34 + rsp2 * 0.32) * r_dist_n) * r_gust * r_macro * s_ww_detail * r_wind * 0.92;
			vec3 rgw = vec3(rg.x, 0.0, rg.y);
			vec2 rg_s = vec2(dot(rgw, v_side), dot(rgw, v_tan));
			sl += rg_s;
			wind_sl += rg_s * 1.15;
			s_wind_rough = max(s_wind_rough, clamp(r_macro * r_gust * r_wind * 0.65, 0.0, 1.5));
		}
	}
#endif
	// player ripples bend the normal everywhere inside the ripple grid (their slope is along
	// world x and z: turned into the surface's own axes, or a wake is lit from the wrong side
	// wherever the river does not run along z)
	vec3 rip = ripple_sample(v_world.xz);
	vec3 rip_w = vec3(rip.y, 0.0, rip.z);
	sl += vec2(dot(rip_w, v_side), dot(rip_w, v_tan)) * 2.0;
	// --- rain: rings where the drops land, and a pelted, matte surface --------
	// A drizzle leaves a smooth surface with a wide ring here and there. The
	// harder it rains the more small, short-lived rings crowd in, until single
	// ones are lost and the water is just rough.
	float rain_w = 0.0;
	float rain_rough = 0.0;
	if (flowing_water_rain > 0.001) {
		float rain = flowing_water_rain;
		// not on a falling sheet; in white water the rings are lost in the churn
		rain_w = (1.0 - fall) * step(v_fall_t, 0.001) * (1.0 - smoothstep(1.5, 3.5, speed));
		vec2 mx = dFdx(v_metric);
		vec2 my = dFdy(v_metric);
		// (seen at a slant a pixel is long and narrow: between the two)
		float px = sqrt(length(mx) * length(my));
		// rain falls in gusts: how hard it comes down drifts over the water
		float gust = mix(0.6, 1.25, smoothstep(0.3, 0.7,
			textureLod(noise_tex, v_world.xz * 0.045 + TIME * vec2(0.013, 0.008), 3.0).b));
		// where the rings are too fine to draw, their sum: a fine chop, two
		// noise reads running against each other so it boils instead of sliding
		float chop_w = rain_w * rain * gust * (1.0 - smoothstep(0.03, 0.09, px));
#ifdef RAIN_LAYERS
		chop_w *= mix(0.3, 1.0, smoothstep(0.004, 0.015, px));
#endif
		if (chop_w > 0.01) {
			vec2 c1 = texture(noise_tex, v_metric * 3.1 + vec2(TIME * 0.67, TIME * 0.41)).rg - 0.5;
			vec2 c2 = texture(noise_tex, v_metric * 4.3 - vec2(TIME * 0.59, -TIME * 0.71)).rg - 0.5;
			sl += (c1 + c2) * 0.4 * chop_w;
		}
#ifdef RAIN_LAYERS
		if (rain_w > 0.01 && px < 0.03) {
			vec2 rr = rain_layer(v_metric, flow, vec2(0.946, 0.326), 0.37, 0.0,
				min(rain * 1.6, 0.9) * gust, px);
#if RAIN_LAYERS >= 2
			rr += rain_layer(v_metric + vec2(3.7, 1.9), flow, vec2(0.438, -0.899), 0.2, 0.41,
				smoothstep(0.1, 0.9, rain) * gust, px);
#endif
#if RAIN_LAYERS >= 3
			rr += rain_layer(v_metric + vec2(0.17, 7.29), flow, vec2(-0.682, 0.731), 0.68, 0.73,
				// (wide rings live long: a current would pull them out of shape)
				min(rain * 2.5, 0.7) * gust * (1.0 - smoothstep(0.2, 0.7, speed)), px);
#endif
#if RAIN_LAYERS >= 4
			rr += rain_layer(v_metric + vec2(5.1, 2.3), flow, vec2(0.829, 0.559), 0.12, 0.19,
				smoothstep(0.35, 1.0, rain) * gust, px);
#endif
			// (where several meet, no steeper than water stands)
			sl += rr * rain_w * min(1.0, 0.6 / max(length(rr), 1e-4));
		}
#endif
		// (up close the rings themselves break the mirror image up)
		rain_rough = rain_w * rain * mix(0.35, 1.0, smoothstep(0.004, 0.02, px));
	}
	// foam is a mat of bubbles: it loses the mirror-smooth wavelets but
	// keeps a lumpy surface of its own
	sl = mix(sl, detail_slope * 0.9 + (bub.ba - 0.5) * 1.0 * bub_w, foam * 0.7);

	vec3 n_world = normalize(v_norm0 - v_side * sl.x - v_tan * sl.y);
	// seen from below: flip. Which side is seen is a property of the surface
	// as drawn, waves included: an eye just above the water looks at the
	// near slope of a crest that stands higher than the eye, and that is
	// still the top of the water.
	vec3 n_face = normalize(cross(dFdx(v_world), dFdy(v_world)));
	if (dot(n_face, v_norm0) < 0.0) {
		n_face = -n_face;
	}
	bool from_below = dot(view_dir, n_face) < 0.0;
	if (has_volume) {
		// (where the columns of a thick fall bend apart its mesh normal can lie
		// along the surface and tells nothing: the triangle itself knows. The
		// outsides of the river's meshes are wound as back faces)
		from_below = FRONT_FACING;
	}
	if (from_below) {
		n_world = -n_world;
	} else if (v_fall_t < 0.001 && !has_volume) {
		// A wave face turned from the eye cannot be seen, but a painted slope steeper than the
		// mesh is drawn all the same: it mirrored what lies under the horizon, took a Fresnel of
		// 1 (the water's own colour gone) and was a black gash. Lift the mirrored ray back to the
		// horizon, softly, and tilt the normal to match.
		vec3 up_ray = reflect(-view_dir, n_world);
		float sunk = 0.06 - dot(up_ray, v_norm0);
		up_ray += v_norm0 * 0.5 * (sunk + sqrt(sunk * sunk + 0.0025));
		n_world = normalize(view_dir + normalize(up_ray));
	}
	float ndv = max(dot(n_world, view_dir), 0.02);
#ifdef NEXTGEN
	vec3 s_cam_up = vec3(INV_VIEW_MATRIX[1].xyz);
	float fresnel_unpol = nextgen_film_fresnel(view_dir, n_world, max(baked_depth, 0.02), 0.0, s_cam_up);
	float fresnel = nextgen_film_fresnel(view_dir, n_world, max(baked_depth, 0.02), s_polarizer, s_cam_up);
	float s_pol_ratio = fresnel / max(fresnel_unpol, 1e-4);
#else
	float fresnel = 0.02 + 0.98 * pow(1.0 - ndv, 5.0);
#endif
	// from under water, beyond the critical angle the surface is a mirror of
	// the water below (total internal reflection); inside it is a window
	float tir = from_below ? 1.0 - smoothstep(0.6, 0.72, ndv) : 0.0;

	// --- water thickness -------------------------------------------------------
	float frag_depth_lin = -VERTEX.z;
#ifdef USE_DEPTH_BUFFER
	float d_raw = texture(depth_tex, SCREEN_UV).x;
	vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, DEPTH_TO_NDC(d_raw));
	vec4 vpos = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
	float scene_depth_lin = -vpos.z / vpos.w;
	float thick_view = scene_depth_lin - frag_depth_lin;
	// far away the depth buffer loses precision: fall back to the baked depth
	float far_w = smoothstep(60.0, 120.0, dist);
	float thickness = mix(max(thick_view, 0.0), baked_depth / max(ndv, 0.35), far_w);
	// the light path through water is bounded by the real depth: grazing
	// views must not turn a shallow stream opaque
	thickness = min(thickness, baked_depth * 3.0 + 0.15);
#else
	float thickness = baked_depth / max(ndv, 0.35);
#endif
#ifdef USE_DEPTH_BUFFER
	// The shoreline is where the surface meets the ground, and the depth
	// buffer knows exactly where that is. The view ray's run through the
	// water times the sine of its angle to the surface is the height of
	// water over the point where it lands: zero right at the waterline,
	// whatever the angle, so the water reaches the bank at eye level too
	// (a shoreline taken from the baked grid stops a cell short of it and
	// leaves a dry strip). Only a few centimetres of fade: soft, no gap.
	float ray_len = max(thick_view, 0.0) * dist / max(frag_depth_lin, 1e-3);
	float column = ray_len * abs(dot(view_dir, v_norm0));
	column = mix(column, baked_depth, far_w);
	// where the bake found the ground well above the water there is none,
	// whatever lies behind (the side of a ribbon over a low bank)
	column = min(column, baked_depth + 0.12);
	float edge = smoothstep(0.0, 0.03, column);
	if (v_fall_t > 0.001 || has_volume) {
		// a falling sheet has no bed under it: only its own thickness
		edge = smoothstep(0.0, 0.04, min(thickness, baked_depth + 0.5));
	}
	edge *= v_fade;
#else
	// without the depth buffer the shoreline comes from the baked grid; it
	// interpolates to zero at the waterline, so fade over the last few
	// centimetres of depth only
	float edge = smoothstep(0.0, 0.05, baked_depth) * v_fade;
#endif
	// Seen from below by a camera that is not in this water (standing under
	// a ledge the river runs along, looking up at its brink): no deeper water
	// column to look into, just a thin layer seen from behind.
	bool outside_below = from_below && v_fall_t < 0.001 && !has_volume
		&& v_world.y - cam_pos.y > baked_depth + 0.35;
	if (outside_below) {
		thickness = min(thickness, baked_depth * 0.5);
	}
	// in the air the light only crosses the sheet itself: a falling sheet is
	// as clear as it is thin, not the colour of the river it came from
	// (only once it has fallen a while: over the brink it is still the river,
	// as deep and as coloured as it was a step upstream - no seam there)
	thickness = mix(thickness, min(thickness, baked_depth), smoothstep(0.2, 0.75, v_fall_t));
	if (fade_out_len_m > 0.001) {
		// (gone, not only clear: the surface writes depth and would cut a hole in the water under it)
		if (v_metric.y > fade_out_start_m + fade_out_len_m) {
			discard;
		}
		edge *= 1.0 - clamp((v_metric.y - fade_out_start_m) / fade_out_len_m, 0.0, 1.0);
	}
	if (fade_in_len_m > 0.001) {
		edge *= clamp(v_metric.y / fade_in_len_m, 0.0, 1.0);
	}

	// --- suspended sediment -------------------------------------------------------
	// silt scatters light: visibility falls off exponentially with the path
	// through the water, in clouds that drift with the current
	float turb = clamp(s_turbidity + flowing_water_turbidity, 0.0, 1.0);
	// runoff brings its own mud: the more of the turbidity is storm, the
	// more the sediment takes the storm colour
	s_sediment = mix(s_sediment, flowing_water_storm_color, flowing_water_turbidity / max(s_turbidity + flowing_water_turbidity, 0.001));
	turb = clamp(turb * mix(1.0, 0.5 + d1.b, s_turb_var), 0.0, 1.0);
	float sigma_sed = turb * turb * 7.0 + turb * 0.7;
	float t_sed = exp(-sigma_sed * thickness);

	// --- transmitted scene (refraction) ----------------------------------------
#ifdef USE_SCREEN_TEXTURE
	vec2 ruv = SCREEN_UV;
#if defined(REFRACTION_FULL) || defined(REFRACTION_SIMPLE)
#if defined(NEXTGEN) && defined(REFRACTION_FULL) && defined(USE_DEPTH_BUFFER)
	// Shallow-safe 3D Snell-refracted bed ray; skip on abyssal/far water where bed is invisible
	if (baked_depth < 14.0 && dist < 95.0) {
		vec2 sl_refr = v_wave_slope + detail_slope * rough_amp * 0.45 + rip.yz * 1.4;
		vec3 n_refr = normalize(v_norm0 - v_side * sl_refr.x - v_tan * sl_refr.y);
		if (from_below) {
			n_refr = -n_refr;
		}
		vec3 s_view_n = normalize((VIEW_MATRIX * vec4(n_refr, 0.0)).xyz);
		vec3 s_view_ray = refract(normalize(VERTEX), s_view_n, 0.7502);
		vec4 s_bed_hit = nextgen_bed_ray(SCREEN_UV, VERTEX, s_view_ray, frag_depth_lin, baked_depth, s_refraction, PROJECTION_MATRIX, INV_PROJECTION_MATRIX, depth_tex);
		ruv = s_bed_hit.xy;
		thickness = min(thickness, max(s_bed_hit.z, baked_depth * 0.25));
	}
#else
	// The bed seen through a tilted surface shifts by about the water
	// thickness times the slope (times 1 - 1/n); on screen that is metres
	// over the height the view covers at this distance. (A fixed screen
	// offset smeared objects standing in the water into jagged streaks.)
	// 0.025, not the physical 0.25: the fine ripples of the wave maps are
	// sharper than real ones, more tears the pebbles on the bed into flakes.
	// abs(): Forward+ flips y, PROJECTION_MATRIX[1][1] is negative there.
	float view_m = 2.0 * dist / max(abs(PROJECTION_MATRIX[1][1]), 0.1);
	vec2 roff = clamp(sl, vec2(-1.0), vec2(1.0)) * 0.025 * s_refraction * min(thickness, 1.2) / max(view_m, 0.5);
	roff = clamp(roff, vec2(-0.03), vec2(0.03));
	ruv = SCREEN_UV + roff;
#ifdef REFRACTION_FULL
	// if the refracted sample is in front of the water, an object above the
	// surface would smear into it: fall back to the straight sample
	float rd_raw = texture(depth_tex, ruv).x;
	vec4 rpos = INV_PROJECTION_MATRIX * vec4(ruv * 2.0 - 1.0, DEPTH_TO_NDC(rd_raw), 1.0);
	float r_depth_lin = -rpos.z / rpos.w;
	if (r_depth_lin < frag_depth_lin - 0.02) {
		ruv = SCREEN_UV;
	}
#endif
#endif
#endif
	// turbid water blurs what is behind it: read a lower mip
	float blur_lod = clamp((1.0 - t_sed) * 5.0 + thickness * (1.0 - s_clarity) * 2.0 + aer * 2.5, 0.0, 5.0);
#ifdef NEXTGEN
	// Blend smoothly into the exact far-LOD deep-water colour before ~140 m switch (skip screen fetch past 125 m)
	float s_far_abyss = mix(1.0, 0.16, smoothstep(2.0, 22.0, baked_depth) * t_sed);
	vec3 s_far_bed = mix(s_scatter * s_far_abyss, s_sediment * mix(1.0, 0.45, smoothstep(4.0, 25.0, baked_depth)), 1.0 - t_sed);
	float s_lod_end = max(vertex_wave_max_dist * 1.4 + 32.0, 52.0);
	float s_far_mix = smoothstep(s_lod_end * 0.48, s_lod_end, dist);
	vec3 scene_refr = s_far_mix >= 0.999
		? s_far_bed
		: mix(SCREEN_TO_LINEAR(textureLod(screen_tex, ruv, blur_lod).rgb), s_far_bed, s_far_mix);
#else
	vec3 scene_refr = SCREEN_TO_LINEAR(textureLod(screen_tex, ruv, blur_lod).rgb);
#endif
#else
#ifdef NEXTGEN
	float s_far_abyss = mix(1.0, 0.16, smoothstep(2.0, 22.0, baked_depth) * t_sed);
	vec3 scene_refr = mix(s_scatter * s_far_abyss, s_sediment * mix(1.0, 0.45, smoothstep(4.0, 25.0, baked_depth)), 1.0 - t_sed);
#else
	vec3 scene_refr = s_scatter;
#endif
#endif

	// --- debug views -------------------------------------------------------------
	if (debug_view > 0) {
		vec3 dbg;
		if (debug_view == 1) {
			dbg = speed_ramp(clamp(speed / 5.0, 0.0, 1.0)) * (0.75 + 0.5 * pattern);
		} else if (debug_view == 2) {
			dbg = mix(vec3(0.03, 0.07, 0.09), vec3(1.0), mask) + vec3(0.0, 0.25, 0.25) * aer * (1.0 - mask);
		} else {
			dbg = mix(vec3(0.85, 0.95, 0.90), vec3(0.02, 0.12, 0.40), clamp(baked_depth / 1.3, 0.0, 1.0));
		}
		ALBEDO = vec3(0.0);
		ROUGHNESS = 1.0;
		SPECULAR = 0.0;
		EMISSION = LINEAR_TO_OUT(dbg);
		ALPHA = edge > 0.02 ? 1.0 : 0.0;
		NORMAL = (VIEW_MATRIX * vec4(v_norm0, 0.0)).xyz;
	} else {
		// --- water colour ----------------------------------------------------------
		float absorb_scale = mix(4.0, 1.0, s_clarity);
		// the colour daylight takes on a short way through this water (and
		// its silt): what bubbles under and between the foam are lit with.
		// Foam and aerated water take their tint from here, never from a
		// fixed blue, so they sit in every water from peat to glacier milk.
		vec3 path_col = exp(-s_absorption * absorb_scale * 0.4);
		vec3 sed_hue = s_sediment / max(max(s_sediment.r, max(s_sediment.g, s_sediment.b)), 1e-3);
		path_col *= mix(vec3(1.0), sed_hue, (1.0 - t_sed) * 0.7);
		vec3 water_hue = path_col / max(max(path_col.r, max(path_col.g, path_col.b)), 1e-3);
#ifdef USE_SCREEN_TEXTURE
		// Shade under water. Whatever lies in shadow under the surface (a
		// rock's underside, the shadow it casts on the bed) was lit by the
		// renderer with sky ambient only, so it comes through navy blue. Under
		// real water that shade is filled by light the water scatters: it has
		// the water's colour, like the lit bed beside it. Re-tint the dark
		// part of the transmitted scene, keeping its brightness.
		if (!from_below && v_fall_t < 0.001) {
			float r_lum = dot(scene_refr, vec3(0.3, 0.59, 0.11));
			// (only as far as there is water to tint it: over a hand's depth a dark wet bank took
			// the water's hue and drew a turquoise line along the shore)
			float shade_w = (1.0 - smoothstep(0.06, 0.25, r_lum)) * smoothstep(0.05, 0.7, thickness);
			vec3 hue_l = water_hue / max(dot(water_hue, vec3(0.3, 0.59, 0.11)), 1e-3);
			scene_refr = mix(scene_refr, hue_l * r_lum, shade_w * 0.95);
		}
#endif
		// bubbles carried under the surface below rapids and falls
		float bubbles = clamp(aer * 0.9, 0.0, 1.0);
		vec3 transmit = exp(-s_absorption * thickness * absorb_scale) * t_sed
			* (1.0 - 0.8 * bubbles * clamp(thickness * 2.0, 0.0, 1.0));
#ifdef STYLIZED
		if (s_bands >= 1.0) {
			// banded depth colour: quantize the transmission
			float t_lum = dot(transmit, vec3(0.333));
			float q = floor(t_lum * s_bands + 0.5) / s_bands;
			transmit *= (t_lum > 0.001 ? q / t_lum : 0.0);
		}
		if (style_use_depth_gradient > 0.5) {
			float gt = clamp(thickness / 3.0, 0.0, 1.0);
			if (s_bands >= 1.0) {
				gt = floor(gt * s_bands + 0.5) / s_bands;
			}
			vec3 grad = texture(style_depth_gradient, vec2(gt, 0.5)).rgb;
			transmit = mix(transmit, 1.0 - gt * (1.0 - grad), 0.85);
		}
#endif
		// what comes back out of the water: its own colour, the sediment
		// where the path is long enough to hit it, pale where it is aerated
		vec3 scatter = mix(s_scatter, s_sediment, 1.0 - t_sed);
		scatter = mix(scatter, path_col * 0.62, bubbles * 0.7);

#if defined(USE_DEPTH_BUFFER) && defined(USE_SCREEN_TEXTURE)
		// --- caustics: light focused onto whatever lies under the water --------
		// drawn here, from the depth buffer, so every material receives them
#ifdef NEXTGEN
		if (s_caustics > 0.001 && !from_below && dist < 76.0 && baked_depth < 10.0 && t_sed > 0.06) {
#else
		if (s_caustics > 0.001 && !from_below) {
#endif
			vec3 bed = (INV_VIEW_MATRIX * vec4(vpos.xyz / vpos.w, 1.0)).xyz;
			float column = v_world.y - bed.y;
			if (column > 0.02) {
				// The light network is cast by the surface onto what lies
				// below: it lands on ground facing up, not on the side of a
				// leg, a log or a rock face, where a straight-down projection
				// draws it as vertical streaks. The receiver's slope comes
				// from the depth buffer.
				vec3 bed_n = normalize(cross(dFdx(bed), dFdy(bed)));
				bed_n *= sign(bed_n.y + 1e-4);
				// a depth step (an object's silhouette) has no surface of its own
				float step_px = max(length(dFdx(bed)), length(dFdy(bed))) / max(dist * 0.002, 1e-4);
				float flat_w = smoothstep(0.45, 0.85, bed_n.y) * (1.0 - smoothstep(4.0, 12.0, step_px));
#ifdef NEXTGEN
				// Wave-coupled Jacobian caustics with subtle chromatic dispersion
				vec3 j_caus = nextgen_bed_focus(bed.xz, column, flow, speed, lake, wind_ripple_strength / 0.4,
					s_sun_l, s_caustics_size, TIME, dist, bed_n.y, step_px);
				scene_refr *= mix(vec3(1.0), j_caus, clamp(s_caustics * t_sed * t_sed, 0.0, 1.5));
#else
				vec2 cuv = bed.xz * (1.0 / max(s_caustics_size, 0.1));
				float c1 = texture(noise_tex, cuv + TIME * vec2(0.021, 0.14)).a;
#ifdef CAUSTICS_FULL
				float c2 = texture(noise_tex, cuv * 1.29 - TIME * vec2(0.035, -0.09)).a;
				float caus = pow(clamp(min(c1, c2) * 1.6, 0.0, 1.0), 3.0) * 1.5;
#else
				float caus = pow(clamp(c1 * 1.2, 0.0, 1.0), 5.0) * 1.2;
#endif
				// sharpest a hand's depth down, fading in the deep and in silt
				float focus = smoothstep(0.02, 0.22, column) * exp(-column * 0.5) * t_sed * t_sed * flat_w;
				// focused light is taken from the gaps between the lines: the
				// bed gets a pattern, not a uniform brightening that burns out
				scene_refr *= 1.0 + (caus - 0.18) * s_caustics * focus * 0.8;
#endif
			}
		}
#endif


		// --- waterfalls -------------------------------------------------------------
		// A fall is the same river, only faster, and its speed comes from the
		// bake. What changes is that the water is now a sheet in the air:
		//  - it has two surfaces (v_shell) and a thickness (the baked depth);
		//  - it is clear where it leaves the lip unbroken, and turns white as
		//    it takes in air a short way down;
		//  - its white water has the structure of falling water - curtains,
		//    strands, fibres, surges - from the fall texture, scrolled along
		//    "time since the lip" so it accelerates with the water;
		//  - it tears into separate strands lower down, and a rock in its
		//    path leaves a gap below it.
		// The river does not stop at the brink: its surface, its colour and
		// its foam carry on over the edge and only give way to the look of
		// falling water as the sheet whitens - there must be no line where
		// the ground ends.
		float fall_amt = max(fall, smoothstep(0.02, 0.4, v_fall_t));
		float fall_cover = 1.0;
		float fall_white = 0.0;
		float fall_dens = 1.0;
		float lower = 1.0 - v_shell;
		float flank = 0.0;
		float side_cover = 0.0;
		if (fall_amt > 0.001 || has_volume) {
			// The texture rides with the water: its coordinate down the fall
			// is the moment the water left the lip (time of flight minus
			// now), so a feature keeps its place in the water and is
			// stretched as the water accelerates - slow and compact at the
			// lip, long fast streaks lower down.
			// (the lower surface runs slightly behind the upper one: parallax)
			float ft = (v_flight.x - TIME * (1.0 - 0.08 * lower)) * FALL_TEX_RATE;
			// columns wander apart as they fall (v_wander, from the vertices)
			vec2 fuv = vec2((v_metric.x + v_wander) * 0.29 + lower * 0.43, ft);
			vec4 f1 = texture(fall_tex, fuv);
			vec4 f2 = texture(fall_tex, fuv * vec2(2.3, 1.7) + vec2(0.37, 0.21));
			// strands inside surges
			fall_dens = clamp((f1.b * 0.65 + f2.b * 0.35) * (0.5 + 1.0 * f1.g), 0.0, 1.0);
			// Thin water breaks up first. The bake gives the sheet's thickness
			// and speed; their product is the water passing per metre of
			// width, and it runs out toward the sides of the fall. There the
			// sheet frays: a whole film at the lip, then strands, then drops.
			float q = has_volume ? v_volume.x : baked_depth * speed;
			float thin = 1.0 - smoothstep(0.015, 0.2, q);
			float side_thin = 1.0 - smoothstep(0.0, 0.12, min(UV.x, 1.0 - UV.x));
			// (the side of a thick body is a wall of water, not a torn edge)
			float fill = 0.0;
			if (has_volume && (fall_volume & FALL_BREAKUP) != 0) {
				fill = smoothstep(0.02, 0.2, v_volume.z + 0.25 * v_volume.w);
				side_thin *= 1.0 - 0.85 * fill;
			}
			thin = max(thin, side_thin);
			float t_down = smoothstep(0.03, 0.6, broken);
			// drops: fine grain that is cut into beads along the fall
			vec4 f3 = texture(fall_tex, fuv * vec2(3.1, 2.6) + vec2(0.11, 0.57));
			float beads = clamp(f3.b * 1.5 - 0.1, 0.0, 1.0) * smoothstep(0.25, 0.6, f2.g + (f3.a - 0.5) * 0.5);
			float edge_dens = mix(fall_dens, beads, 0.7 * t_down);
			float dens_c = mix(fall_dens, edge_dens, thin);
			// whole at the top, torn into strands and drops lower down
			float er = mix(-0.3, 0.36, smoothstep(0.22, 1.0, broken)) + thin * mix(0.1, 0.62, t_down);
			// torn water still hides what is behind it when there is enough
			// of it: strands in front of strands
			if (has_volume && (fall_volume & FALL_BREAKUP) != 0) {
				// and a trickle thins to a veil of strands and drops, but
				// does not vanish on the way down
				er = mix(min(er, 0.42), -0.3, fill * 0.9);
			}
			fall_cover = smoothstep(er, er + mix(0.24, 0.12, thin), dens_c + 0.06);
			fall_dens = mix(fall_dens, dens_c, thin * 0.6);
			// (a rock parts the sheet below it; on the brink itself the water
			// still closes round the rock, so the gap opens on the way down)
			// (not with a volume: such a fall closes again below the rock, and
			// comes down elsewhere than the baked rows, whose wakes would cut
			// square holes in it)
			if (!has_volume) {
				fall_cover *= 1.0 - 0.96 * smoothstep(0.05, 0.4, ax.b) * smoothstep(0.08, 0.4, v_fall_t);
			}
			// unbroken and clear at the lip, aerated white after a short fall
			// (thin water between the strands stays translucent: you see the
			// rock through it)
			fall_white = smoothstep(0.0, 0.32, broken) * mix(smoothstep(0.22, 0.72, fall_dens), 1.0, fill * 0.4);
			if ((fall_volume & FALL_ROPES) != 0 && has_volume) {
				// the same pattern again at the size of the ropes: big water
				// falls in big lumps, with the fine strands on them
				vec4 fr = texture(fall_tex, vec2((v_metric.x + v_wander) * 0.16 / fall_rope_size + 0.61, ft * 0.8 + 0.13 * lower));
				float lumps = fr.b * 0.6 + fr.g * 0.4;
				fall_dens = clamp(mix(fall_dens, fall_dens * 0.55 + lumps * 0.6, 0.8 * fill)
					+ (v_rope.x - 0.5) * 0.3, 0.0, 1.0);
				// (the fine strands on the ropes keep them from looking like cloth)
				sl.x += v_rope.y * 0.7 + (f2.r - 0.5) * 1.1;
			}
			// The back of a thick body has just been dragged over the rock, and
			// its sides over the banks: both are torn white from the brink on,
			// while the middle of its front is still clear. (Left clear, the
			// body looks hollow from the side: glass with the cliff in it.)
			if (has_volume && (fall_volume & FALL_BREAKUP) != 0) {
				float heavy = smoothstep(0.3, 0.9, fall_rope_size);
				// (the sides are where the flow runs out, against its mean, which
				// is what the ropes are sized by: see WaterRiver._rope_size)
				float q_mean = pow(fall_rope_size / 1.3, 2.5);
				flank = heavy * max(lower, 1.0 - smoothstep(0.3, 0.95, v_volume.x / q_mean));
				// (and so is the inside of its front, where an eye beside the
				// fall looks in past the thin edge)
				if (from_below) {
					flank = heavy;
				}
				if (flank * lower > 0.01) {
					// (at the brink the back spans the whole depth of the river
					// in a moment of flight: its strands run straight down)
					vec2 buv = vec2((v_world.x + v_world.z) * 0.33, -v_world.y * 0.22 - TIME * FALL_TEX_RATE * 0.5);
					vec4 b1 = texture(fall_tex, buv);
					vec4 b2 = texture(fall_tex, buv * vec2(2.7, 1.6) + vec2(0.37, 0.21));
					fall_dens = mix(fall_dens, clamp(b1.b * 0.5 + b2.b * 0.5 + (b1.g - 0.5) * 0.4, 0.0, 1.0),
						exp(-v_flight.z * 1.2) * lower * flank);
				}
				float torn_w = flank * max(lower, smoothstep(-0.02, 0.02, v_fall_t));
				fall_white = max(fall_white, torn_w * mix(0.75, 1.0, smoothstep(0.15, 0.6, fall_dens)));
				side_cover = torn_w;
				fall_cover = max(fall_cover, side_cover);
			}
			// Its foot is not a sheet any more: where it hits the pool the
			// water explodes into a boiling wall of white that hides the
			// line where the sheet meets the surface. The boil's top edge is
			// ragged and heaves (clumps rising and falling on their own
			// clock, not riding down with the water).
			// (metres above the pool: fallen = drop * progress^2)
			float above = v_flight.z * (1.0 / max(v_fall_t * v_fall_t, 0.01) - 1.0);
			// (only the last metre or so of the sheet can boil: the rest
			// skips the two reads)
			// (the harder the water lands the higher it boils)
			float hard = 1.0;
			if (has_volume && (fall_volume & FALL_IMPACT) != 0) {
				hard = clamp(pow(v_volume.x * (above + v_flight.z) * 0.5, 0.35), 0.4, 3.0);
			}
			if ((above < 1.2 * hard && v_fall_t > 0.5) || v_plunge > 0.001) {
				vec4 fb1 = texture(fall_tex, vec2(v_metric.x * 0.23 + 0.13, above * 0.21 + TIME * 0.09));
				vec4 fb2 = texture(fall_tex, vec2(v_metric.x * 0.53 + 0.57, above * 0.47 + TIME * 0.23));
				float heave = (fb1.g - 0.5) * 0.5 + (fb2.g - 0.5) * 0.3;
				// (v_plunge: the strip where the sheet's foot meets the pool,
				// whose fall progress blends back to 0, is all boil)
				float boil = max((1.0 - smoothstep(0.2, 0.75, above / hard + heave)) * smoothstep(0.5, 0.8, v_fall_t) * fall_amt,
					smoothstep(0.3, 0.8, v_plunge));
				float boil_d = clamp(fb1.g * 0.5 + fb2.b * 0.5 + 0.2, 0.0, 1.0);
				fall_cover = mix(fall_cover, max(smoothstep(0.15, 0.45, boil_d), max(fill, side_cover)), boil);
				fall_white = mix(fall_white, smoothstep(0.1, 0.6, boil_d), boil);
				fall_dens = mix(fall_dens, boil_d, boil);
			}
			// A body in the fall (WaterFallHits): the water it catches runs
			// off its sides, so a gap opens below it with a thicker rope of
			// white water down each side; both travel down with the water.
			if (fall_hit_on > 0.5 && v_flight.x > 0.0 && v_metric.y > fall_hit_s.x && v_metric.y < fall_hit_s.y) {
				float hr = fall_hit_head + v_flight.x / fall_hit_dt;
				if (hr - fall_hit_head < fall_hit_rows - 2.0) {
					vec3 hit = texture(fall_hit_tex, vec2(UV.x, (hr + 0.5) / fall_hit_rows)).rgb;
					// (flux, 1 = the undisturbed fall)
					float q = hit.r * (255.0 / 128.0);
					float lack = 1.0 - min(q, 1.0);
					float more = smoothstep(0.08, 0.9, q - 1.0);
					// ragged: the gap's edge is the sheet's own strands
					float torn = smoothstep(0.2, 0.8, lack + (fall_dens - 0.5) * 0.8) * smoothstep(0.02, 0.2, lack);
					fall_cover *= 1.0 - torn;
					// the ropes: more water is a full, dense, white sheet
					// (its strands still show: it is not a painted stripe)
					float rope = more * (0.75 + 0.25 * smoothstep(0.2, 0.6, fall_dens));
					fall_cover = mix(fall_cover, 1.0, rope);
					fall_dens = mix(fall_dens, 0.7 + 0.3 * fall_dens, rope);
					fall_white = max(fall_white, rope * 0.92);
					// torn water is white, where there is water at all
					float rim = hit.g * smoothstep(0.1, 0.5, q) * smoothstep(0.25, 0.65, fall_dens + 0.15);
					fall_white = max(fall_white, rim * 0.9);
					fall_dens = max(fall_dens, rim);
				}
			}
			// a little relief across the fall, for the light to catch
			sl.x += (f1.r - 0.5) * 1.5 * fall_amt;
			n_world = normalize(v_norm0 - v_side * sl.x - v_tan * sl.y);
			if (from_below) {
				n_world = -n_world;
			}
			// (the back is bent too tightly to be lit by its own normals, and
			// white water is lit through: it takes the light that falls on the
			// front, a little from its own side. Lit from behind alone it
			// would only get the sky, and be blue)
			vec3 flank_n = -v_norm0 - v_side * clamp((UV.x - 0.5) * 5.0, -1.0, 1.0) * 0.35 + vec3(0.0, 0.4, 0.0);
			n_world = normalize(mix(n_world, normalize(flank_n + v_side * (fall_dens - 0.5) * 0.5), flank * lower));
		}

		// --- compose through Godot's lighting --------------------------------------
		// in-scattered light is lit albedo; the refracted bed is emission
		vec3 albedo = scatter * (1.0 - transmit);
		vec3 emission = scene_refr * transmit * (1.0 - fresnel);
#ifdef NEXTGEN
		// Two-segment Beer-Lambert optics: lit/shadowed volume scattering goes to
		// ALBEDO; ONLY refracted bed radiance goes to EMISSION (no unlit milkiness).
		float s_drop = min(thickness * max(abs(view_dir.y), 0.35), baked_depth + 0.15);
		vec3 s_albedo, s_emission;
		nextgen_two_segment_optics(s_absorption, s_scatter, s_sediment, s_clarity,
			t_sed, thickness, s_drop, aer, scene_refr, n_world, view_dir, s_sun_l,
			s_nextgen_scatter, fresnel, dist, s_albedo, s_emission);
		albedo = s_albedo;
		emission = s_emission;
		if (!from_below && v_fall_t < 0.001) {
			float s_pockets = (d1.b - 0.5) * 1.4;
			vec4 s_aer = nextgen_aerated_subsurface(aer, v_plunge, thickness,
				n_world, s_sun_l, s_pockets, pattern, s_nextgen_scatter,
				path_col, water_hue, s_sediment, t_sed);
			albedo = mix(albedo, s_aer.rgb * (1.0 - fresnel), s_aer.a);
			emission *= (1.0 - s_aer.a * 0.55);
			// Subtle wave-trough self-occlusion on water before surface foam
			albedo *= 1.0 - 0.14 * clamp(length(sl) * 0.45, 0.0, 1.0);
			// Subtle dark meniscus contact shade along shallow edges and around boulders
			float s_contact = 1.0 - 0.14 * (1.0 - smoothstep(0.01, 0.08, s_drop));
			emission *= s_contact;
		}
		// Spiral foam streaks around an active WaterVortex funnel
		if (v_nextgen.z > 0.02) {
			float vf_n = texture(flow_streaks_tex, vec2(v_nextgen.w * 0.45, length(v_world.xz - flowing_water_vortex_pos.xy) * 0.22 - TIME * 0.18)).r;
			float v_foam = smoothstep(0.28, 0.72, vf_n + v_nextgen.z * 0.42) * v_nextgen.z;
			foam = max(foam, v_foam * 0.92);
			cover = max(cover, v_foam * 0.85);
		}
#endif
		// thin foam is a film of bubbles you can see through; only dense
		// foam is opaque. The fine layer gives it grain up close.
		float grain = smoothstep(0.15, 0.85, clamp((pattern - 0.4) * 1.8 + 0.5, 0.0, 1.0) * 0.45 + fine * 0.55);
		// up close the grain is the bubbles themselves: bright walls, the
		// darker film of the big ones
		grain = mix(grain, smoothstep(0.5, 1.0, bub.g), bub_w * 0.6);
		float foam_a = foam * mix(0.55, 0.96, smoothstep(0.15, 0.7, cover)) * mix(0.72, 1.0, grain) * v_fade;
#ifndef STYLIZED
		// a thin veil of bubbles lets the water show through it
		foam_a *= mix(0.62, 1.0, foam_thick);
#endif
		// white water is not paint: bubbles shade each other (neutral grey
		// grain), and thin lace is coloured by the water seen through it
		// while a dense mat is nearly the white of the bubbles
#ifdef STYLIZED
		float tint_k = s_foam_tint * 0.3;
#else
		float tint_k = s_foam_tint;
#endif
		float thin_foam = 1.0 - smoothstep(0.15, 0.8, cover);
#ifndef STYLIZED
		thin_foam = max(thin_foam, 1.0 - foam_thick);
#endif
		vec3 foam_body = mix(vec3(1.0), water_hue, tint_k * mix(0.3, 0.85, thin_foam) * mix(1.0, 0.6, grain));
		vec3 foam_col = s_foam_color * foam_body * mix(0.6, 0.88, grain);
#ifndef STYLIZED
		// volume: the light reaches the crest of a thick mass; a thin veil
		// and the hollows in a mat are lit through water, greyer and cooler
		foam_col *= mix(0.74, 1.04, foam_thick);
#endif
		// on a fall the white water is the aerated sheet, not surface foam:
		// dense curtains are bright, thin water between them greyer and more
		// the colour of the water, and the lower surface sits in the shade
		// of the upper one
		float sheet_d = smoothstep(0.3, 0.92, fall_dens);
		vec3 sheet_col = s_foam_color * mix(vec3(1.0), water_hue, tint_k * mix(0.75, 0.25, sheet_d)) * mix(0.52, 0.88, sheet_d);
		if (has_volume) {
			// light scatters through a thick body of white water: the hollows
			// between its strands are not as dark as holes in a thin sheet
			sheet_col = mix(sheet_col, s_foam_color * 0.86, 0.35 * smoothstep(0.05, 0.6, v_volume.w + v_volume.z));
		}
		sheet_col *= mix(1.0, 0.8, lower);
#ifdef FLOW_TEXTURES
		foam_col *= mix(1.0, mix(0.62, 1.1, smoothstep(0.45, 0.95, bub.g)), bub_w);
#elif defined(FOAM_BUBBLES) && !defined(STYLIZED)
		foam_col *= mix(1.0, clamp((bub.g - 0.86) * 3.0 + 0.96, 0.4, 1.06), bub_w);
#endif
		foam_col = mix(foam_col, sheet_col, max(fall_amt, flank * max(lower, smoothstep(-0.02, 0.02, v_fall_t))));
		foam_a = mix(foam_a, fall_white * 0.97, max(fall_amt, flank * max(lower, smoothstep(-0.02, 0.02, v_fall_t))));
#ifdef NEXTGEN
		if (!from_below && v_fall_t < 0.001) {
			// Advected close-range 3D foam bubble relief (locked to flow, zero static swim)
			foam_col = nextgen_close_foam_stack(foam_col, cover, foam_thick,
				streaks, n_world, v_side, v_tan, s_sun_l, dist, s_close_foam);
		}
#endif
		albedo = mix(albedo, foam_col, foam_a);
		emission *= 1.0 - foam_a;
		float rough = clamp(s_roughness + speed * 0.015, 0.0, 1.0);
#ifdef NEXTGEN
		// Cat's-paws micro-roughness up close + sub-pixel wave variance at distance (kills plastic aerial look)
		float s_dist_rough = smoothstep(45.0, 420.0, dist) * 0.22 * mix(0.28, 1.55, s_wind_rough);
		float s_gust_rough = 0.032 * smoothstep(0.45, 1.25, s_wind_rough);
		rough = clamp(rough + s_gust_rough + s_dist_rough, 0.0, 0.85);
#endif
		float spec = s_specular;
		if (s_sharp > 0.5) {
			rough = 0.03;
		}
		// rain: the pelted surface blurs what it mirrors
		rough = mix(rough, max(rough, 0.28), rain_rough);
		// a bubble mat scatters, it does not mirror: little sky in it (a
		// glossy foam picks up the blue of the sky and reads as a cold film)
		// (up close the bubble domes still catch small glints of the sun)
		rough = mix(rough, mix(0.95, 0.7, bub_w), foam_a);
		spec = mix(spec, mix(0.06, 0.12, bub_w), foam_a);
#ifdef NEXTGEN
		// Polarizer physically attenuates Godot's Sky IBL reflection too
		spec *= mix(1.0, s_pol_ratio, s_polarizer);
#endif
		// aerated water scatters light through itself: matte, lit softly from
		// both sides, no mirror in it
		float fall_a = fall_amt * foam_a;
		rough = mix(rough, 0.95, fall_a);
		spec = mix(spec, 0.08, fall_a);
#ifdef NEXTGEN
		vec3 s_crest_bl = vec3(0.0);
		if (!from_below && v_fall_t < 0.001) {
			s_crest_bl = nextgen_crest_light_through(n_world, view_dir, s_sun_l,
				v_nextgen.x, mask, fresnel, s_nextgen_scatter, water_hue, t_sed) * (1.0 - foam_a);
		}
		BACKLIGHT = vec3(0.28) * fall_a + s_crest_bl;
#else
		BACKLIGHT = vec3(0.28) * fall_a;
#endif
		// (they face the rock, not the sky: no blue mirror in them)
		spec *= 1.0 - flank;

		// (a falling sheet is seen from either side as what it is; the
		// under-water look only applies to a real water surface seen from below)
		// ... by a camera that is in that water
		if (from_below && !outside_below && v_fall_t < 0.001 && v_shell > 0.5) {
			// window: the world above, tinted; mirror: the water's own colour
			albedo = mix(albedo * 0.3, scatter * 0.6, tir);
			emission = mix(scene_refr * 0.9, scatter * 0.25, tir) * (1.0 - foam_a * 0.5);
#ifdef SSR
			// beyond the critical angle the surface is a mirror of what lies
			// under it: the bed and the rocks, dimmed by the water in between
			if (tir > 0.02) {
				vec3 n_mir = normalize((VIEW_MATRIX * vec4(-normalize(v_norm0 - v_side * sl.x * 0.18 - v_tan * sl.y * 0.18), 0.0)).xyz);
				float mir_jitter = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
				vec4 hit = water_mirror_below(VERTEX, n_mir, PROJECTION_MATRIX, INV_PROJECTION_MATRIX, mir_jitter);
				float k = hit.a * tir * tir * (1.0 - foam_a) * 0.6;
				albedo *= 1.0 - k;
				emission = mix(emission, hit.rgb * 0.45 + scatter * 0.1, k);
			}
#endif
			spec = 0.0;
			rough = 1.0;
		}
		ALBEDO = LINEAR_TO_OUT(albedo);
		ROUGHNESS = rough;
		SPECULAR = spec;
		// real alpha for the shore edge and junction fades: whatever is
		// drawn beneath (the pond under a river extension) shows through -
		// the screen texture only holds the opaque pass
		EMISSION = LINEAR_TO_OUT(emission);
		// (the sides of a falling sheet are faded by the mesh, through v_fade,
		// where the baked sheet runs out; fall_cover frays them)
		float in_air = smoothstep(0.0, 0.06, v_fall_t);
		// water that reaches the side of the ribbon has no bank to end at:
		// it thins out over the last hand's width instead of ending in a cut
		// (one cell's width at most: a wider fade would itself leave a
		// strip of missing water along a bank at the ribbon's side)
		float rim = smoothstep(0.0, 0.5 / 48.0, min(UV.x, 1.0 - UV.x));
		ALPHA = clamp(edge, 0.0, 1.0) * rim * mix(1.0, fall_cover, max(fall_amt, in_air))
			* mix(1.0, max(in_air, flank), lower) * (outside_below ? 0.4 : 1.0);
		NORMAL = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);
#if defined(SSR) || defined(NEXTGEN)
		// mirror the surroundings in smooth water (not in foam or falls)
		float mirror = (1.0 - foam_a) * (1.0 - fall_a) * (1.0 - smoothstep(0.25, 0.65, rough));
#ifdef FLOW_TEXTURES
		// torn water holds no image at all (and skips the march)
		mirror *= 1.0 - smoothstep(0.15, 0.6, torn);
#endif
		if (mirror > 0.02 && !from_below) {
			// a calmer normal for the mirror image keeps it readable
#ifdef NEXTGEN
			// Keep near (full) and far (FLOW_TEXTURES_FAR) reflection distortion matched
			vec2 sl_m = (v_wave_slope + wind_sl + swell * rough_amp * 0.45 + rip.yz * 1.5) * 0.25;
#elif defined(FLOW_TEXTURES)
			// (the painted chop is sharp: neighbouring rays would land all over
			// the bank and sparkle - only the long waves bend the image)
			vec2 sl_m = (v_wave_slope + wind_sl + swell * rough_amp * 0.7 + rip.yz * 2.0) * 0.3;
#else
			vec2 sl_m = sl * 0.35;
#endif
#ifdef NEXTGEN
			float plane_match = 0.0;
			vec3 refl_rgb = vec3(0.0);
			float refl_hit = 0.0;
#if CURRENT_RENDERER != RENDERER_COMPATIBILITY
			plane_match = flowing_water_mirror_plane.w
				* (1.0 - smoothstep(0.45, 2.20, abs(v_world.y - flowing_water_mirror_plane.y)));
			if (plane_match > 0.02) {
				vec2 edge_d = smoothstep(vec2(0.0), vec2(0.08), SCREEN_UV)
					* (1.0 - smoothstep(vec2(0.92), vec2(1.0), SCREEN_UV));
				vec3 n_mir_w = normalize(v_norm0 - v_side * sl_m.x - v_tan * sl_m.y);
				vec3 dn_v = (VIEW_MATRIX * vec4(n_mir_w - v_norm0, 0.0)).xyz;
				float shore_damp = smoothstep(0.06, 0.70, baked_depth);
				float dist_damp = mix(1.0, 0.45, smoothstep(10.0, 110.0, dist));
				vec2 m_dist = vec2(dn_v.x * 0.032, dn_v.y * 0.048) * shore_damp * dist_damp * edge_d;
				m_dist = clamp(m_dist, vec2(-0.032, -0.052), vec2(0.032, 0.052));
				vec2 m_uv = vec2(SCREEN_UV.x, 1.0 - SCREEN_UV.y) + m_dist;
				refl_rgb = nextgen_sample_mirror(m_uv, rough, dist);
				refl_hit = plane_match;
			}
#endif
#ifdef SSR
			if (plane_match < 0.15) {
				vec3 n_ssr = normalize((VIEW_MATRIX * vec4(normalize(v_norm0 - v_side * sl_m.x - v_tan * sl_m.y), 0.0)).xyz);
				vec3 n_geo = normalize((VIEW_MATRIX * vec4(v_norm0, 0.0)).xyz);
				vec4 hit = water_ssr(VERTEX, n_ssr, n_geo, PROJECTION_MATRIX, INV_PROJECTION_MATRIX);
				float ssr_w = (1.0 - plane_match) * hit.a;
				float denom = max(plane_match + ssr_w, 1e-4);
				refl_rgb = (refl_rgb * plane_match + hit.rgb * ssr_w) / denom;
				refl_hit = max(plane_match, hit.a);
			}
#endif
#if CURRENT_RENDERER != RENDERER_COMPATIBILITY
			// where neither has an image: banks and woods off the map of heights
			if (flowing_water_skyline_rect.z > 0.0 && refl_hit < 0.95 && fresnel > 0.03) {
				vec3 n_sky = normalize(v_norm0 - v_side * sl_m.x - v_tan * sl_m.y);
				vec4 land = water_skyline(v_world, reflect(-view_dir, n_sky),
					fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715)))));
				float land_w = (1.0 - refl_hit) * land.a;
				refl_rgb = (refl_rgb * refl_hit + land.rgb * land_w) / max(refl_hit + land_w, 1e-4);
				refl_hit += land_w;
			}
#endif
			if (refl_hit > 0.005) {
				float k = clamp(refl_hit * mirror, 0.0, 1.0);
				EMISSION = LINEAR_TO_OUT(emission + refl_rgb * fresnel * k);
				// where planar mirror / SSR supplies the reflection, avoid double sky IBL
				SPECULAR *= 1.0 - k * 0.90;
			}
#elif defined(SSR)
			vec3 n_ssr = normalize((VIEW_MATRIX * vec4(normalize(v_norm0 - v_side * sl_m.x - v_tan * sl_m.y), 0.0)).xyz);
			vec3 n_geo = normalize((VIEW_MATRIX * vec4(v_norm0, 0.0)).xyz);
			vec4 hit = water_ssr(VERTEX, n_ssr, n_geo, PROJECTION_MATRIX, INV_PROJECTION_MATRIX);
			float k = hit.a * mirror;
			EMISSION = LINEAR_TO_OUT(emission + hit.rgb * fresnel * k);
			// where the mirror image is, the sky is not
			SPECULAR *= 1.0 - k * 0.85;
#endif
		}
#endif
	}
}

#ifdef NEXTGEN
void light() {
	float ndl = max(dot(NORMAL, LIGHT), 0.0);
	float back_l = pow(clamp(dot(-VIEW, LIGHT), 0.0, 1.0), 2.5) * 0.72 + 0.28;
	DIFFUSE_LIGHT += (vec3(ndl) + BACKLIGHT * back_l) * ATTENUATION * LIGHT_COLOR / 3.14159265;

	float spec_v = SPECULAR_AMOUNT * 0.5;
	if ((spec_v > 0.00005 || ROUGHNESS < 0.85) && ndl > 0.0001) {
		float water_smooth = 1.0 - smoothstep(0.45, 0.82, ROUGHNESS);
		vec3 ggx = vec3(0.0);
		if (!LIGHT_IS_DIRECTIONAL || water_smooth < 0.999) {
			// Soft dielectric Schlick-GGX for point lights and rough foam highlights
			vec3 H = normalize(VIEW + LIGHT);
			float nh = max(dot(NORMAL, H), 0.0);
			float nv = max(dot(NORMAL, VIEW), 0.02);
			float hv = max(dot(H, VIEW), 0.0);
			float a = max(ROUGHNESS * ROUGHNESS, 0.002);
			float a2 = a * a;
			float denom = nh * nh * (a2 - 1.0) + 1.0;
			float D = a2 / max(1e-5, 3.14159265 * denom * denom);
			float f0 = 0.08 * spec_v;
			float F = f0 + (1.0 - f0) * pow(1.0 - hv, 5.0);
			ggx = vec3(min(8.0, D * F * 0.25 / max(0.1, nv * ndl))) * ndl;
		}

		if (LIGHT_IS_DIRECTIONAL && water_smooth > 0.01) {
			vec3 L_w = normalize((INV_VIEW_MATRIX * vec4(LIGHT, 0.0)).xyz);
			vec3 V_w = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
			vec3 N_w = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
			float dist = length(INV_VIEW_MATRIX[3].xyz - v_world);
			float blend_w = water_blend_w(v_metric.y);
			float s_glitter = mix(style_nextgen_glitter, style_b_nextgen_glitter, blend_w);
			float s_polarizer = mix(style_nextgen_polarizer, style_b_nextgen_polarizer, blend_w);
			bool lake = wind_ripple_strength > 0.001;
			vec3 cam_up = vec3(INV_VIEW_MATRIX[1].xyz);
			float px_m = max(0.012, dist * 0.0018);
			float n_var = 0.0012 + 0.00004 * min(dist, 200.0);
			float w_str = max(wind_ripple_strength / 0.4, 0.55);
			vec3 sun_s = nextgen_direct_sun_light(
				V_w, N_w, L_w, v_world.xz, ROUGHNESS, dist, lake,
				w_str,
				s_glitter, s_polarizer, cam_up,
				vec3(n_var, n_var, 0.0), vec2(px_m, 0.0), vec2(0.0, px_m),
				wind_dir, TIME
			);
			SPECULAR_LIGHT += mix(ggx, sun_s, water_smooth) * ATTENUATION * LIGHT_COLOR;
		} else {
			SPECULAR_LIGHT += ggx * ATTENUATION * LIGHT_COLOR;
		}
	}
}
#endif
