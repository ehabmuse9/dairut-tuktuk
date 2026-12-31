extends Node

## Headless integration test for Part 4 of T04 on the real scenes/driving.tscn.
## Verifies T03 fares, single payment, phase transitions, modal state, route
## lock isolation, and rival-first / player-first outcomes without altering RideManager.

const DRIVING_SCENE_PATH := "res://scenes/driving.tscn"
const DIRECT_GATE_POS := Vector3(0.0, 0.0, -130.0)
const SIDE_GATE_POS := Vector3(-40.0, 0.0, -112.0)

var _passed: int = 0
var _failures: int = 0

var _fares_emitted: Array[int] = []
var _routes_locked: Array[int] = []
var _outcomes_emitted: Array[bool] = []
var _rival_arrivals: int = 0
var _phases_seen: Array[int] = []

func _ready() -> void:
	_run()

func _run() -> void:
	await _test_scene_wiring()
	await _test_t03_lockout_and_rearm()
	await _test_accept_20_player_first_pays_once()
	await _test_haggle_25_rival_first_fare_unchanged()
	await _test_accept_20_rival_first_fare_unchanged()
	await _test_route_lock_survives_result_phase()

	print("SUMMARY: %d/%d passed" % [_passed, _passed + _failures])
	get_tree().quit(0 if _failures == 0 else 1)

func _spawn_driving_scene() -> Dictionary:
	_fares_emitted.clear()
	_routes_locked.clear()
	_outcomes_emitted.clear()
	_rival_arrivals = 0
	_phases_seen.clear()

	var packed: PackedScene = load(DRIVING_SCENE_PATH) as PackedScene
	if packed == null:
		return {}

	var scene: Node = packed.instantiate()
	add_child(scene)
	await _step_physics(2)

	var rm: RideManager = scene.get_node_or_null("RideManager") as RideManager
	var rc: RouteController = scene.get_node_or_null("RouteController") as RouteController
	var rival: RivalTuktuk = scene.get_node_or_null("RivalTuktuk") as RivalTuktuk
	var fork: Node3D = scene.get_node_or_null("ForkGeometry") as Node3D

	var tuktuk: TuktukDriver = null
	var passenger: Node3D = null
	var dropoff: Node3D = null
	if rm != null:
		tuktuk = rm.get_node_or_null(rm.tuktuk_path) as TuktukDriver
		passenger = rm.get_node_or_null(rm.passenger_path) as Node3D
		dropoff = rm.get_node_or_null(rm.dropoff_marker_path) as Node3D
		rm.ride_completed.connect(_on_ride_completed)
		rm.phase_changed.connect(_on_phase_changed)
	if rc != null:
		rc.route_locked.connect(_on_route_locked)
		rc.rival_outcome.connect(_on_rival_outcome)
	if rival != null:
		rival.rival_arrived.connect(_on_rival_arrived)

	return {
		"scene": scene,
		"rm": rm,
		"rc": rc,
		"rival": rival,
		"fork": fork,
		"tuktuk": tuktuk,
		"passenger": passenger,
		"dropoff": dropoff,
	}

func _cleanup_scene(ctx: Dictionary) -> void:
	if ctx.has("scene") and ctx["scene"] != null:
		var scene: Node = ctx["scene"] as Node
		scene.queue_free()
	await _step_physics(1)

func _test_scene_wiring() -> void:
	var ctx: Dictionary = await _spawn_driving_scene()
	var rm: RideManager = ctx.get("rm") as RideManager
	var rc: RouteController = ctx.get("rc") as RouteController
	var rival: RivalTuktuk = ctx.get("rival") as RivalTuktuk
	var fork: Node3D = ctx.get("fork") as Node3D
	var tuktuk: TuktukDriver = ctx.get("tuktuk") as TuktukDriver
	var passenger: Node3D = ctx.get("passenger") as Node3D
	var dropoff: Node3D = ctx.get("dropoff") as Node3D

	var all_present: bool = (
		rm != null
		and rc != null
		and rival != null
		and fork != null
		and tuktuk != null
		and passenger != null
		and dropoff != null
	)
	var signals_wired: bool = false
	if all_present:
		signals_wired = (
			rm.is_connected("phase_changed", Callable(rc, "_on_phase_changed"))
			and rm.is_connected("ride_completed", Callable(rc, "_on_ride_completed"))
			and rm.is_connected("phase_changed", Callable(rival, "_on_phase_changed"))
			and rival.is_connected("rival_arrived", Callable(rc, "_on_rival_arrived"))
		)

	_record(
		"scene_wiring",
		all_present and signals_wired,
		"nodes=%s signals=%s" % [str(all_present), str(signals_wired)]
	)
	await _cleanup_scene(ctx)

