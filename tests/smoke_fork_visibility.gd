extends Node

## Headless suite for T04 part A: the fork has to be readable from the driver's
## seat before the choice, the junction mouth has to be physically open, the
## route must stay unlocked while the tuktuk is inside the mouth, and both
## branches must be drivable ground.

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

	var trip_phase: int = Phase.RIDE_ACTIVE
	var is_modal: bool = false

	func set_phase(next_phase: int) -> void:
		trip_phase = next_phase
		phase_changed.emit(next_phase)

const DRIVING_SCENE_PATH := "res://scenes/driving.tscn"
const WALL_LEFT_X := -7.5
const WALL_PROBE_Y := 1.25
const MOUTH_MIN_WIDTH := 5.0
const GANTRY_TOLERANCE := 2.5
const ANGLE_TOLERANCE_DEG := 3.0

var _passed: int = 0
var _failures: int = 0

func _ready() -> void:
	_run()

func _run() -> void:
	var packed := load(DRIVING_SCENE_PATH) as PackedScene
	if packed == null:
		_report(false, "load_driving_scene", "could not load %s" % DRIVING_SCENE_PATH)
		_finish()
		return
	_report(true, "load_driving_scene", "ok")

	var world: Node3D = packed.instantiate()
	add_child(world)
	await get_tree().physics_frame
	await get_tree().physics_frame

	_check_gantry(world)
	_check_mouth_open(world)
	_check_ground_under_routes(world)
	_check_side_departure_angle()
	await _check_lock_semantics()

	_finish()

func _check_gantry(world: Node3D) -> void:
	var gantry: Node3D = world.find_child("ForkGantry", true, false) as Node3D
	_report(gantry != null, "advance_gantry_exists", "found=%s" % str(gantry != null))
	if gantry == null:
		return
	# Owner's number: the gantry stands 60 m before the split (z = -45.0), which is
	# 4.3 s at the tuktuk's 14 m/s top speed. Literal on purpose: a test that reads
	# the constant cannot catch the constant being shortened.
	var expected_z: float = -45.0
	var beam_z: float = _gantry_beam_z(gantry)
	var dz: float = absf(beam_z - expected_z)
	_report(
		dz <= GANTRY_TOLERANCE,
		"advance_gantry_40m_before_split",
		"gantry_z=%.2f expected_z=%.2f delta=%.2f m (tolerance %.1f)" % [
			beam_z, expected_z, dz, GANTRY_TOLERANCE
		]
	)

	var top_speed := 14.0
	var warning_seconds: float = ForkGeometry.ADVANCE_WARNING_DISTANCE / top_speed
	_report(
		warning_seconds >= 4.2,
		"warning_gives_4s_at_top_speed",
		"%.2f s at %.1f m/s over %.1f m" % [warning_seconds, top_speed, ForkGeometry.ADVANCE_WARNING_DISTANCE]
	)

	var labels: String = _collect_label_text(gantry)
	_report(
		labels.contains("326") and labels.contains("190"),
		"gantry_shows_real_distances",
		"labels=%s" % labels.replace("\n", " ")
	)

	var signage: Node = world.find_child("SplitMouthSignage", true, false)
	_report(signage != null, "mouth_signage_exists", "found=%s" % str(signage != null))
	var arrows: Node = world.find_child("PaintedRoadArrows", true, false)
	_report(arrows != null, "painted_road_arrows_exist", "found=%s" % str(arrows != null))

func _gantry_beam_z(gantry: Node3D) -> float:
	var best: float = 0.0
	for child: Node in gantry.get_children():
		var node3d: Node3D = child as Node3D
		if node3d == null:
			continue
		if absf(node3d.position.z) > absf(best):
			best = node3d.position.z
	return best

func _collect_label_text(root: Node) -> String:
	var out: String = ""
	for node: Node in root.find_children("*", "Label3D", true, false):
		var label: Label3D = node as Label3D
		out += label.text + " | "
	return out

func _check_mouth_open(world: Node3D) -> void:
	var mouth_width: float = absf(ForkGeometry.GAP_1_END_Z - ForkGeometry.GAP_1_START_Z)
	_report(
		mouth_width >= MOUTH_MIN_WIDTH,
		"junction_mouth_at_least_5m",
		"width=%.2f m (min %.1f)" % [mouth_width, MOUTH_MIN_WIDTH]
	)

	var space: PhysicsDirectSpaceState3D = world.get_world_3d().direct_space_state
	for probe: Dictionary in [
		{"z": -105.0, "expect_wall": false, "label": "mouth_center_open"},
		{"z": -100.5, "expect_wall": false, "label": "mouth_north_edge_open"},
		{"z": -113.5, "expect_wall": false, "label": "mouth_south_edge_open"},
		{"z": -98.0, "expect_wall": true, "label": "wall_before_mouth_solid"},
		{"z": -118.0, "expect_wall": true, "label": "wall_after_mouth_solid"},
	]:
		var z: float = probe["z"]
		var q := PhysicsRayQueryParameters3D.create(
			Vector3(WALL_LEFT_X + 0.7, WALL_PROBE_Y, z),
			Vector3(WALL_LEFT_X - 0.7, WALL_PROBE_Y, z)
		)
		q.collide_with_bodies = true
		q.collide_with_areas = false
		var hit: Dictionary = space.intersect_ray(q)
		var has_wall: bool = not hit.is_empty()
		_report(has_wall == bool(probe["expect_wall"]), String(probe["label"]), "wall=%s" % str(has_wall))

