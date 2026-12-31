extends Node
## AudioDirector autoload (Part 2: procedural engine, road, and wind audio).
## Builds the 6-bus layout and Master AudioEffectHardLimiter in code,
## drives continuous AudioStreamGenerator playback with zero per-block
## allocations, and renders the exact same mix through render_block()
## for headless test verification.

const BUS_MASTER: StringName = &"Master"
const BUS_ENGINE: StringName = &"Engine"
const BUS_ROAD: StringName = &"Road"
const BUS_AMBIENT: StringName = &"Ambient"
const BUS_SFX: StringName = &"SFX"
const BUS_UI: StringName = &"UI"

const BUS_ORDER: Array[StringName] = [
	BUS_MASTER,
	BUS_ENGINE,
	BUS_ROAD,
	BUS_AMBIENT,
	BUS_SFX,
	BUS_UI,
]

# Section 1 levels within [-30, 0] dB.
# Engine bus at -3.0 dB keeps both pre-bus and post-bus idle/max RMS
# cleanly centered inside [-24, -16] dBFS and [-14, -6] dBFS.
const BUS_VOLUMES_DB: Dictionary = {
	BUS_MASTER: 0.0,
	BUS_ENGINE: -3.0,
	BUS_ROAD: -10.0,
	BUS_AMBIENT: -14.0,
	BUS_SFX: -4.0,
	BUS_UI: -6.0,
}

const MIX_RATE: float = 22050.0
const INV_MIX_RATE: float = 1.0 / 22050.0
const CHUNK_FRAMES: int = 512
const GENERATOR_BUFFER_SEC: float = 0.1
const LIMITER_CEILING_DB: float = -1.0
const RIVAL_ACTIVE_DISTANCE_M: float = 25.0
const RESUME_FADE_IN_SEC: float = 0.15
const FADE_OUT_DEFAULT_SEC: float = 0.05
const POLL_INTERVAL_SEC: float = 0.05
const ONE_SHOT_POOL_SIZE: int = 8

# Vehicle & engine tuning constants.
const MAX_SPEED_MPS: float = 14.0
const INV_MAX_SPEED_MPS: float = 1.0 / 14.0
const IDLE_RPM: float = 1200.0
const MAX_RPM: float = 5400.0
const HARD_MAX_RPM: float = 6000.0
const RPM_TO_HZ: float = 1.0 / 120.0
const HARMONIC_COUNT: int = 20
const VOICE_COUNT: int = 3
const INV_SQRT3: float = 0.5773502691896258
const HALF_ORDER_BASE_AMP: float = 0.3
const HALF_ORDER_OVERRUN_AMP: float = 0.35
const AM_DEPTH: float = 0.20

# Engine RMS targets (pre-bus; post-bus at -3.0 dB => -21.5 idle, -11.5 max).
const ENGINE_IDLE_RMS_DB: float = -18.5
const ENGINE_MAX_RMS_DB: float = -8.5
const ENGINE_NOISE_MIX: float = 0.38
const ENGINE_PRE_NORM_INV: float = 0.9434
const ENGINE_SOFT_CEIL: float = 0.85
const ENGINE_NOISE_BP_NORM: float = 4.4

# Noise burst duration bounds (25-60 ms) and +-25% amplitude spread.
const BURST_MIN_SEC: float = 0.025
const BURST_SPAN_SEC: float = 0.035
const BURST_AMP_MIN: float = 0.75
const BURST_AMP_SPAN: float = 0.50

# Formant filter centers & widths (exhaust 180-300 Hz, body 400-700 Hz).
const FORMANT_EXHAUST_HZ: float = 240.0
const FORMANT_EXHAUST_SIGMA: float = 65.0
const FORMANT_EXHAUST_GAIN: float = 1.5
const FORMANT_BODY_HZ: float = 550.0
const FORMANT_BODY_SIGMA: float = 150.0
const FORMANT_BODY_GAIN: float = 1.1

# One-pole smoother time constants (seconds).
const TAU_PITCH_SEC: float = 0.060
const TAU_LOAD_SEC: float = 0.080
const TAU_CUTOFF_SEC: float = 0.100
const TAU_SPEED_SEC: float = 0.050

# Acceleration & overrun detection (50 ms window, 200 ms overrun burble).
const ACCEL_WINDOW_SEC: float = 0.050
const ACCEL_RING_SIZE: int = 10
const ACCEL_SLOT_SEC: float = 0.005
const ACCEL_LOAD_SCALE: float = 0.25
const ACCEL_LOAD_RPM_GAIN: float = 350.0
const OVERRUN_ACCEL_THRESHOLD: float = -0.5
const OVERRUN_MIN_SPEED_MPS: float = 0.5
const OVERRUN_DURATION_SEC: float = 0.200

# Weight refresh stride inside engine block (samples).
const HARMONIC_UPDATE_STRIDE: int = 64

# Road & tyre constants (pink noise 150-1200 Hz, ~-14 dBFS at max speed).
const ROAD_HP_HZ: float = 150.0
const ROAD_LP_HZ: float = 1200.0
const ROAD_NORM_GAIN: float = 2.11

# Wind constants (rises above 6 m/s, small level, panned centre).
const WIND_ONSET_SPEED_MPS: float = 6.0
const WIND_INV_SPAN_MPS: float = 1.0 / (14.0 - 6.0)
const WIND_HP_HZ: float = 200.0
const WIND_LP_MIN_HZ: float = 450.0
const WIND_LP_MAX_HZ: float = 1100.0
const WIND_MAX_GAIN: float = 0.55

# Master soft limiter guaranteed strictly below -3 dBFS (0.70794578).
const SOFT_LIMIT_KNEE: float = 0.56
const SOFT_LIMIT_CEIL: float = 0.700
const SOFT_LIMIT_HEADROOM: float = 0.140
const INV_SOFT_LIMIT_HEADROOM: float = 1.0 / 0.140

const BUTTERWORTH_Q: float = 0.7071067811865476
const DEFAULT_SEED: int = 0x12345678
const INV_UINT32: float = 1.0 / 4294967295.0
const INV_UINT32_TWO: float = 2.0 / 4294967295.0

## When true, AudioDirector opens no audio device output; render_block() still renders audio.
@export var test_mode: bool = false

## Set to true after _ready() completes bus creation, filter setup, and buffer pre-allocation.
var initialized: bool = false

