extends Node

## Headless smoke test for RivalTuktuk (updated for CharacterBody3D + matching box collider).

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

var _failures: int = 0
var _checks: int = 0
var _arrivals: int = 0

var _ride_manager: StubRideManager = null
var _dropoff: Node3D = null
var _rival: RivalTuktuk = null

func _ready() -> void:
	_ride_manager = StubRideManager.new()
	_ride_manager.name = "RideManager"
	add_child(_ride_manager)

	_dropoff = Node3D.new()
	_dropoff.name = "DropoffMarker"
	_dropoff.position = RivalTuktuk.DEFAULT_DROPOFF_POSITION
	add_child(_dropoff)

	_rival = RivalTuktuk.new()
	_rival.name = "RivalTuktuk"
	add_child(_rival)
	_rival.rival_arrived.connect(_on_rival_arrived)
	_rival.set_physics_process(false)

	_run_tests()

func _on_rival_arrived() -> void:
	_arrivals += 1

func _run_tests() -> void:
	_check_start_position_and_facing()
	_check_has_matching_box_collider()
	_check_no_move_before_ride_active()
	_check_moves_at_7_mps_direct_lane()
	_check_arrives_once_within_5m()
	_check_parks_clear_of_dropoff()
	_check_reset_for_new_ride()

	if _failures == 0:
		print("PASS: smoke_rival (%d/%d)" % [_checks, _checks])
		get_tree().quit(0)
	else:
		printerr("FAIL: smoke_rival (%d/%d failed)" % [_failures, _checks])
		get_tree().quit(1)

func _check_start_position_and_facing() -> void:
	_rival.reset_rival()
	var ok: bool = (
		_rival.global_position.distance_to(RivalTuktuk.START_POSITION) < 0.001
		and _rival.rotation.distance_to(Vector3.ZERO) < 0.001
		and not _rival.is_moving()
		and not _rival.has_arrived()
	)
	_record(ok, "start_position_and_facing", "pos=%s" % str(_rival.global_position))

func _count_meshes(node: Node) -> int:
	var total: int = 0
	for child: Node in node.get_children():
		if child is MeshInstance3D:
			total += 1
		else:
			total += _count_meshes(child)
	return total

func _check_has_matching_box_collider() -> void:
	# Meshes may live under a cosmetic VisualBody node (the impact slew moves that
	# node, never the collision body), so count them recursively.
	var meshes: int = _count_meshes(_rival)
	var colliders: Array[CollisionShape3D] = []
	var bad: Array[String] = []
	for child: Node in _rival.get_children():
		if child is MeshInstance3D:
			pass
		elif child is CollisionShape3D:
			colliders.append(child as CollisionShape3D)
		elif child is Node3D and child.name == "VisualBody":
			pass
		else:
			bad.append("%s (%s)" % [child.name, child.get_class()])

	var size_ok: bool = false
	if colliders.size() == 1 and colliders[0].shape is BoxShape3D:
		var box: BoxShape3D = colliders[0].shape as BoxShape3D
		size_ok = box.size.distance_to(Vector3(1.3, 1.3, 2.6)) < 0.001

	var ok: bool = (_rival is CharacterBody3D) and meshes == 7 and colliders.size() == 1 and size_ok and bad.is_empty()
	_record(ok, "has_matching_box_collider", "meshes=%d colliders=%d size_ok=%s bad=%s" % [meshes, colliders.size(), str(size_ok), str(bad)])

func _check_no_move_before_ride_active() -> void:
	_rival.reset_rival()
	_rival.advance(3.0)
	var ok: bool = _rival.global_position.distance_to(RivalTuktuk.START_POSITION) < 0.001 and _arrivals == 0
	_record(ok, "no_move_before_ride_active", "pos=%s" % str(_rival.global_position))

func _check_moves_at_7_mps_direct_lane() -> void:
	_arrivals = 0
	_rival.reset_rival()
	_ride_manager.trip_phase = StubRideManager.Phase.RIDE_ACTIVE
	_ride_manager.phase_changed.emit(StubRideManager.Phase.RIDE_ACTIVE)

	_rival.advance(1.0)
	var p1: Vector3 = _rival.global_position

	_rival.advance(16.0)
	var p17: Vector3 = _rival.global_position

	var ok: bool = (
		p1.distance_to(Vector3(0.0, 0.0, -102.0)) < 0.05
		and p17.distance_to(Vector3(0.0, 0.0, -214.0)) < 0.05
		and _arrivals == 0
	)
	_record(ok, "moves_at_7_mps_direct_lane", "1s=%s 17s=%s arrivals=%d" % [str(p1), str(p17), _arrivals])

func _check_arrives_once_within_5m() -> void:
	_rival.advance(0.5) # -> -217.5 (within 5 m of -220) -> arrives
	_rival.advance(5.0) # extra ticks must not emit again
	var ok: bool = _arrivals == 1 and _rival.has_arrived() and _rival.rival_arrived_first
	_record(ok, "arrives_once_within_5m", "arrivals=%d" % _arrivals)

func _check_parks_clear_of_dropoff() -> void:
	var dist: float = _rival.global_position.distance_to(_dropoff.global_position)
	var ok: bool = (
		_rival.global_position.distance_to(RivalTuktuk.PARK_POSITION) < 0.01
		and dist >= 4.0
		and not _rival.is_moving()
	)
	_record(ok, "parks_clear_of_dropoff", "pos=%s dist=%.1f m moving=%s" % [str(_rival.global_position), dist, str(_rival.is_moving())])

func _check_reset_for_new_ride() -> void:
	_ride_manager.trip_phase = StubRideManager.Phase.WAITING_FOR_PICKUP
	_ride_manager.phase_changed.emit(StubRideManager.Phase.WAITING_FOR_PICKUP)
	var ok: bool = (
		_rival.global_position.distance_to(RivalTuktuk.START_POSITION) < 0.001
		and not _rival.has_arrived()
		and not _rival.rival_arrived_first
		and not _rival.is_moving()
	)
	_record(ok, "reset_for_new_ride", "pos=%s arrived=%s" % [str(_rival.global_position), str(_rival.has_arrived())])

func _record(ok: bool, label: String, detail: String) -> void:
	_checks += 1
	if ok:
		print("PASS %s (%s)" % [label, detail])
	else:
		_failures += 1
		printerr("FAIL %s (%s)" % [label, detail])