func _check_ground_under_routes(world: Node3D) -> void:
	var space: PhysicsDirectSpaceState3D = world.get_world_3d().direct_space_state
	var direct_misses: int = _count_ground_misses(space, ForkGeometry.DIRECT_ROUTE)
	var side_misses: int = _count_ground_misses(space, ForkGeometry.SIDE_ROUTE)
	_report(direct_misses == 0, "ground_under_direct_route", "misses=%d of %d samples" % [direct_misses, _sample_count(ForkGeometry.DIRECT_ROUTE)])
	_report(side_misses == 0, "ground_under_side_route", "misses=%d of %d samples" % [side_misses, _sample_count(ForkGeometry.SIDE_ROUTE)])


func _sample_count(route: Array[Vector3]) -> int:
	return (route.size() - 1) * 5 + 1

func _count_ground_misses(space: PhysicsDirectSpaceState3D, route: Array[Vector3]) -> int:
	var misses: int = 0
	var samples: Array[Vector3] = _resample(route, 5)
	for p: Vector3 in samples:
		var q := PhysicsRayQueryParameters3D.create(Vector3(p.x, 6.0, p.z), Vector3(p.x, -6.0, p.z))
		q.collide_with_bodies = true
		q.collide_with_areas = false
		if space.intersect_ray(q).is_empty():
			misses += 1
	return misses

func _resample(route: Array[Vector3], per_segment: int) -> Array[Vector3]:
	var out: Array[Vector3] = []
	for i: int in route.size() - 1:
		for s: int in per_segment:
			out.append(route[i].lerp(route[i + 1], float(s) / float(per_segment)))
	out.append(route[route.size() - 1])
	return out

func _check_side_departure_angle() -> void:
	var a: Vector3 = ForkGeometry.SIDE_ROUTE[0]
	var b: Vector3 = ForkGeometry.SIDE_ROUTE[1]
	var dir: Vector3 = (b - a).normalized()
	var straight := Vector3(0.0, 0.0, -1.0)
	var angle: float = rad_to_deg(acos(clampf(dir.dot(straight), -1.0, 1.0)))
	_report(
		absf(angle - 80.0) <= ANGLE_TOLERANCE_DEG,
		"side_departs_at_80_degrees",
		"angle=%.2f deg (target 80.0 +/- %.1f)" % [angle, ANGLE_TOLERANCE_DEG]
	)

func _check_lock_semantics() -> void:
	# Inside the open mouth the player must still be free to choose.
	var unlocked: Dictionary = await _lock_state_at(Vector3(-8.0, 0.0, -107.0))
	_report(
		not bool(unlocked["locked"]),
		"mouth_inside_stays_unlocked",
		"route=%s locked=%s" % [String(unlocked["route"]), str(unlocked["locked"])]
	)

	var direct: Dictionary = await _lock_state_at(Vector3(0.0, 0.0, -130.0))
	_report(
		bool(direct["locked"]) and int(direct["route_id"]) == RouteController.Route.DIRECT,
		"locks_direct_after_mouth",
		"route=%s locked=%s" % [String(direct["route"]), str(direct["locked"])]
	)

	var side: Dictionary = await _lock_state_at(Vector3(-40.0, 0.0, -112.0))
	_report(
		bool(side["locked"]) and int(side["route_id"]) == RouteController.Route.SIDE,
		"locks_side_after_leaving_left",
		"route=%s locked=%s" % [String(side["route"]), str(side["locked"])]
	)

func _lock_state_at(pos: Vector3) -> Dictionary:
	var world: Node3D = Node3D.new()
	world.name = "LockWorld"
	add_child(world)

	var rm: MockRideManager = MockRideManager.new()
	rm.name = "RideManager"
	world.add_child(rm)

	var player: Node3D = Node3D.new()
	player.name = "Tuktuk"
	player.position = pos
	world.add_child(player)

	var rc: RouteController = RouteController.new()
	rc.name = "RouteController"
	rc.ride_manager_path = NodePath("../RideManager")
	rc.player_path = NodePath("../Tuktuk")
	rc.rival_tuktuk_path = NodePath("")
	world.add_child(rc)

	await get_tree().physics_frame
	await get_tree().physics_frame
	await get_tree().physics_frame

	var result: Dictionary = {
		"locked": rc.is_route_locked,
		"route": rc.get_selected_route_name(),
		"route_id": rc.selected_route,
	}
	world.queue_free()
	await get_tree().process_frame
	return result

func _report(ok: bool, check_name: String, detail: String) -> void:
	if ok:
		_passed += 1
	else:
		_failures += 1
	print("%s: %s (%s)" % ["PASS" if ok else "FAIL", check_name, detail])

func _finish() -> void:
	print("SUMMARY: %s (%d checks, %d failure(s))" % ["PASS" if _failures == 0 else "FAIL", _passed + _failures, _failures])
	get_tree().quit(0 if _failures == 0 else 1)
