# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

extends Node3D
## Waterfall experiments: flies a camera round a gallery of falls and switches
## how all of them carry their volume (WaterRiver.fall_volume).
## Right mouse = look, WASD/QE = move, Shift = faster, 1-7 = model,
## [ ] = thickness, Z X = how far the falls are thrown from the cliff,
## C V = how much of the void behind them they fill, P = pool behind the falls, 0 = back to what the scene was saved with.

const MODELS := [
	["1 Thin sheet (as before)", 0],
	["2 Break-up by height", 1],
	["3 + Air bulking", 1 | 2],
	["4 + Ropes", 1 | 2 | 4],
	["5 + Gathering", 1 | 2 | 4 | 8],
	["6 Everything (+ Impact)", 31],
	["7 Air bulking alone", 2],
]

var _cam: Camera3D
var _label: Label
var _saved := {}
var _thickness := 1.0
var _fill := 1.0
var _reach := -1.0      # -1 = as saved
var _pool := true
var _model := "as saved"
var _yaw := 0.0
var _pitch := 0.0


func rivers() -> Array:
	return find_children("*", "WaterRiver", true, false)


func _ready() -> void:
	_cam = $Camera
	_yaw = _cam.rotation.y
	_pitch = _cam.rotation.x
	for r in rivers():
		_saved[r] = [r.fall_volume, r.fall_reach]
	var layer := CanvasLayer.new()
	layer.name = "UI"
	add_child(layer)
	_label = Label.new()
	_label.position = Vector2(16, 12)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", 6)
	layer.add_child(_label)
	_show()


func _show() -> void:
	_label.text = "%s   thickness x%.2f   reach %s   fill x%.2f   pool behind %s\n1-7 model   0 as saved   [ ] thickness   Z X reach (cliff - arc)   C V fill behind   P pool behind   RMB look, WASD/QE move" % [
		_model, _thickness, "as saved" if _reach < 0.0 else "%.2f" % _reach, _fill, "on" if _pool else "off"]


func set_model(flags: int) -> void:
	for r in rivers():
		r.fall_volume = (flags & 31) | (32 if _pool and flags != 0 else 0)


## 0 = the falls keep to the cliff, 1 = the full arc of their curve.
func set_reach(reach: float) -> void:
	_reach = clampf(reach, 0.0, 1.0)
	for r in rivers():
		r.fall_reach = _reach


func set_pool(on: bool) -> void:
	_pool = on
	for r in rivers():
		r.fall_volume = (r.fall_volume & 31) | (32 if on else 0)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if event.pressed else Input.MOUSE_MODE_VISIBLE
	elif event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_yaw -= event.relative.x * 0.003
		_pitch = clampf(_pitch - event.relative.y * 0.003, -1.5, 1.5)
		_cam.rotation = Vector3(_pitch, _yaw, 0.0)
	elif event is InputEventKey and event.pressed and not event.echo:
		var n: int = event.physical_keycode - KEY_1
		if n >= 0 and n < MODELS.size():
			_model = MODELS[n][0]
			set_model(MODELS[n][1])
		elif event.physical_keycode == KEY_0:
			for r in _saved:
				r.fall_volume = _saved[r][0]
				r.fall_reach = _saved[r][1]
			_model = "as saved"
			_reach = -1.0
			_pool = true
		elif event.physical_keycode in [KEY_Z, KEY_X]:
			var now: float = _reach if _reach >= 0.0 else rivers()[0].fall_reach
			set_reach(now + (0.1 if event.physical_keycode == KEY_X else -0.1))
		elif event.physical_keycode in [KEY_C, KEY_V]:
			_fill = clampf(_fill + (0.25 if event.physical_keycode == KEY_V else -0.25), 0.0, 3.0)
			for r in rivers():
				r.fall_fill = _fill
		elif event.physical_keycode == KEY_P:
			set_pool(not _pool)
		elif event.physical_keycode in [KEY_BRACKETLEFT, KEY_BRACKETRIGHT]:
			_thickness = clampf(_thickness + (0.25 if event.physical_keycode == KEY_BRACKETRIGHT else -0.25), 0.25, 3.0)
			for r in rivers():
				r.set("fall_thickness", _thickness)
		_show()


func _process(delta: float) -> void:
	var d := Vector3(
		float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)),
		float(Input.is_physical_key_pressed(KEY_E)) - float(Input.is_physical_key_pressed(KEY_Q)),
		float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W)))
	if d != Vector3.ZERO:
		_cam.global_position += _cam.global_basis * d.normalized() * delta * (24.0 if Input.is_physical_key_pressed(KEY_SHIFT) else 8.0)
