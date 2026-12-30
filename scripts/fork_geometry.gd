class_name ForkGeometry
extends Node3D

## Part 1 of T04: builds the side-loop fork geometry from primitives,
## splits WallLeft to open the two junction mouths, and verifies/extends
## GroundBody to cover the side corridor.

const DIRECT_ROUTE: Array[Vector3] = [
	Vector3(0.0, 0.0, -105.0),
	Vector3(0.0, 0.0, -205.0),
]

const SIDE_ROUTE: Array[Vector3] = [
	Vector3(0.0, 0.0, -105.0),
	Vector3(-15.0, 0.0, -115.0),
	Vector3(-34.0, 0.0, -140.0),
	Vector3(-34.0, 0.0, -170.0),
	Vector3(-15.0, 0.0, -195.0),
	Vector3(0.0, 0.0, -205.0),
]

const SIDE_ROAD_WIDTH := 6.0
const SIDE_ROAD_HEIGHT := 0.2
const SIDE_ROAD_CENTER_Y := -0.1

const WALL_OFFSET := 3.4
const WALL_HEIGHT := 2.5
const WALL_THICKNESS := 0.3
const WALL_MOUTH_OMIT_LENGTH := 12.0

const GAP_1_START_Z := -104.0
const GAP_1_END_Z := -116.0
const GAP_2_START_Z := -194.0
const GAP_2_END_Z := -206.0
const WALL_LEFT_X := -7.5

const GROUND_REQ_MIN_X := -38.0
const GROUND_REQ_MAX_X := 7.5
const GROUND_REQ_MIN_Z := -210.0
const GROUND_REQ_MAX_Z := -100.0
const GROUND_HEIGHT_TOLERANCE := 0.1
const GROUND_RECT_EPS := 0.01

@export var wall_left_path: NodePath = ^"../Street/RoadBoundary/WallLeft"
@export var ground_body_path: NodePath = ^"../GroundBody"

func _ready() -> void:
	_split_wall_left()
	_ensure_ground_coverage()
	_build_side_road()
	_build_side_markings()
	_build_side_walls()
	_build_gantry()
	_build_route_pads()

static func measure_polyline(points: Array[Vector3]) -> float:
	var total := 0.0
	for i in points.size() - 1:
		total += points[i].distance_to(points[i + 1])
	return total

func _split_wall_left() -> void:
	var wall_left := get_node_or_null(wall_left_path) as CollisionShape3D
	if wall_left == null and get_parent() != null:
		wall_left = get_parent().find_child("WallLeft", true, false) as CollisionShape3D
	if wall_left == null:
		push_error("ForkGeometry: WallLeft not found at %s" % wall_left_path)
		return

	var road_boundary := wall_left.get_parent() as StaticBody3D
	if road_boundary == null:
		push_error("ForkGeometry: WallLeft parent is not a StaticBody3D")
		return

	if not (wall_left.shape is BoxShape3D):
		var found_type := "null" if wall_left.shape == null else wall_left.shape.get_class()
		push_error("ForkGeometry: WallLeft shape is not a BoxShape3D (got %s); leaving WallLeft untouched" % found_type)
		return

	var orig_box := wall_left.shape as BoxShape3D
	var cs_pos := wall_left.global_position
	var wall_x := cs_pos.x
	var wall_y := cs_pos.y
	var thickness := orig_box.size.x
	var height := orig_box.size.y
	var z_max := cs_pos.z + orig_box.size.z * 0.5
	var z_min := cs_pos.z - orig_box.size.z * 0.5

	# Disable WallLeft without mutating its BoxShape3D, which is shared with WallRight.
	wall_left.disabled = true

	var segments := [
		{"name": "WallLeftNorth", "z_hi": z_max, "z_lo": GAP_1_START_Z},
		{"name": "WallLeftMiddle", "z_hi": GAP_1_END_Z, "z_lo": GAP_2_START_Z},
		{"name": "WallLeftSouth", "z_hi": GAP_2_END_Z, "z_lo": z_min},
	]

	for seg in segments:
		var z_hi: float = seg["z_hi"]
		var z_lo: float = seg["z_lo"]
		var seg_len := z_hi - z_lo
		if seg_len <= 0.0:
			continue
		var center_z := (z_hi + z_lo) * 0.5
		_add_split_wall_segment(road_boundary, seg["name"], wall_x, wall_y, center_z, thickness, height, seg_len)