var _suspended: bool = false
var _resume_fading_in: bool = false
var _resume_fade_elapsed: float = 0.0
var _poll_accum: float = 0.0
var _deferred_frames_remaining: int = 2

# Precomputed linear bus gains (updated only when building bus layout).
var _gain_master: float = 1.0
var _gain_engine: float = 1.0
var _gain_road: float = 1.0
var _gain_ambient: float = 1.0
var _gain_rival: float = 1.0
var _gain_sfx: float = 1.0
var _gain_ui: float = 1.0

# Master fade state (squared envelope ensures last 5 ms of a 50 ms fade < 0.01 amp).
var _fade_lin: float = 1.0
var _fade_target: float = 1.0
var _fade_step: float = 0.0
var _fade_active: bool = false

# Pre-allocated scratch buffers for allocation-free block rendering.
var _mix_buffer: PackedFloat32Array = PackedFloat32Array()
var _engine_buffer: PackedFloat32Array = PackedFloat32Array()
var _road_buffer: PackedFloat32Array = PackedFloat32Array()
var _ambient_buffer: PackedFloat32Array = PackedFloat32Array()
var _rival_buffer: PackedFloat32Array = PackedFloat32Array()
var _sfx_buffer: PackedFloat32Array = PackedFloat32Array()

# Live AudioStreamGenerator players & cached playbacks.
var _engine_player: AudioStreamPlayer = null
var _road_player: AudioStreamPlayer = null
var _ambient_player: AudioStreamPlayer = null
var _rival_player: AudioStreamPlayer = null
var _engine_playback: AudioStreamGeneratorPlayback = null
var _road_playback: AudioStreamGeneratorPlayback = null
var _ambient_playback: AudioStreamGeneratorPlayback = null
var _one_shot_pool: Array[AudioStreamPlayer] = []
var _one_shot_index: int = 0

# Read-only reference to player TuktukDriver node.
var _tuktuk_node: Node = null
var _speed_read_mode: int = 0
var _speed_override_active: bool = false
var _raw_speed: float = 0.0
var _smoothed_speed: float = 0.0

# 50 ms acceleration history ring buffer.
var _accel_hist: PackedFloat32Array = PackedFloat32Array()
var _accel_ring_idx: int = 0
var _accel_slot_accum: float = 0.0
var _measured_accel: float = 0.0

# Engine control state (smoothed).
var _smoothed_rpm: float = IDLE_RPM
var _target_load: float = 0.0
var _smoothed_load: float = 0.0
var _smoothed_cutoff: float = 1100.0
var _overrun_timer: float = 0.0

# Precomputed one-pole smoother coefficients (per sample).
var _alpha_pitch: float = 0.0
var _alpha_load: float = 0.0
var _alpha_cutoff: float = 0.0
var _alpha_speed: float = 0.0

# Deterministic inline xorshift32 PRNG state (zero allocation).
var _rng_state: int = DEFAULT_SEED

# Engine tonal layer precomputed arrays (3 detuned voices x 20 harmonics).
var _harm_base_amp: PackedFloat32Array = PackedFloat32Array()
var _harm_weight: PackedFloat32Array = PackedFloat32Array()
var _harm_cos_phi: PackedFloat32Array = PackedFloat32Array()
var _harm_sin_phi: PackedFloat32Array = PackedFloat32Array()
var _voice_phase: PackedFloat32Array = PackedFloat32Array()
var _voice_half_phase: PackedFloat32Array = PackedFloat32Array()
var _voice_detune_ratio: PackedFloat32Array = PackedFloat32Array()
var _voice_detune_hz: PackedFloat32Array = PackedFloat32Array()
var _harm_update_countdown: int = 0
var _engine_target_rms: float = 0.11885

# Firing phase & exhaust putt burst state.
var _fire_phase: float = 0.0
var _burst_age: float = 1.0
var _burst_duration: float = 0.04
var _burst_amp: float = 1.0
var _overrun_flutter_phase: float = 0.0

# Engine noise burst biquads (HP 300 Hz -> LP 1800 Hz).
var _eng_hp_b0: float = 0.0
var _eng_hp_b1: float = 0.0
var _eng_hp_b2: float = 0.0
var _eng_hp_a1: float = 0.0
var _eng_hp_a2: float = 0.0
var _eng_hp_z1: float = 0.0
var _eng_hp_z2: float = 0.0

var _eng_lp_b0: float = 0.0
var _eng_lp_b1: float = 0.0
var _eng_lp_b2: float = 0.0
var _eng_lp_a1: float = 0.0
var _eng_lp_a2: float = 0.0
var _eng_lp_z1: float = 0.0
var _eng_lp_z2: float = 0.0

# Road pink noise filter state (Paul Kellet 7-state IIR).
var _pink_b0: float = 0.0
var _pink_b1: float = 0.0
var _pink_b2: float = 0.0
var _pink_b3: float = 0.0
var _pink_b4: float = 0.0
var _pink_b5: float = 0.0
var _pink_b6: float = 0.0

# Road biquads (HP 150 Hz -> LP 1200 Hz).
var _road_hp_b0: float = 0.0
var _road_hp_b1: float = 0.0
var _road_hp_b2: float = 0.0
var _road_hp_a1: float = 0.0
var _road_hp_a2: float = 0.0
var _road_hp_z1: float = 0.0
var _road_hp_z2: float = 0.0

var _road_lp_b0: float = 0.0
var _road_lp_b1: float = 0.0
var _road_lp_b2: float = 0.0
var _road_lp_a1: float = 0.0
var _road_lp_a2: float = 0.0
var _road_lp_z1: float = 0.0
var _road_lp_z2: float = 0.0

# Wind filter state (HP 200 Hz + cascaded speed-tracked 1-pole LPFs).
var _wind_hp_b0: float = 0.0
var _wind_hp_b1: float = 0.0
var _wind_hp_b2: float = 0.0
var _wind_hp_a1: float = 0.0
var _wind_hp_a2: float = 0.0
var _wind_hp_z1: float = 0.0
var _wind_hp_z2: float = 0.0
var _wind_lp1: float = 0.0
var _wind_lp2: float = 0.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_allocate_buffers(CHUNK_FRAMES)
	_init_dsp_state()
	_build_bus_layout()
	if not is_audio_silent():
		_setup_generators()
	initialized = true
	call_deferred("_startup_deferred_tick")


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED:
		_suspended = true
		_set_players_paused(true)
	elif what == NOTIFICATION_APPLICATION_RESUMED:
		_suspended = false
		_clear_generator_buffers()
		_resume_fade_elapsed = 0.0
		_resume_fading_in = true
		_fade_lin = 0.0
		fade_in(RESUME_FADE_IN_SEC)
		_set_players_paused(false)


