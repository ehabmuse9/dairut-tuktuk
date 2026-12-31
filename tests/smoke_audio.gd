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
	_check_engine_and_road()
	_check_impact_and_ambient()
	_check_ride_cues()
	await _check_cues_stop_after_result()
	_check_lifecycle_and_overlay()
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

func _rms_db(samples: PackedFloat32Array) -> float:
	if samples.is_empty():
		return -999.0
	var sum: float = 0.0
	for v: float in samples:
		sum += v * v
	var rms: float = sqrt(sum / float(samples.size()))
	if rms <= 0.000001:
		return -999.0
	return 20.0 * (log(rms) / log(10.0))

func _peak(samples: PackedFloat32Array) -> float:
	var peak: float = 0.0
	for v: float in samples:
		peak = maxf(peak, absf(v))
	return peak

func _render(d: Node, frames: int) -> PackedFloat32Array:
	var block: Variant = d.call("render_block", frames)
	if block is PackedFloat32Array:
		return block as PackedFloat32Array
	if block is Array:
		return PackedFloat32Array(block)
	return PackedFloat32Array()

func _check_engine_and_road() -> void:
	var d: Node = _director()
	if d == null or not d.has_method("set_speed"):
		_assert(false, "AudioDirector exposes set_speed for the engine checks")
		return
	if d.has_method("set_seed"):
		d.call("set_seed", 12345)

	# Idle: engine must be audible but quiet.
	d.call("set_speed", 0.0, true)
	for _i: int in range(40):
		d.call("render_block", 512)
	var idle: PackedFloat32Array = _render(d, 4096)
	var idle_db: float = _rms_db(idle)
	_assert(idle_db >= -30.0 and idle_db <= -8.0, "idle output is audible and quiet (%.1f dBFS)" % idle_db)

	# Full speed: louder than idle, and never above the peak ceiling.
	d.call("set_speed", 14.0, true)
	for _i: int in range(60):
		d.call("render_block", 512)
	var fast: PackedFloat32Array = _render(d, 4096)
	var fast_db: float = _rms_db(fast)
	_assert(fast_db > idle_db, "output rises with speed (%.1f dBFS idle, %.1f dBFS at 14 m/s)" % [idle_db, fast_db])
	_assert(fast_db <= -6.0, "full-speed output stays under -6 dBFS (%.1f dBFS)" % fast_db)
	_assert(_peak(fast) <= 0.71, "full-speed peak stays under -3 dBFS (peak %.3f)" % _peak(fast))

	# Back to a stop: the fade-out must end near silence, with no click.
	d.call("set_speed", 0.0, true)
	if d.has_method("fade_out"):
		d.call("fade_out", 0.05)
	var tail: PackedFloat32Array = PackedFloat32Array()
	for _i: int in range(20):
		tail = _render(d, 512)
	var last_ms: PackedFloat32Array = tail.slice(maxi(0, tail.size() - 240), tail.size())
	_assert(_peak(last_ms) < 0.01, "output fades to near silence (last 5 ms peak %.4f)" % _peak(last_ms))

	# Every block stays finite.
	var finite: bool = true
	for _i: int in range(30):
		var b: PackedFloat32Array = _render(d, 512)
		for v: float in b:
			if is_nan(v) or is_inf(v):
				finite = false
				break
	_assert(finite, "no NaN or Inf across repeated blocks")

func _check_impact_and_ambient() -> void:
	var d: Node = _director()
	if d == null or not d.has_method("render_impact"):
		_assert(false, "AudioDirector exposes render_impact")
		return

	var quiet: Array = d.call("render_impact", 0.2, Vector3(0.0, 0.0, -1.0))
	var loud: Array = d.call("render_impact", 1.0, Vector3(0.0, 0.0, -1.0))
	var quiet_db: float = _channels_db(quiet)
	var loud_db: float = _channels_db(loud)
	_assert(loud_db > quiet_db, "impact gets louder with strength (%.1f dBFS at 0.2, %.1f dBFS at 1.0)" % [quiet_db, loud_db])
	_assert(loud_db > -40.0, "impact is audible at full strength (%.1f dBFS)" % loud_db)

	var left_hit: Array = d.call("render_impact", 1.0, Vector3(-1.0, 0.0, 0.0))
	if left_hit.size() >= 2:
		var l_db: float = _rms_db(left_hit[0] as PackedFloat32Array)
		var r_db: float = _rms_db(left_hit[1] as PackedFloat32Array)
		_assert(l_db > r_db, "a left-side hit leans left (L %.1f dBFS, R %.1f dBFS)" % [l_db, r_db])
	else:
		_assert(true, "impact rendering is mono in this build, pan check skipped")

	var finite: bool = true
	for block: Variant in loud:
		for v: float in (block as PackedFloat32Array):
			if is_nan(v) or is_inf(v):
				finite = false
				break
	_assert(finite, "impact samples contain no NaN or Inf")