func _add_split_wall_segment(
	road_boundary: StaticBody3D,
	base_name: String,
	wall_x: float,
	wall_y: float,
	center_z: float,
	thickness: float,
	height: float,
	seg_len: float
) -> void:
	# Reproduce the full original width (inner face at x = -4.5, outer face at x = -10.5)
	# while keeping the centre core at WALL_THICKNESS so cross-wall ray probes starting
	# inside the 6 m body still hit it instead of being ignored as inside hits.
	if thickness <= WALL_THICKNESS:
		_create_wall_collision_box(road_boundary, base_name, Vector3(thickness, height, seg_len), Vector3(wall_x, wall_y, center_z))
		return

	var half_thick := thickness * 0.5
	var half_core := WALL_THICKNESS * 0.5
	var side_thickness := half_thick - half_core
	var side_offset := half_core + side_thickness * 0.5

	_create_wall_collision_box(road_boundary, base_name, Vector3(WALL_THICKNESS, height, seg_len), Vector3(wall_x, wall_y, center_z))
	_create_wall_collision_box(road_boundary, "%sInner" % base_name, Vector3(side_thickness, height, seg_len), Vector3(wall_x + side_offset, wall_y, center_z))
	_create_wall_collision_box(road_boundary, "%sOuter" % base_name, Vector3(side_thickness, height, seg_len), Vector3(wall_x - side_offset, wall_y, center_z))

func _create_wall_collision_box(
	parent: StaticBody3D,
	node_name: String,
	size: Vector3,
	world_center: Vector3
) -> void:
	var shape := BoxShape3D.new()
	shape.size = size

	var cs := CollisionShape3D.new()
	cs.name = node_name
	cs.shape = shape
	cs.position = parent.to_local(world_center)
	parent.add_child(cs)

func _ensure_ground_coverage() -> void:
	var ground_body := get_node_or_null(ground_body_path) as StaticBody3D
	if ground_body == null and get_parent() != null:
		ground_body = get_parent().find_child("GroundBody", true, false) as StaticBody3D
	if ground_body == null:
		push_error("ForkGeometry: GroundBody not found at %s" % ground_body_path)
		return

	var uncovered: Array[Rect2] = [
		Rect2(
			GROUND_REQ_MIN_X,
			GROUND_REQ_MIN_Z,
			GROUND_REQ_MAX_X - GROUND_REQ_MIN_X,
			GROUND_REQ_MAX_Z - GROUND_REQ_MIN_Z
		),
	]

	for child in ground_body.get_children():
		if not (child is CollisionShape3D):
			continue
		var cs := child as CollisionShape3D
		if cs.disabled or not (cs.shape is BoxShape3D):
			continue
		var box := cs.shape as BoxShape3D
		var p := cs.global_position
		var top_y := p.y + box.size.y * 0.5
		if absf(top_y) > GROUND_HEIGHT_TOLERANCE:
			continue

		var existing_rect := Rect2(
			p.x - box.size.x * 0.5,
			p.z - box.size.z * 0.5,
			box.size.x,
			box.size.z
		)

		var next_uncovered: Array[Rect2] = []
		for rect in uncovered:
			next_uncovered.append_array(_subtract_rect_xz(rect, existing_rect))
		uncovered = next_uncovered
		if uncovered.is_empty():
			return

	var ext_height := 0.4
	for i in uncovered.size():
		var rect := uncovered[i]
		var ext_box := BoxShape3D.new()
		ext_box.size = Vector3(rect.size.x, ext_height, rect.size.y)

		var ext_cs := CollisionShape3D.new()
		ext_cs.name = "SideCorridorGroundExt" if i == 0 else "SideCorridorGroundExt_%d" % i
		ext_cs.shape = ext_box
		# Top flush at y = 0.0 so driving feel is unchanged.
		ext_cs.position = ground_body.to_local(
			Vector3(
				rect.position.x + rect.size.x * 0.5,
				-ext_height * 0.5,
				rect.position.y + rect.size.y * 0.5
			)
		)
		ground_body.add_child(ext_cs)

func _subtract_rect_xz(a: Rect2, b: Rect2) -> Array[Rect2]:
	var ax0 := a.position.x
	var ax1 := a.end.x
	var az0 := a.position.y
	var az1 := a.end.y

	var ix0 := maxf(ax0, b.position.x)
	var ix1 := minf(ax1, b.end.x)
	var iz0 := maxf(az0, b.position.y)
	var iz1 := minf(az1, b.end.y)

	if ix1 <= ix0 or iz1 <= iz0:
		return [a]

	var result: Array[Rect2] = []
	if ix0 - ax0 > GROUND_RECT_EPS:
		result.append(Rect2(ax0, az0, ix0 - ax0, az1 - az0))
	if ax1 - ix1 > GROUND_RECT_EPS:
		result.append(Rect2(ix1, az0, ax1 - ix1, az1 - az0))
	if iz0 - az0 > GROUND_RECT_EPS and ix1 - ix0 > GROUND_RECT_EPS:
		result.append(Rect2(ix0, az0, ix1 - ix0, iz0 - az0))
	if az1 - iz1 > GROUND_RECT_EPS and ix1 - ix0 > GROUND_RECT_EPS:
		result.append(Rect2(ix0, iz1, ix1 - ix0, az1 - iz1))
	return result

