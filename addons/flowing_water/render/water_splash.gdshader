// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// Splashes thrown up by bodies hitting or running through the water
// (WaterSplash). Every particle is emitted from code with its position,
// velocity, colour and CUSTOM already set; this shader only moves them.
// kind 0 = drops, drawn by water_droplet.gdshader as streaks along their
// velocity (red = the drop's opacity); kind 1 = puffs of fine spray, drawn
// by water_mist.gdshader.
// CUSTOM: x = seed, y = age, z = life (s), w = drop width / puff density.
shader_type particles;

uniform float kind = 0.0;
uniform vec3 wind = vec3(0.4, 0.0, 0.3);

void start() {
	// (nothing is emitted by the node itself: only bursts from code)
	if (RESTART_POSITION) {
		ACTIVE = false;
	}
}

void process() {
	CUSTOM.y += DELTA;
	float t = CUSTOM.y / max(CUSTOM.z, 0.01);
	if (t >= 1.0) {
		ACTIVE = false;
	}
	t = min(t, 1.0);
	if (kind < 0.5) {
		// a drop flies on a ballistic arc back into the water; its life is
		// the time it takes to land. Seen as a streak as long as the
		// distance it covers while the eye holds it.
		VELOCITY.y -= 9.8 * DELTA;
		float w = CUSTOM.w;
		VELOCITY *= 1.0 - DELTA * 0.5 * (1.0 - smoothstep(0.01, 0.035, w));
		float len = w * 1.6 + length(VELOCITY) * 0.026;
		TRANSFORM[0].xyz = vec3(w, 0.0, 0.0);
		TRANSFORM[1].xyz = vec3(0.0, len, 0.0);
		TRANSFORM[2].xyz = vec3(0.0, 0.0, w);
		float a = smoothstep(0.0, 0.06, t) * (1.0 - smoothstep(0.9, 1.0, t));
		COLOR.a = a * COLOR.r * clamp(w * 3.0 / len + 0.35, 0.0, 1.0);
	} else {
		// a puff of fine spray: thrown up, it brakes hard in the air and
		// swells as it spreads, thinning out
		VELOCITY.y -= 4.5 * DELTA;
		VELOCITY *= 1.0 - DELTA * 2.2;
		VELOCITY += wind * DELTA * 0.3;
		float g = 1.0 + DELTA * 1.2;
		TRANSFORM[0].xyz *= g;
		TRANSFORM[1].xyz *= g;
		TRANSFORM[2].xyz *= g;
		COLOR.a = CUSTOM.w * 0.5 * (1.0 - t) * (1.0 - t) * smoothstep(0.0, 0.06, t);
	}
}
