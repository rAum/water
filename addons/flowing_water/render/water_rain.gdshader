// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// Falling rain (WaterRain). There is no particle simulation: every drop's
// place is a function of its number and the time, wrapped into a box around
// the camera, so it hangs in the world while the camera moves through it.
// Three nested boxes hold the near, middle and far drops; a far one stands
// for the many that would each be thinner than a pixel.
//
// The low numbers are fine drizzle, short and slow; the higher the number,
// the larger the drop can be. WaterRain draws the first N of them, so more
// rain is not just more of the same streaks but bigger, faster, longer ones.
//
// A drop shows the sky, upside down: it is lit like a surface facing up, so
// it is bright against dark trees, all but gone against the sky, dark at
// night and bright under a lamp.
shader_type spatial;
render_mode skip_vertex_transform, blend_mix, depth_draw_never, cull_disabled,
	shadows_disabled, specular_disabled, diffuse_lambert_wrap;

uniform vec4 rain_color : source_color = vec4(0.9, 0.93, 0.96, 0.3);
uniform float intensity = 1.0;
uniform float total = 14000.0;
uniform float fall_time = 0.0;
// how far the wind has carried the air so far (m), and its speed (m/s)
uniform vec2 wind_offset = vec2(0.0);
uniform vec2 wind = vec2(0.0);
uniform vec3 camera_velocity = vec3(0.0);
// where the camera looks, on the ground plane: the boxes lie ahead of it
uniform vec2 ahead = vec2(0.0);
// the shutter time a streak is blurred over (s)
uniform float exposure = 0.04;

varying float v_alpha;

vec4 hash4(uint n) {
	uvec4 v = uvec4(n, n + 1u, n + 2u, n + 3u) * 1664525u + 1013904223u;
	v.x += v.y * v.w; v.y += v.z * v.x; v.z += v.x * v.y; v.w += v.y * v.z;
	v ^= v >> 16u;
	v.x += v.y * v.w; v.y += v.z * v.x; v.z += v.x * v.y; v.w += v.y * v.z;
	return vec4(v & uvec4(0xffffffu)) / 16777216.0;
}

void vertex() {
	vec4 h = hash4(uint(INSTANCE_ID) * 7u + 13u);
	float rank = float(INSTANCE_ID) / total;
	int shell = INSTANCE_ID % 8;
	vec3 box = vec3(9.0, 9.0, 9.0);
	vec2 near_fade = vec2(0.8, 2.2);
	float stands_for = 1.0;
	if (shell >= 5) {
		box = vec3(64.0, 32.0, 64.0);
		near_fade = vec2(7.0, 12.0);
		stands_for = 1.9;
	} else if (shell >= 2) {
		box = vec3(24.0, 16.0, 24.0);
		near_fade = vec2(2.5, 5.0);
		stands_for = 1.25;
	}
	// diameter (mm) and the terminal speed that goes with it (Atlas 1973)
	float dia = 0.8 + h.w * (0.5 + 2.8 * rank);
	float speed = 9.65 - 10.3 * exp(-0.6 * dia);
	vec3 vel = vec3(wind.x, -speed, wind.y);

	vec3 cam = CAMERA_POSITION_WORLD;
	vec3 centre = cam + vec3(ahead.x, 0.0, ahead.y) * box.x * 0.32;
	vec3 moved = vec3(wind_offset.x, -speed * fall_time, wind_offset.y);
	vec3 in_box = fract(h.xyz + (moved - centre) / box) - 0.5;
	vec3 world = centre + in_box * box;
	float d = distance(world, cam);

	v_alpha = smoothstep(near_fade.x, near_fade.y, d)
		* (1.0 - smoothstep(0.34, 0.5, length(in_box.xz)))
		* (1.0 - smoothstep(0.4, 0.5, abs(in_box.y)));
	// heavy rain comes in sheets that sweep past with the wind
	vec2 c = (world.xz - wind_offset) * 0.11;
	float sheet = 0.5 + 0.25 * (sin(c.x * 1.7 + sin(c.y * 1.3 + fall_time * 0.21) * 1.9)
		+ sin(c.y * 2.3 - c.x * 0.8 + fall_time * 0.34));
	v_alpha *= mix(1.0, 0.35 + 1.15 * sheet, 0.75 * intensity);
	v_alpha *= mix(0.45, 1.0, fract(h.w * 7.31));
	// a preset with fewer drops makes each count for more
	v_alpha *= pow(20000.0 / total, 0.35);

	// the streak: what the drop sweeps past the moving eye while the shutter
	// is open, wide enough in pixels not to break up into dashes
	// (and fainter for it)
	vec3 pos = (VIEW_MATRIX * vec4(world, 1.0)).xyz;
	vec3 axis = mat3(VIEW_MATRIX) * ((vel - camera_velocity) * exposure);
	float width = dia * 0.0013;
	// (the projection is upside down on some renderers: abs)
	float pixel = 2.0 * d / (abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y);
	float drawn = max(width, pixel * 2.2);
	v_alpha *= pow(width / drawn, 0.6) * stands_for;
	vec3 side = cross(axis, pos);
	side /= max(length(side), 1e-5);
	VERTEX = pos + axis * VERTEX.y + side * VERTEX.x * drawn;
	if (v_alpha < 0.004) {
		VERTEX = vec3(0.0, 0.0, 1.0);   // nothing to see: no pixels either
	}
	NORMAL = mat3(VIEW_MATRIX) * vec3(0.0, 1.0, 0.0);
}

void fragment() {
	float along = smoothstep(0.0, 0.3, UV.y) * (1.0 - smoothstep(0.6, 1.0, UV.y));
	float across = 1.0 - abs(UV.x * 2.0 - 1.0);
	// (a drop gathers light from the whole sky, the bright horizon too)
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	ALBEDO = rain_color.rgb * 1.19;   // (an sRGB value there: the same light)
#else
	ALBEDO = rain_color.rgb * 1.5;
#endif
	ROUGHNESS = 1.0;
	ALPHA = min(rain_color.a * along * across * 1.5 * v_alpha, 1.0);
}
