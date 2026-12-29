extends Control

var turn_left_applied: bool = false
var throttle_applied: bool = false

@onready var left_turn_button: TouchControlButton = $LeftTurnButton
@onready var throttle_button: TouchControlButton = $ThrottleButton
@onready var status_label: Label = $StatusLabel


func _ready() -> void:
	left_turn_button.pressed_state_changed.connect(_on_left_turn_changed)
	throttle_button.pressed_state_changed.connect(_on_throttle_changed)
	_update_status_label()


func _on_left_turn_changed(is_held: bool) -> void:
	turn_left_applied = is_held
	_update_status_label()


func _on_throttle_changed(is_held: bool) -> void:
	throttle_applied = is_held
	_update_status_label()


func _update_status_label() -> void:
	var left_text := "ON" if turn_left_applied else "OFF"
	var throttle_text := "ON" if throttle_applied else "OFF"
	status_label.text = "LEFT TURN: %s    |    THROTTLE: %s" % [left_text, throttle_text]