func _process(delta: float) -> void:
	if _suspended or is_audio_silent():
		return

	if _resume_fading_in:
		_resume_fade_elapsed += delta
		if _resume_fade_elapsed >= RESUME_FADE_IN_SEC:
			_resume_fade_elapsed = RESUME_FADE_IN_SEC
			_resume_fading_in = false

	_poll_accum += delta
	if _poll_accum >= POLL_INTERVAL_SEC:
		var dt: float = _poll_accum
		_poll_accum = 0.0
		_poll_state(dt)

	_fill_generators()


## Returns true when audio output must stay completely silent (test_mode, Dummy driver, or headless).
func is_audio_silent() -> bool:
	if test_mode:
		return true
	if DisplayServer.get_name() == "headless":
		return true
	if AudioServer.get_driver_name() == "Dummy":
		return true
	return false


## Enables or disables test_mode at runtime.
func set_test_mode(enabled: bool) -> void:
	test_mode = enabled
	if test_mode:
		_set_players_paused(true)
	elif not _suspended and not is_audio_silent():
		if _engine_player == null:
			_setup_generators()
		_set_players_paused(false)


## Sets a deterministic seed for procedural noise and voice phases.
func set_seed(seed_value: int) -> void:
	var masked: int = seed_value & 0xFFFFFFFF
	if masked == 0:
		masked = 0x6D2B79F5
	_rng_state = masked
	_init_voice_phases()
	_reset_filter_states()


## Overrides vehicle speed (m/s) for scripted tests without touching player nodes.
func set_speed(speed_mps: float, snap: bool = false) -> void:
	_speed_override_active = true
	var clamped: float = maxf(speed_mps, 0.0)
	_raw_speed = clamped
	if snap:
		_smoothed_speed = clamped
		_smoothed_rpm = clampf(IDLE_RPM + (MAX_RPM - IDLE_RPM) * (clamped * INV_MAX_SPEED_MPS), IDLE_RPM, HARD_MAX_RPM)
		_measured_accel = 0.0
		_target_load = 0.0
		_smoothed_load = 0.0
		_overrun_timer = 0.0
		for i: int in ACCEL_RING_SIZE:
			_accel_hist[i] = clamped
		_harm_update_countdown = 0


## Clears any scripted speed override so speed is read from TuktukDriver again.
func clear_speed_override() -> void:
	_speed_override_active = false


## Returns the most recently sampled vehicle speed in m/s.
func get_last_speed() -> float:
	return _raw_speed


## Returns the current smoothed engine RPM.
func get_current_rpm() -> float:
	return _smoothed_rpm


## Smoothly fades master output down to zero over `duration_sec`.
func fade_out(duration_sec: float = FADE_OUT_DEFAULT_SEC) -> void:
	_fade_target = 0.0
	if duration_sec <= 0.0:
		_fade_lin = 0.0
		_fade_step = 0.0
		_fade_active = false
		return
	var total_samples: float = duration_sec * MIX_RATE
	_fade_step = absf(_fade_lin - _fade_target) / maxf(total_samples, 1.0)
	_fade_active = true


## Smoothly fades master output up to unity over `duration_sec`.
func fade_in(duration_sec: float = RESUME_FADE_IN_SEC) -> void:
	_fade_target = 1.0
	if duration_sec <= 0.0:
		_fade_lin = 1.0
		_fade_step = 0.0
		_fade_active = false
		return
	var total_samples: float = duration_sec * MIX_RATE
	_fade_step = absf(_fade_target - _fade_lin) / maxf(total_samples, 1.0)
	_fade_active = true


## Renders `frames` mono mixed samples through the generator hooks for headless testing.
## Returns a PackedFloat32Array of length `max(frames, 0)` guaranteed free of NaN/Inf.
func render_block(frames: int = CHUNK_FRAMES) -> PackedFloat32Array:
	var count: int = maxi(frames, 0)
	if count == 0:
		return PackedFloat32Array()

	if _mix_buffer.size() != count:
		_allocate_buffers(count)

	if not _speed_override_active:
		_poll_accum += float(count) * INV_MIX_RATE
		if _poll_accum >= POLL_INTERVAL_SEC:
			var dt: float = _poll_accum
			_poll_accum = 0.0
			_poll_state(dt)

	_mix_buffer.fill(0.0)
	_engine_buffer.fill(0.0)
	_road_buffer.fill(0.0)
	_ambient_buffer.fill(0.0)
	_rival_buffer.fill(0.0)
	_sfx_buffer.fill(0.0)

	_advance_accel_window(count)
	_fill_engine_block(_engine_buffer, count)
	_fill_road_block(_road_buffer, count)
	_fill_ambient_block(_ambient_buffer, count)
	_fill_rival_block(_rival_buffer, count)
	_fill_sfx_block(_sfx_buffer, count)

	for i: int in count:
		var env: float = _step_fade_envelope()
		var sample: float = (
			_engine_buffer[i] * _gain_engine
			+ _road_buffer[i] * _gain_road
			+ _ambient_buffer[i] * _gain_ambient
			+ _rival_buffer[i] * _gain_rival
			+ _sfx_buffer[i] * _gain_sfx
		) * _gain_master * env
		_mix_buffer[i] = _soft_limit_master(sample)

	return _mix_buffer


# --- Silent stub playback API (no-ops in Part 2 and while test_mode is on) ---

func play_one_shot(_stream: AudioStream = null, _bus: StringName = BUS_SFX, _volume_db: float = 0.0) -> void:
	if _suspended or is_audio_silent():
		return


func play_impact(_stream: AudioStream = null, _volume_db: float = 0.0) -> void:
	if _suspended or is_audio_silent():
		return


func play_ui(_stream: AudioStream = null, _volume_db: float = 0.0) -> void:
	if _suspended or is_audio_silent():
		return


# --- Procedural fill hooks (zero allocation per block) ---

