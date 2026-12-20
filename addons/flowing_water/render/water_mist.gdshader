// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// Mist and impact spray: soft puffs of fine drops (with cloud_tex set, cloud
// noise churns inside each instead of the round puff). They are big and stacked
// many deep near a fall, so every pixel must be cheap: no engine lighting
// (no shadow lookups per sprite layer), only a lit colour from the sun's
// direction and colour (set by WaterSprayFactory) - drops scatter light
// forward, so a puff glows when the sun is behind it - plus sky light.
// Puffs fade where they meet rock or water (soft particles) and close to
// the camera, so standing in the mist leaves no veil on the screen.
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;

#include "water_compat.gdshaderinc"

uniform sampler2D puff_tex : source_color, filter_linear_mipmap;
uniform sampler2D cloud_tex : filter_linear_mipmap, repeat_enable;
uniform bool clouds = false;         // cloud_tex is set (WaterManager.mist_texture)
uniform float cloud_tile = 0.3;      // noise repeats across one sprite
uniform float churn = 0.035;         // how fast it moves inside the sprite (UV/s)
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest, repeat_disable;
uniform vec3 sun_dir = vec3(0.3, 0.8, 0.2);      // towards the sun (world)
uniform vec3 sun_color = vec3(1.0, 0.97, 0.9);   // colour x energy
// (light from the whole sky and the ground around, scattered many times: all
// but grey. The blue of the zenith alone turns the spray into smoke)
uniform vec3 sky_color = vec3(0.365, 0.38, 0.395);
uniform float soft_distance = 0.5;
// churn at the foot of a fall is water, not haze: its puffs have an edge
// (crisp) and a lit top over a shaded underside (shade). 0 = mist.
uniform float crisp = 0.0;
uniform float shade = 0.0;
// (with shade, COLOR.r is no colour but the puff's height above the pool in
// metres: see water_spray.gdshader)
uniform float near_fade_start = 0.6;
uniform float near_fade_end = 3.0;

varying vec3 v_light;
varying flat float v_seed;
varying float v_up;
varying float v_height;
varying flat vec2 v_uv_up;

void vertex() {
	v_seed = INSTANCE_CUSTOM.x;
	// camera-facing quad that keeps the particle's scale
	mat4 m = mat4(normalize(INV_VIEW_MATRIX[0]), normalize(INV_VIEW_MATRIX[1]),
		normalize(INV_VIEW_MATRIX[2]), MODEL_MATRIX[3]);
	m = m * mat4(vec4(length(MODEL_MATRIX[0].xyz), 0.0, 0.0, 0.0),
		vec4(0.0, length(MODEL_MATRIX[1].xyz), 0.0, 0.0),
		vec4(0.0, 0.0, length(MODEL_MATRIX[2].xyz), 0.0), vec4(0.0, 0.0, 0.0, 1.0));
	MODELVIEW_MATRIX = VIEW_MATRIX * m;
	MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);
	// every puff turned its own way: the same sprite upright many times over
	// reads as a cauliflower
	float turn = fract(float(INSTANCE_ID) * 0.61803) * TAU;
	VERTEX.xy = mat2(vec2(cos(turn), sin(turn)), vec2(-sin(turn), cos(turn))) * VERTEX.xy;
	v_up = VERTEX.y + 0.5;
	v_uv_up = vec2(sin(turn), -cos(turn));
	// height of this corner above the pool
	v_height = COLOR.r + (m * vec4(VERTEX, 1.0)).y - MODEL_MATRIX[3].y;
	// lighting per puff, not per pixel: the view direction to its centre
	vec3 to_puff = normalize(MODEL_MATRIX[3].xyz - INV_VIEW_MATRIX[3].xyz);
	float fwd = max(dot(to_puff, normalize(sun_dir)), 0.0);
	float glow = pow(fwd, 6.0) * 1.4 + fwd * 0.25;
	v_light = sky_color + sun_color * (0.45 + glow);
	// foam is whiter than the sunlight on it: many drops, many bounces
	v_light = mix(v_light, vec3(dot(v_light, vec3(0.3, 0.5, 0.2))) * vec3(0.985, 1.0, 1.02), shade * 0.7);
	// (every puff its own tone, or a bank of them melts into one flat white)
	// (and as white as the foam it lies on)
	v_light *= (1.0 + shade * 0.22) * (1.0 - shade * 0.16 * fract(v_seed * 7.3));
}

void fragment() {
	vec2 c = UV - 0.5;
	float a = COLOR.a;
	float relief = 0.0;
	if (clouds) {
		// two layers drift against each other: it churns, it never scrolls
		vec2 uv = c * cloud_tile + vec2(v_seed * 3.7, v_seed * 9.1);
		float t = TIME * churn;
		vec4 n1 = texture(cloud_tex, uv + vec2(t, t * 0.4));
		vec4 n2 = texture(cloud_tex, uv * 1.7 + vec2(0.31 - t, t * 0.7));
		float m = (n1.r + n1.b) * 0.3 + (n2.g + n2.a) * 0.2;
		float edge = 1.0 - smoothstep(0.1, 1.0, length(c) * 2.0);
		a *= edge * smoothstep(0.34, 0.68, m) * 1.6;
	} else {
		float ta = texture(puff_tex, UV).a;
		a *= mix(ta, smoothstep(0.18, 0.62, ta), crisp);
		if (shade > 0.0) {
			// lumps: lit where the puff thins out upwards, dark where it
			// thickens. Without it a bank of puffs is one flat white.
			relief = ta - texture(puff_tex, UV + v_uv_up * 0.09).a;
		}
	}
	if (shade > 0.0) {
		// a puff runs out into the foam instead of being cut off by the
		// pool in a straight line, each at its own height. (The depth fade
		// below cannot do it: seen along the water the gap is always wide)
		a *= smoothstep(-0.02, 0.1 + 0.22 * fract(v_seed * 13.7), v_height);
	}
	float dist = length(VERTEX);
	a *= smoothstep(near_fade_start, near_fade_end, dist);
	if (a < 0.002) {
		discard;
	}
	float d_raw = texture(depth_tex, SCREEN_UV).x;
	vec4 vp = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, DEPTH_TO_NDC(d_raw), 1.0);
	float gap = -vp.z / vp.w + VERTEX.z;
	a *= clamp(gap / soft_distance, 0.0, 1.0);
	vec3 albedo = shade > 0.0 ? vec3(0.97, 0.98, 0.99) : COLOR.rgb;
	float form = 1.0 - 0.2 * (1.0 - smoothstep(0.1, 0.75, v_up)) + clamp(relief * 0.9, -0.22, 0.12);
	ALBEDO = LINEAR_TO_OUT(albedo * v_light * mix(1.0, form, shade));
	ALPHA = clamp(a, 0.0, 1.0);
}
