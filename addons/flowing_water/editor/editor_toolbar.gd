# SPDX-FileCopyrightText: 2026 Piotr Gródek and the Flowing Water contributors
# SPDX-License-Identifier: Apache-2.0

@tool
extends HBoxContainer
## Compact 3D editor viewport toolbar button ("Water") opening a non-destructive
## live preview popup for WaterManager quality/platform, debug view, storm turbidity,
## rain, and editor planar mirror preview.

var _btn: Button
var _popup: PopupPanel
var _quality_opt: OptionButton
var _debug_opt: OptionButton
var _mud_slider: HSlider
var _mud_val: Label
var _rain_slider: HSlider
var _rain_val: Label
var _mirror_chk: CheckButton
var _syncing := false


func _ready() -> void:
	_btn = Button.new()
	_btn.text = "Water"
	_btn.flat = true
	_btn.tooltip_text = "Live Flowing Water preview controls (non-destructive)."
	var icon_tex := load("res://addons/flowing_water/editor/icons/water_river.svg") as Texture2D
	if icon_tex != null:
		_btn.icon = icon_tex
	_btn.pressed.connect(_open_popup)
	add_child(_btn)

	_popup = PopupPanel.new()
	_popup.name = "WaterPreviewPopup"
	var panel := MarginContainer.new()
	panel.add_theme_constant_override("margin_left", 10)
	panel.add_theme_constant_override("margin_right", 10)
	panel.add_theme_constant_override("margin_top", 8)
	panel.add_theme_constant_override("margin_bottom", 8)
	_popup.add_child(panel)

	var vbox := VBoxContainer.new()
	vbox.custom_minimum_size.x = 260.0
	vbox.add_theme_constant_override("separation", 6)
	panel.add_child(vbox)

	var title := Label.new()
	title.text = "Water Preview (Editor)"
	title.add_theme_font_size_override("font_size", 13)
	vbox.add_child(title)

	# Quality / Platform preset
	var q_row := HBoxContainer.new()
	var q_lbl := Label.new()
	q_lbl.text = "Quality:"
	q_lbl.custom_minimum_size.x = 76.0
	q_row.add_child(q_lbl)
	_quality_opt = OptionButton.new()
	_quality_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_quality_opt.add_item("High (Desktop)", WaterManager_Quality_HIGH)
	_quality_opt.add_item("Medium", WaterManager_Quality_MEDIUM)
	_quality_opt.add_item("Deck / Web (WebGL2)", WaterManager_Quality_DECK)
	_quality_opt.add_item("Low", WaterManager_Quality_LOW)
	_quality_opt.item_selected.connect(func(_idx: int):
		if _syncing: return
		var mgr := _manager()
		if mgr != null:
			mgr.quality = _quality_opt.get_selected_id()
	)
	q_row.add_child(_quality_opt)
	vbox.add_child(q_row)

	# Debug view
	var d_row := HBoxContainer.new()
	var d_lbl := Label.new()
	d_lbl.text = "Debug:"
	d_lbl.custom_minimum_size.x = 76.0
	d_row.add_child(d_lbl)
	_debug_opt = OptionButton.new()
	_debug_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_debug_opt.add_item("Final", 0)
	_debug_opt.add_item("Flow Speed", 1)
	_debug_opt.add_item("Foam Mask", 2)
	_debug_opt.add_item("Depth", 3)
	_debug_opt.item_selected.connect(func(idx: int):
		if _syncing: return
		_set_debug_view(idx)
	)
	d_row.add_child(_debug_opt)
	vbox.add_child(d_row)

	# Mud / Turbidity slider
	var m_row := HBoxContainer.new()
	var m_lbl := Label.new()
	m_lbl.text = "Mud:"
	m_lbl.custom_minimum_size.x = 76.0
	m_row.add_child(m_lbl)
	_mud_slider = HSlider.new()
	_mud_slider.min_value = 0.0
	_mud_slider.max_value = 1.0
	_mud_slider.step = 0.02
	_mud_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mud_val = Label.new()
	_mud_val.custom_minimum_size.x = 34.0
	_mud_val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_mud_slider.value_changed.connect(func(v: float):
		_mud_val.text = "%.2f" % v
		if _syncing: return
		var mgr := _manager()
		if mgr != null:
			mgr.storm_turbidity = v
	)
	m_row.add_child(_mud_slider)
	m_row.add_child(_mud_val)
	vbox.add_child(m_row)

	# Rain slider
	var r_row := HBoxContainer.new()
	var r_lbl := Label.new()
	r_lbl.text = "Rain:"
	r_lbl.custom_minimum_size.x = 76.0
	r_row.add_child(r_lbl)
	_rain_slider = HSlider.new()
	_rain_slider.min_value = 0.0
	_rain_slider.max_value = 1.0
	_rain_slider.step = 0.02
	_rain_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rain_val = Label.new()
	_rain_val.custom_minimum_size.x = 34.0
	_rain_val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_rain_slider.value_changed.connect(func(v: float):
		_rain_val.text = "%.2f" % v
		if _syncing: return
		var mgr := _manager()
		if mgr != null:
			mgr.rain_intensity = v
			mgr.rain_ripples = v
			mgr.rain_wetness = v
	)
	r_row.add_child(_rain_slider)
	r_row.add_child(_rain_val)
	vbox.add_child(r_row)

	# Editor mirror toggle
	_mirror_chk = CheckButton.new()
	_mirror_chk.text = "Editor Mirror Preview"
	_mirror_chk.tooltip_text = "Enable live half-res planar reflections for NEXTGEN water inside the 3D editor viewport."
	_mirror_chk.toggled.connect(func(on: bool):
		if _syncing: return
		var mgr := _manager()
		if mgr != null and "editor_mirror_preview" in mgr:
			mgr.editor_mirror_preview = on
	)
	vbox.add_child(_mirror_chk)

	# Reset button
	var reset := Button.new()
	reset.text = "Reset Preview"
	reset.pressed.connect(func():
		var mgr := _manager()
		if mgr != null:
			mgr.quality = WaterManager_Quality_HIGH
			mgr.storm_turbidity = 0.0
			mgr.rain_intensity = 0.0
			mgr.rain_ripples = 0.0
			mgr.rain_wetness = 0.0
			if "editor_mirror_preview" in mgr:
				mgr.editor_mirror_preview = true
		_set_debug_view(0)
		_sync_from_manager()
	)
	vbox.add_child(reset)

	add_child(_popup)


