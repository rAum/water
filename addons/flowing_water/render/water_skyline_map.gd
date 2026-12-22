# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

class_name WaterSkylineMap
extends RefCounted
## The map of heights that WaterManager.set_skyline() mirrors in the water: how high the
## ground and the trees on it stand.
##
## R is the top (m, world), G how much of the texel is tree.


## `heights`: the ground (m, world), `width` x `depth` samples, row by row along +z, each in
## the middle of its texel of `area` (world x, z). About a metre a texel shows single trees.
## `trees`: any number of [foot: Vector3, height, crown radius, fullness], fullness 0 for a
## cone (a spruce), 1 for a dome (a broadleaf).
## Takes a while on a big map: keep the texture (ResourceSaver) or call it on a thread.
static func tops(heights: PackedFloat32Array, width: int, depth: int, area: Rect2,
		trees: Array = []) -> ImageTexture:
	assert(heights.size() == width * depth)
	var data := PackedFloat32Array()
	data.resize(width * depth * 2)
	for i in width * depth:
		data[i * 2] = heights[i]
	var per_m := Vector2(width, depth) / area.size
	for tree: Array in trees:
		var foot: Vector3 = tree[0]
		var tall: float = tree[1]
		var radius: float = maxf(tree[2], 0.01)
		var full: float = tree[3]
		var c := (Vector2(foot.x, foot.z) - area.position) * per_m - Vector2(0.5, 0.5)
		var r := radius * per_m
		for z in range(maxi(ceili(c.y - r.y), 0), mini(floori(c.y + r.y), depth - 1) + 1):
			for x in range(maxi(ceili(c.x - r.x), 0), mini(floori(c.x + r.x), width - 1) + 1):
				var d := ((Vector2(x, z) - c) / r).length()
				if d >= 1.0:
					continue
				var top: float = foot.y + tall * (0.15 + 0.85 * lerpf(1.0 - d, sqrt(1.0 - d * d), full))
				var k := (z * width + x) * 2
				if top > data[k]:
					data[k] = top
					data[k + 1] = 1.0
	var img := Image.create_from_data(width, depth, false, Image.FORMAT_RGF, data.to_byte_array())
	img.convert(Image.FORMAT_RGH)
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)
