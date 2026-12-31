extends Node

## Headless check for the T04.6 recoil: the player's own body must react to an
## impact and then settle back, with no latching state.
##
## Run:  godot --headless --path . tests/smoke_impact_recoil.tscn

const SETTLE_SECONDS: float = 1.5

var world: Node3D
var tuktuk: TuktukDriver
var throttle_button: TouchControlButton
var _t: float = 0.0
var _phase: int = 0
var _base_pitch: float = 0.0
var _base_roll: float = 0.0
var _peak_pitch: float = 0.0
var _peak_roll: float = 0.0
var _peak_speed_drop: float = 0.0
var _speed_at_hit: float = 0.0
var _passed: int = 0
var _failures: int = 0

func _ready() -> void:
	var packed := load("res://scenes/driving.tscn") as PackedScene
	if packed == null:
		printerr("FAIL: driving.tscn did not load")
		get_tree().quit(1)
		return
	world = packed.instantiate() as Node3D
	add_child(world)
	tuktuk = world.get_node_or_null("Tuktuk") as TuktukDriver
	if tuktuk == null:
		printerr("FAIL: Tuktuk missing")
		get_tree().quit(1)
		return
	if not tuktuk.has_method("apply_impact"):
		printerr("FAIL: TuktukDriver has no apply_impact")
		get_tree().quit(1)
		return
	throttle_button = world.get_node_or_null("HUD/ThrottleButton") as TouchControlButton
	if throttle_button != null:
		throttle_button.is_held = true
	_base_pitch = tuktuk.body_pitch_degrees()
	_base_roll = tuktuk.body_roll_degrees()

func _physics_process(delta: float) -> void:
	if tuktuk == null:
		return
	_t += delta
	if _phase == 0 and _t > 1.5:
		_speed_at_hit = tuktuk.speed
		if throttle_button != null:
			throttle_button.is_held = false
		tuktuk.apply_impact(1.0, Vector3(0.0, 0.0, -1.0))
		_phase = 1
		return
	if _phase == 1:
		_peak_pitch = maxf(_peak_pitch, absf(tuktuk.body_pitch_degrees() - _base_pitch))
		_peak_roll = maxf(_peak_roll, absf(tuktuk.body_roll_degrees() - _base_roll))
		_peak_speed_drop = maxf(_peak_speed_drop, absf(tuktuk.speed - _speed_at_hit))
		if _t > 1.5 + SETTLE_SECONDS:
			_finish()

func _finish() -> void:
	_phase = 2
	var rest_pitch: float = absf(tuktuk.body_pitch_degrees() - _base_pitch)
	var rest_roll: float = absf(tuktuk.body_roll_degrees() - _base_roll)
	_check(_peak_pitch > 0.5, "the body dives on impact", "peak pitch %.2f deg" % _peak_pitch)
	_check(_peak_roll > 0.5, "the body leans on impact", "peak roll %.2f deg" % _peak_roll)
	_check(_peak_speed_drop > 0.05, "the impact costs speed", "peak speed change %.3f m/s" % _peak_speed_drop)
	_check(rest_pitch < maxf(0.15, _peak_pitch * 0.25), "the dive decays back to rest", "rest pitch %.3f deg against a %.2f deg peak" % [rest_pitch, _peak_pitch])
	_check(rest_roll < maxf(0.15, _peak_roll * 0.25), "the lean decays back to rest", "rest roll %.3f deg against a %.2f deg peak" % [rest_roll, _peak_roll])
	if _failures == 0:
		print("PASS: smoke_impact_recoil (%d checks, 0 failures)" % _passed)
	else:
		printerr("FAIL: smoke_impact_recoil (%d checks, %d failures)" % [_passed, _failures])
	get_tree().quit(0 if _failures == 0 else 1)

func _check(condition: bool, label: String, detail: String) -> void:
	if condition:
		_passed += 1
		print("PASS: %s (%s)" % [label, detail])
	else:
		_failures += 1
		printerr("FAIL: %s (%s)" % [label, detail])
