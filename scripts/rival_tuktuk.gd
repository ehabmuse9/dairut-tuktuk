class_name RivalTuktuk
extends CharacterBody3D

## Part 3 of T04 (with runtime StaticBody3D collision proxy): primitive-built
## rival tuk-tuk using CharacterBody3D + BoxShape3D matching the player collider.
## Waits at (0, 0, -95) facing -Z until Phase.RIDE_ACTIVE, drives straight
## along the direct lane at 7.0 m/s, slows briefly on collision (with cooldown),
## backs off and sidesteps laterally around sustained blockers without rotating
## into them or sandwiching a wall-pinned player, emits rival_arrived once
## within 5.0 m horizontally of DropoffMarker, disables its proxy before
## parking at (3.0, 0, -224), and stops.
##
## Direct advance(delta) calls always run the deterministic path (even if a test
## awaits physics_frame). Only RivalTuktuk._physics_process(delta) (and
## advance_for_test(delta)) runs the swept physics collision response path.

signal rival_arrived
signal impact_occurred(strength: float, approach_dir: Vector3)

const START_POSITION := Vector3(0.0, 0.0, -95.0)
const FORK_EXIT_POSITION := Vector3(0.0, 0.0, -205.0)
const DEFAULT_DROPOFF_POSITION := Vector3(0.0, 0.0, -220.0)
const PARK_POSITION := Vector3(3.0, 0.0, -224.0)

const SPEED := 7.0
const ARRIVAL_RADIUS := 5.0

const COLLIDER_SIZE := Vector3(1.3, 1.3, 2.6)
const HALF_WIDTH := COLLIDER_SIZE.x * 0.5
const HALF_HEIGHT := COLLIDER_SIZE.y * 0.5
const HALF_LENGTH := COLLIDER_SIZE.z * 0.5
const ROAD_CLEARANCE := 0.03
const CONTACT_TOLERANCE := 0.05
const GATE_CLEARANCE := 0.01
const MAX_SUBSTEP_DIST := 0.25

const LEFT_WALL_X := -4.5
const RIGHT_WALL_X := 4.5
const WALL_MARGIN := 0.05
const PIN_MARGIN := 0.10
const PIN_TOUCH_MARGIN := 0.10
const ENABLE_CLEARANCE_MARGIN := 0.003

const COLLISION_SPEED_FACTOR := 0.45
const SLOWDOWN_DURATION := 0.75
const COLLISION_COOLDOWN := 1.0
const BLOCKED_DODGE_DELAY := 0.25
const DODGE_DURATION := 2.0
const DODGE_CLEARANCE_X := 1.40
const DODGE_LATERAL_OFFSET := 2.0
const DODGE_RETREAT_MARGIN := 0.12
const DODGE_STALL_FLIP_DELAY := 0.25

const IMPACT_MIN_PLAYER_APPROACH := 1.0
const IMPACT_MIN_RELATIVE_CLOSING := 1.0
const IMPACT_FULL_RELATIVE_CLOSING := 5.0
const IMPACT_COOLDOWN := 0.45
const IMPACT_REARM_SEPARATION := 0.12
const IMPACT_REARM_LOW_CLOSING := 0.5
const IMPACT_REARM_LOW_TIME := 0.1
const IMPACT_VISUAL_DURATION := 0.30
const IMPACT_VISUAL_YAW_DEG := 3.5
const IMPACT_VISUAL_ROLL_DEG := 2.0
const IMPACT_VISUAL_PITCH_DEG := 1.2
const IMPACT_VISUAL_SHOVE := 0.06
const IMPACT_VISUAL_DECAY := 10.0

const RIVAL_PHYSICS_PRIORITY := -100
const BLOCKER_COLLISION_PRIORITY := 0.5

@export var ride_manager_path: NodePath = ^"../RideManager"
@export var dropoff_marker_path: NodePath = ^"../DropoffMarker"
@export var player_path: NodePath = ^"../Tuktuk"

var rival_arrived_first: bool = false

var _ride_manager: Node = null
var _dropoff_marker: Node3D = null
var _player: Node3D = null
var _cached_player_node: Node3D = null
var _cached_player_shape_node: CollisionShape3D = null
var _player_shape_checked: bool = false
var _exception_player_node: Node3D = null

var _blocker: StaticBody3D = null
var _blocker_shape: CollisionShape3D = null
var _blocker_enabled: bool = false
var _pending_blocker_enable: bool = false

var _phase_waiting: int = 0
var _phase_offer: int = 1
var _phase_active: int = 3
var _phase_result: int = 4

var _waypoints: Array[Vector3] = []
var _waypoint_index: int = 1
var _active: bool = false
var _arrived: bool = false
var _body_built: bool = false
var _blocker_built: bool = false
var _in_physics_process: bool = false

var _slowdown_timer: float = 0.0
var _cooldown_timer: float = 0.0
var _blocked_timer: float = 0.0
var _dodge_timer: float = 0.0
var _dodge_stall_timer: float = 0.0
var _dodge_side: float = 1.0
var _dodge_origin_x: float = 0.0
var _dodge_blocker_x: float = 0.0
var _dodge_blocker_z: float = 0.0
var _dodge_retreating: bool = false
var _collision_count: int = 0
var _current_speed: float = 0.0

var _impact_armed: bool = true
var _impact_contact_prev: bool = false
var _impact_cooldown_timer: float = 0.0
var _impact_low_closing_timer: float = 0.0
var _impact_count: int = 0
var _visual_root: Node3D = null
var _visual_slew_timer: float = 0.0
var _visual_slew_elapsed: float = 0.0
var _visual_slew_strength: float = 0.0
var _visual_slew_side: float = 1.0

var _has_last_player_pos: bool = false
var _last_player_pos: Vector3 = Vector3.ZERO

func _ready() -> void:
	add_to_group("rival_tuktuk")
	_configure_physics()
	_build_body()
	_build_blocker()
	_resolve_nodes()
	_resolve_phase_constants()
	_connect_signals()
	reset_rival()

func _exit_tree() -> void:
	_blocker_enabled = false
	_pending_blocker_enable = false
	if _blocker != null and is_instance_valid(_blocker):
		remove_collision_exception_with(_blocker)
		_blocker.queue_free()
	_blocker = null
	_blocker_shape = null
	_blocker_built = false

func _physics_process(delta: float) -> void:
	_ensure_blocker_attached()
	if _pending_blocker_enable and not _arrived:
		_try_enable_blocker()
	_update_impact_feedback(delta)
	_in_physics_process = true
	advance(delta)
	_in_physics_process = false
	if _blocker_enabled and not _arrived:
		_sync_blocker()

func advance(delta: float) -> void:
	if not _active or _arrived or delta <= 0.0:
		_current_speed = 0.0
		velocity = Vector3.ZERO
		return

	_slowdown_timer = maxf(0.0, _slowdown_timer - delta)
	_cooldown_timer = maxf(0.0, _cooldown_timer - delta)

	var dropoff: Vector3 = _get_dropoff_position()
	_sync_final_waypoint(dropoff)

	var effective_speed: float = SPEED * (COLLISION_SPEED_FACTOR if _slowdown_timer > 0.0 else 1.0)
	_current_speed = effective_speed

	if _in_physics_process and is_inside_tree():
		_advance_with_physics_response(delta, effective_speed, dropoff)
	else:
		_advance_deterministic(delta, effective_speed, dropoff)

func advance_for_test(delta: float) -> void:
	_ensure_blocker_attached()
	if _pending_blocker_enable and not _arrived:
		_try_enable_blocker()
	_update_impact_feedback(delta)
	_in_physics_process = true
	advance(delta)
	_in_physics_process = false
	if _blocker_enabled and not _arrived:
		_sync_blocker()