func _build_side_road() -> void:
	var road_root := Node3D.new()
	road_root.name = "SideRoad"
	add_child(road_root)

	var road_mat := StandardMaterial3D.new()
	road_mat.albedo_color = Color(0.2, 0.21, 0.23)
	road_mat.roughness = 0.95

	for i in SIDE_ROUTE.size() - 1:
		var a := SIDE_ROUTE[i]
		var b := SIDE_ROUTE[i + 1]
		var seg_len := a.distance_to(b)
		var mesh := BoxMesh.new()
		mesh.size = Vector3(SIDE_ROAD_WIDTH, SIDE_ROAD_HEIGHT, seg_len)
		mesh.material = road_mat

		var inst := MeshInstance3D.new()
		inst.name = "RoadSeg_%d" % i
		inst.mesh = mesh
		inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		inst.transform = _segment_transform(a, b, SIDE_ROAD_CENTER_Y)
		road_root.add_child(inst)

	# Circular discs seal the outer curve at interior corners without protruding corners.
	var disc_mesh := CylinderMesh.new()
	disc_mesh.top_radius = SIDE_ROAD_WIDTH * 0.5
	disc_mesh.bottom_radius = SIDE_ROAD_WIDTH * 0.5
	disc_mesh.height = SIDE_ROAD_HEIGHT
	disc_mesh.radial_segments = 16
	disc_mesh.material = road_mat

	for i in range(1, SIDE_ROUTE.size() - 1):
		var disc := MeshInstance3D.new()
		disc.name = "RoadJoint_%d" % i
		disc.mesh = disc_mesh
		disc.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		# Drop by 1 mm to avoid Z-fighting with the straight segments.
		disc.position = Vector3(SIDE_ROUTE[i].x, SIDE_ROAD_CENTER_Y - 0.001, SIDE_ROUTE[i].z)
		road_root.add_child(disc)

func _build_side_markings() -> void:
	var markings := Node3D.new()
	markings.name = "SideRoadMarkings"
	add_child(markings)

	var edge_mat := StandardMaterial3D.new()
	edge_mat.albedo_color = Color(0.86, 0.86, 0.82)
	edge_mat.roughness = 0.9

	var edge_offset := SIDE_ROAD_WIDTH * 0.5 - 0.28 # 2.72 m from center, matching main road margin.
	for i in SIDE_ROUTE.size() - 1:
		var a := SIDE_ROUTE[i]
		var b := SIDE_ROUTE[i + 1]
		var seg_len := a.distance_to(b)
		var dir := (b - a).normalized()
		var right := dir.cross(Vector3.UP).normalized()

		var edge_mesh := BoxMesh.new()
		edge_mesh.size = Vector3(0.14, 0.02, seg_len)
		edge_mesh.material = edge_mat

		for side: float in [-1.0, 1.0]:
			var inst := MeshInstance3D.new()
			inst.mesh = edge_mesh
			inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var offset := right * (side * edge_offset)
			inst.transform = _segment_transform(a + offset, b + offset, 0.01)
			markings.add_child(inst)

	var dash_mat := StandardMaterial3D.new()
	dash_mat.albedo_color = Color(0.9, 0.88, 0.78)
	dash_mat.roughness = 0.9

	var dash_mesh := BoxMesh.new()
	dash_mesh.size = Vector3(0.15, 0.02, 3.0)
	dash_mesh.material = dash_mat

	var total_len := measure_polyline(SIDE_ROUTE)
	var s := 5.0
	while s < total_len - 3.0:
		var sample := _sample_polyline(SIDE_ROUTE, s)
		var pos: Vector3 = sample["pos"]
		var dir: Vector3 = sample["dir"]
		var dash := MeshInstance3D.new()
		dash.mesh = dash_mesh
		dash.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		dash.transform = Transform3D(_basis_along(dir), Vector3(pos.x, 0.01, pos.z))
		markings.add_child(dash)
		s += 10.0

