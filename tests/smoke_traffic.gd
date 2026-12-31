extends Node

## Headless suite for T04 part B: the congestion model on the two roads.
## Proves the counts, the deterministic seeding, the passable-gap invariant at
## every station over time, and that a weaving player gets past all six market
## vehicles without being parked behind one - while a straight-line run still
## pays the designed 22-34 s.

const DRIVING_SCENE_PATH := "res://scenes/driving.tscn"
const DT := 1.0 / 60.0
const PLAYER_SPEED := 8.0
const PASS_GAP := 1.4
const AHEAD := 12.0

var _passed: int = 0
var _failures: int = 0
var tm: TrafficManager

func _ready() -> void:
	_run()

func _run() -> void:
	var packed := load(DRIVING_SCENE_PATH) as PackedScene
	if packed == null:
		_report(false, "load_driving_scene", "could not load")
		_finish()
		return
	var world: Node3D = packed.instantiate()
	add_child(world)
	await get_tree().physics_frame
	await get_tree().physics_frame

	tm = world.find_child("TrafficManager", true, false) as TrafficManager
	_report(tm != null, "traffic_manager_in_scene", "found=%s" % str(tm != null))
	if tm == null:
		_finish()
		return

	tm.set_seed(1)

	_report(tm.get_vehicle_count(RouteController.Route.DIRECT) == 6, "market_has_6_vehicles", "count=%d" % tm.get_vehicle_count(RouteController.Route.DIRECT))
	_report(tm.get_vehicle_count(RouteController.Route.SIDE) == 2, "alternative_has_2_vehicles", "count=%d" % tm.get_vehicle_count(RouteController.Route.SIDE))
	_report(absf(tm.get_route_length(RouteController.Route.DIRECT) - 190.0) < 0.1, "market_length_190m", "len=%.3f" % tm.get_route_length(RouteController.Route.DIRECT))
	_report(absf(tm.get_route_length(RouteController.Route.SIDE) - 325.956) < 0.1, "alternative_length_325_956m", "len=%.3f" % tm.get_route_length(RouteController.Route.SIDE))

	_check_seeding()
	await _check_bodies(world)
	_check_exclusion_at_start()
	_check_gap_invariant_over_time()
	_check_straight_line_cost()
	_check_weaving_pass()
	_check_reset()

	_finish()

func _check_seeding() -> void:
	tm.set_seed(7)
	for i: int in 600:
		tm.step(DT)
	var first: Array[Dictionary] = tm.get_vehicles()
	tm.set_seed(7)
	for i: int in 600:
		tm.step(DT)
	var second: Array[Dictionary] = tm.get_vehicles()
	var same := true
	for i: int in first.size():
		if absf(float(first[i]["s"]) - float(second[i]["s"])) > 0.0001:
			same = false
	_report(same, "same_seed_same_run", "10 s replay identical=%s" % str(same))

func _check_bodies(world: Node3D) -> void:
	var rm: RideManager = world.find_child("RideManager", true, false) as RideManager
	if rm != null:
		rm.trip_phase = RideManager.Phase.RIDE_ACTIVE
		rm.phase_changed.emit(RideManager.Phase.RIDE_ACTIVE)
		await get_tree().physics_frame
	var bodies: Array[Node] = world.find_children("*", "AnimatableBody3D", true, false)
	var traffic_bodies: int = 0
	var layer_ok := true
	for node: Node in bodies:
		var body := node as AnimatableBody3D
		if body == null:
			continue
		if body.get_parent() != tm and body != tm:
			continue
		traffic_bodies += 1
		if body.collision_layer != 1:
			layer_ok = false
	_report(traffic_bodies == 8, "eight_animatable_bodies", "count=%d" % traffic_bodies)
	_report(layer_ok, "vehicles_on_layer_1_for_recoil", "all_layer_1=%s" % str(layer_ok))

func _check_exclusion_at_start() -> void:
	tm.set_seed(1)
	var fork_clear := true
	var dropoff_clear := true
	for v: Dictionary in tm.get_vehicles():
		if int(v["route_id"]) != RouteController.Route.DIRECT:
			continue
		var s: float = float(v["s"])
		if s < 25.0 or s > 190.0 - 25.0:
			fork_clear = false
		if absf(s - 190.0) < 12.0:
			dropoff_clear = false
	_report(fork_clear, "no_vehicle_within_25m_of_fork", "ok=%s" % str(fork_clear))
	_report(dropoff_clear, "no_vehicle_within_12m_of_dropoff", "ok=%s" % str(dropoff_clear))

func _check_gap_invariant_over_time() -> void:
	tm.set_seed(1)
	var worst := 999.0
	var violations := 0
	var samples := 0
	for tick: int in 80:
		for f: int in 30:
			tm.step(DT)
		var s := 0.0
		while s <= 170.0:
			var gap: float = tm.get_passable_gap(RouteController.Route.DIRECT, s, s + 20.0)
			samples += 1
			if gap < worst:
				worst = gap
			if gap < PASS_GAP:
				violations += 1
			s += 5.0
	_report(violations == 0, "market_always_has_a_passable_lane", "violations=%d of %d station samples, worst gap %.2f m" % [violations, samples, worst])

	tm.set_seed(1)
	var side_worst := 999.0
	var side_bad := 0
	for tick: int in 80:
		for f: int in 30:
			tm.step(DT)
		var s := 0.0
		while s <= 306.0:
			var gap: float = tm.get_passable_gap(RouteController.Route.SIDE, s, s + 20.0)
			if gap < side_worst:
				side_worst = gap
			if gap < PASS_GAP:
				side_bad += 1
			s += 5.0
	_report(side_bad == 0, "alternative_always_has_a_passable_lane", "violations=%d, worst gap %.2f m" % [side_bad, side_worst])

