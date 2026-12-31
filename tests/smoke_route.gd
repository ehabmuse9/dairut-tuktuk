extends Node

## Headless smoke test for Part 2 of T04 (RouteController decision gates).

class MockRideManager extends Node:
	enum Phase {
		WAITING_FOR_PICKUP = 0,
		OFFER_OPEN = 1,
		PICKUP_LOCKOUT = 2,
		RIDE_ACTIVE = 3,
		RIDE_RESULT = 4,
	}

	signal phase_changed(new_phase: int)
	signal ride_completed(fare: int)

	var trip_phase: int = Phase.WAITING_FOR_PICKUP
	var is_modal: bool = false

	func set_phase(next_phase: int) -> void:
		trip_phase = next_phase
		phase_changed.emit(next_phase)

const DIRECT_POS := Vector3(0.0, 0.0, -130.0)
const SIDE_POS := Vector3(-40.0, 0.0, -112.0)
const OUTSIDE_POS := Vector3(0.0, 0.0, -105.0)
const MOUTH_LEFT_POS := Vector3(-8.0, 0.0, -107.0)

var _passed: int = 0
var _failures: int = 0
var _locked_events: Array[int] = []
var _outcome_events: Array[bool] = []

func _ready() -> void:
	_run()

func _run() -> void:
	var world: Node3D = Node3D.new()
	world.name = "DrivingWorld"
	add_child(world)

	var rm: MockRideManager = MockRideManager.new()
	rm.name = "RideManager"
	world.add_child(rm)

	var player: Node3D = Node3D.new()
	player.name = "Tuktuk"
	player.position = OUTSIDE_POS
	world.add_child(player)

	var rc: RouteController = RouteController.new()
	rc.name = "RouteController"
	rc.ride_manager_path = NodePath("../RideManager")
	rc.player_path = NodePath("../Tuktuk")
	rc.rival_tuktuk_path = NodePath("")
	world.add_child(rc)

	rc.route_locked.connect(_on_route_locked)
	rc.rival_outcome.connect(_on_rival_outcome)

	await _step_physics(2)

	# 1. No lock outside RIDE_ACTIVE.
	var non_active_phases: Array[int] = [
		MockRideManager.Phase.WAITING_FOR_PICKUP,
		MockRideManager.Phase.OFFER_OPEN,
		MockRideManager.Phase.PICKUP_LOCKOUT,
		MockRideManager.Phase.RIDE_RESULT,
	]
	var unlocked_outside: bool = true
	for phase: int in non_active_phases:
		rm.set_phase(phase)
		player.global_position = DIRECT_POS
		await _step_physics(2)
		if rc.is_route_locked or rc.selected_route != RouteController.Route.NONE:
			unlocked_outside = false
		player.global_position = SIDE_POS
		await _step_physics(2)
		if rc.is_route_locked or rc.selected_route != RouteController.Route.NONE:
			unlocked_outside = false
	_record(
		"no_lock_outside_ride_active",
		unlocked_outside and _locked_events.is_empty(),
		"locked=%s events=%d" % [str(rc.is_route_locked), _locked_events.size()]
	)

	# 2. Crossing direct first locks DIRECT; later side crossing does not change it.
	player.global_position = OUTSIDE_POS
	rm.set_phase(MockRideManager.Phase.WAITING_FOR_PICKUP)
	await _step_physics(1)
	rm.set_phase(MockRideManager.Phase.RIDE_ACTIVE)
	player.global_position = DIRECT_POS
	await _step_physics(2)
	var direct_locked: bool = rc.is_route_locked and rc.selected_route == RouteController.Route.DIRECT
	player.global_position = SIDE_POS
	await _step_physics(2)
	var stayed_direct: bool = rc.selected_route == RouteController.Route.DIRECT and _locked_events.size() == 1 and _locked_events[0] == RouteController.Route.DIRECT
	_record(
		"direct_locks_and_blocks_side",
		direct_locked and stayed_direct,
		"route=%s events=%s" % [rc.get_selected_route_name(), str(_locked_events)]
	)

	# 3. Direct route waypoints and length match design numbers.
	var direct_pts: Array[Vector3] = rc.get_route_waypoints()
	var direct_len: float = rc.get_route_length()
	_record(
		"direct_route_waypoints_and_length",
		direct_pts.size() == 2 and is_equal_approx(direct_len, 190.0),
		"pts=%d len=%.4f m" % [direct_pts.size(), direct_len]
	)

	# 4. Lock survives modal state change and re-press / re-entering RIDE_ACTIVE.
	rm.is_modal = true
	await _step_physics(1)
	rm.is_modal = false
	rm.set_phase(MockRideManager.Phase.RIDE_ACTIVE)
	player.global_position = SIDE_POS
	await _step_physics(2)
	_record(
		"lock_survives_modal_and_repress",
		rc.is_route_locked and rc.selected_route == RouteController.Route.DIRECT and _locked_events.size() == 1,
		"route=%s events=%d" % [rc.get_selected_route_name(), _locked_events.size()]
	)

	# 5. Reset on WAITING_FOR_PICKUP and OFFER_OPEN.
	rm.set_phase(MockRideManager.Phase.WAITING_FOR_PICKUP)
	var reset_waiting: bool = not rc.is_route_locked and rc.selected_route == RouteController.Route.NONE
	rm.set_phase(MockRideManager.Phase.RIDE_ACTIVE)
	player.global_position = DIRECT_POS
	await _step_physics(2)
	rm.set_phase(MockRideManager.Phase.OFFER_OPEN)
	var reset_offer: bool = not rc.is_route_locked and rc.selected_route == RouteController.Route.NONE
	_record(
		"reset_on_waiting_and_offer",
		reset_waiting and reset_offer,
		"waiting_reset=%s offer_reset=%s" % [str(reset_waiting), str(reset_offer)]
	)

	# 6. Crossing side first locks SIDE; later direct crossing does not change it.
	_locked_events.clear()
	player.global_position = OUTSIDE_POS
	rm.set_phase(MockRideManager.Phase.RIDE_ACTIVE)
	player.global_position = SIDE_POS
	await _step_physics(2)
	var side_locked: bool = rc.is_route_locked and rc.selected_route == RouteController.Route.SIDE
	player.global_position = DIRECT_POS
	await _step_physics(2)
	var stayed_side: bool = rc.selected_route == RouteController.Route.SIDE and _locked_events.size() == 1 and _locked_events[0] == RouteController.Route.SIDE
	_record(
		"side_locks_and_blocks_direct",
		side_locked and stayed_side,
		"route=%s events=%s" % [rc.get_selected_route_name(), str(_locked_events)]
	)

	# 7. Side route waypoints and length match design numbers.
	var side_pts: Array[Vector3] = rc.get_route_waypoints()
	var side_len: float = rc.get_route_length()
	_record(
		"side_route_waypoints_and_length",
		side_pts.size() == 6 and absf(side_len - 325.956) <= 0.1,
		"pts=%d len=%.4f m" % [side_pts.size(), side_len]
	)

	# 8. Rival outcome signal reports player_first accurately on ride_completed.
	_outcome_events.clear()
	rm.ride_completed.emit(20)
	var player_first_ok: bool = _outcome_events.size() == 1 and _outcome_events[0] == true
	rm.set_phase(MockRideManager.Phase.WAITING_FOR_PICKUP)
	rm.set_phase(MockRideManager.Phase.RIDE_ACTIVE)
	rc.notify_rival_arrived()
	rm.ride_completed.emit(25)
	var rival_first_ok: bool = _outcome_events.size() == 2 and _outcome_events[1] == false
	_record(
		"rival_outcome_signal",
		player_first_ok and rival_first_ok,
		"outcomes=%s" % str(_outcome_events)
	)

	print("SUMMARY: %d/%d passed" % [_passed, _passed + _failures])
	get_tree().quit(0 if _failures == 0 else 1)

func _step_physics(count: int) -> void:
	for i: int in count:
		await get_tree().physics_frame

func _on_route_locked(route_id: int) -> void:
	_locked_events.append(route_id)

func _on_rival_outcome(player_first: bool) -> void:
	_outcome_events.append(player_first)

func _record(label: String, ok: bool, detail: String) -> void:
	if ok:
		_passed += 1
		print("PASS: %s (%s)" % [label, detail])
	else:
		_failures += 1
		print("FAIL: %s (%s)" % [label, detail])