func sync_blocker_for_test() -> void:
	_ensure_blocker_attached()
	if _pending_blocker_enable and not _arrived:
		_try_enable_blocker()
	elif _blocker_enabled and not _arrived:
		_sync_blocker()

func start_race() -> void:
	if _arrived:
		return
	var dropoff: Vector3 = _get_dropoff_position()
	_rebuild_waypoints(dropoff)
	_has_last_player_pos = false
	_active = true
	_ensure_blocker_attached()
	if _pending_blocker_enable or not _blocker_enabled:
		_try_enable_blocker()
	if not _blocker_enabled:
		_ensure_clear_start_with_blocker()

func reset_rival() -> void:
	_active = false
	_arrived = false
	rival_arrived_first = false
	_waypoint_index = 1
	_slowdown_timer = 0.0
	_cooldown_timer = 0.0
	_blocked_timer = 0.0
	_dodge_timer = 0.0
	_dodge_stall_timer = 0.0
	_dodge_side = 1.0
	_dodge_origin_x = START_POSITION.x
	_dodge_blocker_x = START_POSITION.x
	_dodge_blocker_z = START_POSITION.z
	_dodge_retreating = false
	_collision_count = 0
	_current_speed = 0.0
	_impact_armed = true
	_impact_contact_prev = false
	_impact_cooldown_timer = 0.0
	_impact_low_closing_timer = 0.0
	_impact_count = 0
	_visual_slew_timer = 0.0
	_visual_slew_elapsed = 0.0
	_visual_slew_strength = 0.0
	_visual_slew_side = 1.0
	if _visual_root != null and is_instance_valid(_visual_root):
		_visual_root.transform = Transform3D.IDENTITY
	_has_last_player_pos = false
	_last_player_pos = Vector3.ZERO
	velocity = Vector3.ZERO
	_rebuild_waypoints(_get_dropoff_position())

	if not _blocker_built:
		_build_blocker()

	# Disable proxy before teleporting rival back to START_POSITION.
	_disable_blocker()
	_set_world_pos(START_POSITION)
	rotation = Vector3.ZERO

	_ensure_blocker_exception()
	_ensure_player_exception()
	_pending_blocker_enable = true
	_try_enable_blocker()

func is_moving() -> bool:
	return _active and not _arrived

func has_arrived() -> bool:
	return _arrived

func is_slowed() -> bool:
	return _slowdown_timer > 0.0

func get_current_speed() -> float:
	return _current_speed

func get_collision_count() -> int:
	return _collision_count

func get_impact_count() -> int:
	return _impact_count

func is_dodging() -> bool:
	return _dodge_timer > 0.0

func _configure_physics() -> void:
	collision_layer = 0
	collision_mask = 1
	process_physics_priority = RIVAL_PHYSICS_PRIORITY
	motion_mode = CharacterBody3D.MOTION_MODE_FLOATING
	up_direction = Vector3.UP
	floor_stop_on_slope = false
	floor_snap_length = 0.0
	max_slides = 6

func _build_blocker() -> void:
	if _blocker_built and _blocker != null and is_instance_valid(_blocker):
		return
	_blocker_built = true

	_blocker = StaticBody3D.new()
	_blocker.name = "BlockerProxy"
	_blocker.top_level = true
	_blocker.collision_layer = 0
	_blocker.collision_mask = 0
	_blocker.collision_priority = BLOCKER_COLLISION_PRIORITY

	_blocker_shape = CollisionShape3D.new()
	_blocker_shape.name = "BlockerShape"
	var box := BoxShape3D.new()
	box.size = COLLIDER_SIZE
	_blocker_shape.shape = box
	_blocker_shape.position = Vector3(0.0, HALF_HEIGHT + ROAD_CLEARANCE, 0.0)
	_blocker_shape.disabled = true
	_blocker.add_child(_blocker_shape)

	_ensure_blocker_exception()
	call_deferred("_attach_blocker_to_parent")

func _attach_blocker_to_parent() -> void:
	if _blocker == null or not is_instance_valid(_blocker):
		return
	var target_parent: Node = get_parent()
	if target_parent == null or not is_instance_valid(target_parent):
		return
	if _blocker.get_parent() != target_parent:
		if _blocker.get_parent() != null:
			_blocker.get_parent().remove_child(_blocker)
		target_parent.add_child(_blocker)
	_ensure_blocker_exception()
	if _pending_blocker_enable and not _arrived:
		_try_enable_blocker()
	elif _blocker_enabled and not _arrived:
		_sync_blocker()

func _ensure_blocker_attached() -> void:
	if not _blocker_built or _blocker == null or not is_instance_valid(_blocker):
		_build_blocker()
	if _blocker != null and is_instance_valid(_blocker) and _blocker.get_parent() == null:
		_attach_blocker_to_parent()

func _ensure_blocker_exception() -> void:
	if _blocker != null and is_instance_valid(_blocker):
		add_collision_exception_with(_blocker)

func _ensure_player_exception() -> void:
	if _player == null or not is_instance_valid(_player):
		return
	if _exception_player_node == _player:
		return
	if _exception_player_node != null and is_instance_valid(_exception_player_node) and _exception_player_node is PhysicsBody3D:
		remove_collision_exception_with(_exception_player_node as PhysicsBody3D)
	if _player is PhysicsBody3D:
		add_collision_exception_with(_player as PhysicsBody3D)
		_exception_player_node = _player

func _disable_blocker() -> void:
	_pending_blocker_enable = false
	_blocker_enabled = false
	if _blocker != null and is_instance_valid(_blocker):
		_blocker.collision_layer = 0
	if _blocker_shape != null and is_instance_valid(_blocker_shape):
		_blocker_shape.disabled = true

func _try_enable_blocker() -> void:
	if _blocker == null or not is_instance_valid(_blocker) or _blocker_shape == null:
		return
	if _arrived:
		_pending_blocker_enable = false
		return
	if not _blocker.is_inside_tree():
		_pending_blocker_enable = true
		_blocker_enabled = false
		call_deferred("_attach_blocker_to_parent")
		return

	if _player == null or not is_instance_valid(_player):
		_player = _resolve_player()
	_ensure_player_exception()

	var p_boxes: Array[Dictionary] = _get_player_boxes()
	if not p_boxes.is_empty():
		var p_shape_box: Dictionary = p_boxes[0]
		var pen: float = _oriented_xz_penetration(_get_world_pos(), rotation.y, p_shape_box)
		if pen > ENABLE_CLEARANCE_MARGIN:
			_pending_blocker_enable = true
			_blocker_enabled = false
			_blocker.collision_layer = 0
			_blocker_shape.disabled = true
			return

	_pending_blocker_enable = false
	_blocker_enabled = true
	_ensure_blocker_exception()
	_sync_blocker()
	_blocker_shape.disabled = false
	_blocker.collision_layer = 1
	_sync_blocker()

func _ensure_clear_start_with_blocker() -> void:
	if _arrived or not is_inside_tree():
		return
	if _blocker == null or not is_instance_valid(_blocker) or not _blocker.is_inside_tree():
		return

	var p_boxes: Array[Dictionary] = _get_player_boxes()
	if p_boxes.is_empty():
		_try_enable_blocker()
		return

	var cur_pos: Vector3 = _get_world_pos()
	var back_z: float = cur_pos.z
	var ahead_z: float = cur_pos.z
	for p_box: Dictionary in p_boxes:
		var p_center: Vector3 = p_box["center"] as Vector3
		var p_he: Vector3 = p_box["he"] as Vector3
		var p_ax: Vector2 = p_box["ax"] as Vector2
		var p_az: Vector2 = p_box["az"] as Vector2
		var p_world_he_z: float = p_he.x * absf(p_ax.y) + p_he.z * absf(p_az.y)
		var margin: float = HALF_LENGTH + p_world_he_z + 0.25
		back_z = maxf(back_z, p_center.z + margin)
		ahead_z = minf(ahead_z, p_center.z - margin)

	var clear_pos := Vector3(cur_pos.x, START_POSITION.y, back_z)
	if _max_player_penetration(clear_pos, 0.0, p_boxes) > -ENABLE_CLEARANCE_MARGIN:
		clear_pos.z = ahead_z

	_set_world_pos(clear_pos)
	rotation = Vector3.ZERO
	_pending_blocker_enable = true
	_try_enable_blocker()

