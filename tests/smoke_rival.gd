extends Node

## Headless smoke test for Part 3 of T04 (RivalTuktuk).

class MockRideManager extends Node:
	enum Phase {
		WAITING_FOR_PICKUP = 0,
		OFFER_OPEN = 1,
		PICKUP_LOCKOUT = 2,
		RIDE_ACTIVE = 3,
		RIDE_RESULT = 4,
	}

	signal phase_changed(new_phase: int)

	var trip_phase: int = Phase.WAITING_FOR_PICKUP

	func set_phase(next_phase: int) -> void:
		trip_phase = next_phase
		phase_changed.emit(next_phase)

const DROPOFF_POS := Vector3(0.0, 0.02, -220.0)
const START_POS := Vector3(0.0, 0.0, -95.0)
const PARK_POS := Vector3(3.0, 0.0, -224.0)

var _passed: int = 0
var _failures: int = 0
var _arrival_count: int = 0

func _ready() -> void:
	_run()

func _run() -> void:
	var world := Node3D.new()
	world.name = "DrivingWorld"
	add_child(world)

	var rm := MockRideManager.new()
	rm.name = "RideManager"
	world.add_child(rm)

	var dropoff := Node3D.new()
	dropoff.name = "DropoffMarker"
	dropoff.position = DROPOFF_POS
	world.add_child(dropoff)

	var rival := RivalTuktuk.new()
	rival.name = "RivalTuktuk"
	rival.ride_manager_path = NodePath("../RideManager")
	rival.dropoff_marker_path = NodePath("../DropoffMarker")
	world.add_child(rival)

	rival.rival_arrived.connect(_on_rival_arrived)

	# 1. Start position and -Z facing.
	var fwd: Vector3 = -rival.global_transform.basis.z
	_record(
		"start_position_and_facing",
		rival.global_position.is_equal_approx(START_POS) and fwd.distance_to(Vector3(0.0, 0.0, -1.0)) < 0.001,
		"pos=%s fwd=%s" % [str(rival.global_position), str(fwd)]
	)

	# 2. No collision body or CollisionShape3D anywhere in its tree, and primitive meshes exist.
	var bad_nodes: Array[String] = []
	var mesh_count: int = _audit_subtree(rival, bad_nodes)
	_record(
		"no_collision_nodes",
		bad_nodes.is_empty() and mesh_count >= 6,
		"meshes=%d bad=%s" % [mesh_count, str(bad_nodes)]
	)

	# 3. Does not move before RIDE_ACTIVE.
	var non_active: Array[int] = [
		MockRideManager.Phase.WAITING_FOR_PICKUP,
		MockRideManager.Phase.OFFER_OPEN,
		MockRideManager.Phase.PICKUP_LOCKOUT,
	]
	for phase: int in non_active:
		rm.set_phase(phase)
		rival.advance(5.0)
	_record(
		"no_move_before_ride_active",
		rival.global_position.is_equal_approx(START_POS) and _arrival_count == 0 and not rival.is_moving(),
		"pos=%s arrivals=%d" % [str(rival.global_position), _arrival_count]
	)

	# 4. Moves straight down the direct lane at 7.0 m/s after RIDE_ACTIVE.
	rm.set_phase(MockRideManager.Phase.RIDE_ACTIVE)
	rival.advance(1.0)
	var after_1s: Vector3 = rival.global_position
	var speed_ok: bool = is_equal_approx(after_1s.z, START_POS.z - 7.0) and is_zero_approx(after_1s.x)
	rival.advance(10.0) # 11 s total -> z = -172 (inside fork zone, still on x = 0).
	var mid_ok: bool = is_equal_approx(rival.global_position.z, START_POS.z - 77.0) and is_zero_approx(rival.global_position.x)
	rival.advance(6.0) # 17 s total -> z = -214 (6.0 m from drop-off, not arrived yet).
	var pre_arrival_ok: bool = is_equal_approx(rival.global_position.z, -214.0) and _arrival_count == 0 and not rival.has_arrived()
	_record(
		"moves_at_7_mps_direct_lane",
		speed_ok and mid_ok and pre_arrival_ok,
		"1s=%s 17s=%s arrivals=%d" % [str(after_1s), str(rival.global_position), _arrival_count]
	)

	# 5. Arrives once when within 5.0 m horizontally of (0, -220).
	rival.advance(0.2) # 17.2 s total -> crosses z = -215 (within 5.0 m).
	var arrived_once: bool = _arrival_count == 1 and rival.has_arrived() and rival.rival_arrived_first
	rival.advance(10.0)
	var stayed_once: bool = _arrival_count == 1
	_record(
		"arrives_once_within_5m",
		arrived_once and stayed_once,
		"arrivals=%d arrived_first=%s" % [_arrival_count, str(rival.rival_arrived_first)]
	)

	# 6. Parks at (3, 0, -224), clear of drop-off, and stops.
	var dx: float = rival.global_position.x - DROPOFF_POS.x
	var dz: float = rival.global_position.z - DROPOFF_POS.z
	var dist_to_dropoff: float = sqrt(dx * dx + dz * dz)
	_record(
		"parks_clear_of_dropoff",
		rival.global_position.is_equal_approx(PARK_POS) and not rival.is_moving() and dist_to_dropoff >= 5.0 - 0.001,
		"pos=%s dist=%.4f m moving=%s" % [str(rival.global_position), dist_to_dropoff, str(rival.is_moving())]
	)

	# 7. Resets cleanly on WAITING_FOR_PICKUP.
	rm.set_phase(MockRideManager.Phase.WAITING_FOR_PICKUP)
	_record(
		"reset_on_waiting_for_pickup",
		rival.global_position.is_equal_approx(START_POS) and not rival.has_arrived() and not rival.rival_arrived_first and not rival.is_moving(),
		"pos=%s arrived=%s" % [str(rival.global_position), str(rival.has_arrived())]
	)

	print("SUMMARY: %d/%d passed" % [_passed, _passed + _failures])
	get_tree().quit(0 if _failures == 0 else 1)

func _audit_subtree(node: Node, bad_nodes: Array[String]) -> int:
	var meshes: int = 0
	for child: Node in node.get_children():
		if child is CollisionShape3D or child is StaticBody3D or child is CollisionObject3D:
			bad_nodes.append("%s (%s)" % [child.name, child.get_class()])
		if child is MeshInstance3D:
			meshes += 1
		meshes += _audit_subtree(child, bad_nodes)
	return meshes

func _on_rival_arrived() -> void:
	_arrival_count += 1

func _record(label: String, ok: bool, detail: String) -> void:
	if ok:
		_passed += 1
		print("PASS: %s (%s)" % [label, detail])
	else:
		_failures += 1
		print("FAIL: %s (%s)" % [label, detail])
