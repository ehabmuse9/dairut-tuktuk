extends Node3D

## Headless smoke test for Fix 1 (RivalTuktuk <-> Player collision).
## Uses the real scenes/tuktuk.tscn collider (physics script disabled so it
## moves deterministically) against RivalTuktuk over a flat y=0 road plane.
## Runs at Engine.time_scale = 1.0 so every physics tick uses exact 1/60s delta.

const TUKTUK_SCENE_PATH := "res://scenes/tuktuk.tscn"

const BOX_HALF_X := 0.65
const BOX_HALF_Z := 1.3
const MIN_SEPARATION_X := BOX_HALF_X * 2.0 - 0.12 # 1.18 m
const MIN_SEPARATION_Z := BOX_HALF_Z * 2.0 - 0.12 # 2.48 m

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
var _rival_arrived_count: int = 0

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
	# Flat road at y = 0.0 to ensure road contacts do not cause false slowdowns.
	var road := StaticBody3D.new()
	road.name = "Road"
	road.collision_layer = 1
	road.collision_mask = 1
	var road_col := CollisionShape3D.new()
	var road_box := BoxShape3D.new()
	road_box.size = Vector3(40.0, 1.0, 300.0)
	road_col.shape = road_box
	road_col.position = Vector3(0.0, -0.5, -140.0)
	road.add_child(road_col)
	add_child(road)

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
	_rival.rival_arrived.connect(_on_rival_arrived)

func _on_rival_arrived() -> void:
	_rival_arrived_count += 1

func _run_tests() -> void:
	var dt: float = 1.0 / float(Engine.physics_ticks_per_second)

	await _test_road_baseline(dt)
	await _test_front_collision_and_separation(dt)
	await _test_side_collision_and_separation(dt)
	await _test_dropoff_resolution_after_blocker(dt)

	_finish()

func _test_road_baseline(dt: float) -> void:
	print("--- Test 0: Unobstructed road baseline ---")
	_reset_pair(Vector3(10.0, 0.0, -50.0), Vector3.ZERO)
	_rival.start_race()

	for _i: int in range(30):
		await get_tree().physics_frame

	_assert(_rival.get_collision_count() == 0, "no false collision from road (got %d)" % _rival.get_collision_count())
	_assert(not _rival.is_slowed(), "rival not slowed when unobstructed")
	_assert(is_equal_approx(_rival.get_current_speed(), RivalTuktuk.SPEED), "rival speed stays 7.0 m/s (got %.2f)" % _rival.get_current_speed())
	var expected_z: float = RivalTuktuk.START_POSITION.z - RivalTuktuk.SPEED * (30.0 * dt)
	_assert(absf(_rival.global_position.z - expected_z) < 0.35, "rival progressed smoothly along -Z (z=%.2f, expected=%.2f)" % [_rival.global_position.z, expected_z])

