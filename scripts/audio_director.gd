extends Node
## AudioDirector autoload (Part 5: engine, road+wind, impact, rival pass, ambient street, UI cues, ride state wiring, Android lifecycle, dev overlay & build stamp).
## Builds the 6-bus layout and Master AudioEffectHardLimiter in code,
## prebuilds 4 stereo impact WAVs and 8 mono UI/fare WAVs at startup,
## connects read-only to TuktukDriver, rival impact_occurred signals, and ride manager signals,
## drives up to 4 continuous AudioStreamGenerator players with zero per-block allocations,
## handles Android/WM pause & resume with buffer clear and 150 ms fade-in,
## provides a dev-only performance overlay (off by default) and startup build stamp,
## and renders the exact same DSP synchronously through render_block() for headless testing.

signal rival_passed(distance: float, relative_side: float)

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

# Section 1 bus levels within [-30, 0] dB.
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
const ENGINE_BUFFER_SEC: float = 0.15
const ROAD_BUFFER_SEC: float = 0.15
const AMBIENT_BUFFER_SEC: float = 0.20
const RIVAL_BUFFER_SEC: float = 0.12
const LIMITER_CEILING_DB: float = -1.0
const RESUME_FADE_IN_SEC: float = 0.15
const FADE_OUT_DEFAULT_SEC: float = 0.05
const POLL_INTERVAL_SEC: float = 0.05
const RESCAN_INTERVAL_SEC: float = 0.50
const ONE_SHOT_POOL_SIZE: int = 8
const RIDE_CUE_FADE_OUT_SEC: float = 0.12
const RIDE_CUE_FADE_MIN_DB: float = -60.0
const LOCAL_BUILD_COUNTER: int = 1
const DEBUG_OVERLAY_UPDATE_INTERVAL_SEC: float = 0.10

# Mirror of RideManager.Phase enum (scripts/ride_manager.gd is frozen; never reference methods on it).
const RIDE_PHASE_WAITING_FOR_PICKUP: int = 0
const RIDE_PHASE_OFFER_OPEN: int = 1
const RIDE_PHASE_PICKUP_LOCKOUT: int = 2
const RIDE_PHASE_RIDE_ACTIVE: int = 3
const RIDE_PHASE_RIDE_RESULT: int = 4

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

# Weight refresh stride inside block loops (samples).
const HARMONIC_UPDATE_STRIDE: int = 64
const AMB_FILTER_UPDATE_STRIDE: int = 64

# Road & tyre constants (pink noise 150-1200 Hz, ~-14 dBFS at max speed).
const ROAD_HP_HZ: float = 150.0
const ROAD_LP_HZ: float = 1200.0
const ROAD_NORM_GAIN: float = 2.11

# Wind constants (combined in road+wind generator; rises above 6 m/s).
const WIND_ONSET_SPEED_MPS: float = 6.0
const WIND_INV_SPAN_MPS: float = 1.0 / (14.0 - 6.0)
const WIND_HP_HZ: float = 200.0
const WIND_LP_MIN_HZ: float = 450.0
const WIND_LP_MAX_HZ: float = 1100.0
const WIND_MAX_GAIN: float = 0.55

# Impact hit constants (4 prebuilt variations, stereo pan +-0.7, behind 3 kHz LP + 5-15 ms delay).
const IMPACT_VARIATION_COUNT: int = 4
const IMPACT_MAX_FRAMES: int = 12128 # ~0.55 s max incl. 15 ms pre-delay at 22050 Hz.
const IMPACT_TARGET_RMS: float = 0.25118864 # -12.0 dBFS at s = 1.0.
const IMPACT_PEAK_CEIL: float = 0.870 # -1.21 dBFS, strictly <= -1 dBFS (0.89125).
const IMPACT_PAN_MAX: float = 0.7
const IMPACT_BEHIND_Z_THRESHOLD: float = 0.2
const IMPACT_BEHIND_LP_HZ: float = 3000.0
const IMPACT_BEHIND_MIN_DELAY_SEC: float = 0.005
const IMPACT_BEHIND_MAX_DELAY_SEC: float = 0.015
const IMPACT_FADE_MS: float = 4.0

# Rival proximity & pass constants.
const RIVAL_ACTIVE_DISTANCE_M: float = 25.0
const RIVAL_PASS_MAX_DISTANCE_M: float = 12.0
const RIVAL_PASS_REARM_DISTANCE_M: float = 14.0
const RIVAL_FADE_SEC: float = 0.300
const RIVAL_DEFAULT_SPEED_MPS: float = 7.0
const RIVAL_WHOOSH_DURATION_SEC: float = 0.65
const RIVAL_BASE_RPM: float = 1150.0
const RIVAL_MAX_RPM: float = 5200.0
const RIVAL_HARMONICS: int = 6

# Ambient street constants.
const AMB_PINK_HP_HZ: float = 120.0
const AMB_PINK_LP_HZ: float = 500.0
const AMB_PINK_NORM_GAIN: float = 0.405 # ~-30 dBFS (0.03162 linear RMS).
const AMB_AMP_LFO_HZ: float = 0.07
const AMB_AMP_DRIFT_DB: float = 3.0
const AMB_FILTER_LFO_HZ: float = 0.05
const AMB_FILTER_DRIFT_FRAC: float = 0.15
const AMB_BROWN_LP_HZ: float = 80.0
const AMB_BROWN_NORM_GAIN: float = 0.4576 # ~-34 dBFS (0.01995 linear RMS).
const AMB_HORN_MEAN_INTERVAL_SEC: float = 20.0
const AMB_HORN_MIN_INTERVAL_SEC: float = 10.0
const AMB_HORN_SPAN_INTERVAL_SEC: float = 20.0
const AMB_HORN_MIN_DUR_SEC: float = 0.25
const AMB_HORN_SPAN_DUR_SEC: float = 0.45
const AMB_HORN_FREQ_A: float = 380.0
const AMB_HORN_FREQ_B: float = 475.0
const AMB_HORN_LP_HZ: float = 1500.0
const AMB_HORN_LEVEL_LIN: float = 0.06309573 # -24.0 dBFS.
const AMB_CLANK_MIN_INTERVAL_SEC: float = 30.0
const AMB_CLANK_SPAN_INTERVAL_SEC: float = 30.0
const AMB_CLANK_DUR_SEC: float = 0.200
const AMB_CLANK_LEVEL_LIN: float = 0.03981072 # -28.0 dBFS.

# Master soft limiter guaranteed strictly below -3 dBFS (0.70794578) and -1 dBFS (0.89125).
const SOFT_LIMIT_KNEE: float = 0.56
const SOFT_LIMIT_CEIL: float = 0.700
const SOFT_LIMIT_HEADROOM: float = 0.140
const INV_SOFT_LIMIT_HEADROOM: float = 1.0 / 0.140

const BUTTERWORTH_Q: float = 0.7071067811865476
const DEFAULT_SEED: int = 0x12345678
const IMPACT_SEED_BASE: int = 0x51A7C31F
const AMBIENT_SEED_BASE: int = 0x2B992DD7
const RIVAL_SEED_BASE: int = 0x7C4F1E8B
const UI_SEED_BASE: int = 0x3D6A9153
const INV_UINT32: float = 1.0 / 4294967295.0
const INV_UINT32_TWO: float = 2.0 / 4294967295.0

# UI cue identifiers (8 prebuilt mono WAVs).
const UI_PICKUP: StringName = &"pickup"
const UI_OFFER_OPEN: StringName = &"offer_open"
const UI_ACCEPT: StringName = &"accept"
const UI_DECLINE: StringName = &"decline"
const UI_ROUTE_LOCK: StringName = &"route_lock"
const UI_ARRIVAL: StringName = &"arrival"
const UI_RESULT: StringName = &"result"
const UI_FARE: StringName = &"fare"

const UI_CUE_NAMES: Array[StringName] = [
	UI_PICKUP,
	UI_OFFER_OPEN,
	UI_ACCEPT,
	UI_DECLINE,
	UI_ROUTE_LOCK,
	UI_ARRIVAL,
	UI_RESULT,
	UI_FARE,
]

## When true, AudioDirector opens no audio device output; render_block() still renders audio.
@export var test_mode: bool = false

## Development-only performance overlay flag (must remain false on approved HUD).
@export var debug_overlay_enabled: bool = false

## Set to true after _ready() completes bus creation, filter setup, WAV synthesis, and buffer pre-allocation.
var initialized: bool = false

## Number of times the rival_passed event has fired.
var rival_pass_count: int = 0

## Read-only record of UI cue firings keyed by cue StringName (for headless tests).
var cue_fire_counts: Dictionary = {}

var _suspended: bool = false
var _resume_fading_in: bool = false
var _resume_fade_elapsed: float = 0.0
var _poll_accum: float = 0.0
var _rescan_accum: float = 0.0
var _deferred_frames_remaining: int = 2
var _generators_primed: bool = false
var _underrun_count: int = 0

# Build stamp & development performance overlay state.
var _build_stamp: String = ""
var _debug_overlay_visible: bool = false
var _debug_overlay_layer: CanvasLayer = null
var _debug_overlay_label: Label = null
var _debug_overlay_accum: float = 0.0
var _last_frame_ms: float = 0.0
var _last_impact_latency_ms: float = 0.0
var _impact_entry_usec: int = 0

# Ride state tracking (read-only signal mirror).
var _last_ride_phase: int = -1
var _ride_is_modal: bool = false
var _pending_result_cue: bool = false
var _result_cue_played_this_phase: bool = false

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
var _mix_l_buffer: PackedFloat32Array = PackedFloat32Array()
var _mix_r_buffer: PackedFloat32Array = PackedFloat32Array()
var _engine_buffer: PackedFloat32Array = PackedFloat32Array()
var _road_buffer: PackedFloat32Array = PackedFloat32Array()
var _ambient_buffer: PackedFloat32Array = PackedFloat32Array()
var _ambient_l_buffer: PackedFloat32Array = PackedFloat32Array()
var _ambient_r_buffer: PackedFloat32Array = PackedFloat32Array()
var _rival_buffer: PackedFloat32Array = PackedFloat32Array()
var _rival_l_buffer: PackedFloat32Array = PackedFloat32Array()
var _rival_r_buffer: PackedFloat32Array = PackedFloat32Array()
var _sfx_buffer: PackedFloat32Array = PackedFloat32Array()
var _sfx_l_buffer: PackedFloat32Array = PackedFloat32Array()
var _sfx_r_buffer: PackedFloat32Array = PackedFloat32Array()

# Pre-allocated push buffers for zero-allocation AudioStreamGeneratorPlayback.push_buffer().
var _engine_push_buf: PackedVector2Array = PackedVector2Array()
var _road_push_buf: PackedVector2Array = PackedVector2Array()
var _ambient_push_buf: PackedVector2Array = PackedVector2Array()
var _rival_push_buf: PackedVector2Array = PackedVector2Array()

# Live AudioStreamGenerator players & cached playbacks (max 4 active generators).
var _engine_player: AudioStreamPlayer = null
var _road_player: AudioStreamPlayer = null
var _ambient_player: AudioStreamPlayer = null
var _rival_player: AudioStreamPlayer = null
var _engine_playback: AudioStreamGeneratorPlayback = null
var _road_playback: AudioStreamGeneratorPlayback = null
var _ambient_playback: AudioStreamGeneratorPlayback = null
var _rival_playback: AudioStreamGeneratorPlayback = null
var _one_shot_pool: Array[AudioStreamPlayer] = []
var _one_shot_index: int = 0
var _one_shot_is_ui: PackedByteArray = PackedByteArray()
var _one_shot_fading: PackedByteArray = PackedByteArray()
var _one_shot_base_db: PackedFloat32Array = PackedFloat32Array()
var _one_shot_fade_elapsed: PackedFloat32Array = PackedFloat32Array()
var _any_ui_cue_fading: bool = false

# Prebuilt one-shot WAV libraries.
var _impact_streams: Array[AudioStreamWAV] = []
var _impact_var_gains: PackedFloat32Array = PackedFloat32Array()
var _impact_var_durations: PackedFloat32Array = PackedFloat32Array()
var _impact_last_var: int = -1
var _ui_streams: Dictionary = {}

# Pre-allocated stereo voice buffer for active impact rendering in render_block() / render_impact().
var _impact_work_mono: PackedFloat32Array = PackedFloat32Array()
var _impact_voice_l: PackedFloat32Array = PackedFloat32Array()
var _impact_voice_r: PackedFloat32Array = PackedFloat32Array()
var _impact_voice_len: int = 0
var _impact_voice_pos: int = 0
var _impact_voice_active: bool = false

# Read-only references discovered at startup.
var _tuktuk_node: Node = null
var _speed_read_mode: int = 0
var _speed_override_active: bool = false
var _raw_speed: float = 0.0
var _smoothed_speed: float = 0.0

var _rival_node: Node = null
var _rival_speed_read_mode: int = 0
var _connected_impact_ids: Dictionary = {}
var _connected_ride_ids: Dictionary = {}

# Rival proximity & pass state.
var _rival_rel_pos: Vector3 = Vector3(1000.0, 0.0, 1000.0)
var _rival_prev_rel_pos: Vector3 = Vector3(1000.0, 0.0, 1000.0)
var _rival_prev_nonzero_z: float = 0.0
var _rival_has_prev: bool = false
var _rival_speed: float = RIVAL_DEFAULT_SPEED_MPS
var _rival_closing_speed: float = 0.0
var _rival_override_active: bool = false
var _rival_in_range: bool = false
var _rival_fade_lin: float = 0.0
var _rival_fade_step: float = 1.0 / (MIX_RATE * RIVAL_FADE_SEC)
var _rival_pass_latched: bool = false

# Rival DSP state.
var _rival_rng_state: int = RIVAL_SEED_BASE
var _rival_phase: float = 0.0
var _rival_half_phase: float = 0.0
var _rival_fire_phase: float = 0.0
var _rival_burst_age: float = 1.0
var _rival_burst_dur: float = 0.035
var _rival_whoosh_age: float = 10.0
var _rival_hp_b0: float = 0.0
var _rival_hp_b1: float = 0.0
var _rival_hp_b2: float = 0.0
var _rival_hp_a1: float = 0.0
var _rival_hp_a2: float = 0.0
var _rival_hp_z1: float = 0.0
var _rival_hp_z2: float = 0.0
var _rival_lp_b0: float = 0.0
var _rival_lp_b1: float = 0.0
var _rival_lp_b2: float = 0.0
var _rival_lp_a1: float = 0.0
var _rival_lp_a2: float = 0.0
var _rival_lp_z1: float = 0.0
var _rival_lp_z2: float = 0.0
var _rival_whoosh_lp1: float = 0.0
var _rival_whoosh_lp2: float = 0.0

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

