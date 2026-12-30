class_name RivalTuktuk
extends CharacterBody3D

## Part 3 of T04 (with solid player collision): primitive-built rival tuk-tuk
## using CharacterBody3D + BoxShape3D matching the player collider.
## Waits at (0, 0, -95) facing -Z until Phase.RIDE_ACTIVE, drives straight
## along the direct lane at 7.0 m/s, slows briefly on collision (with cooldown),
## sidesteps laterally around sustained blockers without rotating into them,
## emits rival_arrived once within 5.0 m horizontally of DropoffMarker, then
## parks at (3.0, 0, -224) and stops.
##
## Direct advance(delta) calls always run the deterministic path (even if a test
## awaits physics_frame). Only RivalTuktuk._physics_process(delta) runs the
## swept physics collision response path.

signal rival_arrived

const START_POSITION := Vector3(0.0, 0.0, -95.0)
const FORK_EXIT_POSITION := Vector3(0.0, 0.0, -205.0)
const DEFAULT_DROPOFF_POSITION := Vector3(0.0, 0.0, -220.0)
const PARK_POSITION := Vector3(3.0, 0.0, -224.0)

const SPEED := 7.0
const ARRIVAL_RADIUS := 5.0

const COLLIDER_SIZE := Vector3(1.3, 1.3, 2.6)
const ROAD_CLEARANCE := 0.03
const CONTACT_TOLERANCE := 0.05
const COLLISION_SPEED_FACTOR := 0.45
const SLOWDOWN_DURATION := 0.75
const COLLISION_COOLDOWN := 1.0
const BLOCKED_DODGE_DELAY := 0.25
const DODGE_DURATION := 2.0
const DODGE_CLEARANCE_X := 1.40
const DODGE_LATERAL_OFFSET := 2.0
const DODGE_STALL_FLIP_DELAY := 0.25

@export var ride_manager_path: NodePath = ^"../RideManager"
@export var dropoff_marker_path: NodePath = ^"../DropoffMarker"
@export var player_path: NodePath = ^"../Tuktuk"

var rival_arrived_first: bool = false

var _ride_manager: Node = null
var _dropoff_marker: Node3D = null
var _player: Node3D = null

var _phase_waiting: int = 0
var _phase_offer: int = 1
var _phase_active: int = 3
var _phase_result: int = 4

var _waypoints: Array[Vector3] = []
var _waypoint_index: int = 1
var _active: bool = false
var _arrived: bool = false
var _body_built: bool = false
var _in_physics_process: bool = false

var _slowdown_timer: float = 0.0
var _cooldown_timer: float = 0.0
var _blocked_timer: float = 0.0
var _dodge_timer: float = 0.0
var _dodge_stall_timer: float = 0.0
var _dodge_side: float = 1.0
var _dodge_origin_x: float = 0.0
var _dodge_blocker_z: float = 0.0
var _collision_count: int = 0
var _current_speed: float = 0.0

var _has_last_player_pos: bool = false
var _last_player_pos: Vector3 = Vector3.ZERO

func _ready() -> void:
	_configure_physics()
	_build_body()
	_resolve_nodes()
	_resolve_phase_constants()
	_connect_signals()
	reset_rival()

func _physics_process(delta: float) -> void:
	_in_physics_process = true
	advance(delta)
	_in_physics_process = false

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

func start_race() -> void:
	if _arrived:
		return
	var dropoff: Vector3 = _get_dropoff_position()
	_rebuild_waypoints(dropoff)
	_has_last_player_pos = false
	_active = true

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
	_dodge_blocker_z = START_POSITION.z
	_collision_count = 0
	_current_speed = 0.0
	_has_last_player_pos = false
	_last_player_pos = Vector3.ZERO
	velocity = Vector3.ZERO
	_rebuild_waypoints(_get_dropoff_position())
	_set_world_pos(START_POSITION)
	rotation = Vector3.ZERO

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

func is_dodging() -> bool:
	return _dodge_timer > 0.0