func _sync_blocker() -> void:
	if _blocker == null or not is_instance_valid(_blocker):
		return
	if not is_inside_tree() or not _blocker.is_inside_tree():
		return
	var basis_yaw := Basis(Vector3.UP, rotation.y)
	_blocker.global_transform = Transform3D(basis_yaw, global_position)
	_blocker.force_update_transform()

func _update_impact_feedback(delta: float) -> void:
	if delta <= 0.0:
		return
	if _impact_cooldown_timer > 0.0:
		_impact_cooldown_timer = maxf(0.0, _impact_cooldown_timer - delta)
	if _visual_slew_strength > 0.0:
		_visual_slew_timer = maxf(0.0, _visual_slew_timer - delta)
		_visual_slew_elapsed += delta
		_apply_visual_slew()

func _apply_visual_slew() -> void:
	var decay: float = exp(-IMPACT_VISUAL_DECAY * _visual_slew_elapsed)
	if _visual_slew_strength <= 0.0 or decay < 0.01:
		_reset_visual_slew()
		return
	if _visual_root == null or not is_instance_valid(_visual_root):
		return
	var envelope: float = _visual_slew_strength * decay
	var yaw: float = -deg_to_rad(IMPACT_VISUAL_YAW_DEG) * envelope * _visual_slew_side
	var roll: float = -deg_to_rad(IMPACT_VISUAL_ROLL_DEG) * envelope * _visual_slew_side
	var pitch: float = deg_to_rad(IMPACT_VISUAL_PITCH_DEG) * envelope
	_visual_root.position = Vector3(0.0, 0.0, -IMPACT_VISUAL_SHOVE * envelope)
	_visual_root.rotation = Vector3(pitch, yaw, roll)

func _reset_visual_slew() -> void:
	_visual_slew_timer = 0.0
	_visual_slew_elapsed = 0.0
	_visual_slew_strength = 0.0
	if _visual_root != null and is_instance_valid(_visual_root):
		_visual_root.transform = Transform3D.IDENTITY

func _player_relative_closing_speed(
	player_step: Vector3,
	moved: Vector3,
	p_box: Dictionary,
	delta: float
) -> Dictionary:
	if p_box.is_empty() or delta <= 0.0:
		return {
			"valid": false,
			"to_rival_dir": Vector3.ZERO,
			"player_approach": 0.0,
			"rival_away": 0.0,
			"relative_closing": 0.0,
		}

	var p_center: Vector3 = p_box["center"] as Vector3
	var to_rival := Vector3(global_position.x - p_center.x, 0.0, global_position.z - p_center.z)
	if to_rival.length_squared() <= 0.000001:
		return {
			"valid": false,
			"to_rival_dir": Vector3.ZERO,
			"player_approach": 0.0,
			"rival_away": 0.0,
			"relative_closing": 0.0,
		}

	var to_rival_dir: Vector3 = to_rival.normalized()
	var inv_delta: float = 1.0 / delta
	var player_approach: float = player_step.dot(to_rival_dir) * inv_delta
	var rival_away: float = moved.dot(to_rival_dir) * inv_delta
	var relative_closing: float = (player_step - moved).dot(to_rival_dir) * inv_delta
	return {
		"valid": true,
		"to_rival_dir": to_rival_dir,
		"player_approach": player_approach,
		"rival_away": rival_away,
		"relative_closing": relative_closing,
	}

func _evaluate_player_impact(
	contact_now: bool,
	player_step: Vector3,
	moved: Vector3,
	p_box: Dictionary,
	delta: float
) -> void:
	# Explicit anti-repeat guard: never emit while armed is false or cooldown is active,
	# and require a rising edge of contact with prior separation/re-arm.
	if not contact_now or _impact_contact_prev:
		return
	if not _impact_armed or _impact_cooldown_timer > 0.0:
		return

	var closing_info: Dictionary = _player_relative_closing_speed(player_step, moved, p_box, delta)
	if not bool(closing_info["valid"]):
		return

	var player_approach: float = float(closing_info["player_approach"])
	var relative_closing: float = float(closing_info["relative_closing"])
	if player_approach <= IMPACT_MIN_PLAYER_APPROACH:
		return
	if relative_closing <= IMPACT_MIN_RELATIVE_CLOSING:
		return

	var to_rival_dir: Vector3 = closing_info["to_rival_dir"] as Vector3
	var denom: float = IMPACT_FULL_RELATIVE_CLOSING - IMPACT_MIN_RELATIVE_CLOSING
	var strength: float = clampf((relative_closing - IMPACT_MIN_RELATIVE_CLOSING) / denom, 0.0, 1.0)

	# Disarm immediately before emitting so re-entrant or same-contact frames cannot duplicate.
	_impact_armed = false
	_impact_count += 1
	_impact_cooldown_timer = IMPACT_COOLDOWN
	_impact_low_closing_timer = 0.0

	var local_dir: Vector3 = global_transform.basis.inverse() * to_rival_dir
	_visual_slew_side = 1.0 if local_dir.x >= 0.0 else -1.0
	_visual_slew_strength = strength
	_visual_slew_timer = IMPACT_VISUAL_DURATION
	_visual_slew_elapsed = 0.0
	_apply_visual_slew()

	if _player == null or not is_instance_valid(_player):
		_resolve_player()
	if _player != null and is_instance_valid(_player) and _player.has_method("apply_impact"):
		_player.call("apply_impact", strength, to_rival_dir)

	impact_occurred.emit(strength, to_rival_dir)




func _advance_deterministic(delta: float, effective_speed: float, dropoff: Vector3) -> void:
	var remaining: float = effective_speed * delta
	var pos: Vector3 = _get_world_pos()

	while remaining > 0.0 and _waypoint_index < _waypoints.size():
		var target: Vector3 = _waypoints[_waypoint_index]
		var to_target := Vector3(target.x - pos.x, 0.0, target.z - pos.z)
		var dist: float = to_target.length()
		if dist <= 0.0001:
			_waypoint_index += 1
			continue

		var dir: Vector3 = to_target / dist
		if _dodge_timer > 0.0:
			if pos.z < _dodge_blocker_z - (COLLIDER_SIZE.z + 0.4):
				_dodge_timer = 0.0
				_dodge_stall_timer = 0.0
				_dodge_retreating = false
			elif _dodge_retreating:
				if pos.z >= _dodge_blocker_z + COLLIDER_SIZE.z + DODGE_RETREAT_MARGIN:
					_dodge_retreating = false
					dir = Vector3(_dodge_side, 0.0, 0.0)
				else:
					dir = Vector3(0.0, 0.0, 1.0)
			elif _needs_lateral_clearance(pos):
				dir = Vector3(_dodge_side, 0.0, 0.0)
			else:
				var target_x: float = _get_dodge_lane_x()
				var dx: float = target_x - pos.x
				if absf(dx) > 0.15 and pos.z > _dodge_blocker_z - COLLIDER_SIZE.z:
					dir = Vector3(signf(dx) * 0.4, 0.0, -1.0).normalized()
				else:
					dir = Vector3(0.0, 0.0, -1.0)

		var step: float = minf(minf(remaining, dist), MAX_SUBSTEP_DIST) if _dodge_timer <= 0.0 else minf(remaining, MAX_SUBSTEP_DIST)
		pos.x += dir.x * step
		pos.z += dir.z * step
		pos.y = START_POSITION.y
		remaining -= step
		rotation = Vector3.ZERO if _dodge_timer > 0.0 else Vector3(0.0, atan2(-dir.x, -dir.z), 0.0)

		_set_world_pos(pos)
		if _blocker_enabled:
			_sync_blocker()

		if _dodge_timer > 0.0:
			_dodge_timer = maxf(0.0, _dodge_timer - (step / maxf(effective_speed, 0.001)))
		elif dist - step <= 0.0001:
			_waypoint_index += 1
		elif _waypoint_index < _waypoints.size() - 1 and target.z < START_POSITION.z and pos.z <= target.z:
			_waypoint_index += 1

		if _horizontal_distance(pos, dropoff) <= ARRIVAL_RADIUS:
			_set_world_pos(pos)
			_complete_arrival()
			return

	_set_world_pos(pos)
	if _blocker_enabled:
		_sync_blocker()
	if _horizontal_distance(pos, dropoff) <= ARRIVAL_RADIUS:
		_complete_arrival()

