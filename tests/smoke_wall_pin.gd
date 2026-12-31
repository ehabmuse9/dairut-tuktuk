extends Node3D

## Headless smoke test verifying that colliding with RivalTuktuk while pinned
## against the left road wall (inner face at x = -4.5) never pushes the player
## outside road bounds (x >= -4.5 + 0.65 = -3.85) and never overlaps the rival.

const TUKTUK_SCENE_PATH := "res://scenes/tuktuk.tscn"

const WALL_FACE_X := -4.5
const PLAYER_HALF_X := 0.65
const PLAYER_HALF_Z := 1.3
const MIN_LEGAL_PLAYER_X := WALL_FACE_X + PLAYER_HALF_X - 0.02 # -3.87 m (2 cm margin tolerance)
const OVERLAP_X_LIMIT := PLAYER_HALF_X * 2.0 - 0.08 # 1.22 m
const OVERLAP_Z_LIMIT := PLAYER_HALF_Z * 2.0 - 0.08 # 2.52 m

class StubRideManager extends Node:
	signal phase_changed(new_phase: int)
	enum Phase {
		WAITING_FOR_PICKUP,
		OFFER_OPEN,
		OFFER_DECLINED,
		RIDE_ACTIVE,
		RIDE_RESULT,
	}
	var trip_phase: int = Phase.WAITING_FOR_PICKUP
	var tuktuk_path: NodePath = ^"../Tuktuk"

var _failures: int = 0
var _checks: int = 0

var _ride_manager: StubRideManager = null
var _dropoff: Node3D = null
var _rival: RivalTuktuk = null
var _player: CharacterBody3D = null

var _drive_player: bool = false
var _player_target_velocity: Vector3 = Vector3.ZERO

func _ready() -> void:
	_build_world()
	_run_tests()

func _physics_process(_delta: float) -> void:
	if _drive_player and _player != null:
		_player.velocity = _player_target_velocity
		_player.move_and_slide()

func _build_world() -> void:
	# Flat road at y = 0.0.
	var road := StaticBody3D.new()
	road.name = "Road"
	road.collision_layer = 1
	road.collision_mask = 1
	var road_col := CollisionShape3D.new()
	var road_box := BoxShape3D.new()
	road_box.size = Vector3(20.0, 1.0, 300.0)
	road_col.shape = road_box
	road_col.position = Vector3(0.0, -0.5, -140.0)
	road.add_child(road_col)
	add_child(road)

	# Left road wall whose inner (+X) face sits exactly at x = -4.5.
	var left_wall := StaticBody3D.new()
	left_wall.name = "LeftWall"
	left_wall.collision_layer = 1
	left_wall.collision_mask = 1
	var wall_col := CollisionShape3D.new()
	var wall_box := BoxShape3D.new()
	wall_box.size = Vector3(1.0, 4.0, 300.0)
	wall_col.shape = wall_box
	wall_col.position = Vector3(WALL_FACE_X - 0.5, 2.0, -140.0)
	left_wall.add_child(wall_col)
	add_child(left_wall)

	_ride_manager = StubRideManager.new()
	_ride_manager.name = "RideManager"
	add_child(_ride_manager)

	_dropoff = Node3D.new()
	_dropoff.name = "DropoffMarker"
	_dropoff.position = RivalTuktuk.DEFAULT_DROPOFF_POSITION
	add_child(_dropoff)

	var tuktuk_scene: PackedScene = load(TUKTUK_SCENE_PATH) as PackedScene
	_assert(tuktuk_scene != null, "loaded scenes/tuktuk.tscn")
	if tuktuk_scene == null:
		_finish()
		return

	_player = tuktuk_scene.instantiate() as CharacterBody3D
	_assert(_player != null, "player root is CharacterBody3D")
	if _player == null:
		_finish()
		return
	_player.name = "Tuktuk"
	_player.set_physics_process(false)
	_player.set_process(false)
	add_child(_player)

	_rival = RivalTuktuk.new()
	_rival.name = "RivalTuktuk"
	add_child(_rival)

func _run_tests() -> void:
	await _test_head_on_pin_at_left_wall()
	await _test_side_push_at_left_wall()
	await _test_rival_clears_wall_pinned_player()
	_finish()

func _test_head_on_pin_at_left_wall() -> void:
	print("--- Test A: Player pushes head-on into rival while pinned to left wall ---")
	_reset_pair(
		Vector3(WALL_FACE_X + PLAYER_HALF_X, 0.0, -104.0),
		Vector3(-3.0, 0.0, 6.0),
		Vector3(WALL_FACE_X + PLAYER_HALF_X, 0.0, -95.0)
	)

	var min_player_x: float = 999.0
	var overlapped: bool = false
	var hit_rival: bool = false

	for _i: int in range(120):
		await get_tree().physics_frame
		min_player_x = minf(min_player_x, _player.global_position.x)
		if _rival.get_collision_count() > 0:
			hit_rival = true
		if _is_overlapping():
			overlapped = true

	_assert(hit_rival, "head-on wall-pin registered collision")
	_assert(
		min_player_x >= MIN_LEGAL_PLAYER_X,
		"player stayed inside left wall on head-on pin (min x=%.3f >= %.3f)" % [min_player_x, MIN_LEGAL_PLAYER_X]
	)
	_assert(not overlapped, "player never overlapped rival on head-on pin")

