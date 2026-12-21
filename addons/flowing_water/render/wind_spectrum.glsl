#[compute]
#version 450

// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// Two-band periodic directional wind-wave synthesizer inspired by
// sierra-water/src/spectrum.js (Grainger 2023 bimodal spread + gravity-
// capillary dispersion).
//
// Outputs:
//   out_height (r16f):    long-band surface height h0 (metres) over L0 = 24.0 m
//   out_slopes (rgba16f): rg = 0.5 + 1.1 * dh0/dx,z (2.2x physical slope * 0.5)
//                         ba = 0.5 + 1.1 * dh1/dx,z over L1 = 4.2 m (with mip chain)
//
// All modes live on integer lattice frequencies of their band period, so both
// textures tile seamlessly with zero border seams.

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, r16f) restrict writeonly uniform image2D out_height;
layout(set = 0, binding = 1, rgba16f) restrict writeonly uniform image2D out_slopes;

struct WaveMode {
	vec4 k_omega_phase; // x = kx (rad/m), y = kz (rad/m), z = omega (rad/s), w = phase (rad)
	vec4 amp_band;      // x = amplitude (m), y = band (0 or 1), z = unused, w = unused
};

layout(set = 0, binding = 2, std430) restrict readonly buffer Modes {
	WaveMode modes[];
};

layout(push_constant, std430) uniform Params {
	float time;
	float wind_scale;
	float cos_ang;
	float sin_ang;
	int size;
	int mode_count;
	float period0;
	float period1;
} pc;

const float SLOPE_PACK = 0.5 * 2.2; // matches sierra-water windMap (2.2x physical slope)

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	if (id.x >= pc.size || id.y >= pc.size) {
		return;
	}
	vec2 uv = (vec2(id) + 0.5) / float(pc.size);
	// Rotate sample coordinates relative to the reference heading so modes stay
	// lattice-periodic in texture space while the directional spread follows wind.
	// Note: for exact seamless tiling across all wind directions, the shader
	// rotates the UV in fragment space too; here we keep synthesis periodic in (u,v).
	vec2 p0 = uv * pc.period0;
	vec2 p1 = uv * pc.period1;

	float h0 = 0.0;
	vec2 s0 = vec2(0.0);
	vec2 s1 = vec2(0.0);

	for (int i = 0; i < pc.mode_count; i++) {
		vec4 ko = modes[i].k_omega_phase;
		vec4 ab = modes[i].amp_band;
		vec2 p = ab.y < 0.5 ? p0 : p1;
		float ph = dot(ko.xy, p) - ko.z * pc.time + ko.w;
		float sn = sin(ph);
		float cs = cos(ph);
		float a = ab.x * pc.wind_scale;
		if (ab.y < 0.5) {
			h0 += a * sn;
			s0 += a * cs * ko.xy;
		} else {
			s1 += a * cs * ko.xy;
		}
	}

	imageStore(out_height, id, vec4(h0, 0.0, 0.0, 1.0));
	imageStore(out_slopes, id, vec4(
		clamp(0.5 + s0.x * SLOPE_PACK, 0.0, 1.0),
		clamp(0.5 + s0.y * SLOPE_PACK, 0.0, 1.0),
		clamp(0.5 + s1.x * SLOPE_PACK, 0.0, 1.0),
		clamp(0.5 + s1.y * SLOPE_PACK, 0.0, 1.0)
	));
}