func _is_player_behind_rival(
	rival_pos: Vector3,
	lane_dir: Vector3,
	p_box: Dictionary,
	touching: bool
) -> bool:
	if p_box.is_empty() or not touching:
		return false
	var p_center: Vector3 = p_box["center"] as Vector3
	var to_rival := Vector3(rival_pos.x - p_center.x, 0.0, rival_pos.z - p_center.z)
	if to_rival.length_squared() <= 0.000001:
		return false
	return to_rival.normalized().dot(lane_dir) > 0.5

func _advance_with_physics_response(delta: float, effective_speed: float, dropoff: Vector3) -> void:
	if _player == null or not is_instance_valid(_player):
		_player = _resolve_player()
	_ensure_player_exception()
	_ensure_blocker_exception()

	var player_step := Vector3.ZERO
	if _player != null:
		var cur_p_pos: Vector3 = _player.global_position
		if _has_last_player_pos:
			player_step = Vector3(cur_p_pos.x - _last_player_pos.x, 0.0, cur_p_pos.z - _last_player_pos.z)
		else:
			_last_player_pos = cur_p_pos
			_has_last_player_pos = true

	var pos: Vector3 = global_position
	_advance_waypoint_if_reached(pos)
	if _waypoint_index >= _waypoints.size():
		if _horizontal_distance(pos, dropoff) <= ARRIVAL_RADIUS:
			_complete_arrival()
		return

	var target: Vector3 = _waypoints[_waypoint_index]
	var to_target := Vector3(target.x - pos.x, 0.0, target.z - pos.z)
	var dist: float = to_target.length()
	var lane_dir: Vector3 = to_target / dist if dist > 0.0001 else Vector3(0.0, 0.0, -1.0)

	var p_boxes: Array[Dictionary] = _get_player_boxes()
	var p_box: Dictionary = p_boxes[0] if not p_boxes.is_empty() else {}
	var player_reported_any: bool = _player_reported_collision_with_blocker()
	var player_reported_head_on: bool = _player_reported_head_on_blocker_contact(lane_dir)
	var pre_pen: float = _max_player_penetration(pos, rotation.y, p_boxes)
	var pre_touching: bool = not p_boxes.is_empty() and pre_pen >= -CONTACT_TOLERANCE
	var player_pushing_head_on: bool = _is_player_pushing_head_on(pos, lane_dir, player_step, delta, p_box, pre_touching, player_reported_head_on)
	var player_behind_rival: bool = _is_player_behind_rival(pos, lane_dir, p_box, pre_touching)

	var prev_pos: Vector3 = global_position
	var hit_blocker: bool = pre_touching or player_reported_any
	var has_blocker: bool = hit_blocker and not p_box.is_empty()
	var blocker_pos: Vector3 = (p_box["center"] as Vector3) if has_blocker else Vector3.ZERO

	var move_dir: Vector3 = lane_dir
	var expected_step: float = effective_speed * delta
	var keep_zero_rot: bool = false

	if _dodge_timer > 0.0 and not p_box.is_empty():
		var p_center: Vector3 = p_box["center"] as Vector3
		var x_cleared: bool = absf(pos.x - p_center.x) >= (COLLIDER_SIZE.x + 0.55)
		var z_cleared: bool = pos.z <= p_center.z - COLLIDER_SIZE.z
		if x_cleared or z_cleared:
			_dodge_timer = 0.0
			_dodge_stall_timer = 0.0
			_dodge_retreating = false

	if player_pushing_head_on and _dodge_timer <= 0.0:
		velocity = Vector3.ZERO
		if _is_pose_safe(pos, rotation.y, pos, 0.0, p_boxes):
			rotation = Vector3.ZERO
		if _blocker_enabled:
			_sync_blocker()
	else:
		if _dodge_timer > 0.0:
			_dodge_timer = maxf(0.0, _dodge_timer - delta)
			if pos.z < _dodge_blocker_z - (COLLIDER_SIZE.z + 0.4):
				_dodge_timer = 0.0
				_dodge_stall_timer = 0.0
				_dodge_retreating = false
			elif _dodge_retreating:
				if pos.z >= _dodge_blocker_z + COLLIDER_SIZE.z + DODGE_RETREAT_MARGIN:
					_dodge_retreating = false
					move_dir = Vector3(_dodge_side, 0.0, 0.0)
				else:
					move_dir = Vector3(0.0, 0.0, 1.0)
			elif _needs_lateral_clearance(pos):
				move_dir = Vector3(_dodge_side, 0.0, 0.0)
			else:
				var target_x: float = _get_dodge_lane_x()
				var dx: float = target_x - pos.x
				if absf(dx) > 0.15 and pos.z > _dodge_blocker_z - COLLIDER_SIZE.z:
					move_dir = Vector3(signf(dx) * 0.4, 0.0, -1.0).normalized()
				else:
					move_dir = Vector3(0.0, 0.0, -1.0)

		if _dodge_timer > 0.0 or (not p_box.is_empty() and absf(pos.z - (p_box["center"] as Vector3).z) < COLLIDER_SIZE.z + 1.5):
			keep_zero_rot = true

		var cand_rot: float = 0.0 if keep_zero_rot else atan2(-lane_dir.x, -lane_dir.z)
		var total_dist: float = minf(expected_step, dist) if _dodge_timer <= 0.0 else expected_step
		var steps: int = maxi(1, int(ceil(total_dist / MAX_SUBSTEP_DIST)))
		var sub_dist: float = total_dist / float(steps)
		var sub_vec := Vector3(move_dir.x * sub_dist, 0.0, move_dir.z * sub_dist)

		var rejected: bool = false
		var check_pos: Vector3 = pos
		var check_rot: float = rotation.y
		for _j: int in range(steps):
			var next_pos: Vector3 = check_pos + sub_vec
			if not _is_pose_safe(check_pos, check_rot, next_pos, cand_rot, p_boxes):
				rejected = true
				break
			check_pos = next_pos
			check_rot = cand_rot

		if rejected:
			hit_blocker = true
			if not p_box.is_empty():
				has_blocker = true
				blocker_pos = p_box["center"] as Vector3
			velocity = Vector3.ZERO
			if _blocker_enabled:
				_sync_blocker()
		else:
			velocity = Vector3(move_dir.x * effective_speed, 0.0, move_dir.z * effective_speed)
			for _i: int in range(steps):
				var cur_pos: Vector3 = global_position
				var cur_rot: float = rotation.y
				var step_rot: float = cand_rot
				var next_step_pos: Vector3 = cur_pos + sub_vec

				if not _is_pose_safe(cur_pos, cur_rot, next_step_pos, step_rot, p_boxes):
					hit_blocker = true
					if not p_box.is_empty():
						has_blocker = true
						blocker_pos = p_box["center"] as Vector3
					velocity = Vector3.ZERO
					if _blocker_enabled:
						_sync_blocker()
					break

				rotation = Vector3(0.0, step_rot, 0.0)
				var col: KinematicCollision3D = move_and_collide(sub_vec)
				if col != null:
					if absf(col.get_normal().y) <= 0.7:
						hit_blocker = true
					var rem: Vector3 = col.get_remainder()
					var n: Vector3 = col.get_normal()
					n.y = 0.0
					if n.length_squared() > 0.0001:
						n = n.normalized()
						var slide_rem: Vector3 = rem.slide(n)
						slide_rem.y = 0.0
						if slide_rem.length_squared() > 0.000001:
							var slide_pos: Vector3 = global_position
							if _is_pose_safe(slide_pos, rotation.y, slide_pos + slide_rem, rotation.y, p_boxes):
								move_and_collide(slide_rem)
							else:
								hit_blocker = true
								if not p_box.is_empty():
									has_blocker = true
									blocker_pos = p_box["center"] as Vector3
								velocity = Vector3.ZERO
								break

				var after_pos: Vector3 = global_position
				if absf(after_pos.y - START_POSITION.y) > 0.001:
					after_pos.y = START_POSITION.y
					global_position = after_pos

				if _blocker_enabled:
					_sync_blocker()

				if _horizontal_distance(after_pos, dropoff) <= ARRIVAL_RADIUS:
					_complete_arrival()
					return

	var new_pos: Vector3 = global_position
	if absf(new_pos.y - START_POSITION.y) > 0.001:
		new_pos.y = START_POSITION.y
		global_position = new_pos

	if _blocker_enabled:
		_sync_blocker()

	var post_pen: float = -999.0
	if not p_boxes.is_empty():
		post_pen = _max_player_penetration(new_pos, rotation.y, p_boxes)
		if post_pen >= -CONTACT_TOLERANCE:
			hit_blocker = true
			has_blocker = true
			blocker_pos = p_box["center"] as Vector3

	var moved := Vector3(new_pos.x - prev_pos.x, 0.0, new_pos.z - prev_pos.z)
	var forward_progress: float = moved.dot(lane_dir)

	var contact_now: bool = not p_boxes.is_empty() and (pre_touching or player_reported_any or post_pen >= -CONTACT_TOLERANCE)
	_evaluate_player_impact(contact_now, player_step, moved, p_box, delta)
	_impact_contact_prev = contact_now
	if not contact_now and not _impact_armed:
		var separated: bool = post_pen <= -(CONTACT_TOLERANCE + IMPACT_REARM_SEPARATION)
		if separated:
			_impact_armed = true
			_impact_low_closing_timer = 0.0
		else:
			var closing_info: Dictionary = _player_relative_closing_speed(player_step, moved, p_box, delta)
			var rel_closing: float = float(closing_info["relative_closing"])
			if rel_closing < IMPACT_REARM_LOW_CLOSING:
				_impact_low_closing_timer += delta
				if _impact_low_closing_timer >= IMPACT_REARM_LOW_TIME:
					_impact_armed = true
					_impact_low_closing_timer = 0.0
			else:
				_impact_low_closing_timer = 0.0
	else:
		_impact_low_closing_timer = 0.0

	if hit_blocker:
		_register_collision()
		if player_pushing_head_on:
			_blocked_timer = 0.0
		elif player_behind_rival and _dodge_timer <= 0.0:
			_blocked_timer = 0.0
		elif _dodge_timer > 0.0:
			var stalled_retreat: bool = _dodge_retreating and absf(moved.z) < 0.01
			var stalled_lateral: bool = not _dodge_retreating and _needs_lateral_clearance(new_pos) and absf(moved.x) < 0.01
			if stalled_lateral:
				_dodge_stall_timer += delta
				if _dodge_stall_timer >= DODGE_STALL_FLIP_DELAY:
					var flipped: float = -_dodge_side
					if _dodge_side_has_room(flipped, _dodge_blocker_x, p_boxes, new_pos):
						_dodge_side = flipped
					_dodge_stall_timer = 0.0
			elif stalled_retreat:
				_dodge_stall_timer += delta
				if _dodge_stall_timer >= DODGE_STALL_FLIP_DELAY:
					_dodge_retreating = false
					_dodge_stall_timer = 0.0
			else:
				_dodge_stall_timer = 0.0
		elif forward_progress < expected_step * 0.4:
			_blocked_timer += delta
			if _blocked_timer >= BLOCKED_DODGE_DELAY:
				_start_dodge(new_pos, has_blocker, blocker_pos, p_boxes)
	else:
		_blocked_timer = maxf(0.0, _blocked_timer - delta * 2.0)
		_dodge_stall_timer = 0.0

	if _player != null:
		_last_player_pos = _player.global_position
		_has_last_player_pos = true

	_advance_waypoint_if_reached(new_pos)
	if _horizontal_distance(new_pos, dropoff) <= ARRIVAL_RADIUS:
		_complete_arrival()