# Deterministic inline xorshift32 PRNG states (zero allocation, independent per subsystem).
var _rng_state: int = DEFAULT_SEED
var _impact_rng_state: int = IMPACT_SEED_BASE
var _amb_rng_state: int = AMBIENT_SEED_BASE
var _ui_rng_state: int = UI_SEED_BASE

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

# Wind filter state (combined into road+wind generator; HP 200 Hz + cascaded 1-pole LPFs).
var _wind_hp_b0: float = 0.0
var _wind_hp_b1: float = 0.0
var _wind_hp_b2: float = 0.0
var _wind_hp_a1: float = 0.0
var _wind_hp_a2: float = 0.0
var _wind_hp_z1: float = 0.0
var _wind_hp_z2: float = 0.0
var _wind_lp1: float = 0.0
var _wind_lp2: float = 0.0

# Ambient street stereo DSP state.
var _amb_pink_l0: float = 0.0
var _amb_pink_l1: float = 0.0
var _amb_pink_l2: float = 0.0
var _amb_pink_l3: float = 0.0
var _amb_pink_l4: float = 0.0
var _amb_pink_l5: float = 0.0
var _amb_pink_l6: float = 0.0

var _amb_pink_r0: float = 0.0
var _amb_pink_r1: float = 0.0
var _amb_pink_r2: float = 0.0
var _amb_pink_r3: float = 0.0
var _amb_pink_r4: float = 0.0
var _amb_pink_r5: float = 0.0
var _amb_pink_r6: float = 0.0

var _amb_hp_b0: float = 0.0
var _amb_hp_b1: float = 0.0
var _amb_hp_b2: float = 0.0
var _amb_hp_a1: float = 0.0
var _amb_hp_a2: float = 0.0
var _amb_hp_lz1: float = 0.0
var _amb_hp_lz2: float = 0.0
var _amb_hp_rz1: float = 0.0
var _amb_hp_rz2: float = 0.0

var _amb_lp_b0: float = 0.0
var _amb_lp_b1: float = 0.0
var _amb_lp_b2: float = 0.0
var _amb_lp_a1: float = 0.0
var _amb_lp_a2: float = 0.0
var _amb_lp_lz1: float = 0.0
var _amb_lp_lz2: float = 0.0
var _amb_lp_rz1: float = 0.0
var _amb_lp_rz2: float = 0.0

var _amb_brown_alpha: float = 0.0
var _amb_brown_l1: float = 0.0
var _amb_brown_l2: float = 0.0
var _amb_brown_r1: float = 0.0
var _amb_brown_r2: float = 0.0

var _amb_amp_lfo_phase: float = 0.0
var _amb_filter_lfo_phase: float = 0.0
var _amb_amp_drift_lin: float = 1.0
var _amb_filter_countdown: int = 0

# Ambient distant horn state (two-tone 380/475 Hz, LP 1.5 kHz, 0.25-0.7 s, -24 dBFS).
var _amb_horn_timer: float = 16.0
var _amb_horn_active: bool = false
var _amb_horn_age: float = 0.0
var _amb_horn_dur: float = 0.45
var _amb_horn_phase_a: float = 0.0
var _amb_horn_phase_b: float = 0.0
var _amb_horn_gain_l: float = 0.7071
var _amb_horn_gain_r: float = 0.7071
var _amb_horn_lp_b0: float = 0.0
var _amb_horn_lp_b1: float = 0.0
var _amb_horn_lp_b2: float = 0.0
var _amb_horn_lp_a1: float = 0.0
var _amb_horn_lp_a2: float = 0.0
var _amb_horn_lp_z1: float = 0.0
var _amb_horn_lp_z2: float = 0.0

# Ambient distant metal/gate clank state (1.2-2.2 kHz inharmonic ping, 200 ms, -28 dBFS).
var _amb_clank_timer: float = 42.0
var _amb_clank_active: bool = false
var _amb_clank_age: float = 0.0
var _amb_clank_phase_1: float = 0.0
var _amb_clank_phase_2: float = 0.0
var _amb_clank_phase_3: float = 0.0
var _amb_clank_freq_1: float = 1480.0
var _amb_clank_freq_2: float = 1920.0
var _amb_clank_freq_3: float = 2170.0
var _amb_clank_gain_l: float = 0.7071
var _amb_clank_gain_r: float = 0.7071


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build_stamp = _create_build_stamp()
	print("AudioDirector build: %s" % _build_stamp)
	if not test_mode:
		var time_seed: int = int(Time.get_ticks_usec() ^ 0xA5A55A5A) & 0xFFFFFFFF
		if time_seed != 0:
			_rng_state = time_seed
			_impact_rng_state = (time_seed ^ IMPACT_SEED_BASE) & 0xFFFFFFFF
			_amb_rng_state = (time_seed ^ AMBIENT_SEED_BASE) & 0xFFFFFFFF
			_rival_rng_state = (time_seed ^ RIVAL_SEED_BASE) & 0xFFFFFFFF
			_ui_rng_state = (time_seed ^ UI_SEED_BASE) & 0xFFFFFFFF
			if _impact_rng_state == 0:
				_impact_rng_state = IMPACT_SEED_BASE
			if _amb_rng_state == 0:
				_amb_rng_state = AMBIENT_SEED_BASE
			if _rival_rng_state == 0:
				_rival_rng_state = RIVAL_SEED_BASE
			if _ui_rng_state == 0:
				_ui_rng_state = UI_SEED_BASE
	_allocate_buffers(CHUNK_FRAMES)
	_init_dsp_state()
	_build_bus_layout()
	_prebuild_one_shots()
	reset_cue_counts()
	if not is_audio_silent():
		_setup_generators()
		_setup_one_shot_pool()
	if debug_overlay_enabled:
		set_debug_overlay_visible(true)
	initialized = true
	call_deferred("_startup_deferred_tick")


func _exit_tree() -> void:
	stop_all_ride_cues()
	var count: int = mini(_one_shot_pool.size(), _one_shot_is_ui.size())
	for i: int in count:
		if _one_shot_is_ui[i] == 0:
			continue
		var player: AudioStreamPlayer = _one_shot_pool[i]
		if player != null and is_instance_valid(player):
			player.stop()
			player.volume_db = _one_shot_base_db[i]
		_one_shot_fading[i] = 0
		_one_shot_fade_elapsed[i] = 0.0
	_any_ui_cue_fading = false


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		_handle_suspend()
	elif what == NOTIFICATION_APPLICATION_RESUMED or what == NOTIFICATION_WM_WINDOW_FOCUS_IN:
		_handle_resume()


func _process(delta: float) -> void:
	if _suspended:
		return

	if _any_ui_cue_fading:
		_step_ui_cue_fades(delta)

	if _pending_result_cue:
		_pending_result_cue = false
		play_ui_cue(UI_RESULT)

	if _resume_fading_in:
		_resume_fade_elapsed += delta
		if _resume_fade_elapsed >= RESUME_FADE_IN_SEC:
			_resume_fade_elapsed = RESUME_FADE_IN_SEC
			_resume_fading_in = false

	if _debug_overlay_visible:
		_last_frame_ms = delta * 1000.0
		_debug_overlay_accum += delta
		if _debug_overlay_accum >= DEBUG_OVERLAY_UPDATE_INTERVAL_SEC:
			_debug_overlay_accum = 0.0
			_update_debug_overlay()

	_poll_accum += delta
	if _poll_accum >= POLL_INTERVAL_SEC:
		var dt: float = _poll_accum
		_poll_accum = 0.0
		_poll_state(dt)

	if is_audio_silent():
		return

	_fill_generators()


## Returns true when audio is suspended due to application pause or window focus loss.
func is_suspended() -> bool:
	return _suspended


## Returns remaining duration in seconds of the post-resume 150 ms fade-in (0.0 when inactive).
func get_resume_fade_remaining() -> float:
	if not _resume_fading_in:
		return 0.0
	return maxf(RESUME_FADE_IN_SEC - _resume_fade_elapsed, 0.0)


## Shows or hides the development-only performance overlay (defaults OFF).
func set_debug_overlay_visible(enabled: bool) -> void:
	debug_overlay_enabled = enabled
	_debug_overlay_visible = enabled
	if enabled:
		_ensure_debug_overlay()
		if _debug_overlay_layer != null and is_instance_valid(_debug_overlay_layer):
			_debug_overlay_layer.visible = true
		_debug_overlay_accum = 0.0
		_update_debug_overlay()
	else:
		if _debug_overlay_layer != null and is_instance_valid(_debug_overlay_layer):
			_debug_overlay_layer.visible = false


## Returns true if the development-only performance overlay is currently visible.
func is_debug_overlay_visible() -> bool:
	return _debug_overlay_visible


## Returns the non-empty startup build stamp (date, local build counter, audio test_mode flag).
func get_build_stamp() -> String:
	return _build_stamp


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
		if _one_shot_pool.is_empty():
			_setup_one_shot_pool()
		_set_players_paused(false)


## Sets a deterministic seed for procedural noise, voices, ambient events, and impacts.
func set_seed(seed_value: int) -> void:
	var masked: int = seed_value & 0xFFFFFFFF
	if masked == 0:
		masked = 0x6D2B79F5
	_rng_state = masked
	_impact_rng_state = (masked ^ IMPACT_SEED_BASE) & 0xFFFFFFFF
	_amb_rng_state = (masked ^ AMBIENT_SEED_BASE) & 0xFFFFFFFF
	_rival_rng_state = (masked ^ RIVAL_SEED_BASE) & 0xFFFFFFFF
	_ui_rng_state = (masked ^ UI_SEED_BASE) & 0xFFFFFFFF
	if _impact_rng_state == 0:
		_impact_rng_state = IMPACT_SEED_BASE
	if _amb_rng_state == 0:
		_amb_rng_state = AMBIENT_SEED_BASE
	if _rival_rng_state == 0:
		_rival_rng_state = RIVAL_SEED_BASE
	if _ui_rng_state == 0:
		_ui_rng_state = UI_SEED_BASE
	_impact_last_var = -1
	_init_voice_phases()
	_reset_filter_states()
	_reset_ambient_events()
	_prebuild_one_shots()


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


## Returns the current rival speed sample in m/s (defaults to 7.0 m/s).
func get_rival_speed() -> float:
	return _rival_speed


## Returns the number of currently active AudioStreamGenerator players (guaranteed <= 4).
func get_active_generator_count() -> int:
	var count: int = 0
	if _engine_player != null and _engine_player.playing and not _engine_player.stream_paused:
		count += 1
	if _road_player != null and _road_player.playing and not _road_player.stream_paused:
		count += 1
	if _ambient_player != null and _ambient_player.playing and not _ambient_player.stream_paused:
		count += 1
	if _rival_player != null and _rival_player.playing and not _rival_player.stream_paused:
		count += 1
	return count


## Returns the count of detected AudioStreamGenerator buffer underruns.
func get_underrun_count() -> int:
	return _underrun_count


## Returns how many live impact_occurred signal connections are currently attached.
func get_impact_connection_count() -> int:
	var live: int = 0
	var to_erase: Array = []
	for key in _connected_impact_ids.keys():
		var obj: Object = instance_from_id(int(key))
		if obj != null and is_instance_valid(obj) and obj.has_signal(&"impact_occurred"):
			if obj.is_connected(&"impact_occurred", _on_impact_occurred):
				live += 1
			else:
				to_erase.append(key)
		else:
			to_erase.append(key)
	for key in to_erase:
		_connected_impact_ids.erase(key)
	return live


## Returns the number of prebuilt impact AudioStreamWAV variations (always 4).
func get_impact_variation_count() -> int:
	return _impact_streams.size()


## Returns the prebuilt impact AudioStreamWAV variations.
func get_impact_variations() -> Array[AudioStreamWAV]:
	return _impact_streams


## Returns the prebuilt UI/fare AudioStreamWAV for `cue_name`, or null if missing.
func get_ui_stream(cue_name: StringName) -> AudioStreamWAV:
	return _ui_streams.get(cue_name, null) as AudioStreamWAV


## Resets cue_fire_counts to zero for all registered UI cues (for headless tests).
func reset_cue_counts() -> void:
	cue_fire_counts.clear()
	for cue_name: StringName in UI_CUE_NAMES:
		cue_fire_counts[cue_name] = 0


## Stops every active or pending ride UI cue with a short fade (<= 200 ms).
func stop_all_ride_cues() -> void:
	_pending_result_cue = false
	var count: int = mini(_one_shot_pool.size(), _one_shot_is_ui.size())
	for i: int in count:
		if _one_shot_is_ui[i] == 0:
			continue
		var player: AudioStreamPlayer = _one_shot_pool[i]
		if player == null or not is_instance_valid(player):
			_one_shot_is_ui[i] = 0
			_one_shot_fading[i] = 0
			continue
		if player.playing:
			_one_shot_fading[i] = 1
			_one_shot_fade_elapsed[i] = 0.0
			_any_ui_cue_fading = true
		else:
			_one_shot_fading[i] = 0


## Returns the number of times rival_passed has fired since startup or last reset.
func get_rival_pass_count() -> int:
	return rival_pass_count


## Resets rival pass counter and latch state for deterministic tests.
func reset_rival_pass_state() -> void:
	rival_pass_count = 0
	_rival_pass_latched = false
	_rival_has_prev = false
	_rival_prev_nonzero_z = 0.0
	_rival_whoosh_age = 10.0


## Manually feeds a relative rival position (in player local space: -Z front, +Z behind, -X left, +X right).
func update_rival_state(relative_pos: Vector3, rival_speed_mps: float = RIVAL_DEFAULT_SPEED_MPS, dt_sec: float = POLL_INTERVAL_SEC) -> void:
	_rival_override_active = true
	_rival_speed = maxf(rival_speed_mps, 0.0) if is_finite(rival_speed_mps) else RIVAL_DEFAULT_SPEED_MPS
	_apply_rival_relative_position(relative_pos, dt_sec)


## Clears any scripted rival state override so proximity is polled from scene nodes again.
func clear_rival_override() -> void:
	_rival_override_active = false


## Triggers a one-time scene rescan for player, rivals (impact_occurred), and optional ride cues.
func rescan_scene_nodes() -> void:
	_discover_scene_nodes()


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