func _fill_engine_block(out: PackedFloat32Array, frames: int) -> void:
	var speed_norm: float = clampf(_raw_speed * INV_MAX_SPEED_MPS, 0.0, 1.25)
	var base_rpm: float = IDLE_RPM + (MAX_RPM - IDLE_RPM) * speed_norm

	# Load term from measured 50 ms acceleration.
	var raw_load: float = clampf(_measured_accel * ACCEL_LOAD_SCALE, -1.0, 1.0)
	if raw_load < 0.0 and raw_load > -0.125:
		raw_load = 0.0
	elif raw_load > 0.0 and raw_load < 0.075:
		raw_load = 0.0
	_target_load = raw_load

	var target_rpm: float = clampf(
		base_rpm + maxf(_target_load, 0.0) * ACCEL_LOAD_RPM_GAIN,
		IDLE_RPM,
		HARD_MAX_RPM
	)

	var block_dt: float = float(frames) * INV_MIX_RATE
	if _overrun_timer > 0.0:
		_overrun_timer -= block_dt
		if _overrun_timer < 0.0:
			_overrun_timer = 0.0

	var p0: float = _voice_phase[0]
	var p1: float = _voice_phase[1]
	var p2: float = _voice_phase[2]
	var hp0: float = _voice_half_phase[0]
	var hp1: float = _voice_half_phase[1]
	var hp2: float = _voice_half_phase[2]
	var dr0: float = _voice_detune_ratio[0]
	var dr1: float = _voice_detune_ratio[1]
	var dr2: float = _voice_detune_ratio[2]
	var dh0: float = _voice_detune_hz[0]
	var dh1: float = _voice_detune_hz[1]
	var dh2: float = _voice_detune_hz[2]

	for i: int in frames:
		# One-pole smoothers: pitch 60 ms, load 80 ms, cutoff 100 ms.
		_smoothed_speed += _alpha_speed * (_raw_speed - _smoothed_speed)
		_smoothed_rpm += _alpha_pitch * (target_rpm - _smoothed_rpm)
		_smoothed_load += _alpha_load * (_target_load - _smoothed_load)

		var f0: float = _smoothed_rpm * RPM_TO_HZ
		var snorm: float = clampf(_smoothed_speed * INV_MAX_SPEED_MPS, 0.0, 1.0)
		var overrun_norm: float = _overrun_timer * (1.0 / OVERRUN_DURATION_SEC)

		# Accelerating opens upper harmonics; overrun gives a brighter cut; coasting is neutral.
		var target_cutoff: float = 1050.0 + 1350.0 * snorm
		if _smoothed_load > 0.0:
			target_cutoff += 950.0 * _smoothed_load
		if overrun_norm > 0.0:
			target_cutoff += 650.0 * overrun_norm
		_smoothed_cutoff += _alpha_cutoff * (target_cutoff - _smoothed_cutoff)

		if _harm_update_countdown <= 0:
			_update_harmonic_weights(f0, _smoothed_cutoff)
			_engine_target_rms = db_to_linear(lerpf(ENGINE_IDLE_RMS_DB, ENGINE_MAX_RMS_DB, snorm))
			_harm_update_countdown = HARMONIC_UPDATE_STRIDE
		_harm_update_countdown -= 1

		# Advance firing phase & trigger one band-passed exhaust putt burst per firing.
		_fire_phase += f0 * INV_MIX_RATE
		if _fire_phase >= 1.0:
			_fire_phase -= floorf(_fire_phase)
			_burst_duration = BURST_MIN_SEC + _next_rand_01() * BURST_SPAN_SEC
			_burst_age = 0.0
			_burst_amp = BURST_AMP_MIN + _next_rand_01() * BURST_AMP_SPAN

		# Voice frequencies with +-3..7 cents and +-0.5..1.5 Hz detune.
		var f_v0: float = maxf(f0 * dr0 + dh0, 2.0)
		var f_v1: float = maxf(f0 * dr1 + dh1, 2.0)
		var f_v2: float = maxf(f0 * dr2 + dh2, 2.0)

		p0 += TAU * f_v0 * INV_MIX_RATE
		if p0 >= TAU:
			p0 -= TAU
		p1 += TAU * f_v1 * INV_MIX_RATE
		if p1 >= TAU:
			p1 -= TAU
		p2 += TAU * f_v2 * INV_MIX_RATE
		if p2 >= TAU:
			p2 -= TAU

		hp0 += TAU * (0.5 * f_v0) * INV_MIX_RATE
		if hp0 >= TAU:
			hp0 -= TAU
		hp1 += TAU * (0.5 * f_v1) * INV_MIX_RATE
		if hp1 >= TAU:
			hp1 -= TAU
		hp2 += TAU * (0.5 * f_v2) * INV_MIX_RATE
		if hp2 >= TAU:
			hp2 -= TAU

		# Sum harmonics n = 1..20 via angle-addition recurrence (exact, zero extra sin calls).
		var v0: float = _eval_voice_harmonics(p0, 0)
		var v1: float = _eval_voice_harmonics(p1, HARMONIC_COUNT + 1)
		var v2: float = _eval_voice_harmonics(p2, (HARMONIC_COUNT + 1) * 2)
		var tonal: float = (v0 + v1 + v2) * INV_SQRT3

		# Half-order lumpiness at f0/2 (0.3 amp) plus 200 ms overrun burble.
		var half_sig: float = (sin(hp0) + sin(hp1) + sin(hp2)) * INV_SQRT3
		var half_amp: float = HALF_ORDER_BASE_AMP
		if overrun_norm > 0.0:
			_overrun_flutter_phase += TAU * 10.5 * INV_MIX_RATE
			if _overrun_flutter_phase >= TAU:
				_overrun_flutter_phase -= TAU
			var flutter: float = 0.65 + 0.35 * sin(_overrun_flutter_phase)
			half_amp += HALF_ORDER_OVERRUN_AMP * overrun_norm * flutter
		tonal += half_sig * half_amp

		# Exhaust putt noise burst: 300-1800 Hz band-passed white noise, gated by firing phase.
		var burst_env: float = 0.0
		if _burst_age < _burst_duration:
			var t_norm: float = _burst_age / _burst_duration
			var attack: float = minf(t_norm / 0.14, 1.0)
			var decay_t: float = 1.0 - t_norm
			burst_env = attack * decay_t * decay_t
			_burst_age += INV_MIX_RATE

		var raw_white: float = _next_rand_signed()
		var hp_out: float = _eng_hp_b0 * raw_white + _eng_hp_z1
		_eng_hp_z1 = _eng_hp_b1 * raw_white - _eng_hp_a1 * hp_out + _eng_hp_z2
		_eng_hp_z2 = _eng_hp_b2 * raw_white - _eng_hp_a2 * hp_out

		var bp_out: float = _eng_lp_b0 * hp_out + _eng_lp_z1
		_eng_lp_z1 = _eng_lp_b1 * hp_out - _eng_lp_a1 * bp_out + _eng_lp_z2
		_eng_lp_z2 = _eng_lp_b2 * hp_out - _eng_lp_a2 * bp_out

		var load_noise_boost: float = 1.0 + 0.50 * maxf(_smoothed_load, 0.0) + 0.25 * overrun_norm
		var noise_layer: float = bp_out * ENGINE_NOISE_BP_NORM * burst_env * _burst_amp * load_noise_boost * ENGINE_NOISE_MIX

		# Amplitude modulation +-20% at f0.
		var am: float = 1.0 + AM_DEPTH * sin(TAU * _fire_phase)
		var sample: float = (tonal + noise_layer) * ENGINE_PRE_NORM_INV * am * _engine_target_rms

		# Gentle saturation for warm peak control.
		if absf(sample) > ENGINE_SOFT_CEIL * 0.7:
			sample = ENGINE_SOFT_CEIL * tanh(sample / ENGINE_SOFT_CEIL)
		if not is_finite(sample):
			sample = 0.0
		out[i] = sample

	_voice_phase[0] = p0
	_voice_phase[1] = p1
	_voice_phase[2] = p2
	_voice_half_phase[0] = hp0
	_voice_half_phase[1] = hp1
	_voice_half_phase[2] = hp2