func _test_t03_lockout_and_rearm() -> void:
	var ctx: Dictionary = await _spawn_driving_scene()
	var rm: RideManager = ctx["rm"] as RideManager
	var rc: RouteController = ctx["rc"] as RouteController
	var rival: RivalTuktuk = ctx["rival"] as RivalTuktuk
	var tuktuk: TuktukDriver = ctx["tuktuk"] as TuktukDriver
	var passenger: Node3D = ctx["passenger"] as Node3D

	var start_ok: bool = rm.trip_phase == RideManager.Phase.WAITING_FOR_PICKUP and not rm.is_modal()
	await _reach_offer(rm, tuktuk, passenger)
	var offer_ok: bool = rm.trip_phase == RideManager.Phase.OFFER_OPEN and rm.is_modal()

	rm.request_leave()
	await _step_physics(2)
	var lockout_ok: bool = rm.trip_phase == RideManager.Phase.PICKUP_LOCKOUT and not rm.is_modal()

	# Move beyond rearm_distance so WAITING_FOR_PICKUP resumes cleanly.
	var far_pos: Vector3 = Vector3(passenger.global_position.x, tuktuk.global_position.y, passenger.global_position.z + rm.rearm_distance + 3.0)
	_place_stopped(tuktuk, far_pos)
	await _step_physics(3)
	var rearm_ok: bool = rm.trip_phase == RideManager.Phase.WAITING_FOR_PICKUP

	await _reach_offer(rm, tuktuk, passenger)
	var reoffer_ok: bool = rm.trip_phase == RideManager.Phase.OFFER_OPEN and rm.is_modal()

	var observers_quiet: bool = (
		not rc.is_route_locked
		and rc.selected_route == RouteController.Route.NONE
		and not rival.is_moving()
		and _rival_arrivals == 0
		and _routes_locked.is_empty()
		and _fares_emitted.is_empty()
	)

	_record(
		"t03_lockout_and_rearm_unchanged",
		start_ok and offer_ok and lockout_ok and rearm_ok and reoffer_ok and observers_quiet,
		"start=%s offer=%s lockout=%s rearm=%s reoffer=%s quiet=%s" % [
			str(start_ok), str(offer_ok), str(lockout_ok), str(rearm_ok), str(reoffer_ok), str(observers_quiet)
		]
	)
	await _cleanup_scene(ctx)

func _test_accept_20_player_first_pays_once() -> void:
	var ctx: Dictionary = await _spawn_driving_scene()
	var rm: RideManager = ctx["rm"] as RideManager
	var rc: RouteController = ctx["rc"] as RouteController
	var rival: RivalTuktuk = ctx["rival"] as RivalTuktuk
	var tuktuk: TuktukDriver = ctx["tuktuk"] as TuktukDriver
	var passenger: Node3D = ctx["passenger"] as Node3D
	var dropoff: Node3D = ctx["dropoff"] as Node3D

	await _reach_offer(rm, tuktuk, passenger)
	rm.request_accept_ride()
	await _step_physics(1)
	var active_ok: bool = rm.trip_phase == RideManager.Phase.RIDE_ACTIVE and rm.agreed_fare == 20 and not rm.is_modal()

	# Lock direct route; verify it does not alter RideManager phase, fare, or modal state.
	_place_stopped(tuktuk, Vector3(DIRECT_GATE_POS.x, tuktuk.global_position.y, DIRECT_GATE_POS.z))
	await _step_physics(2)
	var lock_ok: bool = (
		rc.is_route_locked
		and rc.selected_route == RouteController.Route.DIRECT
		and _routes_locked == [RouteController.Route.DIRECT]
		and rm.trip_phase == RideManager.Phase.RIDE_ACTIVE
		and rm.agreed_fare == 20
		and not rm.is_modal()
	)

	await _stop_at_dropoff(rm, tuktuk, dropoff)
	var result_ok: bool = (
		rm.trip_phase == RideManager.Phase.RIDE_RESULT
		and rm.is_modal()
		and rm.fare_earned == 20
		and rm.fare_paid
		and rm.completion_count == 1
		and _fares_emitted == [20]
	)
	var outcome_ok: bool = (
		rc.has_rival_outcome()
		and rc.is_player_arrived_first()
		and not rc.is_rival_arrived_first()
		and _outcomes_emitted == [true]
		and not rival.has_arrived()
		and _rival_arrivals == 0
	)

	# Confirm no second payout and no late rival arrival after RIDE_RESULT.
	rm._complete_ride()
	rival.advance(20.0)
	await _stop_at_dropoff(rm, tuktuk, dropoff)
	var single_pay_ok: bool = rm.completion_count == 1 and _fares_emitted == [20] and rm.fare_earned == 20 and _rival_arrivals == 0

	_record(
		"accept_20_player_first_pays_once",
		active_ok and lock_ok and result_ok and outcome_ok and single_pay_ok,
		"fares=%s outcomes=%s rival_arr=%d comp=%d" % [
			str(_fares_emitted), str(_outcomes_emitted), _rival_arrivals, rm.completion_count
		]
	)
	await _cleanup_scene(ctx)