## Renders `frames` mono mixed samples through all active generator hooks for headless testing.
## Also populates internal stereo buffers accessible via get_last_left_channel() / get_last_right_channel().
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
	_mix_l_buffer.fill(0.0)
	_mix_r_buffer.fill(0.0)
	_engine_buffer.fill(0.0)
	_road_buffer.fill(0.0)
	_ambient_buffer.fill(0.0)
	_ambient_l_buffer.fill(0.0)
	_ambient_r_buffer.fill(0.0)
	_rival_buffer.fill(0.0)
	_rival_l_buffer.fill(0.0)
	_rival_r_buffer.fill(0.0)
	_sfx_buffer.fill(0.0)
	_sfx_l_buffer.fill(0.0)
	_sfx_r_buffer.fill(0.0)

	_advance_accel_window(count)
	_fill_engine_block(_engine_buffer, count)
	_fill_road_block(_road_buffer, count)
	_fill_ambient_block(_ambient_buffer, count)
	_fill_rival_block(_rival_buffer, count)
	_fill_sfx_block(_sfx_buffer, count)

	for i: int in count:
		var env: float = _step_fade_envelope()
		var eng: float = _engine_buffer[i] * _gain_engine
		var rd: float = _road_buffer[i] * _gain_road
		var left: float = (
			eng + rd
			+ _ambient_l_buffer[i] * _gain_ambient
			+ _rival_l_buffer[i] * _gain_rival
			+ _sfx_l_buffer[i] * _gain_sfx
		) * _gain_master * env
		var right: float = (
			eng + rd
			+ _ambient_r_buffer[i] * _gain_ambient
			+ _rival_r_buffer[i] * _gain_rival
			+ _sfx_r_buffer[i] * _gain_sfx
		) * _gain_master * env
		left = _soft_limit_master(left)
		right = _soft_limit_master(right)
		_mix_l_buffer[i] = left
		_mix_r_buffer[i] = right
		_mix_buffer[i] = 0.5 * (left + right)

	return _mix_buffer


## Renders `frames` stereo mixed samples and returns `[left, right]`.
func render_stereo_block(frames: int = CHUNK_FRAMES) -> Array[PackedFloat32Array]:
	render_block(frames)
	var result: Array[PackedFloat32Array] = [_mix_l_buffer.duplicate(), _mix_r_buffer.duplicate()]
	return result


## Returns the left channel from the most recent render_block() call.
func get_last_left_channel() -> PackedFloat32Array:
	return _mix_l_buffer


## Returns the right channel from the most recent render_block() call.
func get_last_right_channel() -> PackedFloat32Array:
	return _mix_r_buffer


## Renders `frames` of the isolated ambient street stereo generator (pre-bus, dBFS-calibrated).
## Returns mono average; stereo buffers are in get_last_ambient_left() / get_last_ambient_right().
func render_ambient_block(frames: int = CHUNK_FRAMES) -> PackedFloat32Array:
	var count: int = maxi(frames, 0)
	if count == 0:
		return PackedFloat32Array()
	if _ambient_buffer.size() != count:
		_allocate_buffers(count)
	_ambient_buffer.fill(0.0)
	_ambient_l_buffer.fill(0.0)
	_ambient_r_buffer.fill(0.0)
	_fill_ambient_block(_ambient_buffer, count)
	return _ambient_buffer.duplicate()


## Returns the left channel from the most recent ambient block render.
func get_last_ambient_left() -> PackedFloat32Array:
	return _ambient_l_buffer


## Returns the right channel from the most recent ambient block render.
func get_last_ambient_right() -> PackedFloat32Array:
	return _ambient_r_buffer


## Synthesizes and returns a stereo impact hit `[left, right]` without mixing other buses.
## Peak is guaranteed <= -1 dBFS at strength 1.0, RMS ~ -12 dBFS at strength 1.0.
func render_impact(strength: float, direction: Vector3, variation_index: int = -1, frames: int = 0) -> Array[PackedFloat32Array]:
	var vidx: int = variation_index
	if vidx < 0 or vidx >= IMPACT_VARIATION_COUNT:
		vidx = (_impact_last_var + 1) % IMPACT_VARIATION_COUNT
	_impact_last_var = vidx

	var total_len: int = _prepare_impact_voice(strength, direction, vidx)
	var out_len: int = total_len if frames <= 0 else maxi(frames, 1)
	var out_l := PackedFloat32Array()
	var out_r := PackedFloat32Array()
	out_l.resize(out_len)
	out_r.resize(out_len)
	var copy_len: int = mini(out_len, total_len)
	for i: int in copy_len:
		var sl: float = _impact_voice_l[i]
		var sr: float = _impact_voice_r[i]
		out_l[i] = sl if is_finite(sl) else 0.0
		out_r[i] = sr if is_finite(sr) else 0.0
	for i: int in range(copy_len, out_len):
		out_l[i] = 0.0
		out_r[i] = 0.0
	var pair: Array[PackedFloat32Array] = [out_l, out_r]
	return pair


## Triggers an impact hit into both the active stereo SFX voice and (when live) the one-shot pool.
func trigger_impact(strength: float, direction: Vector3) -> void:
	var start_usec: int = _impact_entry_usec if _impact_entry_usec > 0 else Time.get_ticks_usec()
	_impact_entry_usec = 0

	var vidx: int = (_impact_last_var + 1) % IMPACT_VARIATION_COUNT
	_impact_last_var = vidx

	var total_len: int = _prepare_impact_voice(strength, direction, vidx)
	_impact_voice_len = total_len
	_impact_voice_pos = 0
	_impact_voice_active = total_len > 0

	if _suspended or is_audio_silent() or total_len <= 0:
		_last_impact_latency_ms = float(Time.get_ticks_usec() - start_usec) * 0.001
		return

	var wav: AudioStreamWAV = _encode_stereo_wav(_impact_voice_l, _impact_voice_r, total_len)
	play_one_shot(wav, BUS_SFX, 0.0)
	_last_impact_latency_ms = float(Time.get_ticks_usec() - start_usec) * 0.001


# --- Public one-shot playback API ---

func play_one_shot(stream: AudioStream = null, bus: StringName = BUS_SFX, volume_db: float = 0.0) -> void:
	if _suspended or is_audio_silent() or stream == null:
		return
	if _one_shot_pool.is_empty():
		_setup_one_shot_pool()
	if _one_shot_pool.is_empty():
		return
	var idx: int = _one_shot_index
	var player: AudioStreamPlayer = _one_shot_pool[idx]
	_one_shot_index = (idx + 1) % _one_shot_pool.size()
	player.stop()
	player.stream = stream
	player.bus = bus
	player.volume_db = volume_db
	_one_shot_is_ui[idx] = 1 if bus == BUS_UI else 0
	_one_shot_fading[idx] = 0
	_one_shot_base_db[idx] = volume_db
	_one_shot_fade_elapsed[idx] = 0.0
	player.play()


func play_impact(stream: AudioStream = null, volume_db: float = 0.0) -> void:
	if _suspended or is_audio_silent():
		return
	var start_usec: int = Time.get_ticks_usec()
	if stream != null:
		play_one_shot(stream, BUS_SFX, volume_db)
		_last_impact_latency_ms = float(Time.get_ticks_usec() - start_usec) * 0.001
		return
	if _impact_streams.is_empty():
		return
	var vidx: int = (_impact_last_var + 1) % _impact_streams.size()
	_impact_last_var = vidx
	play_one_shot(_impact_streams[vidx], BUS_SFX, volume_db)
	_last_impact_latency_ms = float(Time.get_ticks_usec() - start_usec) * 0.001


func play_ui(stream: AudioStream = null, volume_db: float = 0.0) -> void:
	if _suspended or is_audio_silent() or stream == null:
		return
	play_one_shot(stream, BUS_UI, volume_db)


func play_ui_cue(cue_name: StringName, volume_db: float = 0.0) -> void:
	if _suspended:
		return
	var stream: AudioStreamWAV = _ui_streams.get(cue_name, null) as AudioStreamWAV
	if stream == null:
		return
	var prev_count: int = int(cue_fire_counts.get(cue_name, 0))
	cue_fire_counts[cue_name] = prev_count + 1
	play_ui(stream, volume_db)


# --- Signal handlers ---

func _on_impact_occurred(strength: float, direction: Vector3) -> void:
	_impact_entry_usec = Time.get_ticks_usec()
	var safe_s: float = strength if is_finite(strength) else 0.5
	var safe_d: Vector3 = direction if (is_finite(direction.x) and is_finite(direction.y) and is_finite(direction.z)) else Vector3.ZERO
	trigger_impact(safe_s, safe_d)


func _on_ride_phase_changed(phase: int) -> void:
	if phase == _last_ride_phase:
		return
	_last_ride_phase = phase
	if phase != RIDE_PHASE_RIDE_RESULT:
		_result_cue_played_this_phase = false
		_pending_result_cue = false
	match phase:
		RIDE_PHASE_OFFER_OPEN:
			play_ui_cue(UI_OFFER_OPEN)
		RIDE_PHASE_RIDE_ACTIVE:
			play_ui_cue(UI_ACCEPT)
		RIDE_PHASE_RIDE_RESULT:
			stop_all_ride_cues()
			_result_cue_played_this_phase = true
			play_ui_cue(UI_ARRIVAL)
			_pending_result_cue = true
		_:
			pass


func _on_ride_modal_state_changed(is_modal: bool = false) -> void:
	_ride_is_modal = is_modal


func _on_ride_pickup() -> void:
	play_ui_cue(UI_PICKUP)


func _on_ride_offer_open() -> void:
	play_ui_cue(UI_OFFER_OPEN)


func _on_ride_accept() -> void:
	play_ui_cue(UI_ACCEPT)


func _on_ride_decline() -> void:
	play_ui_cue(UI_DECLINE)


func _on_ride_route_lock() -> void:
	play_ui_cue(UI_ROUTE_LOCK)


func _on_ride_arrival() -> void:
	play_ui_cue(UI_ARRIVAL)


func _on_ride_result(_fare_earned: int = 0) -> void:
	if _last_ride_phase == RIDE_PHASE_RIDE_RESULT and _result_cue_played_this_phase:
		return
	play_ui_cue(UI_RESULT)


func _on_ride_fare() -> void:
	play_ui_cue(UI_FARE)


# --- Lifecycle, build stamp & dev overlay helpers ---

func _handle_suspend() -> void:
	_suspended = true
	_resume_fading_in = false
	_resume_fade_elapsed = 0.0
	_clear_generator_buffers()
	_set_players_paused(true)


func _handle_resume() -> void:
	if not _suspended:
		return
	_suspended = false
	_clear_generator_buffers()
	_resume_fade_elapsed = 0.0
	_resume_fading_in = true
	_fade_lin = 0.0
	fade_in(RESUME_FADE_IN_SEC)
	_set_players_paused(false)


func _create_build_stamp() -> String:
	var date_str: String = Time.get_date_string_from_system()
	if date_str.is_empty():
		date_str = "unknown-date"
	var mode_str: String = "test" if test_mode else "live"
	return "%s b%d audio=%s" % [date_str, LOCAL_BUILD_COUNTER, mode_str]


func _ensure_debug_overlay() -> void:
	if _debug_overlay_layer != null and is_instance_valid(_debug_overlay_layer):
		return
	var layer: CanvasLayer = CanvasLayer.new()
	layer.name = &"AudioDebugOverlay"
	layer.layer = 100
	var label: Label = Label.new()
	label.name = &"AudioDebugLabel"
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.position = Vector2(12.0, 12.0)
	layer.add_child(label)
	add_child(layer)
	_debug_overlay_layer = layer
	_debug_overlay_label = label


func _compute_generator_fill_percent() -> float:
	var total_fill: float = 0.0
	var active_count: int = 0
	if _engine_player != null and _engine_player.playing and not _engine_player.stream_paused and _engine_playback != null:
		var cap_e: int = maxi(int(ENGINE_BUFFER_SEC * MIX_RATE), 1)
		var avail_e: int = _engine_playback.get_frames_available()
		total_fill += clampf(float(cap_e - avail_e) / float(cap_e), 0.0, 1.0)
		active_count += 1
	if _road_player != null and _road_player.playing and not _road_player.stream_paused and _road_playback != null:
		var cap_r: int = maxi(int(ROAD_BUFFER_SEC * MIX_RATE), 1)
		var avail_r: int = _road_playback.get_frames_available()
		total_fill += clampf(float(cap_r - avail_r) / float(cap_r), 0.0, 1.0)
		active_count += 1
	if _ambient_player != null and _ambient_player.playing and not _ambient_player.stream_paused and _ambient_playback != null:
		var cap_a: int = maxi(int(AMBIENT_BUFFER_SEC * MIX_RATE), 1)
		var avail_a: int = _ambient_playback.get_frames_available()
		total_fill += clampf(float(cap_a - avail_a) / float(cap_a), 0.0, 1.0)
		active_count += 1
	if _rival_player != null and _rival_player.playing and not _rival_player.stream_paused and _rival_playback != null:
		var cap_v: int = maxi(int(RIVAL_BUFFER_SEC * MIX_RATE), 1)
		var avail_v: int = _rival_playback.get_frames_available()
		total_fill += clampf(float(cap_v - avail_v) / float(cap_v), 0.0, 1.0)
		active_count += 1
	if active_count == 0:
		return 0.0
	return (total_fill / float(active_count)) * 100.0


func _compute_generator_skips() -> int:
	var skips: int = 0
	if _engine_playback != null:
		skips += _engine_playback.get_skips()
	if _road_playback != null:
		skips += _road_playback.get_skips()
	if _ambient_playback != null:
		skips += _ambient_playback.get_skips()
	if _rival_playback != null:
		skips += _rival_playback.get_skips()
	return skips


