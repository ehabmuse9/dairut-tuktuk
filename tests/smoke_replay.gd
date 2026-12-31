extends Node

## Deterministic replay harness for the T06 gate.
##
## Run:  godot --headless --path . tests/smoke_replay.tscn
##
## It drives the real driving scene through a fixed scripted input timeline
## twice, with the audio random seed pinned, and requires the two runs to
## produce the same speed, position and ride state. If the audio work ever
## reaches into the ride, fork or collision logic, this is what catches it.

const RUN_TICKS: int = 300          # 5 s of simulated driving at 60 Hz
const GAP_FRAMES: int = 3
const AUDIO_SEED: int = 424242
const SPEED_TOLERANCE: float = 0.001
const POSITION_TOLERANCE: float = 0.01

# tick ranges: throttle, brake, steer_left, steer_right
const TIMELINE := [
	{"until": 90, "throttle": true, "brake": false, "left": false, "right": false},
	{"until": 150, "throttle": true, "brake": false, "left": false, "right": true},
	{"until": 210, "throttle": false, "brake": true, "left": false, "right": false},
	{"until": 300, "throttle": true, "brake": false, "left": true, "right": false},
]

enum Phase { RUN_A, GAP_A, RUN_B, GAP_B, DONE }

var world: Node3D
var tuktuk: TuktukDriver
var ride_manager: Node
var rival: Node3D
var passenger: Node3D
var throttle_button: TouchControlButton
var brake_button: TouchControlButton
var steer_left_button: TouchControlButton
var steer_right_button: TouchControlButton

var _phase: int = Phase.RUN_A
var _tick: int = 0
var _gap: int = 0
var _trace_a: Array[Dictionary] = []
var _trace_b: Array[Dictionary] = []
var _current: Array[Dictionary] = []
var _passed: int = 0
var _failures: int = 0

func _ready() -> void:
	_pin_audio_seed()
	_start_run(Phase.RUN_A)

func _pin_audio_seed() -> void:
	var director: Node = get_node_or_null("/root/AudioDirector")
	if director == null:
		return
	if director.has_method("set_test_mode"):
		director.call("set_test_mode", true)
	if director.has_method("set_seed"):
		director.call("set_seed", AUDIO_SEED)

func _start_run(phase: int) -> void:
	_phase = phase
	_tick = 0
	_current = []
	var packed := load("res://scenes/driving.tscn") as PackedScene
	if packed == null:
		_fail("res://scenes/driving.tscn did not load")
		return
	world = packed.instantiate() as Node3D
	add_child(world)
	tuktuk = world.get_node_or_null("Tuktuk") as TuktukDriver
	ride_manager = world.get_node_or_null("RideManager")
	rival = world.get_node_or_null("Rival") as Node3D
	passenger = world.get_node_or_null("Passenger") as Node3D
	throttle_button = world.get_node_or_null("HUD/ThrottleButton") as TouchControlButton
	brake_button = world.get_node_or_null("HUD/BrakeButton") as TouchControlButton
	steer_left_button = world.get_node_or_null("HUD/SteerLeftButton") as TouchControlButton
	steer_right_button = world.get_node_or_null("HUD/SteerRightButton") as TouchControlButton
	if tuktuk == null or throttle_button == null or brake_button == null:
		_fail("driving.tscn is missing Tuktuk or the HUD buttons")
		return
	if ride_manager != null and ride_manager.has_signal("ride_completed"):
		pass

func _physics_process(_delta: float) -> void:
	match _phase:
		Phase.RUN_A, Phase.RUN_B:
			_step_run()
		Phase.GAP_A, Phase.GAP_B:
			_gap += 1
			if _gap >= GAP_FRAMES:
				_gap = 0
				if _phase == Phase.GAP_A:
					_start_run(Phase.RUN_B)
				else:
					_finish()
		Phase.DONE:
			pass

