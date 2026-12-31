extends Camera3D

## Third-person chase camera for the T02 prototype.
##
## Deliberately not a child of the tuktuk: parenting would inherit the yaw
## instantly and kill the lag that makes the body lean readable. It sits at a
## fixed local offset behind the vehicle and eases both its position and its
## look target, the look target faster than the position.

const JOLT_POSITION := 0.20
const JOLT_SHAKE := 0.07
const JOLT_PITCH_DEG := 1.8
const JOLT_ROLL_DEG := 1.2
const JOLT_YAW_DEG := 1.2
const JOLT_FOV_DIP_DEG := 1.8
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
var _rival_connected := false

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
	_try_connect_rival()

func _physics_process(delta: float) -> void:
	if not _rival_connected:
		_try_connect_rival()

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

	if _jolt_strength > 0.0:
		if _jolt_time >= JOLT_DURATION:
			_jolt_strength = 0.0
			_jolt_time = 0.0
		else:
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

			_jolt_time += delta
			if _jolt_time >= JOLT_DURATION:
				_jolt_strength = 0.0
				_jolt_time = 0.0

func _try_connect_rival() -> void:
	var tree: SceneTree = get_tree()
	if tree == null:
		return
	var rival: Node = tree.get_first_node_in_group("rival_tuktuk")
	if rival == null:
		return
	if rival.has_signal("impact_occurred"):
		if not rival.is_connected("impact_occurred", _on_rival_impact):
			rival.connect("impact_occurred", _on_rival_impact)
		_rival_connected = true

func _on_rival_impact(strength: float, approach_dir: Vector3) -> void:
	_jolt_strength = clampf(strength, 0.0, 1.0)
	_jolt_time = 0.0
	_jolt_phase_offset = randf() * TAU
	var horiz := Vector3(approach_dir.x, 0.0, approach_dir.z)
	if horiz.length_squared() > 0.000001:
		_jolt_direction = horiz.normalized()
	elif is_instance_valid(_target):
		var fwd := Vector3(-_target.global_transform.basis.z.x, 0.0, -_target.global_transform.basis.z.z)
		_jolt_direction = fwd.normalized() if fwd.length_squared() > 0.000001 else Vector3.FORWARD
	else:
		_jolt_direction = Vector3.FORWARD
