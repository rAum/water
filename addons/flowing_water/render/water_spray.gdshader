// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// Spray and mist from baked emission points (port of the prototype's
// SPRAY_VS). kind 0 = short droplets at rocks, kind 1 = slow mist at falls,
// kind 2 = water falling with a waterfall (born with the water's velocity,
// drawn by water_droplet.gdshader as streaks along that velocity),
// and three layers at the foot of a fall, which together hide the line where
// the sheet meets the pool (row 1 then holds the downstream direction in xz,
// landing speed in y):
// kind 3 = churn: dense white puffs that sit on the foot and roll out over
// the pool (a few are thrown higher, so the bank has no flat top),
// kind 5 = burst: drops thrown up and out of the impact on arcs (streaks,
// like kind 2),
// kind 1 = mist: the fine part, rising from the foot and leaving with the wind.
// kind 4 = veil: fine mist shed by the falling sheet on its way down.
// points_tex row 0: xyz = world position, w = unused (list is already
// importance-expanded on the CPU); row 1: xyz = water velocity at the point,
// w = at a fall's foot, 1 in the middle of the line and towards 0 at its ends.
shader_type particles;

uniform sampler2D points_tex : filter_nearest, repeat_disable;
uniform int point_count = 1;
uniform float kind = 0.0;
uniform float life_rand = 0.4;
// strength of the impact (kinds 1 and 3): bigger falls throw bigger puffs
// higher, rather than more of them
uniform float power = 1.0;
uniform vec3 wind = vec3(0.4, 0.0, 0.3);

float prand(inout uint seed) {
	seed = seed * 747796405u + 2891336453u;
	uint w = ((seed >> ((seed >> 28u) + 4u)) ^ seed) * 277803737u;
	w = (w >> 22u) ^ w;
	return float(w) / 4294967295.0;
}