func _build_side_walls() -> void:
	var walls := Node3D.new()
	walls.name = "SideRoadWalls"
	add_child(walls)

	var wall_mat := StandardMaterial3D.new()
	wall_mat.albedo_color = Color(0.58, 0.56, 0.52)
	wall_mat.roughness = 0.92

	var n := SIDE_ROUTE.size()
	var seg_dirs: Array[Vector3] = []
	var seg_rights: Array[Vector3] = []
	for i in n - 1:
		var d := (SIDE_ROUTE[i + 1] - SIDE_ROUTE[i]).normalized()
		seg_dirs.append(d)
		seg_rights.append(d.cross(Vector3.UP).normalized())

	# Trim the first 12 m and last 12 m so both junction mouths are open.
	var start_pt := SIDE_ROUTE[0] + seg_dirs[0] * WALL_MOUTH_OMIT_LENGTH
	var end_pt := SIDE_ROUTE[n - 1] - seg_dirs[n - 2] * WALL_MOUTH_OMIT_LENGTH

	var left_pts: Array[Vector3] = [start_pt - seg_rights[0] * WALL_OFFSET]
	var right_pts: Array[Vector3] = [start_pt + seg_rights[0] * WALL_OFFSET]

	for i in range(1, n - 1):
		var v := SIDE_ROUTE[i]
		left_pts.append(
			_intersect_lines_xz(
				v - seg_rights[i - 1] * WALL_OFFSET, seg_dirs[i - 1],
				v - seg_rights[i] * WALL_OFFSET, seg_dirs[i]
			)
		)
		right_pts.append(
			_intersect_lines_xz(
				v + seg_rights[i - 1] * WALL_OFFSET, seg_dirs[i - 1],
				v + seg_rights[i] * WALL_OFFSET, seg_dirs[i]
			)
		)

	left_pts.append(end_pt - seg_rights[n - 2] * WALL_OFFSET)
	right_pts.append(end_pt + seg_rights[n - 2] * WALL_OFFSET)

	for i in left_pts.size() - 1:
		_add_wall_segment(walls, "OuterWall_%d" % i, left_pts[i], left_pts[i + 1], wall_mat, WALL_THICKNESS)
		_add_wall_segment(walls, "InnerWall_%d" % i, right_pts[i], right_pts[i + 1], wall_mat, WALL_THICKNESS)

	# Flared wall pieces connecting the open mouth ends to WallLeft's gap ends.
	_add_wall_segment(walls, "FlareSplitOuter", left_pts[0], Vector3(WALL_LEFT_X, 0.0, GAP_1_START_Z), wall_mat, 0.0)
	_add_wall_segment(walls, "FlareSplitInner", right_pts[0], Vector3(WALL_LEFT_X, 0.0, GAP_1_END_Z), wall_mat, 0.0)
	_add_wall_segment(walls, "FlareRejoinInner", right_pts[right_pts.size() - 1], Vector3(WALL_LEFT_X, 0.0, GAP_2_START_Z), wall_mat, 0.0)
	_add_wall_segment(walls, "FlareRejoinOuter", left_pts[left_pts.size() - 1], Vector3(WALL_LEFT_X, 0.0, GAP_2_END_Z), wall_mat, 0.0)

func _add_wall_segment(parent: Node3D, node_name: String, a: Vector3, b: Vector3, mat: Material, end_pad: float) -> void:
	var seg_len := a.distance_to(b) + end_pad
	if seg_len <= 0.01:
		return

	var body := StaticBody3D.new()
	body.name = node_name
	body.transform = _segment_transform(a, b, WALL_HEIGHT * 0.5)

	var shape := BoxShape3D.new()
	shape.size = Vector3(WALL_THICKNESS, WALL_HEIGHT, seg_len)
	var cs := CollisionShape3D.new()
	cs.shape = shape
	body.add_child(cs)

	var mesh := BoxMesh.new()
	mesh.size = shape.size
	mesh.material = mat
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	body.add_child(mi)

	parent.add_child(body)

