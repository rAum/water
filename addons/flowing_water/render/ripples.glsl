#[compute]
#version 450

// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// One step of the player-centred ripple simulation (wave equation).
// State textures are RGBA16F: r = height, g = previous height, b = foam
// (0-1: white water churned up by bodies moving through the water),
// a = the most foam this water has held lately (sets how fast it drains).
// The grid recentres on the player and the heights drift with the baked
// current from the world water map, so wakes form V shapes and rings drift
// downstream. Land (depth 0) is a hard wall; the outer cells absorb.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform sampler2D prev_tex;     // rgba as out_img
layout(set = 0, binding = 1, rgba16f) restrict writeonly uniform image2D out_img;
layout(set = 0, binding = 2) uniform sampler2D map_tex;      // world water map
layout(set = 0, binding = 3, std430) restrict readonly buffer Inj {
	// two vec4 per injection:
	// [2i]   xy = world xz, z = radius, w = strength (+ pushes the water down)
	// [2i+1] x = foam added, y = kernel: 0 = dip with a raised rim (a ring
	//        from a footfall), 1 = plain bump (wakes pair a bump ahead of a
	//        body with a dip behind it, so the pair moves no water)
	vec4 inj[];
};

layout(push_constant, std430) uniform Params {
	vec2 origin_old;    // world min corner of the previous grid
	vec2 origin_new;
	vec4 map_rect;      // xy = origin, z = size, w = active
	float grid_size;    // world metres covered by the grid
	float texel;        // metres per texel
	float dt;
	float damp;
	int n;              // texels per side
	int inj_count;
	float map_base;
	float _pad;
} pc;

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	if (id.x >= pc.n || id.y >= pc.n) {
		return;
	}
	vec2 world = pc.origin_new + (vec2(id) + 0.5) * pc.texel;

	// water data at this texel
	vec2 muv = (world - pc.map_rect.xy) / pc.map_rect.z;
	vec4 m = texture(map_tex, clamp(muv, 0.0, 1.0));
	float depth = m.a * 8.0;
	if (pc.map_rect.w < 0.5 || depth <= 0.015) {
		imageStore(out_img, id, vec4(0.0));
		return;
	}
	vec2 flow = (m.rg - 0.5) * 16.0;

	// moves with the current: sample upstream, in the previous grid's frame
	vec2 src = world - flow * pc.dt;
	vec2 uv = (src - pc.origin_old) / pc.grid_size;
	float e = 1.0 / float(pc.n);
	vec4 hv = texture(prev_tex, uv);
	float h = hv.r;
	float hp = hv.g;
	float hl = texture(prev_tex, uv - vec2(e, 0.0)).r;
	float hr = texture(prev_tex, uv + vec2(e, 0.0)).r;
	float hd = texture(prev_tex, uv - vec2(0.0, e)).r;
	float hu = texture(prev_tex, uv + vec2(0.0, e)).r;
	float lap = hl + hr + hd + hu - 4.0 * h;

	// Ripple speed: these are short surface waves, not long shallow-water
	// waves: a couple of metres per second in open water, slower in the
	// shallows. CFL clamped.
	float c = clamp(sqrt(9.81 * depth) * 0.9, 0.6, 2.6);
	float cmax = 0.55 * pc.texel / pc.dt;
	c = min(c, cmax);
	float k = c * c * pc.dt * pc.dt / (pc.texel * pc.texel);

	float hn = (2.0 * h - hp + k * lap) * pc.damp;

	// outer cells absorb waves
	float border = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
	hn *= smoothstep(0.0, 0.06, border);

	// land neighbours reflect a little less (soft wall): damp where shallow
	hn *= smoothstep(0.0, 0.05, depth);

	// A disturbance pushes water aside, it does not remove it: the kernel
	// is a dip with a raised rim and zero net volume ((1 - x) e^-x over the
	// plane integrates to 0). A plain dip took a little water out of the
	// grid with every step and footfall, and the deficit (nothing restores
	// the mean level of a wave equation) piled up into a trough that
	// reached the bed around a wading player, and spread as sharp rings.
	// Foam rides the current like the waves, spreads a little and breaks up
	// over a couple of seconds - from the inside out: the dense churn at the
	// heart of a wake drains and pops fastest, the thin fringe of fine
	// bubbles around it lingers. The decay follows the most foam the water
	// has held lately (a), not the foam left now, so the heart really does
	// clear before its rim (a rate from the foam left now never lets one
	// spot overtake another). On still water nothing carries the foam off,
	// so it fizzes out on the spot, sooner than in a running stream.
	vec2 fl = texture(prev_tex, uv - vec2(e, 0.0)).ba;
	vec2 fr = texture(prev_tex, uv + vec2(e, 0.0)).ba;
	vec2 fd = texture(prev_tex, uv - vec2(0.0, e)).ba;
	vec2 fu = texture(prev_tex, uv + vec2(0.0, e)).ba;
	vec2 fp = mix(hv.ba, 0.25 * (fl + fr + fd + fu), 0.05);
	float foam = fp.x;
	float peak = fp.y * exp(-pc.dt / 3.0);
	float churn = smoothstep(0.04, 0.14, peak);
	float move = smoothstep(0.15, 0.8, length(flow));
	foam *= exp(-pc.dt / mix(mix(2.2, 0.45, churn), mix(3.0, 1.3, churn), move));
	// the last second before the simulation sleeps damps the waves out
	// (damp drops); the foam fades with them instead of vanishing when it stops
	foam *= pc.damp < 0.95 ? pc.damp : 1.0;
	for (int i = 0; i < pc.inj_count; i++) {
		vec4 a = inj[2 * i];
		vec4 b = inj[2 * i + 1];
		vec2 d = world - a.xy;
		float x = dot(d, d) / max(a.z * a.z, 1e-4);
		float g = exp(-x);
		hn -= a.w * (b.y > 0.5 ? g : (1.0 - x) * g);
		foam += b.x * g;
	}
	// whatever mean offset is left (border losses, clamping) relaxes back
	// to the rest level instead of drifting
	hn -= h * 0.0015;
	// ripples, not breakers: a few centimetres at most
	hn = clamp(hn, -0.12, 0.12);
	foam = clamp(foam, 0.0, 1.0) * smoothstep(0.0, 0.06, border);
	peak = max(peak, foam);
	imageStore(out_img, id, vec4(hn, h, foam, peak));
}
