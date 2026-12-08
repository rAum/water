// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// Where a raindrop hits the water it throws up a thin jet and a few beads, a
// few centimetres high, gone in a quarter of a second (WaterRain). Like the
// rain itself there is no simulation: a splash's place and moment follow from
// its number, and the world water map says how high the water stands there
// (no water, no splash).
shader_type spatial;
render_mode skip_vertex_transform, blend_mix, depth_draw_never, cull_disabled,
	shadows_disabled, specular_disabled, diffuse_lambert_wrap;

global uniform sampler2D flowing_water_map : filter_linear, repeat_disable;
global uniform vec4 flowing_water_map_rect;
global uniform float flowing_water_map_base;

uniform vec4 rain_color : source_color = vec4(0.9, 0.93, 0.96, 0.3);
uniform float intensity = 1.0;
uniform float fall_time = 0.0;
uniform vec2 ahead = vec2(0.0);

varying float v_alpha;
varying float v_age;
varying vec3 v_rnd;

vec4 hash4(uint n) {
	uvec4 v = uvec4(n, n + 1u, n + 2u, n + 3u) * 1664525u + 1013904223u;
	v.x += v.y * v.w; v.y += v.z * v.x; v.z += v.x * v.y; v.w += v.y * v.z;
	v ^= v >> 16u;
	v.x += v.y * v.w; v.y += v.z * v.x; v.z += v.x * v.y; v.w += v.y * v.z;
	return vec4(v & uvec4(0xffffffu)) / 16777216.0;
}

void vertex() {
	vec4 own = hash4(uint(INSTANCE_ID) * 11u + 5u);
	float life = mix(0.16, 0.3, own.x);
	float cycle = fall_time / life + own.y * 64.0;
	v_age = fract(cycle);
	vec4 h = hash4(uint(INSTANCE_ID) * 4099u + uint(cycle) * 31u);
	v_rnd = h.zwx;

	float box = INSTANCE_ID % 2 == 0 ? 8.0 : 20.0;
	vec3 cam = CAMERA_POSITION_WORLD;
	vec2 centre = cam.xz + ahead * box * 0.32;
	vec2 in_box = fract(h.xy - centre / box) - 0.5;
	vec2 xz = centre + in_box * box;
	v_alpha = 1.0 - smoothstep(0.36, 0.5, length(in_box));

	vec2 uv = (xz - flowing_water_map_rect.xy) / flowing_water_map_rect.z;
	vec4 m = textureLod(flowing_water_map, uv, 0.0);
	vec2 flow = (m.rg - 0.5) * 16.0;
	bool wet = flowing_water_map_rect.w > 0.5 && m.b > 0.01 && m.a * 8.0 > 0.04
		&& uv.x > 0.0 && uv.y > 0.0 && uv.x < 1.0 && uv.y < 1.0
		&& dot(flow, flow) < 9.0;
	// few drops are big enough to throw much up, more of them in heavy rain
	float size = mix(0.018, 0.075, h.z * h.z * mix(0.35, 1.0, intensity));
	xz += flow * v_age * life;
	float y = (m.b - 2.0) * 2.0 + flowing_water_map_base;
	vec3 pos = (VIEW_MATRIX * vec4(xz.x, y, xz.y, 1.0)).xyz;
	float pixel = 2.0 * length(pos) / (abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y);
	// smaller than a few pixels: hold the size, fade instead of flickering
	float drawn = max(size, pixel * 7.0);
	v_alpha *= sqrt(size / drawn) * smoothstep(0.4, 1.0, length(pos));
	vec3 up = mat3(VIEW_MATRIX) * vec3(0.0, 1.0, 0.0);
	VERTEX = pos + vec3(VERTEX.x * drawn, 0.0, 0.0) + up * (VERTEX.y + 0.45) * drawn;
	if (!wet || v_alpha < 0.02) {
		VERTEX = vec3(0.0, 0.0, 1.0);
	}
	NORMAL = up;
}

float bead(vec2 p, vec2 c, float r) {
	return 1.0 - smoothstep(r * 0.4, r, length(p - c));
}

void fragment() {
	// x -0.5..0.5, y 0 at the water .. 1
	vec2 p = vec2(UV.x - 0.5, 1.0 - UV.y);
	float t = v_age;
	float arc = 4.0 * t * (1.0 - t);
	// the jet: a thin column that shoots up and falls back
	float top = arc * mix(0.35, 0.8, v_rnd.x);
	float jet = (1.0 - smoothstep(0.0, 0.09, abs(p.x + (v_rnd.y - 0.5) * 0.5 * p.y))) * (1.0 - smoothstep(top * 0.6, top + 0.02, p.y));
	// the crown round its foot, spreading as it sinks
	float lean = abs(p.x) - 0.06 - 0.2 * t - p.y * 0.5;
	float crown = (1.0 - smoothstep(0.0, 0.12, abs(lean)))
		* (1.0 - smoothstep(0.0, 0.45 * sqrt(t) + 0.02, p.y)) * (1.0 - smoothstep(0.1, 0.5, t));
	// and beads thrown out of it
	float s = v_rnd.y - 0.5;
	float beads = bead(p, vec2((0.35 + 0.3 * s) * t, 0.08 + arc * (0.55 + 0.3 * s)), 0.075)
		+ bead(p, vec2((-0.4 + 0.3 * s) * t, 0.08 + arc * (0.45 - 0.4 * s)), 0.065)
		+ bead(p, vec2(0.3 * s * t, 0.1 + arc * 0.8 * v_rnd.z), 0.055);
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	ALBEDO = rain_color.rgb * 1.22;   // (an sRGB value there: the same light)
#else
	ALBEDO = rain_color.rgb * 1.6;
#endif
	ROUGHNESS = 1.0;
	// (no hard foot: it rises out of the water)
	float foot = smoothstep(0.02, 0.3, p.y);
	ALPHA = clamp(jet * 0.55 * foot * step(0.45, v_rnd.z) * smoothstep(0.15, 0.35, t) + crown * 0.5 * foot + beads * 0.75, 0.0, 1.0) * v_alpha
		* (1.0 - t * t) * min(rain_color.a * 2.6, 1.0);
}
