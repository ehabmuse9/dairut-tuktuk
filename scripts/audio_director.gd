extends Node
## AudioDirector autoload (Part 1 skeleton).
## Builds the 6-bus layout and Master AudioEffectHardLimiter in code,
## exposes test_mode, render_block(), silent stubs, and empty fill hooks
## for later T06 parts. Produces no sound yet.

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

# Section 1 was not included in the prompt; default levels are within [-30, 0] dB.
const BUS_VOLUMES_DB: Dictionary = {
	BUS_MASTER: 0.0,
	BUS_ENGINE: -6.0,
	BUS_ROAD: -10.0,
	BUS_AMBIENT: -14.0,
	BUS_SFX: -4.0,
	BUS_UI: -6.0,
}

const MIX_RATE: float = 22050.0
const CHUNK_FRAMES: int = 512
const LIMITER_CEILING_DB: float = -1.0
const RIVAL_ACTIVE_DISTANCE_M: float = 25.0
const RESUME_FADE_IN_SEC: float = 0.15
const POLL_INTERVAL_SEC: float = 0.05
const ONE_SHOT_POOL_SIZE: int = 8

## When true, AudioDirector operates strictly as a silent stub with no audio device access.
@export var test_mode: bool = false

## Set to true after _ready() completes bus creation and buffer pre-allocation.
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

# Pre-allocated scratch buffers for allocation-free block rendering.
var _mix_buffer: PackedFloat32Array = PackedFloat32Array()
var _engine_buffer: PackedFloat32Array = PackedFloat32Array()
var _road_buffer: PackedFloat32Array = PackedFloat32Array()
var _ambient_buffer: PackedFloat32Array = PackedFloat32Array()
var _rival_buffer: PackedFloat32Array = PackedFloat32Array()
var _sfx_buffer: PackedFloat32Array = PackedFloat32Array()

# Player slots reserved for later parts (remain null in Part 1).
var _engine_player: AudioStreamPlayer = null
var _road_player: AudioStreamPlayer = null
var _ambient_player: AudioStreamPlayer = null
var _rival_player: AudioStreamPlayer = null
var _one_shot_pool: Array[AudioStreamPlayer] = []
var _one_shot_index: int = 0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_allocate_buffers(CHUNK_FRAMES)
	_build_bus_layout()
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


## Renders `frames` mono mixed samples through the generator hooks for headless testing.
## Returns a PackedFloat32Array of length `max(frames, 0)` guaranteed free of NaN/Inf.
func render_block(frames: int = CHUNK_FRAMES) -> PackedFloat32Array:
	var count: int = maxi(frames, 0)
	if count == 0:
		return PackedFloat32Array()

	if _mix_buffer.size() != count:
		_allocate_buffers(count)

	_mix_buffer.fill(0.0)
	_engine_buffer.fill(0.0)
	_road_buffer.fill(0.0)
	_ambient_buffer.fill(0.0)
	_rival_buffer.fill(0.0)
	_sfx_buffer.fill(0.0)

	_fill_engine_block(_engine_buffer, count)
	_fill_road_block(_road_buffer, count)
	_fill_ambient_block(_ambient_buffer, count)
	_fill_rival_block(_rival_buffer, count)
	_fill_sfx_block(_sfx_buffer, count)

	for i: int in count:
		var sample: float = (
			_engine_buffer[i] * _gain_engine
			+ _road_buffer[i] * _gain_road
			+ _ambient_buffer[i] * _gain_ambient
			+ _rival_buffer[i] * _gain_rival
			+ _sfx_buffer[i] * _gain_sfx
		) * _gain_master
		if not is_finite(sample):
			sample = 0.0
		_mix_buffer[i] = sample

	return _mix_buffer


# --- Silent stub playback API (no-ops in Part 1 and while test_mode is on) ---

func play_one_shot(_stream: AudioStream = null, _bus: StringName = BUS_SFX, _volume_db: float = 0.0) -> void:
	if _suspended or is_audio_silent():
		return


func play_impact(_stream: AudioStream = null, _volume_db: float = 0.0) -> void:
	if _suspended or is_audio_silent():
		return


func play_ui(_stream: AudioStream = null, _volume_db: float = 0.0) -> void:
	if _suspended or is_audio_silent():
		return


# --- Empty fill hooks for later T06 parts ---

func _fill_engine_block(_out: PackedFloat32Array, _frames: int) -> void:
	pass


func _fill_road_block(_out: PackedFloat32Array, _frames: int) -> void:
	pass


func _fill_ambient_block(_out: PackedFloat32Array, _frames: int) -> void:
	pass


func _fill_rival_block(_out: PackedFloat32Array, _frames: int) -> void:
	pass


func _fill_sfx_block(_out: PackedFloat32Array, _frames: int) -> void:
	pass


func _fill_generators() -> void:
	pass


func _clear_generator_buffers() -> void:
	pass


func _discover_scene_nodes() -> void:
	pass


func _poll_state(_dt: float) -> void:
	pass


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