func _test_side_push_at_left_wall() -> void:
	print("--- Test B: Player presses into rival's side and back into left wall ---")
	_reset_pair(
		Vector3(WALL_FACE_X + PLAYER_HALF_X, 0.0, -100.0),
		Vector3(6.0, 0.0, 0.0),
		Vector3(WALL_FACE_X + PLAYER_HALF_X + 1.35, 0.0, -97.5)
	)

	var min_player_x: float = 999.0
	var overlapped: bool = false
	var hit_rival: bool = false

	for _i: int in range(30):
		await get_tree().physics_frame
		min_player_x = minf(min_player_x, _player.global_position.x)
		if _rival.get_collision_count() > 0:
			hit_rival = true
		if _is_overlapping():
			overlapped = true

	# Now push straight back into the left wall while rival passes alongside.
	_player_target_velocity = Vector3(-6.0, 0.0, 0.0)
	for _i: int in range(45):
		await get_tree().physics_frame
		min_player_x = minf(min_player_x, _player.global_position.x)
		if _rival.get_collision_count() > 0:
			hit_rival = true
		if _is_overlapping():
			overlapped = true

	_assert(hit_rival, "side wall-pin registered collision")
	_assert(
		min_player_x >= MIN_LEGAL_PLAYER_X,
		"player stayed inside left wall on side pin (min x=%.3f >= %.3f)" % [min_player_x, MIN_LEGAL_PLAYER_X]
	)
	_assert(not overlapped, "player never overlapped rival on side pin")

func _test_rival_clears_wall_pinned_player() -> void:
	print("--- Test C: Rival dodges clear of player pinned to left wall ---")
	_reset_pair(
		Vector3(WALL_FACE_X + PLAYER_HALF_X, 0.0, -105.0),
		Vector3(-4.0, 0.0, 0.0),
		Vector3(WALL_FACE_X + PLAYER_HALF_X, 0.0, -98.0)
	)

	var min_player_x: float = 999.0
	var overlapped: bool = false
	var hit_rival: bool = false
	var cleared: bool = false

	for _i: int in range(240):
		await get_tree().physics_frame
		min_player_x = minf(min_player_x, _player.global_position.x)
		if _rival.get_collision_count() > 0:
			hit_rival = true
		if _is_overlapping():
			overlapped = true
		if _rival.global_position.z < _player.global_position.z - 3.5:
			cleared = true
			break

	_assert(hit_rival, "rival collided with wall-pinned player")
	_assert(
		min_player_x >= MIN_LEGAL_PLAYER_X,
		"wall-pinned player stayed inside left wall during rival dodge (min x=%.3f >= %.3f)" % [min_player_x, MIN_LEGAL_PLAYER_X]
	)
	_assert(not overlapped, "rival never overlapped wall-pinned player during dodge")
	_assert(cleared, "rival dodged clear toward road center (rival z=%.2f)" % _rival.global_position.z)

func _is_overlapping() -> bool:
	var cs: CollisionShape3D = _player.get_node_or_null("CollisionShape3D") as CollisionShape3D
	if cs == null or not (cs.shape is BoxShape3D):
		return false
	var box: BoxShape3D = cs.shape as BoxShape3D
	var p_center: Vector3 = cs.global_transform.origin
	var p_yaw: float = _player.global_rotation.y
	var r_yaw: float = _rival.global_rotation.y
	var p_ax := Vector2(cos(p_yaw), -sin(p_yaw))
	var p_az := Vector2(sin(p_yaw), cos(p_yaw))
	var r_ax := Vector2(cos(r_yaw), -sin(r_yaw))
	var r_az := Vector2(sin(r_yaw), cos(r_yaw))
	var p_he: Vector3 = box.size * 0.5
	var d := Vector2(_rival.global_position.x - p_center.x, _rival.global_position.z - p_center.z)
	var axes: Array[Vector2] = [p_ax, p_az, r_ax, r_az]
	for u: Vector2 in axes:
		var ra: float = p_he.x * absf(p_ax.dot(u)) + p_he.z * absf(p_az.dot(u))
		var rb: float = PLAYER_HALF_X * absf(r_ax.dot(u)) + PLAYER_HALF_Z * absf(r_az.dot(u))
		if absf(d.dot(u)) >= ra + rb - 0.02:
			return false
	return true

func _reset_pair(player_pos: Vector3, player_vel: Vector3, rival_pos: Vector3) -> void:
	_drive_player = false
	_rival.reset_rival()
	_rival.global_position = rival_pos
	_rival.rotation = Vector3.ZERO
	_rival.start_race()
	_player.velocity = Vector3.ZERO
	_player.global_position = player_pos
	_player.rotation = Vector3.ZERO
	_player_target_velocity = player_vel
	_drive_player = true

func _assert(condition: bool, label: String) -> void:
	_checks += 1
	if condition:
		print("PASS: %s" % label)
	else:
		_failures += 1
		printerr("FAIL: %s" % label)

func _finish() -> void:
	_drive_player = false
	if _failures == 0:
		print("PASS: smoke_wall_pin (%d checks, 0 failures)" % _checks)
		get_tree().quit(0)
	else:
		printerr("FAIL: smoke_wall_pin (%d/%d failed)" % [_failures, _checks])
		get_tree().quit(1)
