#[compute]
#version 450

// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// 2x2 box-filter compute mip generator for flowing_water_wind_map (rgba16f).

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, rgba16f) restrict readonly uniform image2D src_img;
layout(set = 0, binding = 1, rgba16f) restrict writeonly uniform image2D dst_img;

layout(push_constant, std430) uniform Params {
	int dst_w;
	int dst_h;
	int pad0;
	int pad1;
} pc;

void main() {
	ivec2 id = ivec2(gl_GlobalInvocationID.xy);
	if (id.x >= pc.dst_w || id.y >= pc.dst_h) {
		return;
	}
	ivec2 s = id * 2;
	vec4 c = (
		imageLoad(src_img, s) +
		imageLoad(src_img, s + ivec2(1, 0)) +
		imageLoad(src_img, s + ivec2(0, 1)) +
		imageLoad(src_img, s + ivec2(1, 1))
	) * 0.25;
	imageStore(dst_img, id, c);
}
