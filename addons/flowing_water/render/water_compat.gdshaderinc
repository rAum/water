// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

// What differs on the Compatibility renderer (OpenGL). On Forward+ and Mobile
// all of these macros are the plain value.
//
// DEPTH_TO_NDC(raw)   the clip-space z of a depth buffer value, to multiply
//                     with INV_PROJECTION_MATRIX. OpenGL's clip space runs
//                     from -1 to 1, the others' from 0 to 1: without this
//                     every depth lands in front of the water, which then has
//                     no thickness and is not drawn.
// SCREEN_TO_LINEAR(c) a colour read from the screen texture, as linear light
// LINEAR_TO_OUT(c)    linear light as ALBEDO and EMISSION expect it. There
//                     both are sRGB values: unconverted, the water's light
//                     comes out far too dark.
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
#define DEPTH_TO_NDC(raw) ((raw) * 2.0 - 1.0)
// (the engine's own approximations, so the round trip is exact)
vec3 compat_to_linear(vec3 c) {
	return c * (c * (c * 0.305306011 + 0.682171111) + 0.012522878);
}
vec3 compat_to_srgb(vec3 c) {
	return max(vec3(1.055) * pow(max(c, vec3(0.0)), vec3(0.416666667)) - vec3(0.055), vec3(0.0));
}
#define SCREEN_TO_LINEAR(c) compat_to_linear(c)
#define LINEAR_TO_OUT(c) compat_to_srgb(c)
#else
#define DEPTH_TO_NDC(raw) (raw)
#define SCREEN_TO_LINEAR(c) (c)
#define LINEAR_TO_OUT(c) (c)
#endif