func _test_haggle_25_rival_first_fare_unchanged() -> void:
	var ctx: Dictionary = await _spawn_driving_scene()
	var rm: RideManager = ctx["rm"] as RideManager
	var rc: RouteController = ctx["rc"] as RouteController
	var rival: RivalTuktuk = ctx["rival"] as RivalTuktuk
	var tuktuk: TuktukDriver = ctx["tuktuk"] as TuktukDriver
	var passenger: Node3D = ctx["passenger"] as Node3D
	var dropoff: Node3D = ctx["dropoff"] as Node3D

	await _reach_offer(rm, tuktuk, passenger)
	rm.request_haggle()
	await _step_physics(1)
	var active_ok: bool = rm.trip_phase == RideManager.Phase.RIDE_ACTIVE and rm.agreed_fare == 25

	# Lock side route and let rival arrive first while player is still en route.
	_place_stopped(tuktuk, Vector3(SIDE_GATE_POS.x, tuktuk.global_position.y, SIDE_GATE_POS.z))
	await _step_physics(2)
	var side_lock_ok: bool = rc.is_route_locked and rc.selected_route == RouteController.Route.SIDE

	rival.advance(17.5)
	await _step_physics(1)
	var rival_won_non_invasive: bool = (
		_rival_arrivals == 1
		and rival.has_arrived()
		and rival.rival_arrived_first
		and rc.is_rival_arrived_first()
		and not rc.has_rival_outcome()
		and rm.trip_phase == RideManager.Phase.RIDE_ACTIVE
		and rm.agreed_fare == 25
		and rm.fare_earned == 0
		and not rm.fare_paid
		and not rm.is_modal()
		and _fares_emitted.is_empty()
	)

	await _stop_at_dropoff(rm, tuktuk, dropoff)
	var fare_unchanged: bool = (
		rm.trip_phase == RideManager.Phase.RIDE_RESULT
		and rm.fare_earned == 25
		and rm.fare_paid
		and rm.completion_count == 1
		and _fares_emitted == [25]
	)
	var outcome_ok: bool = (
		rc.has_rival_outcome()
		and not rc.is_player_arrived_first()
		and rc.is_rival_arrived_first()
		and _outcomes_emitted == [false]
	)

	# Extra stop frames / _complete_ride() still pay only once.
	rm._complete_ride()
	await _stop_at_dropoff(rm, tuktuk, dropoff)
	var single_pay_ok: bool = rm.completion_count == 1 and _fares_emitted == [25]

	_record(
		"haggle_25_rival_first_fare_unchanged",
		active_ok and side_lock_ok and rival_won_non_invasive and fare_unchanged and outcome_ok and single_pay_ok,
		"fares=%s outcomes=%s rival_arr=%d comp=%d" % [
			str(_fares_emitted), str(_outcomes_emitted), _rival_arrivals, rm.completion_count
		]
	)
	await _cleanup_scene(ctx)