func _is_player_pushing_head_on(
	rival_pos: Vector3,
	lane_dir: Vector3,
	player_step: Vector3,
	delta: float,
	p_box: Dictionary,
	touching: bool,
	reported_head_on: bool
) -> bool:
	if p_box.is_empty():
		return false
	if not touching and not reported_head_on:
		return false

	var p_center: Vector3 = p_box["center"] as Vector3
	var to_rival := Vector3(rival_pos.x - p_center.x, 0.0, rival_pos.z - p_center.z)
	to_rival.y = 0.0
	if to_rival.length_squared() <= 0.000001:
		return false
	var to_rival_dir: Vector3 = to_rival.normalized()

	if to_rival_dir.dot(lane_dir) > -0.5:
		return false

	if reported_head_on:
		return true

	var step_speed_into: float = player_step.dot(to_rival_dir) / maxf(delta, 0.0001)
	var vel_speed_into: float = 0.0
	if _player is CharacterBody3D:
		vel_speed_into = (_player as CharacterBody3D).velocity.dot(to_rival_dir)

	return maxf(step_speed_into, vel_speed_into) > 0.05

func _is_pose_safe(
	cur_pos: Vector3,
	cur_rot: float,
	cand_pos: Vector3,
	cand_rot: float,
	p_boxes: Array[Dictionary]
) -> bool:
	if p_boxes.is_empty():
		return true

	for p_box: Dictionary in p_boxes:
		if _check_wall_pin_violation(cur_pos, cand_pos, cand_rot, p_box):
			return false

	var cur_pen: float = _max_player_penetration(cur_pos, cur_rot, p_boxes)
	var cand_pen: float = _max_player_penetration(cand_pos, cand_rot, p_boxes)

	if cand_pen > -GATE_CLEARANCE:
		if cur_pen > -GATE_CLEARANCE and cand_pen < cur_pen - 0.001:
			return true
		return false
	return true