func _build_gantry() -> void:
	var gantry := Node3D.new()
	gantry.name = "ForkGantry"
	add_child(gantry)

	var frame_mat := StandardMaterial3D.new()
	frame_mat.albedo_color = Color(0.24, 0.26, 0.29)
	frame_mat.roughness = 0.72

	var pillar_mesh := BoxMesh.new()
	pillar_mesh.size = Vector3(0.32, 5.8, 0.32)
	pillar_mesh.material = frame_mat

	var gantry_z := GAP_1_START_Z
	for side: float in [-1.0, 1.0]:
		var pillar := MeshInstance3D.new()
		pillar.mesh = pillar_mesh
		pillar.position = Vector3(side * 7.25, 2.9, gantry_z)
		gantry.add_child(pillar)

	var beam_mesh := BoxMesh.new()
	beam_mesh.size = Vector3(15.2, 0.4, 0.36)
	beam_mesh.material = frame_mat
	var beam := MeshInstance3D.new()
	beam.mesh = beam_mesh
	beam.position = Vector3(0.0, 5.6, gantry_z)
	gantry.add_child(beam)

	# Visual sign boards matching the two route pad colors.
	var direct_mat := StandardMaterial3D.new()
	direct_mat.albedo_color = Color(0.18, 0.68, 0.42)
	direct_mat.roughness = 0.6
	var direct_board_mesh := BoxMesh.new()
	direct_board_mesh.size = Vector3(3.4, 1.1, 0.14)
	direct_board_mesh.material = direct_mat
	var direct_board := MeshInstance3D.new()
	direct_board.name = "DirectSignPanel"
	direct_board.mesh = direct_board_mesh
	direct_board.position = Vector3(1.8, 5.1, gantry_z + 0.24)
	gantry.add_child(direct_board)

	var side_mat := StandardMaterial3D.new()
	side_mat.albedo_color = Color(0.9, 0.56, 0.16)
	side_mat.roughness = 0.6
	var side_board_mesh := BoxMesh.new()
	side_board_mesh.size = Vector3(3.4, 1.1, 0.14)
	side_board_mesh.material = side_mat
	var side_board := MeshInstance3D.new()
	side_board.name = "SideSignPanel"
	side_board.mesh = side_board_mesh
	side_board.position = Vector3(-2.6, 5.1, gantry_z + 0.24)
	gantry.add_child(side_board)

func _build_route_pads() -> void:
	var pads := Node3D.new()
	pads.name = "RoutePads"
	add_child(pads)

	var direct_mat := StandardMaterial3D.new()
	direct_mat.albedo_color = Color(0.18, 0.68, 0.42)
	direct_mat.roughness = 0.85
	var direct_mesh := BoxMesh.new()
	direct_mesh.size = Vector3(4.5, 0.016, 4.0)
	direct_mesh.material = direct_mat
	var direct_pad := MeshInstance3D.new()
	direct_pad.name = "DirectRoutePad"
	direct_pad.mesh = direct_mesh
	direct_pad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	direct_pad.position = Vector3(0.0, 0.008, -110.0)
	pads.add_child(direct_pad)

	var side_sample := _sample_polyline(SIDE_ROUTE, 10.5)
	var side_pos: Vector3 = side_sample["pos"]
	var side_dir: Vector3 = side_sample["dir"]

	var side_mat := StandardMaterial3D.new()
	side_mat.albedo_color = Color(0.9, 0.56, 0.16)
	side_mat.roughness = 0.85
	var side_mesh := BoxMesh.new()
	side_mesh.size = Vector3(4.2, 0.016, 4.0)
	side_mesh.material = side_mat
	var side_pad := MeshInstance3D.new()
	side_pad.name = "SideRoutePad"
	side_pad.mesh = side_mesh
	side_pad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	side_pad.transform = Transform3D(_basis_along(side_dir), Vector3(side_pos.x, 0.008, side_pos.z))
	pads.add_child(side_pad)

func _basis_along(dir: Vector3) -> Basis:
	var forward := Vector3(dir.x, 0.0, dir.z).normalized()
	var back := -forward
	var right := forward.cross(Vector3.UP).normalized()
	return Basis(right, Vector3.UP, back)

func _segment_transform(a: Vector3, b: Vector3, center_y: float) -> Transform3D:
	var mid := (a + b) * 0.5
	mid.y = center_y
	return Transform3D(_basis_along(b - a), mid)

func _sample_polyline(points: Array[Vector3], dist: float) -> Dictionary:
	var rem := dist
	for i in points.size() - 1:
		var a := points[i]
		var b := points[i + 1]
		var seg_len := a.distance_to(b)
		if rem <= seg_len or i == points.size() - 2:
			var t := clampf(rem / maxf(seg_len, 0.0001), 0.0, 1.0)
			return {"pos": a.lerp(b, t), "dir": (b - a).normalized()}
		rem -= seg_len
	return {"pos": points[0], "dir": Vector3(0.0, 0.0, -1.0)}

func _intersect_lines_xz(p1: Vector3, d1: Vector3, p2: Vector3, d2: Vector3) -> Vector3:
	var denom := d1.x * d2.z - d1.z * d2.x
	if absf(denom) < 0.0001:
		return p2
	var dx := p2.x - p1.x
	var dz := p2.z - p1.z
	var t := (dx * d2.z - dz * d2.x) / denom
	return Vector3(p1.x + d1.x * t, 0.0, p1.z + d1.z * t)