func _check_straight_line_cost() -> void:
	var run: Dictionary = _simulate(RouteController.Route.DIRECT, 0.0, false)
	var delay: float = float(run["time"]) - 190.0 / PLAYER_SPEED
	_report(delay >= 22.0 and delay <= 34.0, "market_straight_line_loses_22_to_34s", "time=%.2f s delay=%.2f s" % [float(run["time"]), delay])
	var alt: Dictionary = _simulate(RouteController.Route.SIDE, 0.0, false)
	var alt_delay: float = float(alt["time"]) - 325.956 / PLAYER_SPEED
	_report(alt_delay <= 1.5, "alternative_costs_almost_nothing", "time=%.2f s delay=%.2f s" % [float(alt["time"]), alt_delay])

func _check_weaving_pass() -> void:
	var run: Dictionary = _simulate(RouteController.Route.DIRECT, 0.0, true)
	var max_block: float = float(run["max_block"])
	var total: float = float(run["time"])
	_report(max_block <= 3.0, "weaving_player_never_parked_behind_a_vehicle", "longest continuous slow-down %.2f s" % max_block)
	_report(total <= 40.0, "weaving_player_clears_the_market_road", "market time %.2f s against %.2f s free" % [total, 190.0 / PLAYER_SPEED])

func _check_reset() -> void:
	var rm: RideManager = get_node_or_null("/root/SmokeTraffic/DrivingWorld/RideManager") as RideManager
	if rm == null:
		_report(false, "reset_returns_vehicles_to_start", "no RideManager")
		return
	tm.set_seed(3)
	for i: int in 300:
		tm.step(DT)
	rm.trip_phase = RideManager.Phase.WAITING_FOR_PICKUP
	rm.phase_changed.emit(RideManager.Phase.WAITING_FOR_PICKUP)
	var after: Array[Dictionary] = tm.get_vehicles()
	var start_ok := true
	for v: Dictionary in after:
		if int(v["route_id"]) == RouteController.Route.DIRECT:
			var s: float = float(v["s"])
			if s < 20.0 or s > 170.0:
				start_ok = false
	_report(start_ok, "reset_returns_vehicles_to_start", "ok=%s" % str(start_ok))

func _simulate(route_id: int, _unused: float, weave: bool) -> Dictionary:
	tm.set_seed(1)
	var length: float = tm.get_route_length(route_id)
	var lanes: Array = TrafficManager.LANE_OFFSETS[route_id]
	var player_s := 0.0
	var player_lat := 0.0
	var time := 0.0
	var block_run := 0.0
	var max_block := 0.0
	var guard := 0
	while player_s < length and guard < 60 * 120:
		guard += 1
		var speed := PLAYER_SPEED
		var nearest_gap := 999.0
		var cap_speed := PLAYER_SPEED
		if weave:
			var best_lane: float = float(lanes[0])
			var best_gap := -1.0
			for lane_v: Variant in lanes:
				var lane: float = float(lane_v)
				var gap: float = _gap_ahead(player_s, lane, route_id)
				if gap > best_gap:
					best_gap = gap
					best_lane = lane
			player_lat = best_lane
			nearest_gap = best_gap
		else:
			nearest_gap = _gap_ahead(player_s, player_lat, route_id)
		if nearest_gap < PASS_GAP:
			cap_speed = minf(3.2, _slow_speed(player_s, player_lat, route_id) + 1.5)
		if cap_speed < speed:
			speed = cap_speed
			block_run += DT
			if block_run > max_block:
				max_block = block_run
		else:
			block_run = 0.0
		player_s += speed * DT
		time += DT
		tm.step(DT)
	return {"time": time, "max_block": max_block}

func _slow_speed(player_s: float, player_lat: float, route_id: int) -> float:
	var best_gap := 999.0
	var speed := 8.0
	for v: Dictionary in tm.get_vehicles():
		if int(v["route_id"]) != route_id:
			continue
		if int(v["direction"]) <= 0:
			continue
		var ds: float = float(v["s"]) - player_s
		if ds <= 0.0 or ds > AHEAD:
			continue
		var lat_gap: float = absf(float(v["lateral"]) - player_lat)
		if lat_gap < best_gap:
			best_gap = lat_gap
			speed = float(v["speed"])
	return speed

func _gap_ahead(player_s: float, player_lat: float, route_id: int) -> float:
	var best := 999.0
	for v: Dictionary in tm.get_vehicles():
		if int(v["route_id"]) != route_id:
			continue
		if int(v["direction"]) <= 0:
			continue
		var ds: float = float(v["s"]) - player_s
		if ds <= 0.0 or ds > AHEAD:
			continue
		var lat_gap: float = absf(float(v["lateral"]) - player_lat)
		if lat_gap < best:
			best = lat_gap
	return best

func _report(ok: bool, check_name: String, detail: String) -> void:
	if ok:
		_passed += 1
	else:
		_failures += 1
	print("%s: %s (%s)" % ["PASS" if ok else "FAIL", check_name, detail])

func _finish() -> void:
	print("SUMMARY: %s (%d checks, %d failure(s))" % ["PASS" if _failures == 0 else "FAIL", _passed + _failures, _failures])
	get_tree().quit(0 if _failures == 0 else 1)
