// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// The ripple simulation step of ripples.glsl as a canvas shader, for the
// Compatibility renderer (no compute shaders, e.g. the web): drawn over a
// full SubViewport (RGBA16F, use_hdr_2d) that reads the other one of a
// ping-pong pair. Same maths and the same texture layout:
// r = height, g = previous height, b = foam, a = recent peak foam.
// See ripples.glsl for the notes.
shader_type canvas_item;
render_mode blend_disabled, unshaded;

const int MAX_INJ = 32;

uniform sampler2D prev_tex : filter_linear, repeat_disable;
uniform sampler2D map_tex : filter_linear, repeat_disable;
uniform vec2 origin_old;
uniform vec2 origin_new;
uniform vec4 map_rect;
uniform float grid_size;
uniform float texel;
uniform float dt;
uniform float damp;
uniform float n;
uniform int inj_count;
uniform bool clear_state;
// two per injection, as in ripples.glsl
uniform vec4 inj[64];

void fragment() {
	vec2 world = origin_new + UV * grid_size;
	vec2 muv = (world - map_rect.xy) / map_rect.z;
	vec4 m = texture(map_tex, clamp(muv, 0.0, 1.0));
	float depth = m.a * 8.0;
	if (clear_state || map_rect.w < 0.5 || depth <= 0.015) {
		COLOR = vec4(0.0);
	} else {
		vec2 flow = (m.rg - 0.5) * 16.0;
		vec2 src = world - flow * dt;
		vec2 uv = (src - origin_old) / grid_size;
		float e = 1.0 / n;
		vec4 hv = texture(prev_tex, uv);
		float h = hv.r;
		float hp = hv.g;
		float lap = texture(prev_tex, uv - vec2(e, 0.0)).r + texture(prev_tex, uv + vec2(e, 0.0)).r
			+ texture(prev_tex, uv - vec2(0.0, e)).r + texture(prev_tex, uv + vec2(0.0, e)).r - 4.0 * h;
		float c = clamp(sqrt(9.81 * depth) * 0.9, 0.6, 2.6);
		c = min(c, 0.55 * texel / dt);
		float k = c * c * dt * dt / (texel * texel);
		float hn = (2.0 * h - hp + k * lap) * damp;
		float border = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
		hn *= smoothstep(0.0, 0.06, border);
		hn *= smoothstep(0.0, 0.05, depth);
		// foam drains from the inside out (see ripples.glsl)
		vec2 fl = texture(prev_tex, uv - vec2(e, 0.0)).ba;
		vec2 fr = texture(prev_tex, uv + vec2(e, 0.0)).ba;
		vec2 fd = texture(prev_tex, uv - vec2(0.0, e)).ba;
		vec2 fu = texture(prev_tex, uv + vec2(0.0, e)).ba;
		vec2 fp = mix(hv.ba, 0.25 * (fl + fr + fd + fu), 0.05);
		float foam = fp.x;
		float peak = fp.y * exp(-dt / 3.0);
		float churn = smoothstep(0.04, 0.14, peak);
		float move = smoothstep(0.15, 0.8, length(flow));
		foam *= exp(-dt / mix(mix(2.2, 0.45, churn), mix(3.0, 1.3, churn), move));
		foam *= damp < 0.95 ? damp : 1.0;    // fades out before the simulation sleeps
		for (int i = 0; i < MAX_INJ; i++) {
			if (i >= inj_count) {
				break;
			}
			vec4 a = inj[2 * i];
			vec4 b = inj[2 * i + 1];
			vec2 d = world - a.xy;
			float x = dot(d, d) / max(a.z * a.z, 1e-4);
			float g = exp(-x);
			hn -= a.w * (b.y > 0.5 ? g : (1.0 - x) * g);
			foam += b.x * g;
		}
		hn -= h * 0.0015;
		hn = clamp(hn, -0.12, 0.12);
		foam = clamp(foam, 0.0, 1.0) * smoothstep(0.0, 0.06, border);
		COLOR = vec4(hn, h, foam, max(peak, foam));
	}
}