void start() {
	uint seed = RANDOM_SEED + uint(NUMBER) * 1664525u;
	if (RESTART_POSITION) {
		float drop_w = 0.0;
		int idx = int(prand(seed) * float(point_count - 1) + 0.5);
		vec3 p = texelFetch(points_tex, ivec2(idx, 0), 0).xyz;
		vec4 row1 = texelFetch(points_tex, ivec2(idx, 1), 0);
		vec3 wv = row1.xyz;
		// (the ends of a foot stick out past the sheet: smaller, thinner there)
		float mid = row1.w;
		float jit = kind > 2.5 && (kind < 3.5 || kind > 4.5) ? 0.18 : 0.5;
		// (mist also rises from the feet of the falls: those points carry a
		// landing speed, the pool's own mist points none)
		float foot = step(0.01, wv.y);
		p.x += (prand(seed) - 0.5) * jit;
		p.z += (prand(seed) - 0.5) * jit;
		if (kind > 4.5) {
			// burst: water knocked out of the pool by the fall. Most drops
			// only hop; a few fly high, and downstream more than back
			vec2 dn = wv.xz;
			float land = clamp(wv.y / 7.0, 0.5, 1.4) * sqrt(power);
			float r = prand(seed);
			float up = (1.2 + 4.2 * r * r) * land;
			vec2 side = vec2(-dn.y, dn.x) * (prand(seed) - 0.5) * 2.2;
			vec2 fwd = dn * (prand(seed) * 2.4 - 0.5) * land;
			VELOCITY = vec3(fwd.x + side.x, up, fwd.y + side.y);
			p.y += 0.08;
			float q = prand(seed);
			float s = 0.02 + q * q * 0.055;
			TRANSFORM = mat4(vec4(s, 0, 0, 0), vec4(0, s, 0, 0), vec4(0, 0, s, 0), vec4(p, 1.0));
			COLOR = vec4(0.65 + 0.35 * prand(seed), 0.97, 0.99, 0.0);
			drop_w = s;
		} else if (kind > 3.5) {
			// veil: the finest drops torn off the sheet. The air the fall
			// drags down carries them along at first, a little out from the
			// face (the water's own horizontal direction points away from
			// the rock); then they hang and go with the wind.
			vec2 out_dir = length(wv.xz) > 0.01 ? normalize(wv.xz) : vec2(0.0);
			p.xz += out_dir * (0.15 + 0.3 * prand(seed));
			// (the baked points lie in rows: spread them over the height between)
			p.y += (prand(seed) - 0.5) * 2.0;
			VELOCITY = wv * (0.25 + 0.2 * prand(seed))
				+ vec3(out_dir.x, 0.0, out_dir.y) * (0.3 + 0.6 * prand(seed))
				+ vec3(prand(seed) - 0.5, prand(seed) - 0.5, prand(seed) - 0.5) * 0.5;
			float s = (0.3 + 0.45 * prand(seed)) * sqrt(power);
			TRANSFORM = mat4(vec4(s, 0, 0, 0), vec4(0, s, 0, 0), vec4(0, 0, s, 0), vec4(p, 1.0));
			COLOR = vec4(0.96, 0.98, 0.99, 0.0);
			drop_w = 0.5 + 0.5 * prand(seed);
		} else if (kind > 2.5) {
			// churn: born on the foot line and a little out over the pool,
			// it rolls downstream with the white water under it. One in five
			// is thrown up, as fast as the water that lands.
			vec2 dn = wv.xz;
			float land = clamp(wv.y / 7.0, 0.4, 1.4);
			float size = max(power, sqrt(power));
			// (most on the line, thinning out over the pool: no edge to the bank)
			// It reaches out in tongues that come and go along the line, so
			// the bank has no straight edge on the pool either.
			float lobe = 0.5 + 0.5 * sin(dot(p.xz, vec2(2.1, 1.3)) + TIME * 0.7)
				* sin(dot(p.xz, vec2(-1.2, 2.6)) - TIME * 0.45);
			float o = prand(seed);
			float out_m = o * o * (0.35 + 1.5 * lobe * lobe) * size * mid;
			p.xz += dn * out_m;
			float r = prand(seed);
			float high = step(0.8, r) * (r - 0.8) * 5.0;
			float up = (0.15 + 0.5 * prand(seed) + 2.6 * high) * land * sqrt(power);
			vec2 side = vec2(-dn.y, dn.x) * (prand(seed) - 0.5) * 0.9 * mid;
			vec2 fwd = dn * (0.25 + 0.9 * prand(seed)) * land;
			VELOCITY = vec3(fwd.x + side.x, up, fwd.y + side.y);
			float lift = 0.04 + 0.16 * prand(seed) * size * (1.0 - 0.7 * o);
			p.y += lift;
			// (a weak fall throws thinner puffs, not small hard ones)
			float s = (0.42 + 0.4 * prand(seed)) * size * (1.0 - 0.3 * high) * mix(0.5, 1.0, mid) * (1.0 - 0.35 * o);
			TRANSFORM = mat4(vec4(s, 0, 0, 0), vec4(0, s, 0, 0), vec4(0, 0, s, 0), vec4(p, 1.0));
			// (its own density goes in CUSTOM.w below; red carries its height
			// above the pool, process() keeps it: water_mist.gdshader)
			COLOR = vec4(lift, 0.98, 0.99, 0.0);
			drop_w = (0.65 + 0.35 * prand(seed)) * (1.0 - 0.45 * high) * mix(0.45, 1.0, mid) * (1.0 - 0.45 * o);
		} else if (kind > 1.5) {
			// falling water: leaves the sheet with the water's own velocity
			// (width and opacity vary: many fine drops, a few heavy ones)
			p.y += 0.05 - prand(seed) * 0.15;
			VELOCITY = wv * (0.8 + 0.3 * prand(seed))
				+ vec3((prand(seed) - 0.5) * 0.9, prand(seed) * 0.6 - 0.1, (prand(seed) - 0.5) * 0.9);
			float r = prand(seed);
			float s = 0.012 + r * r * 0.04;
			TRANSFORM = mat4(vec4(s, 0, 0, 0), vec4(0, s, 0, 0), vec4(0, 0, s, 0), vec4(p, 1.0));
			// red carries this drop's own opacity; process() builds alpha from it
			COLOR = vec4(0.35 + 0.6 * prand(seed), 0.96, 0.98, 0.0);
			drop_w = s;
		} else if (kind < 0.5) {
			// droplet: thrown up from the surface, carried by the water
			p.y += 0.03;
			VELOCITY = wv * 0.5
				+ vec3((prand(seed) - 0.5) * 0.8, 1.0 + prand(seed) * 1.8, (prand(seed) - 0.5) * 0.5);
			float s = 0.02 + prand(seed) * 0.035;
			TRANSFORM = mat4(vec4(s, 0, 0, 0), vec4(0, s, 0, 0), vec4(0, 0, s, 0), vec4(p, 1.0));
			COLOR = vec4(0.96, 0.98, 0.99, 0.75);
		} else {
			// mist: slow, grows, drifts with the wind
			p.y += 0.1 + prand(seed) * 0.4;
			VELOCITY = vec3((prand(seed) - 0.5) * 0.7, 0.35 + prand(seed) * 0.7, (prand(seed) - 0.5) * 0.7);
			// from a foot it is carried up and out by the air the fall drags down
			VELOCITY += foot * vec3(wv.x * 0.5, 0.5 + 0.7 * prand(seed), wv.z * 0.5) * clamp(wv.y / 7.0, 0.4, 1.4);
			float s = (0.4 + prand(seed) * 0.7) * sqrt(power);
			VELOCITY *= sqrt(power);
			TRANSFORM = mat4(vec4(s, 0, 0, 0), vec4(0, s, 0, 0), vec4(0, 0, s, 0), vec4(p, 1.0));
			COLOR = vec4(0.96, 0.98, 0.99, 0.05);
		}
		// z = per-particle life fraction (the node lifetime is the maximum),
		// w = width of a falling drop
		CUSTOM = vec4(prand(seed), 0.0, 1.0 - life_rand * prand(seed), drop_w);
	}
}

