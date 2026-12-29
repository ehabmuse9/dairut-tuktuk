extends Camera3D

## Third-person chase camera for the T02 prototype.
##
## Deliberately not a child of the tuktuk: parenting would inherit the yaw
## instantly and kill the lag that makes the body lean readable. It sits at a
## fixed local offset behind the vehicle and eases both its position and its
## look target, the look target faster than the position.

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

func _ready() -> void:
	_target = get_node_or_null(target_path) as Node3D
	if _target:
		global_position = _target.global_transform * offset
		_look_at_point = _target.global_position + Vector3.UP * look_height
		look_at(_look_at_point, Vector3.UP)
	fov = base_fov

func _physics_process(delta: float) -> void:
	if not is_instance_valid(_target):
		return

	var desired_position: Vector3 = _target.global_transform * offset
	var desired_look: Vector3 = _target.global_position + Vector3.UP * look_height

	global_position = global_position.lerp(desired_position, 1.0 - exp(-position_response * delta))
	_look_at_point = _look_at_point.lerp(desired_look, 1.0 - exp(-look_response * delta))

	if global_position.distance_to(_look_at_point) > 0.05:
		look_at(_look_at_point, Vector3.UP)

	var target_speed: Variant = _target.get("speed")
	if target_speed != null:
		var ratio := clampf(absf(float(target_speed)) / fov_reference_speed, 0.0, 1.0)
		fov = lerpf(fov, base_fov + fov_at_top_speed * ratio, 1.0 - exp(-4.0 * delta))