func _step_run() -> void:
	if tuktuk == null:
		_fail("the tuktuk vanished during the run")
		_phase = Phase.DONE
		return
	var step: Dictionary = TIMELINE[TIMELINE.size() - 1]
	for entry: Dictionary in TIMELINE:
		if _tick < int(entry["until"]):
			step = entry
			break
	throttle_button.is_held = bool(step["throttle"])
	brake_button.is_held = bool(step["brake"])
	steer_left_button.is_held = bool(step["left"])
	steer_right_button.is_held = bool(step["right"])

	var sample: Dictionary = {
		"tick": _tick,
		"speed": tuktuk.speed,
		"x": tuktuk.global_position.x,
		"z": tuktuk.global_position.z,
		"phase": _ride_phase(),
		"rival_x": rival.global_position.x if rival != null else 0.0,
	}
	_current.append(sample)
	_tick += 1
	if _tick < RUN_TICKS:
		return

	if _phase == Phase.RUN_A:
		_trace_a = _current
		_phase = Phase.GAP_A
	else:
		_trace_b = _current
		_phase = Phase.GAP_B
	throttle_button.is_held = false
	brake_button.is_held = false
	steer_left_button.is_held = false
	steer_right_button.is_held = false
	_tick = 0
	if world != null:
		world.queue_free()
		world = null
		tuktuk = null

func _ride_phase() -> int:
	if ride_manager == null:
		return -1
	var value: Variant = ride_manager.get("trip_phase")
	if value == null:
		return -1
	return int(value)

func _finish() -> void:
	_phase = Phase.DONE
	_check(_trace_a.size() == _trace_b.size() and _trace_a.size() == RUN_TICKS, "both runs recorded the same number of ticks",
		"A=%d B=%d" % [_trace_a.size(), _trace_b.size()])
	if _trace_a.size() == _trace_b.size():
		var max_speed_delta: float = 0.0
		var max_pos_delta: float = 0.0
		var phase_mismatch: int = 0
		for i: int in range(_trace_a.size()):
			max_speed_delta = maxf(max_speed_delta, absf(float(_trace_a[i]["speed"]) - float(_trace_b[i]["speed"])))
			var dx: float = absf(float(_trace_a[i]["x"]) - float(_trace_b[i]["x"]))
			var dz: float = absf(float(_trace_a[i]["z"]) - float(_trace_b[i]["z"]))
			max_pos_delta = maxf(max_pos_delta, maxf(dx, dz))
			if int(_trace_a[i]["phase"]) != int(_trace_b[i]["phase"]):
				phase_mismatch += 1
		_check(max_speed_delta <= SPEED_TOLERANCE, "two runs agree on speed", "max delta %.6f m/s" % max_speed_delta)
		_check(max_pos_delta <= POSITION_TOLERANCE, "two runs agree on position", "max delta %.6f m" % max_pos_delta)
		_check(phase_mismatch == 0, "two runs agree on the ride phase", "%d ticks disagreed" % phase_mismatch)

	var peak: float = 0.0
	for sample: Dictionary in _trace_a:
		peak = maxf(peak, absf(float(sample["speed"])))
	_check(peak > 5.0, "the scripted timeline actually drove the tuktuk", "peak speed %.2f m/s" % peak)
	var first_phase: int = int(_trace_a[0]["phase"]) if _trace_a.size() > 0 else -1
	_check(first_phase >= 0, "the ride manager reports a phase in the replay scene",
		"phase %d" % first_phase)
	# The ride loop, the fork and the collision keep their own suites
	# (smoke_ride, smoke_fork, smoke_t04_integration); this harness exists to
	# prove the audio work did not make those runs non-deterministic.

	if _failures == 0:
		print("PASS: smoke_replay (%d checks, 0 failures)" % _passed)
	else:
		printerr("FAIL: smoke_replay (%d checks, %d failures)" % [_passed, _failures])
	get_tree().quit(0 if _failures == 0 else 1)

func _check(condition: bool, label: String, detail: String) -> void:
	if condition:
		_passed += 1
		print("PASS: %s (%s)" % [label, detail])
	else:
		_failures += 1
		printerr("FAIL: %s (%s)" % [label, detail])

func _fail(label: String) -> void:
	_failures += 1
	printerr("FAIL: %s" % label)
