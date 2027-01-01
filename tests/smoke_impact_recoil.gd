extends Node

## Headless check for the T04.6 recoil: the player's own body must react to an
## impact and then settle back, with no latching state.
##
## Run:  godot --headless --path . tests/smoke_impact_recoil.tscn

const SETTLE_SECONDS: float = 1.5

## Latch phase: the penalty must not be rebuildable in a frame, must still be
## holding inside the window, and must be gone once the window has passed.
## Position is irrelevant here: the throttle model lives in `speed`, and a wall
## stop does not touch that scalar.
const LATCH_MARKS: Array[float] = [0.10, 0.50, 0.60, 1.00]
const LATCH_END: float = 1.00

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
var _latch_t: float = 0.0
var _latch_hit: bool = false
var _latch_samples: Dictionary = {}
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
	if _phase == 2:
		_run_latch_phase(delta)
		return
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
	_start_latch_phase()

## Second phase: hold the throttle, hit at full strength from top speed, and
## watch what the speed does afterwards.
func _start_latch_phase() -> void:
	if throttle_button != null:
		throttle_button.is_held = true
	_phase = 2
	_latch_t = 0.0
	_latch_hit = false
	_latch_samples.clear()

func _run_latch_phase(delta: float) -> void:
	_latch_t += delta
	if not _latch_hit:
		tuktuk.speed = tuktuk.max_speed
		tuktuk.apply_impact(1.0, Vector3(0.0, 0.0, -1.0))
		_latch_hit = true
		_latch_t = 0.0
		return
	for mark: float in LATCH_MARKS:
		if not _latch_samples.has(mark) and _latch_t >= mark:
			_latch_samples[mark] = tuktuk.speed
	if _latch_t >= LATCH_END:
		_finish_all()

func _finish_all() -> void:
	_phase = 3
	var top: float = tuktuk.max_speed
	var s10: float = float(_latch_samples.get(0.10, -1.0))
	var s50: float = float(_latch_samples.get(0.50, -1.0))
	var s60: float = float(_latch_samples.get(0.60, -1.0))
	var s100: float = float(_latch_samples.get(1.00, -1.0))
	print("LATCH samples: 0.10s=%.2f 0.50s=%.2f 0.60s=%.2f 1.00s=%.2f top=%.2f" % [s10, s50, s60, s100, top])
	_check(s10 >= 0.0 and s10 < top - 2.0, "a full hit takes a real bite out of top speed", "%.2f m/s at 0.10 s against a top of %.2f" % [s10, top])
	_check(s50 >= 0.0 and s50 < top - 0.5, "the throttle has not rebuilt the lost speed inside the window", "%.2f m/s at 0.50 s against a top of %.2f" % [s50, top])
	_check(s60 >= 0.0 and s60 < top - 0.05, "the window is still holding at its close", "%.2f m/s at 0.60 s against a top of %.2f" % [s60, top])
	_check(s100 >= top - 0.2, "the speed is restored once the window has passed", "%.2f m/s at 1.00 s against a top of %.2f" % [s100, top])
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