func _configure_physics() -> void:
	collision_layer = 1
	collision_mask = 1
	motion_mode = CharacterBody3D.MOTION_MODE_FLOATING
	up_direction = Vector3.UP
	floor_stop_on_slope = false
	floor_snap_length = 0.0
	max_slides = 6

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
			if pos.z < _dodge_blocker_z - 3.0:
				_dodge_timer = 0.0
				_dodge_stall_timer = 0.0
			elif absf(pos.x - _dodge_origin_x) < DODGE_CLEARANCE_X:
				dir = Vector3(_dodge_side, 0.0, 0.0)
			else:
				var target_x: float = _dodge_origin_x + _dodge_side * DODGE_LATERAL_OFFSET
				var dx: float = target_x - pos.x
				if absf(dx) > 0.15 and pos.z > _dodge_blocker_z - 2.6:
					dir = Vector3(signf(dx) * 0.4, 0.0, -1.0).normalized()
				else:
					dir = Vector3(0.0, 0.0, -1.0)

		var step: float = minf(remaining, dist) if _dodge_timer <= 0.0 else remaining
		pos.x += dir.x * step
		pos.z += dir.z * step
		pos.y = START_POSITION.y
		remaining -= step
		rotation = Vector3.ZERO if _dodge_timer > 0.0 else Vector3(0.0, atan2(-dir.x, -dir.z), 0.0)

		if _dodge_timer > 0.0:
			_dodge_timer = maxf(0.0, _dodge_timer - (step / maxf(effective_speed, 0.001)))
		elif dist - step <= 0.0001:
			_waypoint_index += 1
		elif _waypoint_index < _waypoints.size() - 1 and target.z < START_POSITION.z and pos.z <= target.z:
			_waypoint_index += 1

		if _horizontal_distance(pos, dropoff) <= ARRIVAL_RADIUS:
			_complete_arrival()
			return

	_set_world_pos(pos)
	if _horizontal_distance(pos, dropoff) <= ARRIVAL_RADIUS:
		_complete_arrival()