func _update_debug_overlay() -> void:
	if _debug_overlay_label == null or not is_instance_valid(_debug_overlay_label):
		return
	var fps: int = int(Engine.get_frames_per_second())
	var active_gens: int = get_active_generator_count()
	var fill_pct: float = _compute_generator_fill_percent()
	var skips: int = _compute_generator_skips()
	_debug_overlay_label.text = "%s\nFPS: %d  Frame: %.2f ms\nGens: %d  BufFill: %.1f%%  Skips: %d\nImpactLat: %.2f ms" % [
		_build_stamp,
		fps,
		_last_frame_ms,
		active_gens,
		fill_pct,
		skips,
		_last_impact_latency_ms,
	]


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
		_smoothed_speed += _alpha_speed * (_raw_speed - _smoothed_speed)
		_smoothed_rpm += _alpha_pitch * (target_rpm - _smoothed_rpm)
		_smoothed_load += _alpha_load * (_target_load - _smoothed_load)

		var f0: float = _smoothed_rpm * RPM_TO_HZ
		var snorm: float = clampf(_smoothed_speed * INV_MAX_SPEED_MPS, 0.0, 1.0)
		var overrun_norm: float = _overrun_timer * (1.0 / OVERRUN_DURATION_SEC)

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

		_fire_phase += f0 * INV_MIX_RATE
		if _fire_phase >= 1.0:
			_fire_phase -= floorf(_fire_phase)
			_burst_duration = BURST_MIN_SEC + _next_rand_01() * BURST_SPAN_SEC
			_burst_age = 0.0
			_burst_amp = BURST_AMP_MIN + _next_rand_01() * BURST_AMP_SPAN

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

		var v0: float = _eval_voice_harmonics(p0, 0)
		var v1: float = _eval_voice_harmonics(p1, HARMONIC_COUNT + 1)
		var v2: float = _eval_voice_harmonics(p2, (HARMONIC_COUNT + 1) * 2)
		var tonal: float = (v0 + v1 + v2) * INV_SQRT3

		var half_sig: float = (sin(hp0) + sin(hp1) + sin(hp2)) * INV_SQRT3
		var half_amp: float = HALF_ORDER_BASE_AMP
		if overrun_norm > 0.0:
			_overrun_flutter_phase += TAU * 10.5 * INV_MIX_RATE
			if _overrun_flutter_phase >= TAU:
				_overrun_flutter_phase -= TAU
			var flutter: float = 0.65 + 0.35 * sin(_overrun_flutter_phase)
			half_amp += HALF_ORDER_OVERRUN_AMP * overrun_norm * flutter
		tonal += half_sig * half_amp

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

		var am: float = 1.0 + AM_DEPTH * sin(TAU * _fire_phase)
		var sample: float = (tonal + noise_layer) * ENGINE_PRE_NORM_INV * am * _engine_target_rms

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
	# Combined road + wind generator.
	var spd: float = _smoothed_speed
	if spd <= 0.001:
		return

	var road_gain: float = pow(clampf(spd * INV_MAX_SPEED_MPS, 0.0, 1.0), 0.7) * ROAD_NORM_GAIN
	var has_wind: bool = spd > WIND_ONSET_SPEED_MPS
	var wind_gain: float = 0.0
	var wind_lp_alpha: float = 0.0
	if has_wind:
		var w: float = clampf((spd - WIND_ONSET_SPEED_MPS) * WIND_INV_SPAN_MPS, 0.0, 1.0)
		wind_gain = w * w * WIND_MAX_GAIN
		var lp_hz: float = lerpf(WIND_LP_MIN_HZ, WIND_LP_MAX_HZ, w)
		wind_lp_alpha = 1.0 - exp(-TAU * lp_hz * INV_MIX_RATE)

	for i: int in frames:
		# Paul Kellet 7-state pink noise filter for road/tyre.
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

		var hp_out: float = _road_hp_b0 * pink + _road_hp_z1
		_road_hp_z1 = _road_hp_b1 * pink - _road_hp_a1 * hp_out + _road_hp_z2
		_road_hp_z2 = _road_hp_b2 * pink - _road_hp_a2 * hp_out

		var bp_out: float = _road_lp_b0 * hp_out + _road_lp_z1
		_road_lp_z1 = _road_lp_b1 * hp_out - _road_lp_a1 * bp_out + _road_lp_z2
		_road_lp_z2 = _road_lp_b2 * hp_out - _road_lp_a2 * bp_out

		var sample: float = bp_out * road_gain

		if has_wind:
			var w_white: float = _next_rand_signed()
			var w_hp: float = _wind_hp_b0 * w_white + _wind_hp_z1
			_wind_hp_z1 = _wind_hp_b1 * w_white - _wind_hp_a1 * w_hp + _wind_hp_z2
			_wind_hp_z2 = _wind_hp_b2 * w_white - _wind_hp_a2 * w_hp
			_wind_lp1 += wind_lp_alpha * (w_hp - _wind_lp1)
			_wind_lp2 += wind_lp_alpha * (_wind_lp1 - _wind_lp2)
			sample += _wind_lp2 * wind_gain

		if not is_finite(sample):
			sample = 0.0
		out[i] = sample


func _fill_ambient_block(out_mono: PackedFloat32Array, frames: int) -> void:
	# Continuous stereo ambient street:
	#  - Pink noise 120-500 Hz at -30 dBFS, amp drift +-3 dB at 0.07 Hz, filter drift +-15% at 0.05 Hz.
	#  - Brown noise low-pass 80 Hz at -34 dBFS.
	#  - Distant two-tone horn 380/475 Hz, LP 1.5 kHz, 0.25-0.7 s, -24 dBFS, ~20 s average interval.
	#  - Optional distant metal/gate clank 1.2-2.2 kHz inharmonic ping, 200 ms, -28 dBFS, 30-60 s interval.
	var amp_lfo_inc: float = TAU * AMB_AMP_LFO_HZ * INV_MIX_RATE
	var flt_lfo_inc: float = TAU * AMB_FILTER_LFO_HZ * INV_MIX_RATE
	var horn_inc_a: float = TAU * AMB_HORN_FREQ_A * INV_MIX_RATE
	var horn_inc_b: float = TAU * AMB_HORN_FREQ_B * INV_MIX_RATE
	var ba: float = _amb_brown_alpha
	var br: float = 1.0 - ba

	for i: int in frames:
		_amb_amp_lfo_phase += amp_lfo_inc
		if _amb_amp_lfo_phase >= TAU:
			_amb_amp_lfo_phase -= TAU
		_amb_filter_lfo_phase += flt_lfo_inc
		if _amb_filter_lfo_phase >= TAU:
			_amb_filter_lfo_phase -= TAU

		if _amb_filter_countdown <= 0:
			_amb_amp_drift_lin = db_to_linear(AMB_AMP_DRIFT_DB * sin(_amb_amp_lfo_phase))
			var drift_mul: float = 1.0 + AMB_FILTER_DRIFT_FRAC * sin(_amb_filter_lfo_phase)
			_update_ambient_bandpass_coeffs(AMB_PINK_HP_HZ * drift_mul, AMB_PINK_LP_HZ * drift_mul)
			_amb_filter_countdown = AMB_FILTER_UPDATE_STRIDE
		_amb_filter_countdown -= 1

		# Left pink noise (Paul Kellet 7-state).
		var wl: float = _next_amb_rand_signed()
		_amb_pink_l0 = 0.99886 * _amb_pink_l0 + wl * 0.0555179
		_amb_pink_l1 = 0.99332 * _amb_pink_l1 + wl * 0.0750759
		_amb_pink_l2 = 0.96900 * _amb_pink_l2 + wl * 0.1538520
		_amb_pink_l3 = 0.86650 * _amb_pink_l3 + wl * 0.3104856
		_amb_pink_l4 = 0.55000 * _amb_pink_l4 + wl * 0.5329522
		_amb_pink_l5 = -0.7616 * _amb_pink_l5 - wl * 0.0168980
		var pink_l: float = (
			_amb_pink_l0 + _amb_pink_l1 + _amb_pink_l2 + _amb_pink_l3
			+ _amb_pink_l4 + _amb_pink_l5 + _amb_pink_l6 + wl * 0.5362
		) * 0.11
		_amb_pink_l6 = wl * 0.115926

		var hpl: float = _amb_hp_b0 * pink_l + _amb_hp_lz1
		_amb_hp_lz1 = _amb_hp_b1 * pink_l - _amb_hp_a1 * hpl + _amb_hp_lz2
		_amb_hp_lz2 = _amb_hp_b2 * pink_l - _amb_hp_a2 * hpl
		var bpl: float = _amb_lp_b0 * hpl + _amb_lp_lz1
		_amb_lp_lz1 = _amb_lp_b1 * hpl - _amb_lp_a1 * bpl + _amb_lp_lz2
		_amb_lp_lz2 = _amb_lp_b2 * hpl - _amb_lp_a2 * bpl

		# Right pink noise (decorrelated).
		var wr: float = _next_amb_rand_signed()
		_amb_pink_r0 = 0.99886 * _amb_pink_r0 + wr * 0.0555179
		_amb_pink_r1 = 0.99332 * _amb_pink_r1 + wr * 0.0750759
		_amb_pink_r2 = 0.96900 * _amb_pink_r2 + wr * 0.1538520
		_amb_pink_r3 = 0.86650 * _amb_pink_r3 + wr * 0.3104856
		_amb_pink_r4 = 0.55000 * _amb_pink_r4 + wr * 0.5329522
		_amb_pink_r5 = -0.7616 * _amb_pink_r5 - wr * 0.0168980
		var pink_r: float = (
			_amb_pink_r0 + _amb_pink_r1 + _amb_pink_r2 + _amb_pink_r3
			+ _amb_pink_r4 + _amb_pink_r5 + _amb_pink_r6 + wr * 0.5362
		) * 0.11
		_amb_pink_r6 = wr * 0.115926

		var hpr: float = _amb_hp_b0 * pink_r + _amb_hp_rz1
		_amb_hp_rz1 = _amb_hp_b1 * pink_r - _amb_hp_a1 * hpr + _amb_hp_rz2
		_amb_hp_rz2 = _amb_hp_b2 * pink_r - _amb_hp_a2 * hpr
		var bpr: float = _amb_lp_b0 * hpr + _amb_lp_rz1
		_amb_lp_rz1 = _amb_lp_b1 * hpr - _amb_lp_a1 * bpr + _amb_lp_rz2
		_amb_lp_rz2 = _amb_lp_b2 * hpr - _amb_lp_a2 * bpr

		# Brown noise low-pass 80 Hz (cascaded 1-pole LPFs for -12 dB/oct rumble).
		var bwl: float = _next_amb_rand_signed()
		_amb_brown_l1 = br * _amb_brown_l1 + ba * bwl
		_amb_brown_l2 = br * _amb_brown_l2 + ba * _amb_brown_l1
		var bwr: float = _next_amb_rand_signed()
		_amb_brown_r1 = br * _amb_brown_r1 + ba * bwr
		_amb_brown_r2 = br * _amb_brown_r2 + ba * _amb_brown_r1

		var pink_gain: float = AMB_PINK_NORM_GAIN * _amb_amp_drift_lin
		var sl: float = bpl * pink_gain + _amb_brown_l2 * AMB_BROWN_NORM_GAIN
		var sr: float = bpr * pink_gain + _amb_brown_r2 * AMB_BROWN_NORM_GAIN

		# Distant two-tone horn (~20 s average).
		if not _amb_horn_active:
			_amb_horn_timer -= INV_MIX_RATE
			if _amb_horn_timer <= 0.0:
				_trigger_ambient_horn()
		else:
			if _amb_horn_age >= _amb_horn_dur:
				_amb_horn_active = false
				_amb_horn_timer = AMB_HORN_MIN_INTERVAL_SEC + _next_amb_rand_01() * AMB_HORN_SPAN_INTERVAL_SEC
			else:
				var henv: float = 1.0
				if _amb_horn_age < 0.015:
					henv = 0.5 * (1.0 - cos(PI * (_amb_horn_age / 0.015)))
				elif _amb_horn_age > _amb_horn_dur - 0.025:
					var rem: float = maxf(_amb_horn_dur - _amb_horn_age, 0.0)
					henv = 0.5 * (1.0 - cos(PI * (rem / 0.025)))
				_amb_horn_phase_a += horn_inc_a
				if _amb_horn_phase_a >= TAU:
					_amb_horn_phase_a -= TAU
				_amb_horn_phase_b += horn_inc_b
				if _amb_horn_phase_b >= TAU:
					_amb_horn_phase_b -= TAU
				var hraw: float = (sin(_amb_horn_phase_a) + sin(_amb_horn_phase_b)) * 0.5
				# Gentle odd harmonics for distant reed horn warmth before 1.5 kHz LPF.
				hraw += 0.22 * (sin(_amb_horn_phase_a * 2.0) + sin(_amb_horn_phase_b * 2.0)) * 0.5
				var hlp: float = _amb_horn_lp_b0 * hraw + _amb_horn_lp_z1
				_amb_horn_lp_z1 = _amb_horn_lp_b1 * hraw - _amb_horn_lp_a1 * hlp + _amb_horn_lp_z2
				_amb_horn_lp_z2 = _amb_horn_lp_b2 * hraw - _amb_horn_lp_a2 * hlp
				var hsample: float = hlp * henv * AMB_HORN_LEVEL_LIN
				sl += hsample * _amb_horn_gain_l
				sr += hsample * _amb_horn_gain_r
				_amb_horn_age += INV_MIX_RATE

		# Optional distant metal/gate clank (every 30-60 s).
		if not _amb_clank_active:
			_amb_clank_timer -= INV_MIX_RATE
			if _amb_clank_timer <= 0.0:
				_trigger_ambient_clank()
		else:
			if _amb_clank_age >= AMB_CLANK_DUR_SEC:
				_amb_clank_active = false
				_amb_clank_timer = AMB_CLANK_MIN_INTERVAL_SEC + _next_amb_rand_01() * AMB_CLANK_SPAN_INTERVAL_SEC
			else:
				var cenv: float = exp(-_amb_clank_age / 0.050)
				if _amb_clank_age < 0.003:
					cenv *= 0.5 * (1.0 - cos(PI * (_amb_clank_age / 0.003)))
				_amb_clank_phase_1 += TAU * _amb_clank_freq_1 * INV_MIX_RATE
				if _amb_clank_phase_1 >= TAU:
					_amb_clank_phase_1 -= TAU
				_amb_clank_phase_2 += TAU * _amb_clank_freq_2 * INV_MIX_RATE
				if _amb_clank_phase_2 >= TAU:
					_amb_clank_phase_2 -= TAU
				_amb_clank_phase_3 += TAU * _amb_clank_freq_3 * INV_MIX_RATE
				if _amb_clank_phase_3 >= TAU:
					_amb_clank_phase_3 -= TAU
				var csig: float = (
					sin(_amb_clank_phase_1) * 0.55
					+ sin(_amb_clank_phase_2) * 0.30
					+ sin(_amb_clank_phase_3) * 0.15
				) * cenv * AMB_CLANK_LEVEL_LIN
				sl += csig * _amb_clank_gain_l
				sr += csig * _amb_clank_gain_r
				_amb_clank_age += INV_MIX_RATE

		if not is_finite(sl):
			sl = 0.0
		if not is_finite(sr):
			sr = 0.0
		_ambient_l_buffer[i] = sl
		_ambient_r_buffer[i] = sr
		out_mono[i] = 0.5 * (sl + sr)


