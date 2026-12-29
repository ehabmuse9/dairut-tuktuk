extends Node

## Headless self-check for the T02 driving prototype.
##
## Run:  godot --headless --path . tests/smoke_driving.tscn
##
## It loads the real driving scene, feeds scripted button states for a few
## seconds of simulated driving and prints PASS/FAIL for the movement rules the
## plan promised. It cannot replace the phone test; it only stops an obviously
## broken build from being handed over.

const STEP_DEFINITIONS := [
	{"name": "standstill_steer", "seconds": 1.5, "throttle": false, "brake": false, "steer": 1.0},
	{"name": "throttle", "seconds": 1.5, "throttle": true, "brake": false, "steer": 0.0},
	{"name": "turn_right", "seconds": 1.0, "throttle": true, "brake": false, "steer": 1.0},
	{"name": "brake_to_reverse", "seconds": 2.0, "throttle": false, "brake": true, "steer": 0.0},
	{"name": "coast", "seconds": 1.0, "throttle": false, "brake": false, "steer": 0.0},
]

var world: Node3D
var tuktuk: TuktukDriver
var camera: Camera3D
var throttle_button: TouchControlButton
var brake_button: TouchControlButton
var steer_left_button: TouchControlButton
var steer_right_button: TouchControlButton

var _step_index := 0
var _step_time := 0.0
var _start_heading := 0.0
var _start_speed := 0.0
var _max_speed := 0.0
var _min_speed := 0.0
var _max_roll := 0.0
var _min_roll := 0.0
var _min_pitch := 0.0
var _max_abs_steer_root_roll := 0.0

var _results: Array[String] = []
var _failures := 0

func _ready() -> void:
	var packed := load("res://scenes/driving.tscn") as PackedScene
	if packed == null:
		printerr("FAIL: res://scenes/driving.tscn did not load")
		get_tree().quit(1)
		return
	world = packed.instantiate() as Node3D
	add_child(world)
	tuktuk = world.get_node_or_null("Tuktuk") as TuktukDriver
	camera = world.get_node_or_null("ChaseCamera") as Camera3D
	throttle_button = world.get_node_or_null("HUD/ThrottleButton") as TouchControlButton
	brake_button = world.get_node_or_null("HUD/BrakeButton") as TouchControlButton
	steer_left_button = world.get_node_or_null("HUD/SteerLeftButton") as TouchControlButton
	steer_right_button = world.get_node_or_null("HUD/SteerRightButton") as TouchControlButton
	if tuktuk == null or camera == null or throttle_button == null or brake_button == null:
		printerr("FAIL: Tuktuk or ChaseCamera missing from driving.tscn")
		get_tree().quit(1)
		return
	_begin_step()

func _physics_process(delta: float) -> void:
	if tuktuk == null:
		return

	_max_speed = maxf(_max_speed, tuktuk.speed)
	_min_speed = minf(_min_speed, tuktuk.speed)
	_max_roll = maxf(_max_roll, tuktuk.body_roll_degrees())
	_min_roll = minf(_min_roll, tuktuk.body_roll_degrees())
	_min_pitch = minf(_min_pitch, tuktuk.body_pitch_degrees())
	_max_abs_steer_root_roll = maxf(_max_abs_steer_root_roll, absf(rad_to_deg(tuktuk.rotation.z)))

	_step_time += delta
	if _step_time < float(STEP_DEFINITIONS[_step_index]["seconds"]):
		return

	_finish_step()
	_step_index += 1
	if _step_index >= STEP_DEFINITIONS.size():
		_finish()
		return
	_begin_step()

func _begin_step() -> void:
	var step: Dictionary = STEP_DEFINITIONS[_step_index]
	# Drive the real buttons, not the driver directly: DrivingWorld polls the
	# button state every physics frame and would overwrite anything else.
	throttle_button.is_held = step["throttle"]
	brake_button.is_held = step["brake"]
	steer_left_button.is_held = float(step["steer"]) < -0.5
	steer_right_button.is_held = float(step["steer"]) > 0.5
	_step_time = 0.0
	_start_heading = tuktuk.heading
	_start_speed = tuktuk.speed
	_max_speed = tuktuk.speed
	_min_speed = tuktuk.speed
	_max_roll = tuktuk.body_roll_degrees()
	_min_roll = tuktuk.body_roll_degrees()
	_min_pitch = tuktuk.body_pitch_degrees()

func _finish_step() -> void:
	var step_name: String = STEP_DEFINITIONS[_step_index]["name"]
	var heading_delta := tuktuk.heading - _start_heading
	match step_name:
		"standstill_steer":
			_check("no turning on the spot", absf(heading_delta) < 0.01, "heading changed %.3f rad" % heading_delta)
			_check("no lean at standstill", absf(tuktuk.body_roll_degrees()) < 0.5, "roll %.2f deg" % tuktuk.body_roll_degrees())
			_check("no creep at standstill", absf(tuktuk.speed) < 0.01, "speed %.2f" % tuktuk.speed)
		"throttle":
			_check("throttle accelerates", _max_speed > 8.0, "top speed in 1.5 s was %.2f m/s" % _max_speed)
			_check("acceleration squat is visible", tuktuk.body_pitch_degrees() > 0.2, "pitch %.2f deg" % tuktuk.body_pitch_degrees())
		"turn_right":
			_check("steer right turns right", heading_delta < -0.3, "heading delta %.3f rad" % heading_delta)
			_check("body leans while turning", _max_roll > 2.0, "max roll %.2f deg" % _max_roll)
			_check("lean is outward for a right turn", _max_roll > 0.0, "max roll %.2f deg" % _max_roll)
		"brake_to_reverse":
			_check("brake stops the tuktuk", _min_speed <= 0.05, "min speed %.2f" % _min_speed)
			_check("holding brake reverses", tuktuk.speed < -0.3, "end speed %.2f" % tuktuk.speed)
			_check("brake dive is visible", _min_pitch < -0.3, "min pitch %.2f deg" % _min_pitch)
		"coast":
			_check("coasting slows down", absf(tuktuk.speed) < absf(_start_speed) + 0.01, "speed %.2f from %.2f" % [tuktuk.speed, _start_speed])
	_check("root node stays upright (lean lives on the Body child)", _max_abs_steer_root_roll < 0.01, "root roll %.3f deg" % _max_abs_steer_root_roll)
	_check("camera stays behind and above", camera.global_position.distance_to(tuktuk.global_position) > 4.0 and camera.global_position.y > tuktuk.global_position.y + 1.0, "camera %s" % camera.global_position)

func _check(label: String, passed: bool, detail: String) -> void:
	if passed:
		_results.append("PASS  %s  (%s)" % [label, detail])
	else:
		_failures += 1
		_results.append("FAIL  %s  (%s)" % [label, detail])

func _finish() -> void:
	for line in _results:
		print(line)
	print("---")
	if _failures == 0:
		print("SMOKE TEST PASSED (%d checks)" % _results.size())
	else:
		print("SMOKE TEST FAILED (%d of %d checks)" % [_failures, _results.size()])
	get_tree().quit(0 if _failures == 0 else 1)