const WaterManager_Quality_DECK := 0
const WaterManager_Quality_LOW := 1
const WaterManager_Quality_MEDIUM := 2
const WaterManager_Quality_HIGH := 3


func _manager() -> Node:
	if not is_inside_tree():
		return null
	return get_tree().root.get_node_or_null("WaterManager")


func _open_popup() -> void:
	_sync_from_manager()
	_popup.reset_size()
	var rect: Rect2 = _btn.get_screen_rect()
	var pos := Vector2i(int(rect.position.x), int(rect.end.y + 4))
	var screen_rect := DisplayServer.screen_get_usable_rect(DisplayServer.window_get_current_screen())
	var pop_sz := _popup.size
	if pop_sz.x > 0 and pop_sz.y > 0 and screen_rect.size.x > 0 and screen_rect.size.y > 0:
		pos.x = clampi(pos.x, screen_rect.position.x, maxi(screen_rect.position.x, screen_rect.end.x - pop_sz.x))
		pos.y = clampi(pos.y, screen_rect.position.y, maxi(screen_rect.position.y, screen_rect.end.y - pop_sz.y))
	_popup.position = pos
	_popup.popup()


func _sync_from_manager() -> void:
	_syncing = true
	var mgr := _manager()
	if mgr != null:
		var q: int = int(mgr.quality)
		for i in _quality_opt.item_count:
			if _quality_opt.get_item_id(i) == q:
				_quality_opt.select(i)
				break
		_mud_slider.value = float(mgr.storm_turbidity)
		_mud_val.text = "%.2f" % float(mgr.storm_turbidity)
		_rain_slider.value = float(mgr.rain_ripples)
		_rain_val.text = "%.2f" % float(mgr.rain_ripples)
		if "editor_mirror_preview" in mgr:
			_mirror_chk.button_pressed = bool(mgr.editor_mirror_preview)
		var bodies = mgr.get("_bodies")
		if bodies is Array:
			for b in bodies:
				if is_instance_valid(b) and "debug_view" in b:
					var dv: int = clampi(int(b.get("debug_view")), 0, _debug_opt.item_count - 1)
					_debug_opt.select(dv)
					break
	_syncing = false


func _set_debug_view(mode: int) -> void:
	var mgr := _manager()
	if mgr == null:
		return
	var bodies = mgr.get("_bodies")
	if bodies is Array:
		for b in bodies:
			if is_instance_valid(b) and "debug_view" in b:
				b.set("debug_view", mode)