func _fill_rival_block(out_mono: PackedFloat32Array, frames: int) -> void:
	if not _rival_in_range and _rival_fade_lin <= 0.0001 and _rival_whoosh_age >= RIVAL_WHOOSH_DURATION_SEC:
		return

	var dist: float = _rival_rel_pos.length()
	var atten: float = 1.0 / (1.0 + dist * dist * 0.04)
	var doppler: float = clampf(1.0 + (_rival_closing_speed / 343.0) * 3.0, 0.85, 1.18)
	var rival_snorm: float = clampf(_rival_speed * INV_MAX_SPEED_MPS, 0.0, 1.25)
	var rival_rpm: float = clampf(RIVAL_BASE_RPM + (RIVAL_MAX_RPM - RIVAL_BASE_RPM) * rival_snorm, RIVAL_BASE_RPM, HARD_MAX_RPM)
	var f0: float = rival_rpm * RPM_TO_HZ * doppler
	var pan: float = clampf(_rival_rel_pos.x / maxf(dist, 1.0), -1.0, 1.0) * IMPACT_PAN_MAX
	var pan_angle: float = (pan + 1.0) * 0.25 * PI
	var gain_l: float = cos(pan_angle)
	var gain_r: float = sin(pan_angle)
	var target_fade: float = 1.0 if _rival_in_range else 0.0

	for i: int in frames:
		if _rival_fade_lin < target_fade:
			_rival_fade_lin = minf(_rival_fade_lin + _rival_fade_step, target_fade)
		elif _rival_fade_lin > target_fade:
			_rival_fade_lin = maxf(_rival_fade_lin - _rival_fade_step, target_fade)

		_rival_phase += TAU * f0 * INV_MIX_RATE
		if _rival_phase >= TAU:
			_rival_phase -= TAU
		_rival_half_phase += TAU * (0.5 * f0) * INV_MIX_RATE
		if _rival_half_phase >= TAU:
			_rival_half_phase -= TAU
		_rival_fire_phase += f0 * INV_MIX_RATE
		if _rival_fire_phase >= 1.0:
			_rival_fire_phase -= floorf(_rival_fire_phase)
			_rival_burst_age = 0.0
			_rival_burst_dur = 0.025 + _next_rival_rand_01() * 0.025

		var tonal: float = 0.0
		var c1: float = cos(_rival_phase)
		var s1: float = sin(_rival_phase)
		var cn: float = c1
		var sn: float = s1
		for n: int in range(1, RIVAL_HARMONICS + 1):
			tonal += sn / float(n)
			var next_c: float = cn * c1 - sn * s1
			sn = sn * c1 + cn * s1
			cn = next_c
		tonal = tonal * 0.42 + sin(_rival_half_phase) * 0.28

		var burst_env: float = 0.0
		if _rival_burst_age < _rival_burst_dur:
			var tn: float = _rival_burst_age / _rival_burst_dur
			var att: float = minf(tn / 0.15, 1.0)
			var dec: float = 1.0 - tn
			burst_env = att * dec * dec
			_rival_burst_age += INV_MIX_RATE

		var white: float = _next_rival_rand_signed()
		var hp_out: float = _rival_hp_b0 * white + _rival_hp_z1
		_rival_hp_z1 = _rival_hp_b1 * white - _rival_hp_a1 * hp_out + _rival_hp_z2
		_rival_hp_z2 = _rival_hp_b2 * white - _rival_hp_a2 * hp_out
		var bp_out: float = _rival_lp_b0 * hp_out + _rival_lp_z1
		_rival_lp_z1 = _rival_lp_b1 * hp_out - _rival_lp_a1 * bp_out + _rival_lp_z2
		_rival_lp_z2 = _rival_lp_b2 * hp_out - _rival_lp_a2 * bp_out

		var engine_sig: float = (tonal + bp_out * 1.8 * burst_env) * 0.22 * atten * _rival_fade_lin

		# Pass-by whoosh envelope triggered on rival_passed.
		var whoosh_sig: float = 0.0
		if _rival_whoosh_age < RIVAL_WHOOSH_DURATION_SEC:
			var wn: float = _rival_whoosh_age / RIVAL_WHOOSH_DURATION_SEC
			var wenv: float = sin(PI * wn)
			wenv *= wenv
			var wfc: float = lerpf(1600.0, 320.0, wn)
			var wa: float = 1.0 - exp(-TAU * wfc * INV_MIX_RATE)
			var ww: float = _next_rival_rand_signed()
			_rival_whoosh_lp1 += wa * (ww - _rival_whoosh_lp1)
			_rival_whoosh_lp2 += wa * (_rival_whoosh_lp1 - _rival_whoosh_lp2)
			whoosh_sig = _rival_whoosh_lp2 * wenv * 0.55
			_rival_whoosh_age += INV_MIX_RATE

		var sig: float = engine_sig + whoosh_sig
		if not is_finite(sig):
			sig = 0.0
		var sl: float = sig * gain_l
		var sr: float = sig * gain_r
		_rival_l_buffer[i] = sl
		_rival_r_buffer[i] = sr
		out_mono[i] = 0.5 * (sl + sr)


func _fill_sfx_block(out_mono: PackedFloat32Array, frames: int) -> void:
	if not _impact_voice_active:
		return

	var rem: int = _impact_voice_len - _impact_voice_pos
	var copy_len: int = mini(frames, rem)
	for i: int in copy_len:
		var sl: float = _impact_voice_l[_impact_voice_pos + i]
		var sr: float = _impact_voice_r[_impact_voice_pos + i]
		if not is_finite(sl):
			sl = 0.0
		if not is_finite(sr):
			sr = 0.0
		_sfx_l_buffer[i] = sl
		_sfx_r_buffer[i] = sr
		out_mono[i] = 0.5 * (sl + sr)

	_impact_voice_pos += copy_len
	if _impact_voice_pos >= _impact_voice_len:
		_impact_voice_active = false
		_impact_voice_pos = 0


func _fill_generators() -> void:
	if _suspended:
		return
	if _engine_playback == null or _road_playback == null or _ambient_playback == null:
		return

	# Update rival generator play/stop lifecycle based on proximity + 300 ms exit fade.
	var want_rival: bool = _rival_in_range or _rival_fade_lin > 0.0001 or _rival_whoosh_age < RIVAL_WHOOSH_DURATION_SEC
	if want_rival:
		if _rival_player == null:
			_rival_player = _create_generator_player(&"RivalGenerator", BUS_ENGINE, RIVAL_BUFFER_SEC, true)
			_rival_playback = _rival_player.get_stream_playback() as AudioStreamGeneratorPlayback
		elif not _rival_player.playing:
			_rival_player.play()
			_rival_playback = _rival_player.get_stream_playback() as AudioStreamGeneratorPlayback
	else:
		if _rival_player != null and _rival_player.playing:
			_rival_player.stop()

	var eng_cap: int = int(ENGINE_BUFFER_SEC * MIX_RATE)
	var rd_cap: int = int(ROAD_BUFFER_SEC * MIX_RATE)
	var amb_cap: int = int(AMBIENT_BUFFER_SEC * MIX_RATE)

	var eng_avail: int = _engine_playback.get_frames_available()
	var rd_avail: int = _road_playback.get_frames_available()
	var amb_avail: int = _ambient_playback.get_frames_available()

	if _generators_primed:
		if eng_avail >= eng_cap or rd_avail >= rd_cap or amb_avail >= amb_cap:
			_underrun_count += 1

	# Fill in CHUNK_FRAMES blocks via pre-allocated PackedVector2Array (zero allocations).
	while eng_avail >= CHUNK_FRAMES:
		_advance_accel_window(CHUNK_FRAMES)
		_fill_engine_block(_engine_buffer, CHUNK_FRAMES)
		for i: int in CHUNK_FRAMES:
			var env: float = _step_fade_envelope() * _gain_master
			var e: float = _engine_buffer[i] * env
			if not is_finite(e):
				e = 0.0
			_engine_push_buf[i] = Vector2(e, e)
		_engine_playback.push_buffer(_engine_push_buf)
		eng_avail = _engine_playback.get_frames_available()

	while rd_avail >= CHUNK_FRAMES:
		_fill_road_block(_road_buffer, CHUNK_FRAMES)
		var env_r: float = _fade_lin * _fade_lin * _gain_master
		for i: int in CHUNK_FRAMES:
			var r: float = _road_buffer[i] * env_r
			if not is_finite(r):
				r = 0.0
			_road_push_buf[i] = Vector2(r, r)
		_road_playback.push_buffer(_road_push_buf)
		rd_avail = _road_playback.get_frames_available()

	while amb_avail >= CHUNK_FRAMES:
		_fill_ambient_block(_ambient_buffer, CHUNK_FRAMES)
		var env_a: float = _fade_lin * _fade_lin * _gain_master
		for i: int in CHUNK_FRAMES:
			var al: float = _ambient_l_buffer[i] * env_a
			var ar: float = _ambient_r_buffer[i] * env_a
			if not is_finite(al):
				al = 0.0
			if not is_finite(ar):
				ar = 0.0
			_ambient_push_buf[i] = Vector2(al, ar)
		_ambient_playback.push_buffer(_ambient_push_buf)
		amb_avail = _ambient_playback.get_frames_available()

	if _rival_player != null and _rival_player.playing and _rival_playback != null:
		var riv_avail: int = _rival_playback.get_frames_available()
		while riv_avail >= CHUNK_FRAMES:
			_fill_rival_block(_rival_buffer, CHUNK_FRAMES)
			var env_v: float = _fade_lin * _fade_lin * _gain_master
			for i: int in CHUNK_FRAMES:
				var vl: float = _rival_l_buffer[i] * env_v
				var vr: float = _rival_r_buffer[i] * env_v
				if not is_finite(vl):
					vl = 0.0
				if not is_finite(vr):
					vr = 0.0
				_rival_push_buf[i] = Vector2(vl, vr)
			_rival_playback.push_buffer(_rival_push_buf)
			riv_avail = _rival_playback.get_frames_available()

	_generators_primed = true


func _clear_generator_buffers() -> void:
	if _engine_playback != null:
		_engine_playback.clear_buffer()
	if _road_playback != null:
		_road_playback.clear_buffer()
	if _ambient_playback != null:
		_ambient_playback.clear_buffer()
	if _rival_playback != null:
		_rival_playback.clear_buffer()
	_generators_primed = false


func _step_ui_cue_fades(delta: float) -> void:
	var still_fading: bool = false
	var count: int = mini(_one_shot_pool.size(), _one_shot_fading.size())
	for i: int in count:
		if _one_shot_fading[i] == 0:
			continue
		var player: AudioStreamPlayer = _one_shot_pool[i]
		if player == null or not is_instance_valid(player) or not player.playing:
			_one_shot_fading[i] = 0
			_one_shot_fade_elapsed[i] = 0.0
			continue
		var elapsed: float = _one_shot_fade_elapsed[i] + maxf(delta, 0.0)
		_one_shot_fade_elapsed[i] = elapsed
		var t: float = elapsed / RIDE_CUE_FADE_OUT_SEC
		if t >= 1.0:
			player.stop()
			player.volume_db = _one_shot_base_db[i]
			_one_shot_fading[i] = 0
			_one_shot_fade_elapsed[i] = 0.0
		else:
			player.volume_db = lerpf(_one_shot_base_db[i], RIDE_CUE_FADE_MIN_DB, t)
			still_fading = true
	_any_ui_cue_fading = still_fading


# --- Scene node discovery (read-only) ---

func _discover_scene_nodes() -> void:
	if not is_inside_tree():
		return
	var tree: SceneTree = get_tree()
	if tree == null:
		return

	# 1. Locate player TuktukDriver node.
	var candidate: Node = tree.get_first_node_in_group(&"player")
	if candidate == null:
		candidate = tree.get_first_node_in_group(&"tuktuk")
	if candidate == null:
		candidate = tree.get_first_node_in_group(&"tuktuk_driver")
	if candidate == null and tree.current_scene != null:
		candidate = _find_tuktuk_node_recursive(tree.current_scene)
	if candidate == null and tree.root != null:
		candidate = _find_tuktuk_node_recursive(tree.root)

	if candidate != null and is_instance_valid(candidate):
		_tuktuk_node = candidate
		_speed_read_mode = _detect_speed_read_mode(candidate)
	else:
		_tuktuk_node = null
		_speed_read_mode = 0

	# 2. One-time walk for rival nodes (impact_occurred signal) and ride signals.
	if tree.root != null:
		_scan_signals_recursive(tree.root)

	if _rival_node == null or not is_instance_valid(_rival_node):
		var rgroup: Node = tree.get_first_node_in_group(&"rival")
		if rgroup == null:
			rgroup = tree.get_first_node_in_group(&"rivals")
		if rgroup != null and is_instance_valid(rgroup):
			_rival_node = rgroup
			_rival_speed_read_mode = _detect_speed_read_mode(rgroup)


func _scan_signals_recursive(node: Node) -> void:
	if node == self or not is_instance_valid(node):
		return

	if node.has_signal(&"impact_occurred"):
		var id: int = node.get_instance_id()
		if not node.is_connected(&"impact_occurred", _on_impact_occurred):
			node.connect(&"impact_occurred", _on_impact_occurred)
		_connected_impact_ids[id] = true
		if _rival_node == null or not is_instance_valid(_rival_node):
			_rival_node = node
			_rival_speed_read_mode = _detect_speed_read_mode(node)
	elif (_rival_node == null or not is_instance_valid(_rival_node)) and _is_rival_candidate(node):
		_rival_node = node
		_rival_speed_read_mode = _detect_speed_read_mode(node)

	_try_connect_ride_signals(node)

	var count: int = node.get_child_count()
	for i: int in count:
		_scan_signals_recursive(node.get_child(i))


func _try_connect_ride_signals(node: Node) -> void:
	var id: int = node.get_instance_id()
	if _connected_ride_ids.has(id):
		return
	var matched: bool = false
	if node.has_signal(&"phase_changed") and not node.is_connected(&"phase_changed", _on_ride_phase_changed):
		node.connect(&"phase_changed", _on_ride_phase_changed, CONNECT_DEFERRED)
		matched = true
	if node.has_signal(&"modal_state_changed") and not node.is_connected(&"modal_state_changed", _on_ride_modal_state_changed):
		node.connect(&"modal_state_changed", _on_ride_modal_state_changed, CONNECT_DEFERRED)
		matched = true
	if node.has_signal(&"pickup_started") and not node.is_connected(&"pickup_started", _on_ride_pickup):
		node.connect(&"pickup_started", _on_ride_pickup, CONNECT_DEFERRED)
		matched = true
	if node.has_signal(&"offer_opened") and not node.is_connected(&"offer_opened", _on_ride_offer_open):
		node.connect(&"offer_opened", _on_ride_offer_open, CONNECT_DEFERRED)
		matched = true
	if node.has_signal(&"offer_accepted") and not node.is_connected(&"offer_accepted", _on_ride_accept):
		node.connect(&"offer_accepted", _on_ride_accept, CONNECT_DEFERRED)
		matched = true
	if node.has_signal(&"offer_declined") and not node.is_connected(&"offer_declined", _on_ride_decline):
		node.connect(&"offer_declined", _on_ride_decline, CONNECT_DEFERRED)
		matched = true
	if node.has_signal(&"route_locked") and not node.is_connected(&"route_locked", _on_ride_route_lock):
		node.connect(&"route_locked", _on_ride_route_lock, CONNECT_DEFERRED)
		matched = true
	if node.has_signal(&"arrived") and not node.is_connected(&"arrived", _on_ride_arrival):
		node.connect(&"arrived", _on_ride_arrival, CONNECT_DEFERRED)
		matched = true
	if node.has_signal(&"ride_completed") and not node.is_connected(&"ride_completed", _on_ride_result):
		node.connect(&"ride_completed", _on_ride_result, CONNECT_DEFERRED)
		matched = true
	if node.has_signal(&"fare_paid") and not node.is_connected(&"fare_paid", _on_ride_fare):
		node.connect(&"fare_paid", _on_ride_fare, CONNECT_DEFERRED)
		matched = true
	if matched:
		_connected_ride_ids[id] = true


