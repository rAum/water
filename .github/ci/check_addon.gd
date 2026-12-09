# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends SceneTree
## Release check: loads every script, shader and resource of the addon in a
## blank project, the way a user's project would. Exit 1 if any fails.
## Run: godot --headless --path <project> --script res://check_addon.gd

const ROOT := "res://addons/flowing_water"
const KINDS := ["gd", "gdshader", "gdshaderinc", "glsl", "tres", "res", "png", "svg", "wav"]

var _failed := 0
var _checked := 0


func _init() -> void:
	_walk(ROOT)
	print("check_addon: %d files, %d failure(s)" % [_checked, _failed])
	quit(1 if _failed > 0 or _checked == 0 else 0)


func _walk(dir: String) -> void:
	for f in DirAccess.get_files_at(dir):
		var ext := f.get_extension()
		if ext in KINDS:
			_check(dir.path_join(f), ext)
	for d in DirAccess.get_directories_at(dir):
		_walk(dir.path_join(d))


func _check(path: String, ext: String) -> void:
	# (.gdshaderinc is only loadable through the shaders that include it)
	if ext == "gdshaderinc":
		return
	_checked += 1
	var res := load(path)
	var ok := res != null
	if ok and res is Script:
		ok = (res as Script).can_instantiate()
	if ok and res is RDShaderFile:
		var spirv := (res as RDShaderFile).get_spirv()
		for stage in ["compute", "vertex", "fragment"]:
			var err: String = spirv.get("compile_error_" + stage)
			if err != "":
				push_error("%s (%s): %s" % [path, stage, err])
				ok = false
	if not ok:
		_failed += 1
		printerr("FAIL ", path)