func _check_wall_pin_violation(
	cur_pos: Vector3,
	cand_pos: Vector3,
	cand_rot: float,
	p_box: Dictionary
) -> bool:
	if p_box.is_empty():
		return false

	var p_center: Vector3 = p_box["center"] as Vector3
	var p_he: Vector3 = p_box["he"] as Vector3
	var p_ax: Vector2 = p_box["ax"] as Vector2
	var p_az: Vector2 = p_box["az"] as Vector2

	var p_world_he_x: float = p_he.x * absf(p_ax.x) + p_he.z * absf(p_az.x)
	var p_world_he_z: float = p_he.x * absf(p_ax.y) + p_he.z * absf(p_az.y)

	var r_basis := Basis(Vector3.UP, cand_rot)
	var r_ax := Vector2(r_basis.x.x, r_basis.x.z)
	var r_az := Vector2(r_basis.z.x, r_basis.z.z)
	var r_world_he_x: float = HALF_WIDTH * absf(r_ax.x) + HALF_LENGTH * absf(r_az.x)
	var r_world_he_z: float = HALF_WIDTH * absf(r_ax.y) + HALF_LENGTH * absf(r_az.y)

	if cand_pos.z > cur_pos.z + 0.00001 and absf(cand_pos.x - cur_pos.x) <= 0.00001:
		return false

	var z_overlap_or_touch: bool = absf(cand_pos.z - p_center.z) <= (r_world_he_z + p_world_he_z + PIN_TOUCH_MARGIN)
	var x_blocks_z: bool = absf(cand_pos.x - p_center.x) < (r_world_he_x + p_world_he_x + GATE_CLEARANCE)

	var left_clearance: float = (p_center.x - p_world_he_x) - LEFT_WALL_X
	if left_clearance <= PIN_MARGIN and cur_pos.x >= p_center.x - 0.05:
		if cand_pos.x < p_center.x - 0.00001:
			return true
		if z_overlap_or_touch and cand_pos.x < cur_pos.x - 0.00001:
			return true
		if x_blocks_z and z_overlap_or_touch and cand_pos.z < cur_pos.z - 0.00001:
			return true

	var right_clearance: float = RIGHT_WALL_X - (p_center.x + p_world_he_x)
	if right_clearance <= PIN_MARGIN and cur_pos.x <= p_center.x + 0.05:
		if cand_pos.x > p_center.x + 0.00001:
			return true
		if z_overlap_or_touch and cand_pos.x > cur_pos.x + 0.00001:
			return true
		if x_blocks_z and z_overlap_or_touch and cand_pos.z < cur_pos.z - 0.00001:
			return true

	return false

func _max_player_penetration(rival_pos: Vector3, rival_yaw: float, p_boxes: Array[Dictionary]) -> float:
	if p_boxes.is_empty():
		return -999.0
	var worst: float = -999.0
	for p_box: Dictionary in p_boxes:
		var pen: float = _oriented_xz_penetration(rival_pos, rival_yaw, p_box)
		if pen > worst:
			worst = pen
	return worst

func _oriented_xz_penetration(rival_pos: Vector3, rival_yaw: float, p_box: Dictionary) -> float:
	if p_box.is_empty():
		return -999.0

	var p_center: Vector3 = p_box["center"] as Vector3
	var p_he: Vector3 = p_box["he"] as Vector3
	var r_center_y: float = rival_pos.y + HALF_HEIGHT + ROAD_CLEARANCE
	if absf(r_center_y - p_center.y) >= (HALF_HEIGHT + p_he.y):
		return -999.0

	var r_basis := Basis(Vector3.UP, rival_yaw)
	var a_ax := Vector2(r_basis.x.x, r_basis.x.z)
	var a_az := Vector2(r_basis.z.x, r_basis.z.z)
	var b_ax: Vector2 = p_box["ax"] as Vector2
	var b_az: Vector2 = p_box["az"] as Vector2

	a_ax = a_ax.normalized() if a_ax.length_squared() > 0.000001 else Vector2(1.0, 0.0)
	a_az = a_az.normalized() if a_az.length_squared() > 0.000001 else Vector2(0.0, 1.0)
	b_ax = b_ax.normalized() if b_ax.length_squared() > 0.000001 else Vector2(1.0, 0.0)
	b_az = b_az.normalized() if b_az.length_squared() > 0.000001 else Vector2(0.0, 1.0)

	var d := Vector2(p_center.x - rival_pos.x, p_center.z - rival_pos.z)
	var axes: Array[Vector2] = [a_ax, a_az, b_ax, b_az]
	var min_pen: float = 1e9

	for u: Vector2 in axes:
		var r_a: float = HALF_WIDTH * absf(a_ax.dot(u)) + HALF_LENGTH * absf(a_az.dot(u))
		var r_b: float = p_he.x * absf(b_ax.dot(u)) + p_he.z * absf(b_az.dot(u))
		var pen: float = (r_a + r_b) - absf(d.dot(u))
		if pen < min_pen:
			min_pen = pen

	return min_pen

func _get_player_boxes() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if _player == null or not is_instance_valid(_player) or not _player.is_inside_tree():
		return result

	var shape_offset := Vector3(0.0, HALF_HEIGHT + ROAD_CLEARANCE, 0.0)
	var half_extents := COLLIDER_SIZE * 0.5

	if (not _player_shape_checked or _cached_player_node != _player
		or (_cached_player_shape_node != null and (not is_instance_valid(_cached_player_shape_node) or _cached_player_shape_node.disabled))):
		_cached_player_node = _player
		_player_shape_checked = true
		_cached_player_shape_node = _find_box_shape_node(_player)

	var shape_xform: Transform3D = _player.global_transform
	if _cached_player_shape_node != null and is_instance_valid(_cached_player_shape_node):
		var box: BoxShape3D = _cached_player_shape_node.shape as BoxShape3D
		if box != null:
			shape_xform = _cached_player_shape_node.global_transform
			var sx: float = shape_xform.basis.x.length()
			var sy: float = shape_xform.basis.y.length()
			var sz: float = shape_xform.basis.z.length()
			half_extents = Vector3(box.size.x * 0.5 * sx, box.size.y * 0.5 * sy, box.size.z * 0.5 * sz)
	else:
		shape_xform.origin = _player.global_transform * shape_offset

	var bx := Vector2(shape_xform.basis.x.x, shape_xform.basis.x.z)
	var bz := Vector2(shape_xform.basis.z.x, shape_xform.basis.z.z)
	bx = bx.normalized() if bx.length_squared() > 0.000001 else Vector2(1.0, 0.0)
	bz = bz.normalized() if bz.length_squared() > 0.000001 else Vector2(0.0, 1.0)

	var primary_box: Dictionary = {
		"center": shape_xform.origin,
		"he": half_extents,
		"ax": bx,
		"az": bz,
	}
	result.append(primary_box)

	var p_xform: Transform3D = _player.global_transform
	var origin_center: Vector3 = p_xform * shape_offset
	var origin_he := Vector3(
		maxf(half_extents.x, HALF_WIDTH),
		maxf(half_extents.y, HALF_HEIGHT),
		maxf(half_extents.z, HALF_LENGTH)
	)
	var px := Vector2(p_xform.basis.x.x, p_xform.basis.x.z)
	var pz := Vector2(p_xform.basis.z.x, p_xform.basis.z.z)
	px = px.normalized() if px.length_squared() > 0.000001 else Vector2(1.0, 0.0)
	pz = pz.normalized() if pz.length_squared() > 0.000001 else Vector2(0.0, 1.0)

	var differs: bool = (
		origin_center.distance_to(shape_xform.origin) > 0.005
		or origin_he.x > half_extents.x + 0.005
		or origin_he.z > half_extents.z + 0.005
		or absf(px.dot(bx)) < 0.9999
		or absf(pz.dot(bz)) < 0.9999
	)
	if differs:
		result.append({
			"center": origin_center,
			"he": origin_he,
			"ax": px,
			"az": pz,
		})

	return result

