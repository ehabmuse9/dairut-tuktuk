extends Node

const DRIVING_SCENE_PATH := "res://scenes/driving.tscn"
const DIRECT_EXPECTED_LEN := 190.0
const SIDE_EXPECTED_LEN := 325.956
const SIDE_LEN_TOLERANCE := 0.1
const WALL_LEFT_X := -7.5
const WALL_PROBE_Y := 1.25
const CLEARANCE_RADIUS := 2.5

var _passed := 0
var _failures := 0

func _ready() -> void:
	var packed := load(DRIVING_SCENE_PATH) as PackedScene
	if packed == null:
		_report(false, "load_driving_scene", "Could not load %s" % DRIVING_SCENE_PATH)
		get_tree().quit(1)
		return

	var world := packed.instantiate()
	add_child(world)

	# Wait for physics server to flush newly created/split StaticBody3D shapes.
	await get_tree().physics_frame
	await get_tree().physics_frame

	_check_route_lengths()

	var space := (world as Node3D).get_world_3d().direct_space_state
	_check_wall_left_gaps(space)
	_check_side_centerline(space)

	print("SUMMARY: %s (%d checks, %d failure(s))" % ["PASS" if _failures == 0 else "FAIL", _passed + _failures, _failures])
	get_tree().quit(0 if _failures == 0 else 1)

func _check_route_lengths() -> void:
	var direct_len := ForkGeometry.measure_polyline(ForkGeometry.DIRECT_ROUTE)
	_report(
		is_equal_approx(direct_len, DIRECT_EXPECTED_LEN),
		"direct_route_length",
		"got %.4f m (expected %.1f m)" % [direct_len, DIRECT_EXPECTED_LEN]
	)

	var side_len := ForkGeometry.measure_polyline(ForkGeometry.SIDE_ROUTE)
	_report(
		absf(side_len - SIDE_EXPECTED_LEN) <= SIDE_LEN_TOLERANCE,
		"side_route_length",
		"got %.4f m (expected %.2f +/- %.2f m)" % [side_len, SIDE_EXPECTED_LEN, SIDE_LEN_TOLERANCE]
	)

func _check_wall_left_gaps(space: PhysicsDirectSpaceState3D) -> void:
	for probe: Dictionary in [
		{"z": -105.0, "expect_wall": false, "label": "wall_left_gap1_z_-105_open"},
		{"z": -290.0, "expect_wall": false, "label": "wall_left_gap2_z_-290_open"},
		{"z": -99.0, "expect_wall": true, "label": "wall_left_north_of_gap1_z_-99_solid"},
		{"z": -116.0, "expect_wall": true, "label": "wall_left_south_of_gap1_z_-116_solid"},
		{"z": -200.0, "expect_wall": true, "label": "wall_left_mid_z_-200_solid"},
		{"z": -305.0, "expect_wall": true, "label": "wall_left_south_of_gap2_z_-305_solid"},
	]:
		var z: float = probe["z"]
		var expect_wall: bool = probe["expect_wall"]
		var label: String = probe["label"]

		var q := PhysicsRayQueryParameters3D.create(
			Vector3(WALL_LEFT_X + 0.7, WALL_PROBE_Y, z),
			Vector3(WALL_LEFT_X - 0.7, WALL_PROBE_Y, z)
		)
		q.collide_with_bodies = true
		q.collide_with_areas = false
		var hit := space.intersect_ray(q)
		var has_wall := not hit.is_empty()
		var detail: String = "hit=%s" % (str(hit.get("collider", "")) if has_wall else "none")
		_report(has_wall == expect_wall, label, detail)

func _check_side_centerline(space: PhysicsDirectSpaceState3D) -> void:
	var pts := ForkGeometry.SIDE_ROUTE
	var samples: Array[Vector3] = []
	for p in pts:
		samples.append(p)
	for i in pts.size() - 1:
		var a := pts[i]
		var b := pts[i + 1]
		var seg_len := a.distance_to(b)
		var steps := maxi(1, int(ceil(seg_len / 2.0)))
		for k in range(1, steps):
			samples.append(a.lerp(b, float(k) / float(steps)))

	var ground_ok := true
	var ground_detail: String = "all %d samples hit ground at y=0" % samples.size()
	for p in samples:
		var rq := PhysicsRayQueryParameters3D.create(
			Vector3(p.x, 2.0, p.z),
			Vector3(p.x, -2.0, p.z)
		)
		rq.collide_with_bodies = true
		rq.collide_with_areas = false
		var hit := space.intersect_ray(rq)
		if hit.is_empty():
			ground_ok = false
			ground_detail = "missing ground at (%.2f, %.2f)" % [p.x, p.z]
			break
		var hit_y: float = (hit["position"] as Vector3).y
		if absf(hit_y) > 0.05 or not (hit["collider"] is StaticBody3D):
			ground_ok = false
			ground_detail = "bad ground at (%.2f, %.2f): y=%.3f collider=%s" % [p.x, p.z, hit_y, str(hit["collider"])]
			break
	_report(ground_ok, "side_centerline_ground", ground_detail)

	# Vertical cylinder radius 2.5 m spanning y in [0.2, 2.2] avoids hitting flat ground at y = 0.
	var cyl := CylinderShape3D.new()
	cyl.radius = CLEARANCE_RADIUS
	cyl.height = 2.0

	var clear_ok := true
	var clear_detail: String = "all %d samples clear within %.1f m" % [samples.size(), CLEARANCE_RADIUS]
	for p in samples:
		var sq := PhysicsShapeQueryParameters3D.new()
		sq.shape = cyl
		sq.transform = Transform3D(Basis.IDENTITY, Vector3(p.x, 1.2, p.z))
		sq.collide_with_bodies = true
		sq.collide_with_areas = false
		var hits := space.intersect_shape(sq, 8)
		for h: Dictionary in hits:
			var col: Object = h.get("collider") as Object
			if col is StaticBody3D:
				var body: StaticBody3D = col as StaticBody3D
				clear_ok = false
				clear_detail = "blocked at (%.2f, %.2f) by %s" % [p.x, p.z, body.name]
				break
		if not clear_ok:
			break
	_report(clear_ok, "side_centerline_clearance", clear_detail)

func _report(ok: bool, check_name: String, detail: String) -> void:
	if ok:
		_passed += 1
	else:
		_failures += 1
	print("%s: %s (%s)" % ["PASS" if ok else "FAIL", check_name, detail])