func _poll_state(dt: float) -> void:
	if _tuktuk_node == null or not is_instance_valid(_tuktuk_node) or get_impact_connection_count() == 0:
		_rescan_accum += dt
		if _rescan_accum >= RESCAN_INTERVAL_SEC:
			_rescan_accum = 0.0
			_discover_scene_nodes()

	if not _speed_override_active and _tuktuk_node != null and is_instance_valid(_tuktuk_node):
		var spd: float = _read_node_speed(_tuktuk_node, _speed_read_mode, _raw_speed)
		if is_finite(spd):
			_raw_speed = maxf(spd, 0.0)

	if not _rival_override_active and _rival_node != null and is_instance_valid(_rival_node):
		var rspd: float = _read_node_speed(_rival_node, _rival_speed_read_mode, RIVAL_DEFAULT_SPEED_MPS)
		if is_finite(rspd) and rspd >= 0.0:
			_rival_speed = rspd
		if _tuktuk_node is Node3D and _rival_node is Node3D:
			var p3d: Node3D = _tuktuk_node as Node3D
			var r3d: Node3D = _rival_node as Node3D
			var world_delta: Vector3 = r3d.global_position - p3d.global_position
			var local_delta: Vector3 = p3d.global_transform.basis.inverse() * world_delta
			_apply_rival_relative_position(local_delta, dt)


func _apply_rival_relative_position(rel_pos: Vector3, dt_sec: float) -> void:
	var dist: float = rel_pos.length()
	var prev_dist: float = _rival_prev_rel_pos.length() if _rival_has_prev else dist

	if _rival_has_prev and dt_sec > 0.0001:
		_rival_closing_speed = clampf((prev_dist - dist) / dt_sec, -40.0, 40.0)
	else:
		_rival_closing_speed = 0.0

	_rival_in_range = dist <= RIVAL_ACTIVE_DISTANCE_M

	# Reset pass latch once rival moves well clear of the passing zone.
	if _rival_pass_latched and dist > RIVAL_PASS_REARM_DISTANCE_M:
		_rival_pass_latched = false

	if _rival_has_prev:
		var both_outside: bool = dist > RIVAL_ACTIVE_DISTANCE_M and prev_dist > RIVAL_ACTIVE_DISTANCE_M
		if not both_outside and not _rival_pass_latched:
			var crossed: bool = false
			var cross_pos: Vector3 = rel_pos

			# Primary check: longitudinal (Z) sign flip relative to player heading.
			if absf(rel_pos.z) > 0.0001 and absf(_rival_prev_nonzero_z) > 0.0001:
				if (_rival_prev_nonzero_z < 0.0 and rel_pos.z > 0.0) or (_rival_prev_nonzero_z > 0.0 and rel_pos.z < 0.0):
					var denom: float = absf(_rival_prev_nonzero_z) + absf(rel_pos.z)
					var t: float = absf(_rival_prev_nonzero_z) / maxf(denom, 0.0001)
					cross_pos = _rival_prev_rel_pos.lerp(rel_pos, t)
					crossed = true
			# Fallback for strictly 1D lateral (X-only) tests where Z stays zero.
			elif absf(rel_pos.z) <= 0.0001 and absf(_rival_prev_rel_pos.z) <= 0.0001:
				if (_rival_prev_rel_pos.x < 0.0 and rel_pos.x > 0.0) or (_rival_prev_rel_pos.x > 0.0 and rel_pos.x < 0.0):
					var denom_x: float = absf(_rival_prev_rel_pos.x) + absf(rel_pos.x)
					var tx: float = absf(_rival_prev_rel_pos.x) / maxf(denom_x, 0.0001)
					cross_pos = _rival_prev_rel_pos.lerp(rel_pos, tx)
					crossed = true

			if crossed:
				var cross_dist: float = cross_pos.length()
				if cross_dist <= RIVAL_PASS_MAX_DISTANCE_M:
					_rival_pass_latched = true
					rival_pass_count += 1
					_rival_whoosh_age = 0.0
					rival_passed.emit(cross_dist, signf(cross_pos.x))

	if absf(rel_pos.z) > 0.0001:
		_rival_prev_nonzero_z = rel_pos.z
	_rival_prev_rel_pos = rel_pos
	_rival_rel_pos = rel_pos
	_rival_has_prev = true


# --- Impact synthesis (4 prebuilt variations + strength/direction scaling) ---

func _prepare_impact_voice(strength: float, direction: Vector3, var_idx: int) -> int:
	var s: float = clampf(strength, 0.0, 1.0)
	var amp_scale: float = 0.35 + 0.65 * s
	var decay_scale: float = 0.7 + 0.6 * s
	var clank_count: int = 2 + roundi(4.0 * s)

	var base_dur: float = _impact_var_durations[var_idx]
	var raw_len: int = mini(int(base_dur * MIX_RATE), IMPACT_MAX_FRAMES - 400)
	_synthesize_impact_mono(_impact_work_mono, raw_len, var_idx, decay_scale, clank_count)

	# Normalize using the variation's calibrated s=1.0 reference gain, then scale by amp_scale.
	var gain: float = _impact_var_gains[var_idx] * amp_scale
	for i: int in raw_len:
		var v: float = _impact_work_mono[i] * gain
		if absf(v) > IMPACT_PEAK_CEIL * 0.85:
			v = IMPACT_PEAK_CEIL * tanh(v / IMPACT_PEAK_CEIL)
		if v > IMPACT_PEAK_CEIL:
			v = IMPACT_PEAK_CEIL
		elif v < -IMPACT_PEAK_CEIL:
			v = -IMPACT_PEAK_CEIL
		_impact_work_mono[i] = v if is_finite(v) else 0.0

	# Map direction to listener local space when player transform is available.
	var local_dir: Vector3 = Vector3.ZERO
	if direction.length_squared() > 0.0001:
		local_dir = direction.normalized()
		if _tuktuk_node is Node3D and is_instance_valid(_tuktuk_node):
			var p3d: Node3D = _tuktuk_node as Node3D
			local_dir = p3d.global_transform.basis.inverse() * local_dir

	var pan: float = clampf(local_dir.x, -1.0, 1.0) * IMPACT_PAN_MAX
	var pan_angle: float = (pan + 1.0) * 0.25 * PI
	var gain_l: float = cos(pan_angle)
	var gain_r: float = sin(pan_angle)

	# Behind (+Z): 3 kHz low-pass and 5-15 ms pre-delay.
	var is_behind: bool = local_dir.z > IMPACT_BEHIND_Z_THRESHOLD
	var pre_delay_frames: int = 0
	if is_behind:
		var bz: float = clampf(local_dir.z, 0.0, 1.0)
		var delay_sec: float = lerpf(IMPACT_BEHIND_MIN_DELAY_SEC, IMPACT_BEHIND_MAX_DELAY_SEC, bz)
		pre_delay_frames = int(delay_sec * MIX_RATE)
		var lp: PackedFloat32Array = _design_biquad_lpf(IMPACT_BEHIND_LP_HZ, BUTTERWORTH_Q)
		var b0: float = lp[0]
		var b1: float = lp[1]
		var b2: float = lp[2]
		var a1: float = lp[3]
		var a2: float = lp[4]
		var z1: float = 0.0
		var z2: float = 0.0
		for i: int in raw_len:
			var x: float = _impact_work_mono[i]
			var y: float = b0 * x + z1
			z1 = b1 * x - a1 * y + z2
			z2 = b2 * x - a2 * y
			_impact_work_mono[i] = y if is_finite(y) else 0.0

	var total_len: int = mini(raw_len + pre_delay_frames, IMPACT_MAX_FRAMES)
	for i: int in pre_delay_frames:
		_impact_voice_l[i] = 0.0
		_impact_voice_r[i] = 0.0
	var body_len: int = total_len - pre_delay_frames
	for i: int in body_len:
		var mono: float = _impact_work_mono[i]
		_impact_voice_l[pre_delay_frames + i] = mono * gain_l
		_impact_voice_r[pre_delay_frames + i] = mono * gain_r
	if total_len > 0:
		_impact_voice_l[total_len - 1] = 0.0
		_impact_voice_r[total_len - 1] = 0.0
	return total_len


func _synthesize_impact_mono(out: PackedFloat32Array, frames: int, var_idx: int, decay_scale: float, clank_count: int) -> void:
	# Deterministic per-variation RNG so each of the 4 variations stays distinct & reproducible.
	var vrng: int = (IMPACT_SEED_BASE + var_idx * 0x1F3D5B79) & 0xFFFFFFFF
	if vrng == 0:
		vrng = 0x6D2B79F5

	# (a) Sub thump: sine 70-110 Hz, 20 ms attack, 120 ms * decay_scale exponential decay.
	var r0: float = _step_local_rand01(vrng)
	vrng = _advance_local_rng(vrng)
	var sub_freq: float = 70.0 + r0 * 40.0
	var sub_attack: float = 0.020
	var sub_decay: float = 0.120 * decay_scale

	# (b) Body: band-passed noise 200-450 Hz, 90 ms * decay_scale decay.
	var body_decay: float = 0.090 * decay_scale
	var bhp: PackedFloat32Array = _design_biquad_hpf(200.0, BUTTERWORTH_Q)
	var blp: PackedFloat32Array = _design_biquad_lpf(450.0, BUTTERWORTH_Q)
	var bhp_z1: float = 0.0
	var bhp_z2: float = 0.0
	var blp_z1: float = 0.0
	var blp_z2: float = 0.0

	# (c) Clank: 2-6 short grains at 2-5 kHz of 8-20 ms spread over 0-80 ms.
	var clank_starts := PackedInt32Array()
	var clank_lens := PackedInt32Array()
	var clank_freqs := PackedFloat32Array()
	var clank_amps := PackedFloat32Array()
	clank_starts.resize(clank_count)
	clank_lens.resize(clank_count)
	clank_freqs.resize(clank_count)
	clank_amps.resize(clank_count)
	for g: int in clank_count:
		var u_start: float = _step_local_rand01(vrng)
		vrng = _advance_local_rng(vrng)
		var u_dur: float = _step_local_rand01(vrng)
		vrng = _advance_local_rng(vrng)
		var u_freq: float = _step_local_rand01(vrng)
		vrng = _advance_local_rng(vrng)
		var u_amp: float = _step_local_rand01(vrng)
		vrng = _advance_local_rng(vrng)
		clank_starts[g] = int(u_start * 0.080 * MIX_RATE)
		clank_lens[g] = int((0.008 + u_dur * 0.012) * MIX_RATE)
		clank_freqs[g] = 2000.0 + u_freq * 3000.0
		clank_amps[g] = 0.65 + u_amp * 0.35

	# (d) Metal ring: 2-3 inharmonic partials 900-2400 Hz, decay 150-300 ms, low.
	var ring_count: int = 2 + (var_idx % 2)
	var ring_freqs := PackedFloat32Array()
	var ring_decays := PackedFloat32Array()
	ring_freqs.resize(ring_count)
	ring_decays.resize(ring_count)
	for k: int in ring_count:
		var uf: float = _step_local_rand01(vrng)
		vrng = _advance_local_rng(vrng)
		var ud: float = _step_local_rand01(vrng)
		vrng = _advance_local_rng(vrng)
		ring_freqs[k] = 900.0 + uf * 1500.0
		ring_decays[k] = (0.150 + ud * 0.150) * decay_scale

	# (e) Air puff: 500-1500 Hz noise, 40 ms * decay_scale, low.
	var air_decay: float = 0.040 * decay_scale
	var ahp: PackedFloat32Array = _design_biquad_hpf(500.0, BUTTERWORTH_Q)
	var alp: PackedFloat32Array = _design_biquad_lpf(1500.0, BUTTERWORTH_Q)
	var ahp_z1: float = 0.0
	var ahp_z2: float = 0.0
	var alp_z1: float = 0.0
	var alp_z2: float = 0.0

	var sub_phase: float = 0.0
	for i: int in frames:
		var t: float = float(i) * INV_MIX_RATE

		# (a) Sub thump.
		var sub_env: float = exp(-t / sub_decay)
		if t < sub_attack:
			sub_env *= 0.5 * (1.0 - cos(PI * (t / sub_attack)))
		var pitch_drop: float = 1.0 + 0.35 * exp(-t / 0.025)
		sub_phase += TAU * sub_freq * pitch_drop * INV_MIX_RATE
		var sub_sig: float = sin(sub_phase) * sub_env * 0.90

		# (b) Body noise 200-450 Hz.
		var wn_b: float = _step_local_rand01(vrng) * 2.0 - 1.0
		vrng = _advance_local_rng(vrng)
		var bh: float = bhp[0] * wn_b + bhp_z1
		bhp_z1 = bhp[1] * wn_b - bhp[3] * bh + bhp_z2
		bhp_z2 = bhp[2] * wn_b - bhp[4] * bh
		var bb: float = blp[0] * bh + blp_z1
		blp_z1 = blp[1] * bh - blp[3] * bb + blp_z2
		blp_z2 = blp[2] * bh - blp[4] * bb
		var body_sig: float = bb * 3.6 * exp(-t / body_decay) * 0.72

		# (c) Clank grains.
		var clank_sig: float = 0.0
		for g: int in clank_count:
			var local_i: int = i - clank_starts[g]
			var glen: int = clank_lens[g]
			if local_i >= 0 and local_i < glen:
				var gt: float = float(local_i) * INV_MIX_RATE
				var gn: float = float(local_i) / float(maxi(glen, 1))
				var genv: float = sin(PI * gn) * exp(-gn * 2.2)
				var gosc: float = sin(TAU * clank_freqs[g] * gt) + 0.35 * sin(TAU * clank_freqs[g] * 1.47 * gt)
				clank_sig += gosc * genv * clank_amps[g] * 0.28

		# (d) Metal ring (low).
		var ring_sig: float = 0.0
		for k: int in ring_count:
			ring_sig += sin(TAU * ring_freqs[k] * t) * exp(-t / ring_decays[k])
		ring_sig *= (0.14 / float(ring_count))

		# (e) Air puff 500-1500 Hz (low).
		var wn_a: float = _step_local_rand01(vrng) * 2.0 - 1.0
		vrng = _advance_local_rng(vrng)
		var ah: float = ahp[0] * wn_a + ahp_z1
		ahp_z1 = ahp[1] * wn_a - ahp[3] * ah + ahp_z2
		ahp_z2 = ahp[2] * wn_a - ahp[4] * ah
		var ab: float = alp[0] * ah + alp_z1
		alp_z1 = alp[1] * ah - alp[3] * ab + alp_z2
		alp_z2 = alp[2] * ah - alp[4] * ab
		var air_sig: float = ab * 2.2 * exp(-t / air_decay) * 0.22

		var total: float = sub_sig + body_sig + clank_sig + ring_sig + air_sig
		out[i] = total if is_finite(total) else 0.0

	_apply_raised_cosine_fades(out, frames, IMPACT_FADE_MS, IMPACT_FADE_MS)