func _test_front_collision_and_separation(dt: float) -> void:
	print("--- Test 1: Front (head-on) collision & separation ---")
	_reset_pair(Vector3(0.0, 0.0, -104.0), Vector3(0.0, 0.0, 8.0))
	_rival.start_race()

	var hit_detected: bool = false
	var min_z_sep: float = 999.0
	var impacted_speed_samples: Array[float] = []
	var impact_start_z: float = 0.0
	var post_contact_ticks: int = 0
	var overlapped: bool = false
	var impact_started: bool = false

	for _i: int in range(90):
		var prev_pz: float = _player.global_position.z
		await get_tree().physics_frame
		var cur_pz: float = _player.global_position.z
		var dx: float = absf(_rival.global_position.x - _player.global_position.x)
		var dz: float = absf(_rival.global_position.z - _player.global_position.z)

		if dx < BOX_HALF_X * 2.0 - 0.05:
			min_z_sep = minf(min_z_sep, dz)

		if _player_overlaps_rival(0.02):
			overlapped = true

		if _rival.get_collision_count() > 0:
			hit_detected = true

		if not impact_started and absf((cur_pz - prev_pz) / dt) < 6.0:
			impact_started = true
			impact_start_z = prev_pz

		if impact_started:
			impacted_speed_samples.append((cur_pz - prev_pz) / dt)
			post_contact_ticks += 1
			if post_contact_ticks >= 10:
				break

	_assert(hit_detected, "front collision registered by rival")
	_assert(_rival.is_slowed(), "rival slowed after front collision")
	_assert(not overlapped, "player's collider never entered the rival's box head-on (min origin dz=%.3f)" % min_z_sep)

	var avg_player_speed: float = _average(impacted_speed_samples)
	var free_dist: float = 8.0 * (float(post_contact_ticks) * dt)
	var actual_dist: float = _player.global_position.z - impact_start_z
	var dist_lost: float = free_dist - actual_dist
	_assert(
		not impacted_speed_samples.is_empty() and avg_player_speed < 4.5 and dist_lost > 0.5,
		"player slowed on front impact (avg=%.2f m/s vs 8.0 m/s command, lost=%.2f m of %.2f m)" % [avg_player_speed, dist_lost, free_dist]
	)

	# Separate laterally for 65 ticks (~1.08s, covering the 0.75s slowdown + clearance)
	# and verify neither body is trapped.
	var sep_start_x: float = _player.global_position.x
	var rival_start_z: float = _rival.global_position.z
	_player_target_velocity = Vector3(6.0, 0.0, 0.0)
	for _i: int in range(65):
		await get_tree().physics_frame

	var player_lat_move: float = _player.global_position.x - sep_start_x
	var rival_fwd_move: float = rival_start_z - _rival.global_position.z
	_assert(player_lat_move > 2.5, "player separated freely after front collision (dx=%.2f)" % player_lat_move)
	_assert(rival_fwd_move > 1.0, "rival continued moving after front collision (dz=%.2f)" % rival_fwd_move)

func _test_side_collision_and_separation(dt: float) -> void:
	print("--- Test 2: Side collision & separation ---")
	_reset_pair(Vector3(3.2, 0.0, -97.0), Vector3(-6.0, 0.0, 0.0))
	_rival.start_race()

	var hit_detected: bool = false
	var min_x_sep: float = 999.0
	var impacted_speed_samples: Array[float] = []
	var post_contact_ticks: int = 0

	for _i: int in range(90):
		var prev_px: float = _player.global_position.x
		await get_tree().physics_frame
		var cur_px: float = _player.global_position.x
		var dx: float = absf(_rival.global_position.x - _player.global_position.x)
		var dz: float = absf(_rival.global_position.z - _player.global_position.z)

		if dz < BOX_HALF_Z * 2.0 - 0.1:
			min_x_sep = minf(min_x_sep, dx)

		if _rival.get_collision_count() > 0:
			if not hit_detected:
				hit_detected = true
				continue

		if hit_detected:
			impacted_speed_samples.append(absf(cur_px - prev_px) / dt)
			post_contact_ticks += 1
			if post_contact_ticks >= 8:
				break

	_assert(hit_detected, "side collision registered by rival")
	_assert(_rival.is_slowed(), "rival slowed after side collision")
	_assert(min_x_sep >= MIN_SEPARATION_X, "neither passed through on side hit (min dx=%.3f >= %.3f)" % [min_x_sep, MIN_SEPARATION_X])

	var avg_player_speed: float = _average(impacted_speed_samples)
	_assert(not impacted_speed_samples.is_empty() and avg_player_speed < 3.5, "player slowed on side impact (avg=%.2f m/s vs 6.0 m/s command)" % avg_player_speed)

	# Separate back to the right and ensure both continue normally.
	var rival_z_before: float = _rival.global_position.z
	_player_target_velocity = Vector3(6.0, 0.0, 0.0)
	for _i: int in range(30):
		await get_tree().physics_frame

	_assert(_player.global_position.x > 2.5, "player separated cleanly after side collision (x=%.2f)" % _player.global_position.x)
	_assert(_rival.global_position.z < rival_z_before - 1.0, "rival continued along -Z after side collision (dz=%.2f)" % (rival_z_before - _rival.global_position.z))