func _find_box_shape_node(root: Node) -> CollisionShape3D:
	var best_enabled: CollisionShape3D = null
	var best_enabled_area: float = -1.0
	var best_disabled: CollisionShape3D = null
	var best_disabled_area: float = -1.0

	for child: Node in root.get_children():
		if child is CollisionShape3D:
			var cs: CollisionShape3D = child as CollisionShape3D
			if cs.shape is BoxShape3D:
				var b: BoxShape3D = cs.shape as BoxShape3D
				var area: float = b.size.x * b.size.z
				if not cs.disabled:
					if area > best_enabled_area:
						best_enabled = cs
						best_enabled_area = area
				elif area > best_disabled_area:
					best_disabled = cs
					best_disabled_area = area

	if best_enabled != null:
		return best_enabled
	if best_disabled != null:
		return best_disabled

	for found: Node in root.find_children("*", "CollisionShape3D", true, false):
		if found.get_parent() is Area3D:
			continue
		var cs: CollisionShape3D = found as CollisionShape3D
		if cs.shape is BoxShape3D:
			var b: BoxShape3D = cs.shape as BoxShape3D
			var area: float = b.size.x * b.size.z
			if not cs.disabled:
				if area > best_enabled_area:
					best_enabled = cs
					best_enabled_area = area
			elif area > best_disabled_area:
				best_disabled = cs
				best_disabled_area = area

	return best_enabled if best_enabled != null else best_disabled

func _player_reported_collision_with_blocker() -> bool:
	if not (_player is CharacterBody3D):
		return false
	var pb: CharacterBody3D = _player as CharacterBody3D
	var count: int = pb.get_slide_collision_count()
	for i: int in range(count):
		var pcol: KinematicCollision3D = pb.get_slide_collision(i)
		if pcol == null:
			continue
		var collider: Object = pcol.get_collider()
		if collider == self or (_blocker != null and collider == _blocker):
			return true
	return false

func _player_reported_head_on_blocker_contact(lane_dir: Vector3) -> bool:
	if not (_player is CharacterBody3D):
		return false
	var pb: CharacterBody3D = _player as CharacterBody3D
	var count: int = pb.get_slide_collision_count()
	for i: int in range(count):
		var pcol: KinematicCollision3D = pb.get_slide_collision(i)
		if pcol == null:
			continue
		var collider: Object = pcol.get_collider()
		if collider == self or (_blocker != null and collider == _blocker):
			var n: Vector3 = pcol.get_normal()
			n.y = 0.0
			if n.length_squared() > 0.0001 and n.normalized().dot(lane_dir) > 0.5:
				return true
	return false

func _advance_waypoint_if_reached(pos: Vector3) -> void:
	while _waypoint_index < _waypoints.size():
		var target: Vector3 = _waypoints[_waypoint_index]
		var dist: float = _horizontal_distance(pos, target)
		if dist <= 1.2:
			_waypoint_index += 1
			continue
		if _waypoint_index < _waypoints.size() - 1 and target.z < START_POSITION.z and pos.z <= target.z:
			_waypoint_index += 1
			continue
		break

func _register_collision() -> void:
	if _cooldown_timer > 0.0:
		return
	_collision_count += 1
	_slowdown_timer = SLOWDOWN_DURATION
	_cooldown_timer = COLLISION_COOLDOWN

func _start_dodge(pos: Vector3, has_blocker: bool, blocker_pos: Vector3, p_boxes: Array[Dictionary]) -> void:
	var bx: float = blocker_pos.x if has_blocker else pos.x
	var bz: float = blocker_pos.z if has_blocker else pos.z - COLLIDER_SIZE.z

	var preferred: float = -1.0 if (has_blocker and bx > pos.x + 0.05) else 1.0
	var chosen: float = 0.0
	if _dodge_side_has_room(preferred, bx, p_boxes, pos):
		chosen = preferred
	elif _dodge_side_has_room(-preferred, bx, p_boxes, pos):
		chosen = -preferred
	else:
		_blocked_timer = 0.0
		return

	_dodge_origin_x = pos.x
	_dodge_blocker_x = bx
	_dodge_blocker_z = bz
	_dodge_side = chosen
	_dodge_retreating = has_blocker and absf(pos.z - bz) < (COLLIDER_SIZE.z + DODGE_RETREAT_MARGIN) and pos.z >= bz
	_dodge_timer = DODGE_DURATION
	_dodge_stall_timer = 0.0
	_blocked_timer = 0.0

func _dodge_side_has_room(side: float, blocker_x: float, p_boxes: Array[Dictionary], rival_pos: Vector3) -> bool:
	var min_center_x: float = LEFT_WALL_X + HALF_WIDTH + WALL_MARGIN
	var max_center_x: float = RIGHT_WALL_X - HALF_WIDTH - WALL_MARGIN

	for p_box: Dictionary in p_boxes:
		var p_center: Vector3 = p_box["center"] as Vector3
		var p_he: Vector3 = p_box["he"] as Vector3
		var p_ax: Vector2 = p_box["ax"] as Vector2
		var p_az: Vector2 = p_box["az"] as Vector2
		var p_world_he_x: float = p_he.x * absf(p_ax.x) + p_he.z * absf(p_az.x)
		var left_clearance: float = (p_center.x - p_world_he_x) - LEFT_WALL_X
		var right_clearance: float = RIGHT_WALL_X - (p_center.x + p_world_he_x)
		if left_clearance <= PIN_MARGIN and rival_pos.x >= p_center.x - 0.05 and side < 0.0:
			return false
		if right_clearance <= PIN_MARGIN and rival_pos.x <= p_center.x + 0.05 and side > 0.0:
			return false

	var target_clear_x: float = blocker_x + side * (COLLIDER_SIZE.x + 0.10)
	if side < 0.0:
		return target_clear_x >= min_center_x
	return target_clear_x <= max_center_x

func _needs_lateral_clearance(pos: Vector3) -> bool:
	var min_center_x: float = LEFT_WALL_X + HALF_WIDTH + WALL_MARGIN
	var max_center_x: float = RIGHT_WALL_X - HALF_WIDTH - WALL_MARGIN
	var target_x: float = clampf(
		maxf(_dodge_origin_x + DODGE_CLEARANCE_X, _dodge_blocker_x + COLLIDER_SIZE.x + 0.10) if _dodge_side > 0.0 else minf(_dodge_origin_x - DODGE_CLEARANCE_X, _dodge_blocker_x - COLLIDER_SIZE.x - 0.10),
		min_center_x,
		max_center_x
	)
	if _dodge_side > 0.0:
		return pos.x < target_x - 0.02
	return pos.x > target_x + 0.02

func _get_dodge_lane_x() -> float:
	var min_center_x: float = LEFT_WALL_X + HALF_WIDTH + WALL_MARGIN
	var max_center_x: float = RIGHT_WALL_X - HALF_WIDTH - WALL_MARGIN
	var desired: float = _dodge_origin_x + _dodge_side * DODGE_LATERAL_OFFSET
	var min_clear: float = _dodge_blocker_x + _dodge_side * (COLLIDER_SIZE.x + 0.10)
	if _dodge_side > 0.0:
		return clampf(maxf(desired, min_clear), min_center_x, max_center_x)
	return clampf(minf(desired, min_clear), min_center_x, max_center_x)

func _complete_arrival() -> void:
	if _arrived:
		return
	_arrived = true
	_active = false
	rival_arrived_first = true
	_current_speed = 0.0
	velocity = Vector3.ZERO
	_reset_visual_slew()
	_disable_blocker()
	_set_world_pos(PARK_POSITION)
	rotation = Vector3.ZERO
	rival_arrived.emit()