void process() {
	float t = CUSTOM.y / max(LIFETIME * CUSTOM.z, 0.01);
	t = min(t, 1.0);
	CUSTOM.y += DELTA;
	// (kinds drawn as streaks: the drops of the fall and of the burst)
	bool drop = (kind > 1.5 && kind < 2.5) || kind > 4.5;
	if (drop) {
		VELOCITY.y -= 9.8 * DELTA;
	} else if (kind > 3.5) {
		// veil: brakes in the air within a second, then drifts with the wind
		// and sinks slowly, spreading as it goes
		VELOCITY = mix(VELOCITY, wind * 0.8 + vec3(0.0, -0.25, 0.0), min(DELTA * 1.5, 1.0));
		float g = length(TRANSFORM[0].xyz) < 2.2 * sqrt(power) ? 1.0 + DELTA * 0.55 : 1.0;
		TRANSFORM[0].xyz *= g;
		TRANSFORM[1].xyz *= g;
		TRANSFORM[2].xyz *= g;
	} else if (kind > 2.5) {
		// churn: heavy drops fall back, the fine ones it is made of hang in
		// the air - it decelerates hard and swells as it spreads
		VELOCITY.y -= 3.2 * DELTA;
		VELOCITY *= 1.0 - DELTA * 1.8;
		VELOCITY += wind * DELTA * 0.2;
		COLOR.r += VELOCITY.y * DELTA;
		float g = 1.0 + DELTA * 0.8;
		TRANSFORM[0].xyz *= g;
		TRANSFORM[1].xyz *= g;
		TRANSFORM[2].xyz *= g;
	} else if (kind < 0.5) {
		VELOCITY.y -= 9.8 * DELTA;
	} else {
		VELOCITY = mix(VELOCITY, wind + vec3(0.0, 0.05, 0.0), DELTA * 0.45);
		// mist grows as it ages (up to ~2 m: past that a puff only adds
		// overdraw, not mist)
		float g = length(TRANSFORM[0].xyz) < 2.0 * sqrt(power) ? 1.0 + DELTA * 0.45 : 1.0;
		TRANSFORM[0].xyz *= g;
		TRANSFORM[1].xyz *= g;
		TRANSFORM[2].xyz *= g;
	}
	// fade in fast, fade out over life
	float a = (1.0 - t) * smoothstep(0.0, 0.12, t);
	if (kind > 3.5 && !drop) {
		COLOR.a = a * CUSTOM.w * 0.22;
	} else if (kind > 2.5 && !drop) {
		// dense while it sits on the foot, thinning as it rolls away
		COLOR.a = CUSTOM.w * 0.6 * min(power + 0.3, 1.0) * (1.0 - smoothstep(0.35, 1.0, t)) * smoothstep(0.0, 0.1, t);
	} else if (drop) {
		// falling water is seen as a streak: as long as the distance it
		// covers while the eye (or the shutter) holds it, so it lengthens as
		// it speeds up. Air drag slows the finest drops a little.
		float w = CUSTOM.w;
		VELOCITY *= 1.0 - DELTA * 0.6 * (1.0 - smoothstep(0.012, 0.04, w));
		float len = w * 1.6 + length(VELOCITY) * 0.028;
		TRANSFORM[0].xyz = vec3(w, 0.0, 0.0);
		TRANSFORM[1].xyz = vec3(0.0, len, 0.0);
		TRANSFORM[2].xyz = vec3(0.0, 0.0, w);
		// a stretched drop spreads the same water over more length, so it
		// is fainter
		COLOR.a = a * COLOR.r * clamp(w * 3.0 / len + 0.35, 0.0, 1.0);
	} else {
		COLOR.a = a * (kind < 0.5 ? 0.7 : 0.045);
	}
}
