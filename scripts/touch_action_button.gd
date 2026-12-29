class_name TouchActionButton
extends Panel

signal activated()

@export var button_text: String = ""
@export var enabled: bool = true

var _active_touch_index: int = -1

@onready var _label: Label = $Label


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.text = button_text
	_apply_enabled_visual()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_APPLICATION_PAUSED:
		_active_touch_index = -1
	elif what == NOTIFICATION_VISIBILITY_CHANGED and not is_visible_in_tree():
		_active_touch_index = -1


func _input(event: InputEvent) -> void:
	if not (event is InputEventScreenTouch):
		return

	var touch_event := event as InputEventScreenTouch

	if touch_event.canceled or touch_event.index < 0:
		if touch_event.index < 0 or touch_event.index == _active_touch_index:
			_active_touch_index = -1
		return

	if touch_event.pressed:
		if _active_touch_index == -1 and enabled and is_visible_in_tree():
			if _contains_screen_point(touch_event.position):
				_active_touch_index = touch_event.index
	else:
		if touch_event.index == _active_touch_index:
			_active_touch_index = -1
			if enabled and is_visible_in_tree() and _contains_screen_point(touch_event.position):
				activated.emit()


func set_enabled(value: bool) -> void:
	enabled = value
	if not enabled:
		_active_touch_index = -1
	_apply_enabled_visual()


func _contains_screen_point(event_pos: Vector2) -> bool:
	var local_pos := get_global_transform_with_canvas().affine_inverse() * event_pos
	return Rect2(Vector2.ZERO, size).has_point(local_pos)


func _apply_enabled_visual() -> void:
	if _label == null:
		return
	_label.modulate = Color(1.0, 1.0, 1.0, 1.0) if enabled else Color(1.0, 1.0, 1.0, 0.45)
