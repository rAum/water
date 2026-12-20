# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

@tool
class_name WaterMeshCache
extends Resource
## The chunks of a river's mesh that are slow to build (waterfalls and the
## pools under them), kept on disk so a game does not build them at load.
##
## Plain water is not in here: the river builds it faster than a file loads.
## Written by the editor next to the bake ("..._water_mesh.res", uncompressed:
## unpacking would cost more than reading) and used only while `signature`
## still matches the river; otherwise the river builds those chunks as before.

## Hash of everything the mesh was built from (see WaterRiver._mesh_signature).
@export var signature: int = 0
## Hash of the colliders around the river when the chunks were built (rocks
## shape the falls); checked by the editor when the scene is saved.
@export var collider_hash: int = 0
## Per chunk: its mesh, with its LODs.
@export var meshes: Array[ArrayMesh] = []
## Per chunk: the curve offsets of its first and last row.
@export var spans: PackedVector2Array = []
## Per chunk: how many of `foot_points` are its own.
@export var foot_counts: PackedInt32Array = []
## Where the falls land (spray and mist rise there), in the river's space,
## and the downstream direction there (xz) with the landing speed in y.
@export var foot_points: PackedVector3Array = []
@export var foot_dirs: PackedVector3Array = []


func is_whole() -> bool:
	if meshes.size() != spans.size() or meshes.size() != foot_counts.size() \
			or foot_points.size() != foot_dirs.size():
		return false
	var feet := 0
	for n in foot_counts:
		feet += n
	return feet == foot_points.size() and not meshes.has(null)


## The chunk whose rows run from s0 to s1, or -1.
func find(s0: float, s1: float) -> int:
	for n in spans.size():
		if absf(spans[n].x - s0) < 0.0005 and absf(spans[n].y - s1) < 0.0005:
			return n
	return -1