func _test_accept_20_rival_first_fare_unchanged() -> void:
	var ctx: Dictionary = await _spawn_driving_scene()
	var rm: RideManager = ctx["rm"] as RideManager
	var rc: RouteController = ctx["rc"] as RouteController
	var rival: RivalTuktuk = ctx["rival"] as RivalTuktuk
	var tuktuk: TuktukDriver = ctx["tuktuk"] as TuktukDriver
	var passenger: Node3D = ctx["passenger"] as Node3D
	var dropoff: Node3D = ctx["dropoff"] as Node3D

	await _reach_offer(rm, tuktuk, passenger)
	rm.request_accept_ride()
	await _step_physics(1)
	rival.advance(17.5)
	await _step_physics(1)
	var pre_finish_ok: bool = (
		_rival_arrivals == 1
		and rm.trip_phase == RideManager.Phase.RIDE_ACTIVE
		and rm.agreed_fare == 20
		and rm.fare_earned == 0
		and not rm.fare_paid
	)

	await _stop_at_dropoff(rm, tuktuk, dropoff)
	var post_finish_ok: bool = (
		rm.trip_phase == RideManager.Phase.RIDE_RESULT
		and rm.fare_earned == 20
		and _fares_emitted == [20]
		and rm.completion_count == 1
		and _outcomes_emitted == [false]
		and rc.is_rival_arrived_first()
		and not rc.is_player_arrived_first()
	)

	_record(
		"accept_20_rival_first_fare_unchanged",
		pre_finish_ok and post_finish_ok,
		"fares=%s outcomes=%s rival_arr=%d" % [str(_fares_emitted), str(_outcomes_emitted), _rival_arrivals]
	)
	await _cleanup_scene(ctx)

func _test_route_lock_survives_result_phase() -> void:
	var ctx: Dictionary = await _spawn_driving_scene()
	var rm: RideManager = ctx["rm"] as RideManager
	var rc: RouteController = ctx["rc"] as RouteController
	var tuktuk: TuktukDriver = ctx["tuktuk"] as TuktukDriver
	var passenger: Node3D = ctx["passenger"] as Node3D
	var dropoff: Node3D = ctx["dropoff"] as Node3D

	await _reach_offer(rm, tuktuk, passenger)
	rm.request_accept_ride()
	await _step_physics(1)

	_place_stopped(tuktuk, Vector3(SIDE_GATE_POS.x, tuktuk.global_position.y, SIDE_GATE_POS.z))
	await _step_physics(2)
	await _stop_at_dropoff(rm, tuktuk, dropoff)

	var ok: bool = (
		rm.trip_phase == RideManager.Phase.RIDE_RESULT
		and rm.is_modal()
		and rm.is_driving_blocked()
		and rc.is_route_locked
		and rc.selected_route == RouteController.Route.SIDE
		and _routes_locked == [RouteController.Route.SIDE]
	)

	_record(
		"route_lock_survives_result_phase",
		ok,
		"phase=%d route=%s locked=%s modal=%s" % [
			int(rm.trip_phase), rc.get_selected_route_name(), str(rc.is_route_locked), str(rm.is_modal())
		]
	)
	await _cleanup_scene(ctx)

func _reach_offer(rm: RideManager, tuktuk: TuktukDriver, passenger: Node3D) -> void:
	var target: Vector3 = Vector3(passenger.global_position.x, tuktuk.global_position.y, passenger.global_position.z)
	for i: int in 10:
		_place_stopped(tuktuk, target)
		await get_tree().physics_frame
		if rm.trip_phase == RideManager.Phase.OFFER_OPEN:
			return

func _stop_at_dropoff(rm: RideManager, tuktuk: TuktukDriver, dropoff: Node3D) -> void:
	var target: Vector3 = Vector3(dropoff.global_position.x, tuktuk.global_position.y, dropoff.global_position.z)
	var frames: int = maxi(5, rm.dropoff_stop_frames_required + 2)
	for i: int in frames:
		_place_stopped(tuktuk, target)
		await get_tree().physics_frame

func _place_stopped(tuktuk: TuktukDriver, pos: Vector3) -> void:
	tuktuk.global_position = pos
	tuktuk.speed = 0.0
	if "velocity" in tuktuk:
		tuktuk.set("velocity", Vector3.ZERO)

func _step_physics(count: int) -> void:
	for i: int in count:
		await get_tree().physics_frame

func _on_ride_completed(fare_earned: int) -> void:
	_fares_emitted.append(fare_earned)

func _on_phase_changed(phase: RideManager.Phase) -> void:
	_phases_seen.append(int(phase))

func _on_route_locked(route_id: int) -> void:
	_routes_locked.append(route_id)

func _on_rival_outcome(player_first: bool) -> void:
	_outcomes_emitted.append(player_first)

func _on_rival_arrived() -> void:
	_rival_arrivals += 1

func _record(label: String, ok: bool, detail: String) -> void:
	if ok:
		_passed += 1
		print("PASS: %s (%s)" % [label, detail])
	else:
		_failures += 1
		print("FAIL: %s (%s)" % [label, detail])