func _fill_road_block(out: PackedFloat32Array, frames: int) -> void:
	var spd: float = _smoothed_speed
	if spd <= 0.001:
		return

	var gain: float = pow(clampf(spd * INV_MAX_SPEED_MPS, 0.0, 1.0), 0.7) * ROAD_NORM_GAIN
	for i: int in frames:
		# Paul Kellet 7-state pink noise filter.
		var white: float = _next_rand_signed()
		_pink_b0 = 0.99886 * _pink_b0 + white * 0.0555179
		_pink_b1 = 0.99332 * _pink_b1 + white * 0.0750759
		_pink_b2 = 0.96900 * _pink_b2 + white * 0.1538520
		_pink_b3 = 0.86650 * _pink_b3 + white * 0.3104856
		_pink_b4 = 0.55000 * _pink_b4 + white * 0.5329522
		_pink_b5 = -0.7616 * _pink_b5 - white * 0.0168980
		var pink: float = (
			_pink_b0 + _pink_b1 + _pink_b2 + _pink_b3
			+ _pink_b4 + _pink_b5 + _pink_b6 + white * 0.5362
		) * 0.11
		_pink_b6 = white * 0.115926

		# Band-pass 150-1200 Hz.
		var hp_out: float = _road_hp_b0 * pink + _road_hp_z1
		_road_hp_z1 = _road_hp_b1 * pink - _road_hp_a1 * hp_out + _road_hp_z2
		_road_hp_z2 = _road_hp_b2 * pink - _road_hp_a2 * hp_out

		var bp_out: float = _road_lp_b0 * hp_out + _road_lp_z1
		_road_lp_z1 = _road_lp_b1 * hp_out - _road_lp_a1 * bp_out + _road_lp_z2
		_road_lp_z2 = _road_lp_b2 * hp_out - _road_lp_a2 * bp_out

		var sample: float = bp_out * gain
		if not is_finite(sample):
			sample = 0.0
		out[i] = sample


func _fill_ambient_block(out: PackedFloat32Array, frames: int) -> void:
	var spd: float = _smoothed_speed
	if spd <= WIND_ONSET_SPEED_MPS:
		return

	var w: float = clampf((spd - WIND_ONSET_SPEED_MPS) * WIND_INV_SPAN_MPS, 0.0, 1.0)
	var wind_gain: float = w * w * WIND_MAX_GAIN
	var lp_hz: float = lerpf(WIND_LP_MIN_HZ, WIND_LP_MAX_HZ, w)
	var lp_alpha: float = 1.0 - exp(-TAU * lp_hz * INV_MIX_RATE)

	for i: int in frames:
		var white: float = _next_rand_signed()
		var hp_out: float = _wind_hp_b0 * white + _wind_hp_z1
		_wind_hp_z1 = _wind_hp_b1 * white - _wind_hp_a1 * hp_out + _wind_hp_z2
		_wind_hp_z2 = _wind_hp_b2 * white - _wind_hp_a2 * hp_out

		_wind_lp1 += lp_alpha * (hp_out - _wind_lp1)
		_wind_lp2 += lp_alpha * (_wind_lp1 - _wind_lp2)

		var sample: float = _wind_lp2 * wind_gain
		if not is_finite(sample):
			sample = 0.0
		out[i] = sample


func _fill_rival_block(_out: PackedFloat32Array, _frames: int) -> void:
	pass


func _fill_sfx_block(_out: PackedFloat32Array, _frames: int) -> void:
	pass


func _fill_generators() -> void:
	if _engine_playback == null or _road_playback == null or _ambient_playback == null:
		return

	var avail: int = mini(
		mini(_engine_playback.get_frames_available(), _road_playback.get_frames_available()),
		mini(_ambient_playback.get_frames_available(), CHUNK_FRAMES)
	)
	if avail <= 0:
		return

	_engine_buffer.fill(0.0)
	_road_buffer.fill(0.0)
	_ambient_buffer.fill(0.0)

	_advance_accel_window(avail)
	_fill_engine_block(_engine_buffer, avail)
	_fill_road_block(_road_buffer, avail)
	_fill_ambient_block(_ambient_buffer, avail)

	for i: int in avail:
		var env: float = _step_fade_envelope() * _gain_master
		var e: float = _engine_buffer[i] * env
		var r: float = _road_buffer[i] * env
		var a: float = _ambient_buffer[i] * env

		if not is_finite(e):
			e = 0.0
		if not is_finite(r):
			r = 0.0
		if not is_finite(a):
			a = 0.0

		# Centre-panned stereo frames (L == R).
		_engine_playback.push_frame(Vector2(e, e))
		_road_playback.push_frame(Vector2(r, r))
		_ambient_playback.push_frame(Vector2(a, a))


