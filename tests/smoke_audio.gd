extends Node

## Headless acceptance test for the T06 audio system.
## Part 1 checks: the AudioDirector autoload exists, the six-bus layout and the
## master limiter are built in code, and render_block produces a finite block of
## the requested length. Later parts add their own checks to this suite.

const EXPECTED_BUSES := ["Master", "Engine", "Road", "Ambient", "SFX", "UI"]

var _passed: int = 0
var _failures: int = 0

func _ready() -> void:
	_check_autoload()
	_check_buses()
	_check_limiter()
	_check_render_block()
	_finish()

func _assert(condition: bool, label: String) -> void:
	if condition:
		_passed += 1
		print("PASS: %s" % label)
	else:
		_failures += 1
		printerr("FAIL: %s" % label)

func _director() -> Node:
	return get_node_or_null("/root/AudioDirector")

func _check_autoload() -> void:
	var d: Node = _director()
	_assert(d != null, "AudioDirector autoload is present")
	if d == null:
		return
	_assert(d.has_method("render_block"), "AudioDirector exposes render_block")
	_assert(d.has_method("set_test_mode") or "test_mode" in d, "AudioDirector exposes a test mode")

func _check_buses() -> void:
	var missing: Array[String] = []
	for bus_name: String in EXPECTED_BUSES:
		if AudioServer.get_bus_index(bus_name) < 0:
			missing.append(bus_name)
	_assert(missing.is_empty(), "all six buses exist (%s missing)" % str(missing))
	_assert(AudioServer.bus_count >= EXPECTED_BUSES.size(), "bus count is at least 6 (got %d)" % AudioServer.bus_count)

	var out_of_range: Array[String] = []
	for i: int in range(AudioServer.bus_count):
		var db: float = AudioServer.get_bus_volume_db(i)
		if db < -30.0 or db > 0.0:
			out_of_range.append("%s=%.1f" % [AudioServer.get_bus_name(i), db])
	_assert(out_of_range.is_empty(), "every bus volume is within -30..0 dB (%s)" % str(out_of_range))

func _check_limiter() -> void:
	var master: int = AudioServer.get_bus_index("Master")
	if master < 0:
		_assert(false, "master bus exists for the limiter check")
		return
	var has_limiter: bool = false
	var ceiling: float = 0.0
	for i: int in range(AudioServer.get_bus_effect_count(master)):
		var fx: AudioEffect = AudioServer.get_bus_effect(master, i)
		if fx is AudioEffectHardLimiter:
			has_limiter = true
			ceiling = (fx as AudioEffectHardLimiter).ceiling_db
	_assert(has_limiter, "Master carries a HardLimiter")
	if has_limiter:
		_assert(ceiling <= -1.0, "limiter ceiling is -1 dB or lower (got %.1f dB)" % ceiling)

func _check_render_block() -> void:
	var d: Node = _director()
	if d == null or not d.has_method("render_block"):
		_assert(false, "render_block available for the block check")
		return
	var block: Variant = d.call("render_block", 512)
	var is_array: bool = block is PackedFloat32Array or block is Array
	_assert(is_array, "render_block returns a sample block")
	if not is_array:
		return
	var samples: PackedFloat32Array = block if block is PackedFloat32Array else PackedFloat32Array(block)
	_assert(samples.size() == 512, "render_block returns 512 frames (got %d)" % samples.size())
	var finite: bool = true
	for v: float in samples:
		if is_nan(v) or is_inf(v):
			finite = false
			break
	_assert(finite, "render_block contains no NaN or Inf")

func _finish() -> void:
	if _failures == 0:
		print("PASS: smoke_audio (%d checks, 0 failures)" % _passed)
		get_tree().quit(0)
	else:
		printerr("FAIL: smoke_audio (%d/%d failed)" % [_failures, _passed + _failures])
		get_tree().quit(1)