func _prebuild_one_shots() -> void:
	# 4 prebuilt stereo impact WAV variations (22050 Hz, 16-bit PCM, uncompressed, no loop).
	_impact_streams.clear()
	_impact_var_durations = PackedFloat32Array([0.34, 0.39, 0.44, 0.37])
	_impact_var_gains.resize(IMPACT_VARIATION_COUNT)

	for v: int in IMPACT_VARIATION_COUNT:
		var dur: float = _impact_var_durations[v]
		var n: int = mini(int(dur * MIX_RATE), IMPACT_MAX_FRAMES - 400)
		var mono := PackedFloat32Array()
		mono.resize(n)
		# Reference calibration at strength s = 1.0 (decay 1.3, 6 clanks).
		_synthesize_impact_mono(mono, n, v, 1.3, 6)

		var sum_sq: float = 0.0
		var peak: float = 0.0
		for i: int in n:
			var x: float = mono[i]
			sum_sq += x * x
			var ax: float = absf(x)
			if ax > peak:
				peak = ax
		var rms: float = sqrt(sum_sq / float(maxi(n, 1)))
		var g: float = IMPACT_TARGET_RMS / maxf(rms, 0.0001)
		if peak * g > IMPACT_PEAK_CEIL:
			g = IMPACT_PEAK_CEIL / maxf(peak, 0.0001)
		_impact_var_gains[v] = g

		var left := PackedFloat32Array()
		var right := PackedFloat32Array()
		left.resize(n)
		right.resize(n)
		for i: int in n:
			var sample: float = clampf(mono[i] * g, -IMPACT_PEAK_CEIL, IMPACT_PEAK_CEIL)
			left[i] = sample * 0.70710678
			right[i] = sample * 0.70710678
		left[n - 1] = 0.0
		right[n - 1] = 0.0
		_impact_streams.append(_encode_stereo_wav(left, right, n))

	# 8 prebuilt mono UI/fare WAVs (22050 Hz, 16-bit PCM, uncompressed, no loop, 3-5 ms fades).
	_ui_streams.clear()
	_ui_streams[UI_PICKUP] = _build_ui_pickup()
	_ui_streams[UI_OFFER_OPEN] = _build_ui_offer_open()
	_ui_streams[UI_ACCEPT] = _build_ui_accept()
	_ui_streams[UI_DECLINE] = _build_ui_decline()
	_ui_streams[UI_ROUTE_LOCK] = _build_ui_route_lock()
	_ui_streams[UI_ARRIVAL] = _build_ui_arrival()
	_ui_streams[UI_RESULT] = _build_ui_result()
	_ui_streams[UI_FARE] = _build_ui_fare()


func _build_ui_pickup() -> AudioStreamWAV:
	# Two rising notes, 392 -> 523 Hz, ~90 ms each, slight detune and soft attack.
	var n: int = int(0.24 * MIX_RATE)
	var buf := PackedFloat32Array()
	buf.resize(n)
	for i: int in n:
		var t: float = float(i) * INV_MIX_RATE
		var s: float = 0.0
		if t < 0.14:
			var e1: float = minf(t / 0.010, 1.0) * exp(-t / 0.065)
			s += (sin(TAU * 392.0 * t) * 0.7 + sin(TAU * 394.5 * t) * 0.3) * e1
		if t >= 0.09:
			var t2: float = t - 0.09
			var e2: float = minf(t2 / 0.012, 1.0) * exp(-t2 / 0.080)
			s += (sin(TAU * 523.0 * t2) * 0.7 + sin(TAU * 526.0 * t2) * 0.3) * e2
		buf[i] = s * 0.32
	_apply_raised_cosine_fades(buf, n, 4.0, 5.0)
	return _encode_mono_wav(buf, n)


func _build_ui_offer_open() -> AudioStreamWAV:
	# 220 Hz thump + 1-2 kHz noise tick (seat/door mechanical, not a chime).
	var n: int = int(0.16 * MIX_RATE)
	var buf := PackedFloat32Array()
	buf.resize(n)
	var hp: PackedFloat32Array = _design_biquad_hpf(1000.0, BUTTERWORTH_Q)
	var lp: PackedFloat32Array = _design_biquad_lpf(2000.0, BUTTERWORTH_Q)
	var hz1: float = 0.0
	var hz2: float = 0.0
	var lz1: float = 0.0
	var lz2: float = 0.0
	for i: int in n:
		var t: float = float(i) * INV_MIX_RATE
		var thump: float = sin(TAU * 220.0 * t * (1.0 + 0.18 * exp(-t / 0.012))) * exp(-t / 0.045)
		var wn: float = _next_ui_rand_signed()
		var h: float = hp[0] * wn + hz1
		hz1 = hp[1] * wn - hp[3] * h + hz2
		hz2 = hp[2] * wn - hp[4] * h
		var b: float = lp[0] * h + lz1
		lz1 = lp[1] * h - lp[3] * b + lz2
		lz2 = lp[2] * h - lp[4] * b
		var tick: float = b * 2.5 * exp(-t / 0.012)
		buf[i] = (thump * 0.45 + tick * 0.30)
	_apply_raised_cosine_fades(buf, n, 3.0, 4.0)
	return _encode_mono_wav(buf, n)


func _build_ui_accept() -> AudioStreamWAV:
	# 440 -> 660 Hz fifth, short, small noise click.
	var n: int = int(0.20 * MIX_RATE)
	var buf := PackedFloat32Array()
	buf.resize(n)
	for i: int in n:
		var t: float = float(i) * INV_MIX_RATE
		var s: float = 0.0
		if t < 0.12:
			s += (sin(TAU * 440.0 * t) + 0.18 * sin(TAU * 1210.0 * t)) * exp(-t / 0.055)
		if t >= 0.065:
			var t2: float = t - 0.065
			s += (sin(TAU * 660.0 * t2) + 0.15 * sin(TAU * 1815.0 * t2)) * exp(-t2 / 0.065)
		var click: float = _next_ui_rand_signed() * exp(-t / 0.005) * 0.22
		buf[i] = (s * 0.28 + click)
	_apply_raised_cosine_fades(buf, n, 3.0, 4.0)
	return _encode_mono_wav(buf, n)


func _build_ui_decline() -> AudioStreamWAV:
	# 330 -> 247 Hz falling, softer, muted high end.
	var n: int = int(0.24 * MIX_RATE)
	var buf := PackedFloat32Array()
	buf.resize(n)
	var lp_state: float = 0.0
	var lp_a: float = 1.0 - exp(-TAU * 900.0 * INV_MIX_RATE)
	for i: int in n:
		var t: float = float(i) * INV_MIX_RATE
		var s: float = 0.0
		if t < 0.14:
			s += sin(TAU * 330.0 * t) * exp(-t / 0.070)
		if t >= 0.085:
			var t2: float = t - 0.085
			s += sin(TAU * 247.0 * t2) * exp(-t2 / 0.085)
		lp_state += lp_a * (s - lp_state)
		buf[i] = lp_state * 0.26
	_apply_raised_cosine_fades(buf, n, 4.0, 5.0)
	return _encode_mono_wav(buf, n)


func _build_ui_route_lock() -> AudioStreamWAV:
	# 196 + 294 Hz settle chord, ~400 ms decay, plus paper-like noise puff.
	var n: int = int(0.48 * MIX_RATE)
	var buf := PackedFloat32Array()
	buf.resize(n)
	var hp: PackedFloat32Array = _design_biquad_hpf(700.0, BUTTERWORTH_Q)
	var lp: PackedFloat32Array = _design_biquad_lpf(2800.0, BUTTERWORTH_Q)
	var hz1: float = 0.0
	var hz2: float = 0.0
	var lz1: float = 0.0
	var lz2: float = 0.0
	for i: int in n:
		var t: float = float(i) * INV_MIX_RATE
		var chord: float = (
			sin(TAU * 196.0 * t) * 0.55
			+ sin(TAU * 294.0 * t) * 0.45
			+ sin(TAU * 588.0 * t) * 0.10
		) * exp(-t / 0.19)
		var wn: float = _next_ui_rand_signed()
		var h: float = hp[0] * wn + hz1
		hz1 = hp[1] * wn - hp[3] * h + hz2
		hz2 = hp[2] * wn - hp[4] * h
		var b: float = lp[0] * h + lz1
		lz1 = lp[1] * h - lp[3] * b + lz2
		lz2 = lp[2] * h - lp[4] * b
		var puff: float = b * 1.4 * exp(-t / 0.045) * 0.25
		buf[i] = chord * 0.30 + puff
	_apply_raised_cosine_fades(buf, n, 4.0, 5.0)
	return _encode_mono_wav(buf, n)


func _build_ui_arrival() -> AudioStreamWAV:
	# Three-note ascending arpeggio on D-minor pentatonic (D4, F4, A4), 120 ms each, last note longer.
	var n: int = int(0.50 * MIX_RATE)
	var buf := PackedFloat32Array()
	buf.resize(n)
	var freqs: PackedFloat32Array = PackedFloat32Array([293.66, 349.23, 440.00])
	var starts: PackedFloat32Array = PackedFloat32Array([0.0, 0.12, 0.24])
	var decays: PackedFloat32Array = PackedFloat32Array([0.085, 0.095, 0.180])
	for i: int in n:
		var t: float = float(i) * INV_MIX_RATE
		var s: float = 0.0
		for k: int in 3:
			if t >= starts[k]:
				var tk: float = t - starts[k]
				var f: float = freqs[k]
				var tone: float = sin(TAU * f * tk) + 0.22 * sin(TAU * f * 2.0 * tk) + 0.08 * sin(TAU * f * 2.76 * tk)
				s += tone * exp(-tk / decays[k]) * 0.24
		buf[i] = s
	_apply_raised_cosine_fades(buf, n, 4.0, 5.0)
	return _encode_mono_wav(buf, n)


func _build_ui_result() -> AudioStreamWAV:
	# Two-note confirmation, ~250 ms, fuller.
	var n: int = int(0.32 * MIX_RATE)
	var buf := PackedFloat32Array()
	buf.resize(n)
	for i: int in n:
		var t: float = float(i) * INV_MIX_RATE
		var s: float = 0.0
		if t < 0.18:
			s += (sin(TAU * 293.66 * t) * 0.65 + sin(TAU * 440.0 * t) * 0.35) * exp(-t / 0.095)
		if t >= 0.09:
			var t2: float = t - 0.09
			s += (sin(TAU * 440.0 * t2) * 0.6 + sin(TAU * 587.33 * t2) * 0.4 + sin(TAU * 293.66 * t2) * 0.25) * exp(-t2 / 0.125)
		buf[i] = s * 0.28
	_apply_raised_cosine_fades(buf, n, 4.0, 5.0)
	return _encode_mono_wav(buf, n)


func _build_ui_fare() -> AudioStreamWAV:
	# Coin drop: two inharmonic metallic partials ~2100 and 3200 Hz, 30 ms decay, small low thump, slight detune.
	var n: int = int(0.20 * MIX_RATE)
	var buf := PackedFloat32Array()
	buf.resize(n)
	var f1: float = 2100.0 + _next_ui_rand_signed() * 90.0
	var f2: float = 3200.0 + _next_ui_rand_signed() * 140.0
	for i: int in n:
		var t: float = float(i) * INV_MIX_RATE
		var coin: float = (
			sin(TAU * f1 * t) * 0.55
			+ sin(TAU * f2 * t) * 0.45
		) * exp(-t / 0.030)
		var thump: float = sin(TAU * 165.0 * t) * exp(-t / 0.022) * 0.28
		var transient: float = _next_ui_rand_signed() * exp(-t / 0.004) * 0.14
		buf[i] = (coin * 0.34 + thump + transient)
	_apply_raised_cosine_fades(buf, n, 3.0, 4.0)
	return _encode_mono_wav(buf, n)


func _apply_raised_cosine_fades(buf: PackedFloat32Array, length: int, fade_in_ms: float, fade_out_ms: float) -> void:
	if length <= 1:
		return
	var fi: int = mini(int(fade_in_ms * 0.001 * MIX_RATE), length / 2)
	var fo: int = mini(int(fade_out_ms * 0.001 * MIX_RATE), length / 2)
	for i: int in fi:
		var w: float = 0.5 * (1.0 - cos(PI * (float(i) / float(maxi(fi, 1)))))
		buf[i] *= w
	for i: int in fo:
		var w: float = 0.5 * (1.0 - cos(PI * (float(i) / float(maxi(fo, 1)))))
		buf[length - 1 - i] *= w
	buf[0] = 0.0
	buf[length - 1] = 0.0


func _encode_mono_wav(samples: PackedFloat32Array, length: int) -> AudioStreamWAV:
	var bytes := PackedByteArray()
	bytes.resize(length * 2)
	for i: int in length:
		var s: float = samples[i]
		if not is_finite(s):
			s = 0.0
		var v: int = clampi(int(roundf(s * 32767.0)), -32768, 32767)
		bytes.encode_s16(i * 2, v)
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = int(MIX_RATE)
	wav.stereo = false
	wav.loop_mode = AudioStreamWAV.LOOP_DISABLED
	wav.data = bytes
	return wav


func _encode_stereo_wav(left: PackedFloat32Array, right: PackedFloat32Array, length: int) -> AudioStreamWAV:
	var bytes := PackedByteArray()
	bytes.resize(length * 4)
	for i: int in length:
		var sl: float = left[i]
		var sr: float = right[i]
		if not is_finite(sl):
			sl = 0.0
		if not is_finite(sr):
			sr = 0.0
		var vl: int = clampi(int(roundf(sl * 32767.0)), -32768, 32767)
		var vr: int = clampi(int(roundf(sr * 32767.0)), -32768, 32767)
		var offset: int = i * 4
		bytes.encode_s16(offset, vl)
		bytes.encode_s16(offset + 2, vr)
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = int(MIX_RATE)
	wav.stereo = true
	wav.loop_mode = AudioStreamWAV.LOOP_DISABLED
	wav.data = bytes
	return wav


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


func _update_ambient_bandpass_coeffs(hp_hz: float, lp_hz: float) -> void:
	var w_hp: float = TAU * clampf(hp_hz, 20.0, MIX_RATE * 0.45) * INV_MIX_RATE
	var c_hp: float = cos(w_hp)
	var s_hp: float = sin(w_hp)
	var a_hp: float = s_hp / (2.0 * BUTTERWORTH_Q)
	var inv_hp: float = 1.0 / (1.0 + a_hp)
	_amb_hp_b0 = (1.0 + c_hp) * 0.5 * inv_hp
	_amb_hp_b1 = -(1.0 + c_hp) * inv_hp
	_amb_hp_b2 = _amb_hp_b0
	_amb_hp_a1 = -2.0 * c_hp * inv_hp
	_amb_hp_a2 = (1.0 - a_hp) * inv_hp

	var w_lp: float = TAU * clampf(lp_hz, 40.0, MIX_RATE * 0.45) * INV_MIX_RATE
	var c_lp: float = cos(w_lp)
	var s_lp: float = sin(w_lp)
	var a_lp: float = s_lp / (2.0 * BUTTERWORTH_Q)
	var inv_lp: float = 1.0 / (1.0 + a_lp)
	_amb_lp_b0 = (1.0 - c_lp) * 0.5 * inv_lp
	_amb_lp_b1 = (1.0 - c_lp) * inv_lp
	_amb_lp_b2 = _amb_lp_b0
	_amb_lp_a1 = -2.0 * c_lp * inv_lp
	_amb_lp_a2 = (1.0 - a_lp) * inv_lp