func _clear_generator_buffers() -> void:
	if _engine_playback != null:
		_engine_playback.clear_buffer()
	if _road_playback != null:
		_road_playback.clear_buffer()
	if _ambient_playback != null:
		_ambient_playback.clear_buffer()


func _discover_scene_nodes() -> void:
	if not is_inside_tree():
		return
	var tree: SceneTree = get_tree()
	if tree == null:
		return

	var candidate: Node = tree.get_first_node_in_group(&"player")
	if candidate == null:
		candidate = tree.get_first_node_in_group(&"tuktuk")
	if candidate == null:
		candidate = tree.get_first_node_in_group(&"tuktuk_driver")
	if candidate == null and tree.current_scene != null:
		candidate = _find_tuktuk_node_recursive(tree.current_scene)

	if candidate != null and is_instance_valid(candidate):
		_tuktuk_node = candidate
		_speed_read_mode = _detect_speed_read_mode(candidate)
	else:
		_tuktuk_node = null
		_speed_read_mode = 0


func _poll_state(_dt: float) -> void:
	if _speed_override_active:
		return
	if _tuktuk_node == null or not is_instance_valid(_tuktuk_node):
		_discover_scene_nodes()
		if _tuktuk_node == null or not is_instance_valid(_tuktuk_node):
			return

	var spd: float = _read_node_speed(_tuktuk_node)
	if is_finite(spd):
		_raw_speed = maxf(spd, 0.0)


# --- Internal DSP helpers ---

func _eval_voice_harmonics(phase: float, phase_offset: int) -> float:
	var c1: float = cos(phase)
	var s1: float = sin(phase)
	var cn: float = c1
	var sn: float = s1
	var sum: float = 0.0

	for n: int in range(1, HARMONIC_COUNT + 1):
		var pi: int = phase_offset + n
		var hn: float = sn * _harm_cos_phi[pi] + cn * _harm_sin_phi[pi]
		sum += hn * _harm_weight[n]
		var next_c: float = cn * c1 - sn * s1
		sn = sn * c1 + cn * s1
		cn = next_c

	return sum


func _update_harmonic_weights(f0: float, cutoff_hz: float) -> void:
	var safe_cutoff: float = maxf(cutoff_hz, 200.0)
	var sum_sq: float = 0.0

	for n: int in range(1, HARMONIC_COUNT + 1):
		var freq: float = float(n) * f0
		var de: float = (freq - FORMANT_EXHAUST_HZ) / FORMANT_EXHAUST_SIGMA
		var exhaust_boost: float = FORMANT_EXHAUST_GAIN * exp(-0.5 * de * de)
		var db: float = (freq - FORMANT_BODY_HZ) / FORMANT_BODY_SIGMA
		var body_boost: float = FORMANT_BODY_GAIN * exp(-0.5 * db * db)
		var rc: float = freq / safe_cutoff
		var lp: float = 1.0 / (1.0 + rc * rc)
		var w: float = _harm_base_amp[n] * (1.0 + exhaust_boost + body_boost) * lp
		_harm_weight[n] = w
		sum_sq += w * w

	var rms_norm: float = sqrt(0.5 * sum_sq)
	var inv_norm: float = 1.0 / maxf(rms_norm, 0.0001)
	for n: int in range(1, HARMONIC_COUNT + 1):
		_harm_weight[n] *= inv_norm


func _advance_accel_window(frames: int) -> void:
	var dt: float = float(frames) * INV_MIX_RATE
	_accel_slot_accum += dt
	while _accel_slot_accum >= ACCEL_SLOT_SEC:
		_accel_slot_accum -= ACCEL_SLOT_SEC
		var oldest: float = _accel_hist[_accel_ring_idx]
		_accel_hist[_accel_ring_idx] = _raw_speed
		_accel_ring_idx += 1
		if _accel_ring_idx >= ACCEL_RING_SIZE:
			_accel_ring_idx = 0
		_measured_accel = (_raw_speed - oldest) / ACCEL_WINDOW_SEC
		if _measured_accel < OVERRUN_ACCEL_THRESHOLD and _raw_speed > OVERRUN_MIN_SPEED_MPS:
			_overrun_timer = OVERRUN_DURATION_SEC


func _step_fade_envelope() -> float:
	if _fade_active:
		if _fade_lin > _fade_target:
			_fade_lin -= _fade_step
			if _fade_lin <= _fade_target:
				_fade_lin = _fade_target
				_fade_active = false
		elif _fade_lin < _fade_target:
			_fade_lin += _fade_step
			if _fade_lin >= _fade_target:
				_fade_lin = _fade_target
				_fade_active = false
	return _fade_lin * _fade_lin


func _soft_limit_master(x: float) -> float:
	if not is_finite(x):
		return 0.0
	var ax: float = absf(x)
	if ax <= SOFT_LIMIT_KNEE:
		return x
	var excess: float = (ax - SOFT_LIMIT_KNEE) * INV_SOFT_LIMIT_HEADROOM
	var limited: float = SOFT_LIMIT_KNEE + SOFT_LIMIT_HEADROOM * tanh(excess)
	if limited > SOFT_LIMIT_CEIL:
		limited = SOFT_LIMIT_CEIL
	return limited if x >= 0.0 else -limited


func _next_rand_01() -> float:
	var x: int = _rng_state & 0xFFFFFFFF
	x ^= (x << 13) & 0xFFFFFFFF
	x ^= (x >> 17) & 0xFFFFFFFF
	x ^= (x << 5) & 0xFFFFFFFF
	_rng_state = x
	return float(x) * INV_UINT32


func _next_rand_signed() -> float:
	var x: int = _rng_state & 0xFFFFFFFF
	x ^= (x << 13) & 0xFFFFFFFF
	x ^= (x >> 17) & 0xFFFFFFFF
	x ^= (x << 5) & 0xFFFFFFFF
	_rng_state = x
	return float(x) * INV_UINT32_TWO - 1.0


# --- Internal setup ---

func _startup_deferred_tick() -> void:
	_deferred_frames_remaining -= 1
	if _deferred_frames_remaining > 0:
		call_deferred("_startup_deferred_tick")
		return
	_discover_scene_nodes()


func _allocate_buffers(frames: int) -> void:
	_mix_buffer.resize(frames)
	_engine_buffer.resize(frames)
	_road_buffer.resize(frames)
	_ambient_buffer.resize(frames)
	_rival_buffer.resize(frames)
	_sfx_buffer.resize(frames)
	_mix_buffer.fill(0.0)
	_engine_buffer.fill(0.0)
	_road_buffer.fill(0.0)
	_ambient_buffer.fill(0.0)
	_rival_buffer.fill(0.0)
	_sfx_buffer.fill(0.0)


