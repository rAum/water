// SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
// SPDX-License-Identifier: Apache-2.0

shader_type spatial;
render_mode depth_draw_always, cull_disabled, specular_schlick_ggx;
#define NEXTGEN
#define FLOW_TEXTURES 2
#define DETAIL_LAYERS 1
#define USE_SCREEN_TEXTURE
#define USE_DEPTH_BUFFER
#define REFRACTION_SIMPLE
#define VERTEX_WAVES
#define RAIN_LAYERS 2
#include "water_surface_body.gdshaderinc"
