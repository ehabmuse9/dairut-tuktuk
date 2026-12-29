class_name TouchControlButton
extends Panel

signal pressed_state_changed(is_held: bool)

@export var button_text: String = "BUTTON"
@export var color_off: Color = Color(0.18, 0.21, 0.27, 1.0)
@export var border_color_off: Color = Color(0.38, 0.43, 0.52, 1.0)
@export var color_on: Color = Color(0.16, 0.85, 0.45, 1.0)
@export var border_color_on: Color = Color(0.85, 1.0, 0.90, 1.0)
@export var text_color_off: Color = Color(0.82, 0.86, 0.92, 1.0)
@export var text_color_on: Color = Color(0.05, 0.14, 0.08, 1.0)

var is_held: bool = false

var _active_touch_indices: Dictionary = {}
var _style_off: StyleBoxFlat
var _style_on: StyleBoxFlat

@onready var _label: Label = $Label


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_style_off = _make_style(color_off, border_color_off, 4, false)
	_style_on = _make_style(color_on, border_color_on, 8, true)
	_label.text = button_text
	_apply_visual()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_APPLICATION_PAUSED:
		clear_touches()


func _input(event: InputEvent) -> void:
	if not (event is InputEventScreenTouch):
		return

	var touch_event := event as InputEventScreenTouch

	if touch_event.canceled or touch_event.index < 0:
		if touch_event.index < 0:
			clear_touches()
		elif _active_touch_indices.has(touch_event.index):
			_active_touch_indices.erase(touch_event.index)
			_update_held_state()
		return

	if touch_event.pressed:
		if _contains_screen_point(touch_event.position):
			_active_touch_indices[touch_event.index] = true
			_update_held_state()
	else:
		if _active_touch_indices.has(touch_event.index):
			_active_touch_indices.erase(touch_event.index)
			_update_held_state()


func clear_touches() -> void:
	if _active_touch_indices.is_empty():
		return
	_active_touch_indices.clear()
	_update_held_state()


func _contains_screen_point(event_pos: Vector2) -> bool:
	var local_pos := get_global_transform_with_canvas().affine_inverse() * event_pos
	return Rect2(Vector2.ZERO, size).has_point(local_pos)


func _update_held_state() -> void:
	var now_held := not _active_touch_indices.is_empty()
	if now_held == is_held:
		return
	is_held = now_held
	_apply_visual()
	pressed_state_changed.emit(is_held)


func _apply_visual() -> void:
	add_theme_stylebox_override("panel", _style_on if is_held else _style_off)
	_label.add_theme_color_override("font_color", text_color_on if is_held else text_color_off)


func _make_style(bg_color: Color, border_color: Color, border_width: int, glowing: bool) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = bg_color
	style.border_color = border_color
	style.set_border_width_all(border_width)
	style.set_corner_radius_all(28)
	if glowing:
		style.shadow_color = Color(bg_color.r, bg_color.g, bg_color.b, 0.55)
		style.shadow_size = 18
	else:
		style.shadow_size = 0
	return style