func _init_dsp_state() -> void:
	_alpha_pitch = 1.0 - exp(-1.0 / (MIX_RATE * TAU_PITCH_SEC))
	_alpha_load = 1.0 - exp(-1.0 / (MIX_RATE * TAU_LOAD_SEC))
	_alpha_cutoff = 1.0 - exp(-1.0 / (MIX_RATE * TAU_CUTOFF_SEC))
	_alpha_speed = 1.0 - exp(-1.0 / (MIX_RATE * TAU_SPEED_SEC))

	_accel_hist.resize(ACCEL_RING_SIZE)
	_accel_hist.fill(0.0)

	_harm_base_amp.resize(HARMONIC_COUNT + 1)
	_harm_weight.resize(HARMONIC_COUNT + 1)
	_harm_base_amp[0] = 0.0
	_harm_weight[0] = 0.0
	for n: int in range(1, HARMONIC_COUNT + 1):
		_harm_base_amp[n] = 1.0 / pow(float(n), 0.9)
		_harm_weight[n] = 0.0

	_harm_cos_phi.resize((HARMONIC_COUNT + 1) * VOICE_COUNT)
	_harm_sin_phi.resize((HARMONIC_COUNT + 1) * VOICE_COUNT)
	_voice_phase.resize(VOICE_COUNT)
	_voice_half_phase.resize(VOICE_COUNT)
	_voice_detune_ratio.resize(VOICE_COUNT)
	_voice_detune_hz.resize(VOICE_COUNT)

	# Three detuned voices at +-3..7 cents and +-0.5..1.5 Hz.
	_voice_detune_ratio[0] = 1.0
	_voice_detune_ratio[1] = pow(2.0, -5.0 / 1200.0)
	_voice_detune_ratio[2] = pow(2.0, 6.0 / 1200.0)
	_voice_detune_hz[0] = 0.0
	_voice_detune_hz[1] = -0.9
	_voice_detune_hz[2] = 1.2

	_init_voice_phases()
	_compute_filter_coeffs()
	_reset_filter_states()
	_update_harmonic_weights(IDLE_RPM * RPM_TO_HZ, _smoothed_cutoff)
	_engine_target_rms = db_to_linear(ENGINE_IDLE_RMS_DB)


func _init_voice_phases() -> void:
	for v: int in VOICE_COUNT:
		_voice_phase[v] = _next_rand_01() * TAU
		_voice_half_phase[v] = _next_rand_01() * TAU
		var offset: int = (HARMONIC_COUNT + 1) * v
		_harm_cos_phi[offset] = 1.0
		_harm_sin_phi[offset] = 0.0
		for n: int in range(1, HARMONIC_COUNT + 1):
			var phi: float = _next_rand_01() * TAU
			_harm_cos_phi[offset + n] = cos(phi)
			_harm_sin_phi[offset + n] = sin(phi)


func _compute_filter_coeffs() -> void:
	# Engine burst HPF 300 Hz & LPF 1800 Hz.
	var hp_e: PackedFloat32Array = _design_biquad_hpf(300.0, BUTTERWORTH_Q)
	_eng_hp_b0 = hp_e[0]
	_eng_hp_b1 = hp_e[1]
	_eng_hp_b2 = hp_e[2]
	_eng_hp_a1 = hp_e[3]
	_eng_hp_a2 = hp_e[4]

	var lp_e: PackedFloat32Array = _design_biquad_lpf(1800.0, BUTTERWORTH_Q)
	_eng_lp_b0 = lp_e[0]
	_eng_lp_b1 = lp_e[1]
	_eng_lp_b2 = lp_e[2]
	_eng_lp_a1 = lp_e[3]
	_eng_lp_a2 = lp_e[4]

	# Road pink noise HPF 150 Hz & LPF 1200 Hz.
	var hp_r: PackedFloat32Array = _design_biquad_hpf(ROAD_HP_HZ, BUTTERWORTH_Q)
	_road_hp_b0 = hp_r[0]
	_road_hp_b1 = hp_r[1]
	_road_hp_b2 = hp_r[2]
	_road_hp_a1 = hp_r[3]
	_road_hp_a2 = hp_r[4]

	var lp_r: PackedFloat32Array = _design_biquad_lpf(ROAD_LP_HZ, BUTTERWORTH_Q)
	_road_lp_b0 = lp_r[0]
	_road_lp_b1 = lp_r[1]
	_road_lp_b2 = lp_r[2]
	_road_lp_a1 = lp_r[3]
	_road_lp_a2 = lp_r[4]

	# Wind HPF 200 Hz.
	var hp_w: PackedFloat32Array = _design_biquad_hpf(WIND_HP_HZ, BUTTERWORTH_Q)
	_wind_hp_b0 = hp_w[0]
	_wind_hp_b1 = hp_w[1]
	_wind_hp_b2 = hp_w[2]
	_wind_hp_a1 = hp_w[3]
	_wind_hp_a2 = hp_w[4]


func _design_biquad_lpf(fc: float, q: float) -> PackedFloat32Array:
	var w0: float = TAU * clampf(fc, 10.0, MIX_RATE * 0.45) * INV_MIX_RATE
	var cos_w0: float = cos(w0)
	var sin_w0: float = sin(w0)
	var alpha: float = sin_w0 / (2.0 * q)
	var inv_a0: float = 1.0 / (1.0 + alpha)
	var b0: float = (1.0 - cos_w0) * 0.5 * inv_a0
	var b1: float = (1.0 - cos_w0) * inv_a0
	var b2: float = b0
	var a1: float = -2.0 * cos_w0 * inv_a0
	var a2: float = (1.0 - alpha) * inv_a0
	return PackedFloat32Array([b0, b1, b2, a1, a2])


func _design_biquad_hpf(fc: float, q: float) -> PackedFloat32Array:
	var w0: float = TAU * clampf(fc, 10.0, MIX_RATE * 0.45) * INV_MIX_RATE
	var cos_w0: float = cos(w0)
	var sin_w0: float = sin(w0)
	var alpha: float = sin_w0 / (2.0 * q)
	var inv_a0: float = 1.0 / (1.0 + alpha)
	var b0: float = (1.0 + cos_w0) * 0.5 * inv_a0
	var b1: float = -(1.0 + cos_w0) * inv_a0
	var b2: float = b0
	var a1: float = -2.0 * cos_w0 * inv_a0
	var a2: float = (1.0 - alpha) * inv_a0
	return PackedFloat32Array([b0, b1, b2, a1, a2])