func _build_body() -> void:
	if _body_built:
		return
	_body_built = true

	var col_shape := CollisionShape3D.new()
	col_shape.name = "CollisionShape3D"
	var box := BoxShape3D.new()
	box.size = COLLIDER_SIZE
	col_shape.shape = box
	col_shape.position = Vector3(0.0, HALF_HEIGHT + ROAD_CLEARANCE, 0.0)
	add_child(col_shape)

	_visual_root = Node3D.new()
	_visual_root.name = "VisualBody"
	add_child(_visual_root)

	var body_mat := StandardMaterial3D.new()
	body_mat.albedo_color = Color(0.82, 0.12, 0.12)
	body_mat.roughness = 0.55

	var roof_mat := StandardMaterial3D.new()
	roof_mat.albedo_color = Color(0.7, 0.08, 0.08)
	roof_mat.roughness = 0.6

	var glass_mat := StandardMaterial3D.new()
	glass_mat.albedo_color = Color(0.14, 0.18, 0.24)
	glass_mat.roughness = 0.25

	var wheel_mat := StandardMaterial3D.new()
	wheel_mat.albedo_color = Color(0.1, 0.1, 0.1)
	wheel_mat.roughness = 0.9

	var beacon_mat := StandardMaterial3D.new()
	beacon_mat.albedo_color = Color(1.0, 0.1, 0.1)
	beacon_mat.emission_enabled = true
	beacon_mat.emission = Color(1.0, 0.12, 0.12)
	beacon_mat.emission_energy_multiplier = 1.6
	beacon_mat.roughness = 0.3

	var chassis_mesh := BoxMesh.new()
	chassis_mesh.size = Vector3(1.4, 0.7, 2.5)
	chassis_mesh.material = body_mat
	_add_mesh("Chassis", chassis_mesh, Vector3(0.0, 0.55, 0.0), Vector3.ZERO)

	var cabin_mesh := BoxMesh.new()
	cabin_mesh.size = Vector3(1.36, 0.9, 1.8)
	cabin_mesh.material = roof_mat
	_add_mesh("Cabin", cabin_mesh, Vector3(0.0, 1.35, 0.25), Vector3.ZERO)

	var windshield_mesh := BoxMesh.new()
	windshield_mesh.size = Vector3(1.24, 0.45, 0.08)
	windshield_mesh.material = glass_mat
	_add_mesh("Windshield", windshield_mesh, Vector3(0.0, 1.35, -0.66), Vector3.ZERO)

	var wheel_mesh := CylinderMesh.new()
	wheel_mesh.top_radius = 0.26
	wheel_mesh.bottom_radius = 0.26
	wheel_mesh.height = 0.18
	wheel_mesh.radial_segments = 16
	wheel_mesh.material = wheel_mat
	var wheel_rot := Vector3(0.0, 0.0, PI * 0.5)
	_add_mesh("WheelFront", wheel_mesh, Vector3(0.0, 0.26, -1.0), wheel_rot)
	_add_mesh("WheelRearLeft", wheel_mesh, Vector3(-0.68, 0.26, 0.85), wheel_rot)
	_add_mesh("WheelRearRight", wheel_mesh, Vector3(0.68, 0.26, 0.85), wheel_rot)

	var beacon_mesh := BoxMesh.new()
	beacon_mesh.size = Vector3(0.34, 0.22, 0.34)
	beacon_mesh.material = beacon_mat
	_add_mesh("RoofBeacon", beacon_mesh, Vector3(0.0, 1.91, 0.15), Vector3.ZERO)

func _add_mesh(node_name: String, mesh: Mesh, pos: Vector3, rot: Vector3) -> void:
	var inst := MeshInstance3D.new()
	inst.name = node_name
	inst.mesh = mesh
	inst.position = pos
	inst.rotation = rot
	if _visual_root != null and is_instance_valid(_visual_root):
		_visual_root.add_child(inst)
	else:
		add_child(inst)

func _resolve_nodes() -> void:
	_ride_manager = get_node_or_null(ride_manager_path)
	if _ride_manager == null and get_parent() != null:
		_ride_manager = get_parent().find_child("RideManager", true, false)
	if _ride_manager == null:
		push_error("RivalTuktuk: RideManager not found at %s" % ride_manager_path)

	if not dropoff_marker_path.is_empty():
		_dropoff_marker = get_node_or_null(dropoff_marker_path) as Node3D
	if _dropoff_marker == null and get_parent() != null:
		_dropoff_marker = get_parent().find_child("DropoffMarker", true, false) as Node3D

	_player = _resolve_player()
	_ensure_player_exception()

func _resolve_player() -> Node3D:
	if not player_path.is_empty():
		var node: Node3D = get_node_or_null(player_path) as Node3D
		if node != null:
			return node
	if _ride_manager != null:
		var tuktuk_path_val: Variant = _ride_manager.get("tuktuk_path")
		if tuktuk_path_val is NodePath:
			var tp: NodePath = tuktuk_path_val as NodePath
			if not tp.is_empty():
				var from_rm: Node3D = _ride_manager.get_node_or_null(tp) as Node3D
				if from_rm != null:
					return from_rm
	var parent: Node = get_parent()
	if parent == null:
		return null
	for candidate_name: String in ["Tuktuk", "Player", "TuktukBody"]:
		var found: Node3D = parent.find_child(candidate_name, true, false) as Node3D
		if found != null:
			return found
	return null

func _resolve_phase_constants() -> void:
	if _ride_manager == null:
		return
	var script: Script = _ride_manager.get_script() as Script
	if script == null:
		return
	var constants: Dictionary = script.get_script_constant_map()
	if constants.has("Phase") and constants["Phase"] is Dictionary:
		var phase_enum: Dictionary = constants["Phase"] as Dictionary
		if phase_enum.has("WAITING_FOR_PICKUP"):
			_phase_waiting = int(phase_enum["WAITING_FOR_PICKUP"])
		if phase_enum.has("OFFER_OPEN"):
			_phase_offer = int(phase_enum["OFFER_OPEN"])
		if phase_enum.has("RIDE_ACTIVE"):
			_phase_active = int(phase_enum["RIDE_ACTIVE"])
		if phase_enum.has("RIDE_RESULT"):
			_phase_result = int(phase_enum["RIDE_RESULT"])

func _connect_signals() -> void:
	if _ride_manager == null:
		return
	if _ride_manager.has_signal("phase_changed") and not _ride_manager.is_connected("phase_changed", _on_phase_changed):
		_ride_manager.connect("phase_changed", _on_phase_changed)

func _on_phase_changed(new_phase: int) -> void:
	if new_phase == _phase_waiting or new_phase == _phase_offer:
		reset_rival()
	elif new_phase == _phase_active:
		start_race()
	elif new_phase == _phase_result:
		_active = false
		_current_speed = 0.0
		velocity = Vector3.ZERO

func _rebuild_waypoints(dropoff: Vector3) -> void:
	_waypoints = [
		START_POSITION,
		FORK_EXIT_POSITION,
		Vector3(dropoff.x, 0.0, dropoff.z),
	]

func _sync_final_waypoint(dropoff: Vector3) -> void:
	if _waypoints.size() < 3:
		_rebuild_waypoints(dropoff)
		return
	_waypoints[2] = Vector3(dropoff.x, 0.0, dropoff.z)

func _get_dropoff_position() -> Vector3:
	if _dropoff_marker != null:
		var p: Vector3 = _dropoff_marker.global_position if _dropoff_marker.is_inside_tree() else _dropoff_marker.position
		return Vector3(p.x, 0.0, p.z)
	return DEFAULT_DROPOFF_POSITION

func _get_world_pos() -> Vector3:
	return global_position if is_inside_tree() else position

func _set_world_pos(pos: Vector3) -> void:
	if is_inside_tree():
		global_position = pos
	else:
		position = pos

func _horizontal_distance(a: Vector3, b: Vector3) -> float:
	var dx: float = a.x - b.x
	var dz: float = a.z - b.z
	return sqrt(dx * dx + dz * dz)