func _test_dropoff_resolution_after_blocker(_dt: float) -> void:
	print("--- Test 3: Rival reaches drop-off past parked player ---")
	_rival_arrived_count = 0
	_reset_pair(Vector3(0.0, 0.0, -106.0), Vector3.ZERO)
	_drive_player = false
	_player.velocity = Vector3.ZERO
	_rival.start_race()

	# Run real physics ticks through contact and dodge until clear of the player.
	var min_z_sep: float = 999.0
	var hit_blocker: bool = false
	var cleared_blocker: bool = false
	var overlapped_parked: bool = false

	for _i: int in range(360):
		await get_tree().physics_frame
		if _rival.get_collision_count() > 0:
			hit_blocker = true
		if _player_overlaps_rival(0.02):
			overlapped_parked = true
		var dx: float = absf(_rival.global_position.x - _player.global_position.x)
		var dz: float = absf(_rival.global_position.z - _player.global_position.z)
		if dx < BOX_HALF_X * 2.0 - 0.05:
			min_z_sep = minf(min_z_sep, dz)
		if _rival.global_position.z < _player.global_position.z - 3.5:
			cleared_blocker = true
			break

	# Finish remaining unobstructed straightaway deterministically.
	if cleared_blocker:
		for _i: int in range(250):
			_rival.advance(0.1)
			if _rival.has_arrived():
				break

	_assert(hit_blocker, "rival collided with parked player")
	_assert(not overlapped_parked, "rival went around parked player without overlap (min origin dz=%.3f)" % min_z_sep)
	_assert(cleared_blocker, "rival dodged clear of parked player (z=%.2f)" % _rival.global_position.z)
	_assert(_rival.has_arrived(), "rival reached drop-off despite collision")
	_assert(_rival_arrived_count == 1, "rival_arrived emitted exactly once (got %d)" % _rival_arrived_count)
	_assert(_rival.rival_arrived_first, "rival_arrived_first is true")
	_assert(_rival.global_position.distance_to(RivalTuktuk.PARK_POSITION) < 0.05, "rival parked at PARK_POSITION (got %s)" % str(_rival.global_position))

func _reset_pair(player_pos: Vector3, player_vel: Vector3) -> void:
	_drive_player = false
	_rival.reset_rival()
	_player.velocity = Vector3.ZERO
	_player.global_position = player_pos
	_player.rotation = Vector3.ZERO
	_player_target_velocity = player_vel
	_drive_player = true

func _average(values: Array[float]) -> float:
	if values.is_empty():
		return 0.0
	var total: float = 0.0
	for v: float in values:
		total += v
	return total / float(values.size())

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
		print("PASS: smoke_rival_collision (%d checks, 0 failures)" % _checks)
		get_tree().quit(0)
	else:
		printerr("FAIL: smoke_rival_collision (%d/%d failed)" % [_failures, _checks])
		get_tree().quit(1)

func _player_collider_box() -> Dictionary:
	var cs: CollisionShape3D = _player.get_node_or_null("CollisionShape3D") as CollisionShape3D
	if cs == null or not (cs.shape is BoxShape3D):
		return {}
	var box: BoxShape3D = cs.shape as BoxShape3D
	var xf: Transform3D = cs.global_transform
	var yaw: float = _player.global_rotation.y
	var ax := Vector2(cos(yaw), -sin(yaw))
	var az := Vector2(sin(yaw), cos(yaw))
	return {
		"center": xf.origin,
		"he": box.size * 0.5,
		"ax": ax,
		"az": az,
	}

func _player_overlaps_rival(tol: float) -> bool:
	var pb: Dictionary = _player_collider_box()
	if pb.is_empty():
		return false
	var p_center: Vector3 = pb["center"] as Vector3
	var p_he: Vector3 = pb["he"] as Vector3
	var p_ax: Vector2 = pb["ax"] as Vector2
	var p_az: Vector2 = pb["az"] as Vector2
	var r_yaw: float = _rival.global_rotation.y
	var r_ax := Vector2(cos(r_yaw), -sin(r_yaw))
	var r_az := Vector2(sin(r_yaw), cos(r_yaw))
	var r_center: Vector3 = _rival.global_position
	var d := Vector2(r_center.x - p_center.x, r_center.z - p_center.z)
	var axes: Array[Vector2] = [p_ax, p_az, r_ax, r_az]
	for u: Vector2 in axes:
		var ra: float = p_he.x * absf(p_ax.dot(u)) + p_he.z * absf(p_az.dot(u))
		var rb: float = BOX_HALF_X * absf(r_ax.dot(u)) + BOX_HALF_Z * absf(r_az.dot(u))
		if absf(d.dot(u)) >= ra + rb - tol:
			return false
	return true