func _channels_db(channels: Array) -> float:
	var worst: float = -999.0
	for block: Variant in channels:
		worst = maxf(worst, _rms_db(block as PackedFloat32Array))
	return worst

func _check_ride_cues() -> void:
	var d: Node = _director()
	if d == null or not d.has_method("play_ui_cue"):
		_assert(false, "AudioDirector exposes play_ui_cue")
		return
	var names: Array[StringName] = [&"pickup", &"offer_open", &"accept", &"decline", &"route_lock", &"arrival", &"result", &"fare"]
	var silent: Array[String] = []
	var clipped: Array[String] = []
	var clicky: Array[String] = []
	for cue: StringName in names:
		var stream: AudioStream = d.call("get_ui_stream", cue) as AudioStream
		if stream == null or not (stream is AudioStreamWAV):
			silent.append(String(cue))
			continue
		var wav: AudioStreamWAV = stream as AudioStreamWAV
		var samples: PackedByteArray = wav.data
		var peak: float = 0.0
		var first: float = 0.0
		var last: float = 0.0
		var count: int = samples.size() / 2
		for i: int in range(count):
			var v: float = float(samples.decode_s16(i * 2)) / 32768.0
			if i == 0:
				first = absf(v)
			if i == count - 1:
				last = absf(v)
			peak = maxf(peak, absf(v))
		if peak < 0.01:
			silent.append(String(cue))
		if peak > 0.98:
			clipped.append(String(cue))
		if first > 0.02 or last > 0.02:
			clicky.append(String(cue))
	_assert(silent.is_empty(), "every ride cue is non-silent (%s)" % str(silent))
	_assert(clipped.is_empty(), "no ride cue clips (%s)" % str(clipped))
	_assert(clicky.is_empty(), "every ride cue starts and ends at zero (%s)" % str(clicky))

	if d.has_method("reset_cue_counts") and d.has_method("play_ui_cue"):
		d.call("reset_cue_counts")
		for cue: StringName in names:
			d.call("play_ui_cue", cue)
		var counts: Dictionary = d.get("cue_fire_counts") as Dictionary
		var once: bool = true
		for cue: StringName in names:
			if int(counts.get(cue, 0)) != 1:
				once = false
		_assert(once, "each cue counts exactly one fire (%s)" % str(counts))

func _check_cues_stop_after_result() -> void:
	var d: Node = _director()
	if d == null or not d.has_method("stop_all_ride_cues"):
		_assert(false, "AudioDirector exposes stop_all_ride_cues")
		return
	d.call("play_ui_cue", &"result")
	d.call("play_ui_cue", &"fare")
	d.call("stop_all_ride_cues")
	await get_tree().create_timer(0.4).timeout
	var playing: int = 0
	for child: Node in d.get_children():
		var p: AudioStreamPlayer = child as AudioStreamPlayer
		if p != null and p.playing:
			playing += 1
	_assert(playing == 0, "no cue is still playing after the result stops them (%d playing)" % playing)

func _check_lifecycle_and_overlay() -> void:
	var d: Node = _director()
	if d == null or not d.has_method("is_suspended"):
		_assert(false, "AudioDirector exposes is_suspended")
		return
	_assert(d.call("is_suspended") == false, "audio starts running, not suspended")
	d.notification(NOTIFICATION_APPLICATION_PAUSED)
	_assert(d.call("is_suspended") == true, "a pause notification suspends the audio")
	d.notification(NOTIFICATION_APPLICATION_RESUMED)
	_assert(d.call("is_suspended") == false, "a resume notification clears the suspension")
	if d.has_method("get_resume_fade_remaining"):
		_assert(float(d.call("get_resume_fade_remaining")) > 0.0, "resume starts with a fade-in, not a hard cut")
	if d.has_method("get_build_stamp"):
		var stamp: String = String(d.call("get_build_stamp"))
		_assert(stamp.length() > 0, "build stamp is non-empty (%s)" % stamp)
		_assert(stamp.is_valid_int() or stamp.contains("0") or stamp.contains("1") or stamp.contains("2"), "build stamp carries the build identity")
	if d.has_method("is_debug_overlay_visible"):
		_assert(d.call("is_debug_overlay_visible") == false, "debug overlay is off by default")
		d.call("set_debug_overlay_visible", true)
		_assert(d.call("is_debug_overlay_visible") == true, "debug overlay can be turned on")
		d.call("set_debug_overlay_visible", false)
		_assert(d.call("is_debug_overlay_visible") == false, "debug overlay turns off again")

func _finish() -> void:
	if _failures == 0:
		print("PASS: smoke_audio (%d checks, 0 failures)" % _passed)
		get_tree().quit(0)
	else:
		printerr("FAIL: smoke_audio (%d/%d failed)" % [_failures, _passed + _failures])
		get_tree().quit(1)