func _advance_with_physics_response(delta: float, effective_speed: float, dropoff: Vector3) -> void:
	if _player == null:
		_player = _resolve_player()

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

	# Resolve any overlap before moving. If the player pushed into us (measured
	# from actual frame displacement OR velocity), hold our ground and resolve
	# the player flush outside instead of letting it bulldoze us away.
	var pre_contact: Dictionary = _compute_player_contact()
	var player_pushing: bool = _apply_overlap_resolution(pre_contact, player_step, delta)
	var pre_mtv_dir: Vector3 = (pre_contact["mtv"] as Vector3).normalized() if bool(pre_contact["overlapping"]) and (pre_contact["mtv"] as Vector3).length_squared() > 0.000001 else Vector3.ZERO
	var player_pushing_head_on: bool = player_pushing and pre_mtv_dir.dot(lane_dir) < -0.5

	var prev_pos: Vector3 = global_position
	var hit_blocker: bool = bool(pre_contact["touching"])
	var has_blocker: bool = bool(pre_contact["touching"])
	var blocker_pos: Vector3 = _player.global_position if has_blocker and _player != null else Vector3.ZERO

	var move_dir: Vector3 = lane_dir
	var expected_step: float = effective_speed * delta

	if player_pushing_head_on:
		# Player is actively driving head-on into us: hold position and do not dodge yet.
		velocity = Vector3.ZERO
		rotation = Vector3.ZERO
	else:
		if _dodge_timer > 0.0:
			_dodge_timer = maxf(0.0, _dodge_timer - delta)
			if pos.z < _dodge_blocker_z - 3.0:
				_dodge_timer = 0.0
				_dodge_stall_timer = 0.0
			elif absf(pos.x - _dodge_origin_x) < DODGE_CLEARANCE_X:
				# Phase 1: pure lateral sidestep along blocker's bumper so we never push in.
				move_dir = Vector3(_dodge_side, 0.0, 0.0)
			else:
				# Phase 2: cleared blocker's side; drive past along -Z.
				var target_x: float = _dodge_origin_x + _dodge_side * DODGE_LATERAL_OFFSET
				var dx: float = target_x - pos.x
				if absf(dx) > 0.15 and pos.z > _dodge_blocker_z - 2.6:
					move_dir = Vector3(signf(dx) * 0.4, 0.0, -1.0).normalized()
				else:
					move_dir = Vector3(0.0, 0.0, -1.0)

		# Keep facing straight -Z while dodging so rotating corners never sweep into the player.
		rotation = Vector3.ZERO if _dodge_timer > 0.0 else Vector3(0.0, atan2(-lane_dir.x, -lane_dir.z), 0.0)

		var step_dist: float = minf(expected_step, dist) if _dodge_timer <= 0.0 else expected_step
		var step_vec := Vector3(move_dir.x * step_dist, 0.0, move_dir.z * step_dist)
		velocity = Vector3(move_dir.x * effective_speed, 0.0, move_dir.z * effective_speed)

		# Swept collision move: exact distance when clear, flush stop + horizontal slide on contact.
		var col: KinematicCollision3D = move_and_collide(step_vec)
		if col != null:
			var col_obj: Object = col.get_collider()
			var is_player_col: bool = _player != null and col_obj == _player
			if is_player_col or absf(col.get_normal().y) <= 0.7:
				hit_blocker = true
				if is_player_col:
					has_blocker = true
					blocker_pos = _player.global_position
				elif not has_blocker and col_obj is Node3D:
					has_blocker = true
					blocker_pos = (col_obj as Node3D).global_position

			var rem: Vector3 = col.get_remainder()
			var n: Vector3 = col.get_normal()
			n.y = 0.0
			if n.length_squared() > 0.0001:
				n = n.normalized()
				var slide_rem: Vector3 = rem.slide(n)
				slide_rem.y = 0.0
				if slide_rem.length_squared() > 0.000001:
					var col2: KinematicCollision3D = move_and_collide(slide_rem)
					if col2 != null:
						var col2_obj: Object = col2.get_collider()
						var is_p2: bool = _player != null and col2_obj == _player
						if is_p2 or absf(col2.get_normal().y) <= 0.7:
							hit_blocker = true
							if is_p2:
								has_blocker = true
								blocker_pos = _player.global_position
							elif not has_blocker and col2_obj is Node3D:
								has_blocker = true
								blocker_pos = (col2_obj as Node3D).global_position

	# Final pass: guarantee zero horizontal overlap with player regardless of tick order.
	var post_contact: Dictionary = _compute_player_contact()
	if bool(post_contact["touching"]):
		hit_blocker = true
		has_blocker = true
		if _player != null:
			blocker_pos = _player.global_position
		if _apply_overlap_resolution(post_contact, player_step, delta):
			player_pushing = true
			var post_mtv_dir: Vector3 = (post_contact["mtv"] as Vector3).normalized() if (post_contact["mtv"] as Vector3).length_squared() > 0.000001 else Vector3.ZERO
			if post_mtv_dir.dot(lane_dir) < -0.5:
				player_pushing_head_on = true

	# Also catch side contacts reported by the player's own move_and_slide().
	if not hit_blocker and _player_reported_collision_with_self():
		hit_blocker = true
		has_blocker = true
		blocker_pos = _player.global_position

	var new_pos: Vector3 = global_position
	if absf(new_pos.y - START_POSITION.y) > 0.001:
		new_pos.y = START_POSITION.y
		global_position = new_pos

	var moved := Vector3(new_pos.x - prev_pos.x, 0.0, new_pos.z - prev_pos.z)
	var forward_progress: float = moved.dot(lane_dir)

	if hit_blocker:
		_register_collision()
		if player_pushing_head_on:
			# Wait until the player stops pushing before dodging or resuming.
			_blocked_timer = 0.0
		elif _dodge_timer > 0.0:
			if absf(new_pos.x - _dodge_origin_x) < DODGE_CLEARANCE_X and absf(moved.x) < 0.01:
				_dodge_stall_timer += delta
				if _dodge_stall_timer >= DODGE_STALL_FLIP_DELAY:
					_dodge_side = -_dodge_side
					_dodge_stall_timer = 0.0
			else:
				_dodge_stall_timer = 0.0
		elif forward_progress < expected_step * 0.4:
			_blocked_timer += delta
			if _blocked_timer >= BLOCKED_DODGE_DELAY:
				_start_dodge(new_pos, has_blocker, blocker_pos)
	else:
		_blocked_timer = maxf(0.0, _blocked_timer - delta * 2.0)
		_dodge_stall_timer = 0.0

	# Record player's resolved position so next tick's player_step reflects only
	# the player's own movement, not our pushback.
	if _player != null:
		_last_player_pos = _player.global_position
		_has_last_player_pos = true

	_advance_waypoint_if_reached(new_pos)
	if _horizontal_distance(new_pos, dropoff) <= ARRIVAL_RADIUS:
		_complete_arrival()