func _reset_filter_states() -> void:
	_eng_hp_z1 = 0.0
	_eng_hp_z2 = 0.0
	_eng_lp_z1 = 0.0
	_eng_lp_z2 = 0.0
	_pink_b0 = 0.0
	_pink_b1 = 0.0
	_pink_b2 = 0.0
	_pink_b3 = 0.0
	_pink_b4 = 0.0
	_pink_b5 = 0.0
	_pink_b6 = 0.0
	_road_hp_z1 = 0.0
	_road_hp_z2 = 0.0
	_road_lp_z1 = 0.0
	_road_lp_z2 = 0.0
	_wind_hp_z1 = 0.0
	_wind_hp_z2 = 0.0
	_wind_lp1 = 0.0
	_wind_lp2 = 0.0


func _setup_generators() -> void:
	if _engine_player == null:
		_engine_player = _create_generator_player(&"EngineGenerator", BUS_ENGINE)
		_engine_playback = _engine_player.get_stream_playback() as AudioStreamGeneratorPlayback
	if _road_player == null:
		_road_player = _create_generator_player(&"RoadGenerator", BUS_ROAD)
		_road_playback = _road_player.get_stream_playback() as AudioStreamGeneratorPlayback
	if _ambient_player == null:
		_ambient_player = _create_generator_player(&"AmbientGenerator", BUS_AMBIENT)
		_ambient_playback = _ambient_player.get_stream_playback() as AudioStreamGeneratorPlayback


func _create_generator_player(node_name: StringName, bus_name: StringName) -> AudioStreamPlayer:
	var stream := AudioStreamGenerator.new()
	stream.mix_rate = MIX_RATE
	stream.buffer_length = GENERATOR_BUFFER_SEC

	var player := AudioStreamPlayer.new()
	player.name = node_name
	player.bus = bus_name
	player.stream = stream
	player.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(player)
	player.play()
	return player


func _find_tuktuk_node_recursive(node: Node) -> Node:
	if _is_tuktuk_candidate(node):
		return node
	var count: int = node.get_child_count()
	for i: int in count:
		var found: Node = _find_tuktuk_node_recursive(node.get_child(i))
		if found != null:
			return found
	return null


func _is_tuktuk_candidate(node: Node) -> bool:
	var script: Script = node.get_script()
	if script != null:
		var gname: StringName = script.get_global_name()
		if gname == &"TuktukDriver":
			return true
		var spath: String = script.resource_path
		if spath.contains("tuktuk_driver"):
			return true
	var nname: String = str(node.name).to_lower()
	if nname.contains("tuktuk"):
		return _detect_speed_read_mode(node) != 0
	return false


func _detect_speed_read_mode(node: Node) -> int:
	if "speed" in node:
		return 1
	if "current_speed" in node:
		return 2
	if node.has_method(&"get_speed"):
		return 5
	if "velocity" in node:
		return 3
	if "linear_velocity" in node:
		return 4
	return 0


func _read_node_speed(node: Node) -> float:
	match _speed_read_mode:
		1:
			return absf(float(node.get("speed")))
		2:
			return absf(float(node.get("current_speed")))
		3:
			var vel: Vector3 = node.get("velocity") as Vector3
			return Vector2(vel.x, vel.z).length()
		4:
			var lvel: Vector3 = node.get("linear_velocity") as Vector3
			return Vector2(lvel.x, lvel.z).length()
		5:
			return absf(float(node.call(&"get_speed")))
		_:
			return _raw_speed


func _build_bus_layout() -> void:
	while AudioServer.bus_count > 1:
		AudioServer.remove_bus(AudioServer.bus_count - 1)

	AudioServer.set_bus_name(0, BUS_MASTER)
	AudioServer.set_bus_volume_db(0, float(BUS_VOLUMES_DB[BUS_MASTER]))
	AudioServer.set_bus_mute(0, false)
	AudioServer.set_bus_solo(0, false)
	AudioServer.set_bus_bypass_effects(0, false)
	while AudioServer.get_bus_effect_count(0) > 0:
		AudioServer.remove_bus_effect(0, 0)

	var limiter := AudioEffectHardLimiter.new()
	limiter.ceiling_db = LIMITER_CEILING_DB
	AudioServer.add_bus_effect(0, limiter, 0)
	AudioServer.set_bus_effect_enabled(0, 0, true)

	for i: int in range(1, BUS_ORDER.size()):
		var bus_name: StringName = BUS_ORDER[i]
		var idx: int = AudioServer.bus_count
		AudioServer.add_bus(idx)
		AudioServer.set_bus_name(idx, bus_name)
		AudioServer.set_bus_send(idx, BUS_MASTER)
		AudioServer.set_bus_volume_db(idx, float(BUS_VOLUMES_DB[bus_name]))
		AudioServer.set_bus_mute(idx, false)
		AudioServer.set_bus_solo(idx, false)
		AudioServer.set_bus_bypass_effects(idx, false)

	_cache_bus_gains()


func _cache_bus_gains() -> void:
	_gain_master = db_to_linear(float(BUS_VOLUMES_DB[BUS_MASTER]))
	_gain_engine = db_to_linear(float(BUS_VOLUMES_DB[BUS_ENGINE]))
	_gain_road = db_to_linear(float(BUS_VOLUMES_DB[BUS_ROAD]))
	_gain_ambient = db_to_linear(float(BUS_VOLUMES_DB[BUS_AMBIENT]))
	_gain_rival = _gain_engine
	_gain_sfx = db_to_linear(float(BUS_VOLUMES_DB[BUS_SFX]))
	_gain_ui = db_to_linear(float(BUS_VOLUMES_DB[BUS_UI]))


func _set_players_paused(paused: bool) -> void:
	if _engine_player != null:
		_engine_player.stream_paused = paused
	if _road_player != null:
		_road_player.stream_paused = paused
	if _ambient_player != null:
		_ambient_player.stream_paused = paused
	if _rival_player != null:
		_rival_player.stream_paused = paused
	for player: AudioStreamPlayer in _one_shot_pool:
		if player != null:
			player.stream_paused = paused
