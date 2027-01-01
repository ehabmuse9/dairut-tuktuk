extends Camera3D

## Third-person chase camera for the T02 prototype.
##
## Deliberately not a child of the tuktuk: parenting would inherit the yaw
## instantly and kill the lag that makes the body lean readable. It sits at a
## fixed local offset behind the vehicle and eases both its position and its
## look target, the look target faster than the position.

const JOLT_POSITION := 0.08
const JOLT_SHAKE := 0.07
const JOLT_PITCH_DEG := 0.9
const JOLT_ROLL_DEG := 0.6
const JOLT_YAW_DEG := 1.2
const JOLT_FOV_DIP_DEG := 0.9
const JOLT_DURATION := 0.30
const JOLT_POSITION_DECAY := 16.0
const JOLT_ROTATION_DECAY := 12.0
const JOLT_FOV_DECAY := 10.0
const JOLT_SHAKE_HZ := 18.0

@export var target_path: NodePath
@export var offset := Vector3(0.0, 2.2, 5.2)
@export var look_height := 1.0
@export var position_response := 7.0
@export var look_response := 10.0
@export var base_fov := 62.0
@export var fov_at_top_speed := 6.0
@export var fov_reference_speed := 14.0

var _target: Node3D
var _look_at_point := Vector3.ZERO
var _base_position := Vector3.ZERO
var _base_basis := Basis.IDENTITY
var _base_fov := 0.0

var _jolt_strength := 0.0
var _jolt_time := 0.0
var _jolt_direction := Vector3.ZERO
var _jolt_phase_offset := 0.0

func _ready() -> void:
	_target = get_node_or_null(target_path) as Node3D
	if _target:
		global_position = _target.global_transform * offset
		_look_at_point = _target.global_position + Vector3.UP * look_height
		look_at(_look_at_point, Vector3.UP)
	fov = base_fov
	_base_position = global_position
	_base_basis = global_transform.basis
	_base_fov = fov


func _physics_process(delta: float) -> void:
	if not is_instance_valid(_target):
		return

	var desired_position: Vector3 = _target.global_transform * offset
	var desired_look: Vector3 = _target.global_position + Vector3.UP * look_height

	_base_position = _base_position.lerp(desired_position, 1.0 - exp(-position_response * delta))
	_look_at_point = _look_at_point.lerp(desired_look, 1.0 - exp(-look_response * delta))

	global_position = _base_position
	if global_position.distance_to(_look_at_point) > 0.05:
		look_at(_look_at_point, Vector3.UP)
		_base_basis = global_transform.basis
	else:
		global_transform.basis = _base_basis

	var target_speed: Variant = _target.get("speed")
	if target_speed != null:
		var ratio := clampf(absf(float(target_speed)) / fov_reference_speed, 0.0, 1.0)
		_base_fov = lerpf(_base_fov, base_fov + fov_at_top_speed * ratio, 1.0 - exp(-4.0 * delta))
	fov = _base_fov

	# The kick reads the body's own reaction, not the rival's signal, so the
	# camera and the vehicle move as one event. The clock is the driver's, not
	# an accumulator, so every accepted hit starts its own kick.
	var reaction_strength: float = 0.0
	var reaction_remaining: float = 0.0
	var reaction_elapsed: float = 0.0
	var reaction_push_dir := Vector3.ZERO
	if _target.has_method("impact_reaction"):
		var reaction_val: Variant = _target.call("impact_reaction")
		if reaction_val is Dictionary:
			var reaction: Dictionary = reaction_val
			reaction_strength = clampf(float(reaction.get("strength", 0.0)), 0.0, 1.0)
			reaction_remaining = maxf(float(reaction.get("remaining", 0.0)), 0.0)
			reaction_elapsed = clampf(float(reaction.get("elapsed", 0.0)), 0.0, JOLT_DURATION)
			var push_val: Variant = reaction.get("push_dir", Vector3.ZERO)
			if push_val is Vector3:
				reaction_push_dir = push_val

	if reaction_strength > 0.0 and reaction_remaining > 0.0:
		var is_new_hit: bool = _jolt_strength <= 0.0 or reaction_elapsed < _jolt_time or reaction_strength > _jolt_strength
		if is_new_hit:
			_jolt_phase_offset = randf() * TAU
		_jolt_strength = reaction_strength
		_jolt_time = reaction_elapsed
		var horiz_push := Vector3(reaction_push_dir.x, 0.0, reaction_push_dir.z)
		if horiz_push.length_squared() > 0.000001:
			_jolt_direction = -horiz_push.normalized()
		else:
			var fwd := Vector3(-_target.global_transform.basis.z.x, 0.0, -_target.global_transform.basis.z.z)
			_jolt_direction = fwd.normalized() if fwd.length_squared() > 0.000001 else Vector3.FORWARD

		var pos_env: float = _jolt_strength * exp(-JOLT_POSITION_DECAY * _jolt_time)
		var rot_env: float = _jolt_strength * exp(-JOLT_ROTATION_DECAY * _jolt_time)
		var fov_env: float = _jolt_strength * exp(-JOLT_FOV_DECAY * _jolt_time)
		var phase: float = _jolt_phase_offset + TAU * JOLT_SHAKE_HZ * _jolt_time

		var shake_x: float = sin(phase) * JOLT_SHAKE * pos_env
		var shake_y: float = cos(phase) * JOLT_SHAKE * pos_env
		var right: Vector3 = _base_basis.x
		var up: Vector3 = _base_basis.y
		global_position += _jolt_direction * (JOLT_POSITION * pos_env) + right * shake_x + up * shake_y

		var pitch: float = -deg_to_rad(JOLT_PITCH_DEG) * rot_env
		var roll: float = deg_to_rad(JOLT_ROLL_DEG) * rot_env * sin(phase)
		var yaw: float = deg_to_rad(JOLT_YAW_DEG) * rot_env * cos(phase)
		global_transform.basis = _base_basis * Basis.from_euler(Vector3(pitch, yaw, roll))

		fov = _base_fov - JOLT_FOV_DIP_DEG * fov_env
	else:
		_jolt_time = 0.0
		_jolt_strength = 0.0