func _apply_overlap_resolution(contact: Dictionary, player_step: Vector3, delta: float) -> bool:
	if not bool(contact["overlapping"]):
		return false
	var mtv: Vector3 = contact["mtv"] as Vector3
	if mtv.length_squared() <= 0.000001:
		return false

	# mtv points from player -> rival (pushing rival away from player).
	# Check both actual frame displacement (player_step) and velocity so this
	# works even if move_and_slide() already cleared/modified pb.velocity.
	var mtv_dir: Vector3 = mtv.normalized()
	var step_speed_into: float = player_step.dot(mtv_dir) / maxf(delta, 0.0001)
	var vel_speed_into: float = 0.0
	if _player is CharacterBody3D:
		var pb: CharacterBody3D = _player as CharacterBody3D
		vel_speed_into = pb.velocity.dot(mtv_dir)

	var player_into: bool = maxf(step_speed_into, vel_speed_into) > 0.05
	if player_into and _player != null:
		var p_pos: Vector3 = _player.global_position
		_player.global_position = Vector3(p_pos.x - mtv.x, p_pos.y, p_pos.z - mtv.z)
		if _player is CharacterBody3D:
			var pb2: CharacterBody3D = _player as CharacterBody3D
			var v_into: float = pb2.velocity.dot(mtv_dir)
			if v_into > 0.0:
				pb2.velocity -= mtv_dir * v_into
		return true

	# Player is parked or moving away: keep player untouched and resolve on us.
	global_position = Vector3(global_position.x + mtv.x, START_POSITION.y, global_position.z + mtv.z)
	return false

func _compute_player_contact() -> Dictionary:
	var result := {
		"touching": false,
		"overlapping": false,
		"mtv": Vector3.ZERO,
	}
	if _player == null or not is_inside_tree():
		return result

	var my_pos: Vector3 = global_position
	var p_pos: Vector3 = _player.global_position
	if absf(my_pos.y - p_pos.y) >= COLLIDER_SIZE.y:
		return result

	var my_he_x: float = COLLIDER_SIZE.x * 0.5
	var my_he_y: float = COLLIDER_SIZE.y * 0.5
	var my_he_z: float = COLLIDER_SIZE.z * 0.5

	var my_basis_inv: Basis = global_transform.basis.inverse()
	var rel: Basis = my_basis_inv * _player.global_transform.basis

	var p_he_x: float = absf(rel.x.x) * my_he_x + absf(rel.y.x) * my_he_y + absf(rel.z.x) * my_he_z
	var p_he_z: float = absf(rel.x.z) * my_he_x + absf(rel.y.z) * my_he_y + absf(rel.z.z) * my_he_z

	var local_delta: Vector3 = my_basis_inv * (my_pos - p_pos)
	var overlap_x: float = (my_he_x + p_he_x) - absf(local_delta.x)
	var overlap_z: float = (my_he_z + p_he_z) - absf(local_delta.z)

	if overlap_x >= -CONTACT_TOLERANCE and overlap_z >= -CONTACT_TOLERANCE:
		result["touching"] = true
		if overlap_x > 0.001 and overlap_z > 0.001:
			result["overlapping"] = true
			var push_local := Vector3.ZERO
			if overlap_x < overlap_z:
				var sx: float = 1.0 if local_delta.x >= 0.0 else -1.0
				push_local = Vector3(sx * overlap_x, 0.0, 0.0)
			else:
				var sz: float = 1.0 if local_delta.z >= 0.0 else -1.0
				push_local = Vector3(0.0, 0.0, sz * overlap_z)
			var push_world: Vector3 = global_transform.basis * push_local
			push_world.y = 0.0
			result["mtv"] = push_world

	return result

func _player_reported_collision_with_self() -> bool:
	if not (_player is CharacterBody3D):
		return false
	var pb: CharacterBody3D = _player as CharacterBody3D
	var count: int = pb.get_slide_collision_count()
	for i: int in range(count):
		var pcol: KinematicCollision3D = pb.get_slide_collision(i)
		if pcol != null and pcol.get_collider() == self:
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

func _start_dodge(pos: Vector3, has_blocker: bool, blocker_pos: Vector3) -> void:
	_dodge_origin_x = pos.x
	_dodge_blocker_z = blocker_pos.z if has_blocker else pos.z - COLLIDER_SIZE.z
	if has_blocker and blocker_pos.x > pos.x + 0.05:
		_dodge_side = -1.0
	else:
		_dodge_side = 1.0
	_dodge_timer = DODGE_DURATION
	_dodge_stall_timer = 0.0
	_blocked_timer = 0.0

func _complete_arrival() -> void:
	if _arrived:
		return
	_arrived = true
	_active = false
	rival_arrived_first = true
	_current_speed = 0.0
	velocity = Vector3.ZERO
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
	col_shape.position = Vector3(0.0, COLLIDER_SIZE.y * 0.5 + ROAD_CLEARANCE, 0.0)
	add_child(col_shape)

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