func _trigger_ambient_horn() -> void:
	_amb_horn_active = true
	_amb_horn_age = 0.0
	_amb_horn_dur = AMB_HORN_MIN_DUR_SEC + _next_amb_rand_01() * AMB_HORN_SPAN_DUR_SEC
	_amb_horn_phase_a = 0.0
	_amb_horn_phase_b = 0.0
	_amb_horn_lp_z1 = 0.0
	_amb_horn_lp_z2 = 0.0
	var pan: float = (_next_amb_rand_01() * 2.0 - 1.0) * 0.5
	var angle: float = (pan + 1.0) * 0.25 * PI
	_amb_horn_gain_l = cos(angle)
	_amb_horn_gain_r = sin(angle)


func _trigger_ambient_clank() -> void:
	_amb_clank_active = true
	_amb_clank_age = 0.0
	_amb_clank_phase_1 = 0.0
	_amb_clank_phase_2 = 0.0
	_amb_clank_phase_3 = 0.0
	var base: float = 1200.0 + _next_amb_rand_01() * 550.0
	_amb_clank_freq_1 = base
	_amb_clank_freq_2 = clampf(base * (1.29 + _next_amb_rand_01() * 0.12), 1200.0, 2200.0)
	_amb_clank_freq_3 = clampf(base * (1.58 + _next_amb_rand_01() * 0.18), 1200.0, 2200.0)
	var pan: float = (_next_amb_rand_01() * 2.0 - 1.0) * 0.6
	var angle: float = (pan + 1.0) * 0.25 * PI
	_amb_clank_gain_l = cos(angle)
	_amb_clank_gain_r = sin(angle)


func _reset_ambient_events() -> void:
	_amb_horn_active = false
	_amb_horn_age = 0.0
	_amb_horn_timer = AMB_HORN_MIN_INTERVAL_SEC + _next_amb_rand_01() * AMB_HORN_SPAN_INTERVAL_SEC
	_amb_clank_active = false
	_amb_clank_age = 0.0
	_amb_clank_timer = AMB_CLANK_MIN_INTERVAL_SEC + _next_amb_rand_01() * AMB_CLANK_SPAN_INTERVAL_SEC
	_amb_amp_lfo_phase = 0.0
	_amb_filter_lfo_phase = 0.0
	_amb_amp_drift_lin = 1.0
	_amb_filter_countdown = 0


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


# Inline xorshift32 PRNG helpers (zero allocation).

func _advance_local_rng(state: int) -> int:
	var x: int = state & 0xFFFFFFFF
	x ^= (x << 13) & 0xFFFFFFFF
	x ^= (x >> 17) & 0xFFFFFFFF
	x ^= (x << 5) & 0xFFFFFFFF
	return x


func _step_local_rand01(state: int) -> float:
	return float(_advance_local_rng(state)) * INV_UINT32


func _next_rand_01() -> float:
	_rng_state = _advance_local_rng(_rng_state)
	return float(_rng_state) * INV_UINT32


func _next_rand_signed() -> float:
	_rng_state = _advance_local_rng(_rng_state)
	return float(_rng_state) * INV_UINT32_TWO - 1.0


func _next_amb_rand_01() -> float:
	_amb_rng_state = _advance_local_rng(_amb_rng_state)
	return float(_amb_rng_state) * INV_UINT32


func _next_amb_rand_signed() -> float:
	_amb_rng_state = _advance_local_rng(_amb_rng_state)
	return float(_amb_rng_state) * INV_UINT32_TWO - 1.0


func _next_rival_rand_01() -> float:
	_rival_rng_state = _advance_local_rng(_rival_rng_state)
	return float(_rival_rng_state) * INV_UINT32


func _next_rival_rand_signed() -> float:
	_rival_rng_state = _advance_local_rng(_rival_rng_state)
	return float(_rival_rng_state) * INV_UINT32_TWO - 1.0


func _next_ui_rand_signed() -> float:
	_ui_rng_state = _advance_local_rng(_ui_rng_state)
	return float(_ui_rng_state) * INV_UINT32_TWO - 1.0


# --- Internal setup ---

func _startup_deferred_tick() -> void:
	_deferred_frames_remaining -= 1
	if _deferred_frames_remaining > 0:
		call_deferred("_startup_deferred_tick")
		return
	_discover_scene_nodes()


func _allocate_buffers(frames: int) -> void:
	_mix_buffer.resize(frames)
	_mix_l_buffer.resize(frames)
	_mix_r_buffer.resize(frames)
	_engine_buffer.resize(frames)
	_road_buffer.resize(frames)
	_ambient_buffer.resize(frames)
	_ambient_l_buffer.resize(frames)
	_ambient_r_buffer.resize(frames)
	_rival_buffer.resize(frames)
	_rival_l_buffer.resize(frames)
	_rival_r_buffer.resize(frames)
	_sfx_buffer.resize(frames)
	_sfx_l_buffer.resize(frames)
	_sfx_r_buffer.resize(frames)
	_mix_buffer.fill(0.0)
	_mix_l_buffer.fill(0.0)
	_mix_r_buffer.fill(0.0)
	_engine_buffer.fill(0.0)
	_road_buffer.fill(0.0)
	_ambient_buffer.fill(0.0)
	_ambient_l_buffer.fill(0.0)
	_ambient_r_buffer.fill(0.0)
	_rival_buffer.fill(0.0)
	_rival_l_buffer.fill(0.0)
	_rival_r_buffer.fill(0.0)
	_sfx_buffer.fill(0.0)
	_sfx_l_buffer.fill(0.0)
	_sfx_r_buffer.fill(0.0)

	if _engine_push_buf.size() != CHUNK_FRAMES:
		_engine_push_buf.resize(CHUNK_FRAMES)
		_road_push_buf.resize(CHUNK_FRAMES)
		_ambient_push_buf.resize(CHUNK_FRAMES)
		_rival_push_buf.resize(CHUNK_FRAMES)

	if _impact_work_mono.size() != IMPACT_MAX_FRAMES:
		_impact_work_mono.resize(IMPACT_MAX_FRAMES)
		_impact_voice_l.resize(IMPACT_MAX_FRAMES)
		_impact_voice_r.resize(IMPACT_MAX_FRAMES)
		_impact_work_mono.fill(0.0)
		_impact_voice_l.fill(0.0)
		_impact_voice_r.fill(0.0)

	if _one_shot_is_ui.size() != ONE_SHOT_POOL_SIZE:
		_one_shot_is_ui.resize(ONE_SHOT_POOL_SIZE)
		_one_shot_is_ui.fill(0)
		_one_shot_fading.resize(ONE_SHOT_POOL_SIZE)
		_one_shot_fading.fill(0)
		_one_shot_base_db.resize(ONE_SHOT_POOL_SIZE)
		_one_shot_base_db.fill(0.0)
		_one_shot_fade_elapsed.resize(ONE_SHOT_POOL_SIZE)
		_one_shot_fade_elapsed.fill(0.0)


func _init_dsp_state() -> void:
	_alpha_pitch = 1.0 - exp(-1.0 / (MIX_RATE * TAU_PITCH_SEC))
	_alpha_load = 1.0 - exp(-1.0 / (MIX_RATE * TAU_LOAD_SEC))
	_alpha_cutoff = 1.0 - exp(-1.0 / (MIX_RATE * TAU_CUTOFF_SEC))
	_alpha_speed = 1.0 - exp(-1.0 / (MIX_RATE * TAU_SPEED_SEC))
	_amb_brown_alpha = 1.0 - exp(-TAU * AMB_BROWN_LP_HZ * INV_MIX_RATE)
	_rival_fade_step = 1.0 / (MIX_RATE * RIVAL_FADE_SEC)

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

	_voice_detune_ratio[0] = 1.0
	_voice_detune_ratio[1] = pow(2.0, -5.0 / 1200.0)
	_voice_detune_ratio[2] = pow(2.0, 6.0 / 1200.0)
	_voice_detune_hz[0] = 0.0
	_voice_detune_hz[1] = -0.9
	_voice_detune_hz[2] = 1.2

	_init_voice_phases()
	_compute_filter_coeffs()
	_reset_filter_states()
	_reset_ambient_events()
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

	# Ambient pink noise band-pass 120-500 Hz (updated dynamically by LFO).
	_update_ambient_bandpass_coeffs(AMB_PINK_HP_HZ, AMB_PINK_LP_HZ)

	# Ambient distant horn LPF 1.5 kHz.
	var lp_h: PackedFloat32Array = _design_biquad_lpf(AMB_HORN_LP_HZ, BUTTERWORTH_Q)
	_amb_horn_lp_b0 = lp_h[0]
	_amb_horn_lp_b1 = lp_h[1]
	_amb_horn_lp_b2 = lp_h[2]
	_amb_horn_lp_a1 = lp_h[3]
	_amb_horn_lp_a2 = lp_h[4]

	# Rival exhaust burst BP 320-1600 Hz.
	var hp_rv: PackedFloat32Array = _design_biquad_hpf(320.0, BUTTERWORTH_Q)
	_rival_hp_b0 = hp_rv[0]
	_rival_hp_b1 = hp_rv[1]
	_rival_hp_b2 = hp_rv[2]
	_rival_hp_a1 = hp_rv[3]
	_rival_hp_a2 = hp_rv[4]

	var lp_rv: PackedFloat32Array = _design_biquad_lpf(1600.0, BUTTERWORTH_Q)
	_rival_lp_b0 = lp_rv[0]
	_rival_lp_b1 = lp_rv[1]
	_rival_lp_b2 = lp_rv[2]
	_rival_lp_a1 = lp_rv[3]
	_rival_lp_a2 = lp_rv[4]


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
	_amb_pink_l0 = 0.0
	_amb_pink_l1 = 0.0
	_amb_pink_l2 = 0.0
	_amb_pink_l3 = 0.0
	_amb_pink_l4 = 0.0
	_amb_pink_l5 = 0.0
	_amb_pink_l6 = 0.0
	_amb_pink_r0 = 0.0
	_amb_pink_r1 = 0.0
	_amb_pink_r2 = 0.0
	_amb_pink_r3 = 0.0
	_amb_pink_r4 = 0.0
	_amb_pink_r5 = 0.0
	_amb_pink_r6 = 0.0
	_amb_hp_lz1 = 0.0
	_amb_hp_lz2 = 0.0
	_amb_hp_rz1 = 0.0
	_amb_hp_rz2 = 0.0
	_amb_lp_lz1 = 0.0
	_amb_lp_lz2 = 0.0
	_amb_lp_rz1 = 0.0
	_amb_lp_rz2 = 0.0
	_amb_brown_l1 = 0.0
	_amb_brown_l2 = 0.0
	_amb_brown_r1 = 0.0
	_amb_brown_r2 = 0.0
	_amb_horn_lp_z1 = 0.0
	_amb_horn_lp_z2 = 0.0
	_rival_hp_z1 = 0.0
	_rival_hp_z2 = 0.0
	_rival_lp_z1 = 0.0
	_rival_lp_z2 = 0.0
	_rival_whoosh_lp1 = 0.0
	_rival_whoosh_lp2 = 0.0


func _setup_generators() -> void:
	if _engine_player == null:
		_engine_player = _create_generator_player(&"EngineGenerator", BUS_ENGINE, ENGINE_BUFFER_SEC, false)
		_engine_playback = _engine_player.get_stream_playback() as AudioStreamGeneratorPlayback
	if _road_player == null:
		_road_player = _create_generator_player(&"RoadGenerator", BUS_ROAD, ROAD_BUFFER_SEC, false)
		_road_playback = _road_player.get_stream_playback() as AudioStreamGeneratorPlayback
	if _ambient_player == null:
		_ambient_player = _create_generator_player(&"AmbientGenerator", BUS_AMBIENT, AMBIENT_BUFFER_SEC, false)
		_ambient_playback = _ambient_player.get_stream_playback() as AudioStreamGeneratorPlayback
	if _rival_player == null:
		# Created stopped; started only when rival is within 25 m (active generators <= 4).
		_rival_player = _create_generator_player(&"RivalGenerator", BUS_ENGINE, RIVAL_BUFFER_SEC, true)
		_rival_playback = _rival_player.get_stream_playback() as AudioStreamGeneratorPlayback


func _create_generator_player(node_name: StringName, bus_name: StringName, buffer_sec: float, start_stopped: bool) -> AudioStreamPlayer:
	var stream := AudioStreamGenerator.new()
	stream.mix_rate = MIX_RATE
	stream.buffer_length = buffer_sec

	var player := AudioStreamPlayer.new()
	player.name = node_name
	player.bus = bus_name
	player.stream = stream
	player.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(player)
	if not start_stopped:
		player.play()
	return player


func _setup_one_shot_pool() -> void:
	if not _one_shot_pool.is_empty():
		return
	for i: int in ONE_SHOT_POOL_SIZE:
		var player := AudioStreamPlayer.new()
		player.name = StringName("OneShot_%d" % i)
		player.bus = BUS_SFX
		player.process_mode = Node.PROCESS_MODE_ALWAYS
		add_child(player)
		_one_shot_pool.append(player)


func _find_tuktuk_node_recursive(node: Node) -> Node:
	if node == self or not is_instance_valid(node):
		return null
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
	if nname.contains("tuktuk") and not nname.contains("rival"):
		return _detect_speed_read_mode(node) != 0
	return false


func _is_rival_candidate(node: Node) -> bool:
	if node.has_signal(&"impact_occurred"):
		return true
	var script: Script = node.get_script()
	if script != null:
		var gname: StringName = script.get_global_name()
		if gname == &"RivalTuktuk":
			return true
		var spath: String = script.resource_path
		if spath.contains("rival_tuktuk"):
			return true
	var nname: String = str(node.name).to_lower()
	if nname.contains("rival"):
		return true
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


func _read_node_speed(node: Node, mode: int, fallback: float) -> float:
	match mode:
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
			return fallback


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
	_gain_ui = db_to_linear(float(BUS_UI_GAIN_FALLBACK()))


func BUS_UI_GAIN_FALLBACK() -> float:
	return float(BUS_VOLUMES_DB[BUS_UI])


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
