class_name ForkGeometry
extends Node3D

## Part A of T04: builds the real-scale fork geometry from primitives,
## visually and physically splits WallLeft to open both 14 m junction mouths,
## departs the alternative route left at ~80 degrees (326 m) while the market
## route continues straight (190 m) to the same drop-off, adds early readable
## gantry signage (~60 m before the split) and painted road arrows, and
## ensures GroundBody covers both corridors.

const DIRECT_ROUTE: Array[Vector3] = [
	Vector3(0.0, 0.0, -105.0),
	Vector3(0.0, 0.0, -295.0),
]

# Departs straight-left at ~80.0 deg from (0, 0, -1): atan2(75.5, 13.3) = 80.01 deg.
# Total length = 76.6625 + 20.6155 + 131.4000 + 20.6155 + 76.6625 = 325.956 m (~326 m).
const SIDE_ROUTE: Array[Vector3] = [
	Vector3(0.0, 0.0, -105.0),
	Vector3(-75.5, 0.0, -118.3),
	Vector3(-88.5, 0.0, -134.3),
	Vector3(-88.5, 0.0, -265.7),
	Vector3(-75.5, 0.0, -281.7),
	Vector3(0.0, 0.0, -295.0),
]

const MAIN_ROAD_WIDTH := 9.0
const SIDE_ROAD_WIDTH := 6.0
const SIDE_ROAD_HEIGHT := 0.2
const SIDE_ROAD_CENTER_Y := -0.1

const WALL_OFFSET := 3.4
const WALL_HEIGHT := 2.5
const WALL_THICKNESS := 0.3
const WALL_MOUTH_OMIT_LENGTH := 13.0

# 14 m wide openings (>5 m minimum) clear the 80-deg turn across a 6 m thick wall.
const GAP_1_START_Z := -100.0
const GAP_1_END_Z := -114.0
const GAP_2_START_Z := -286.0
const GAP_2_END_Z := -300.0
const WALL_LEFT_X := -7.5
const DEFAULT_WALL_INNER_X := -4.5
const DEFAULT_WALL_OUTER_X := -10.5

# Advance warning gantry sits 60 m before the fork at z = -105.0 (about 4.3 s
# at the 14 m/s top speed, about 7.5 s at 8 m/s).
const FORK_SPLIT_Z := -105.0
const ADVANCE_WARNING_DISTANCE := 60.0
const ADVANCE_GANTRY_Z := FORK_SPLIT_Z + ADVANCE_WARNING_DISTANCE

const GROUND_REQ_MIN_X := -96.0
const GROUND_REQ_MAX_X := 7.5
const GROUND_REQ_MIN_Z := -310.0
const GROUND_REQ_MAX_Z := -95.0
const GROUND_HEIGHT_TOLERANCE := 0.1
const GROUND_RECT_EPS := 0.01

const COLOR_ASPHALT := Color(0.2, 0.21, 0.23)
const COLOR_DIRECT := Color(0.14, 0.64, 0.38)
const COLOR_SIDE := Color(0.92, 0.52, 0.10)
const COLOR_ARROW_WHITE := Color(0.95, 0.95, 0.90)
const COLOR_ARROW_AMBER := Color(1.0, 0.78, 0.18)
const COLOR_WALL := Color(0.62, 0.58, 0.51)

@export var wall_left_path: NodePath = ^"../Street/RoadBoundary/WallLeft"
@export var ground_body_path: NodePath = ^"../GroundBody"

var _wall_left_inner_x: float = DEFAULT_WALL_INNER_X
var _wall_left_outer_x: float = DEFAULT_WALL_OUTER_X

func _ready() -> void:
	_split_wall_left()
	_ensure_ground_coverage()
	_build_direct_road_extension()
	_build_side_road()
	_build_junction_aprons()
	_build_side_markings()
	_build_side_walls()
	_build_advance_gantry()
	_build_mouth_signage()
	_build_road_arrows()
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

	_wall_left_inner_x = wall_x + thickness * 0.5
	_wall_left_outer_x = wall_x - thickness * 0.5

	# Disable WallLeft without mutating its BoxShape3D, which is shared with WallRight.
	wall_left.disabled = true

	# Hide original left-wall visual mesh(es) so the gaps actually open visually.
	_hide_original_wall_left_visuals(wall_left, road_boundary, wall_x, thickness)

	var visual_root := Node3D.new()
	visual_root.name = "SplitWallLeftMeshes"
	add_child(visual_root)

	var wall_mat := StandardMaterial3D.new()
	wall_mat.albedo_color = COLOR_WALL
	wall_mat.roughness = 0.92

	var segments: Array[Dictionary] = [
		{"name": "WallLeftNorth", "z_hi": z_max, "z_lo": GAP_1_START_Z},
		{"name": "WallLeftMiddle", "z_hi": GAP_1_END_Z, "z_lo": GAP_2_START_Z},
		{"name": "WallLeftSouth", "z_hi": GAP_2_END_Z, "z_lo": z_min},
	]

	for seg: Dictionary in segments:
		var z_hi: float = seg["z_hi"]
		var z_lo: float = seg["z_lo"]
		var seg_len := z_hi - z_lo
		if seg_len <= 0.0:
			continue
		var center_z := (z_hi + z_lo) * 0.5
		var seg_name: String = seg["name"]
		_add_split_wall_segment(road_boundary, seg_name, wall_x, wall_y, center_z, thickness, height, seg_len)
		_add_split_wall_visual(visual_root, "%sMesh" % seg_name, Vector3(thickness, height, seg_len), Vector3(wall_x, wall_y, center_z), wall_mat)

	# Frame the exposed opening corners on the solid wall ends with amber-banded markers.
	_build_mouth_corner_markers(visual_root, wall_y, height)

func _hide_original_wall_left_visuals(
	wall_left: CollisionShape3D,
	road_boundary: StaticBody3D,
	wall_x: float,
	thickness: float
) -> void:
	var seen: Dictionary = {}
	var search_roots: Array[Node] = [wall_left, road_boundary]
	if road_boundary.get_parent() != null:
		search_roots.append(road_boundary.get_parent())

	for root: Node in search_roots:
		_hide_matching_wall_meshes_recursive(root, seen, wall_x, thickness)

func _hide_matching_wall_meshes_recursive(
	node: Node,
	seen: Dictionary,
	wall_x: float,
	thickness: float
) -> void:
	if node == self or seen.has(node):
		return
	seen[node] = true

	if node is GeometryInstance3D:
		var gi := node as GeometryInstance3D
		if not (gi is Label3D) and _is_original_wall_left_visual(gi, wall_x, thickness):
			gi.visible = false

	for child: Node in node.get_children():
		_hide_matching_wall_meshes_recursive(child, seen, wall_x, thickness)

func _is_original_wall_left_visual(gi: GeometryInstance3D, wall_x: float, thickness: float) -> bool:
	var local_aabb := gi.get_aabb()
	if local_aabb.size.length_squared() <= 0.0001:
		return false

	var world_aabb := gi.global_transform * local_aabb
	var center := world_aabb.get_center()
	var lower_name := gi.name.to_lower()

	# Never hide right-side walls, roads, markings, or ground slabs.
	if lower_name.contains("right") or center.x > -1.0:
		return false
	if world_aabb.size.y < 0.8:
		return false

	var overlaps_gap_1 := world_aabb.position.z < GAP_1_START_Z and world_aabb.end.z > GAP_1_END_Z
	var overlaps_gap_2 := world_aabb.position.z < GAP_2_START_Z and world_aabb.end.z > GAP_2_END_Z
	var overlaps_either_mouth := (
		(world_aabb.position.z < GAP_1_START_Z and world_aabb.end.z > GAP_1_END_Z)
		or (world_aabb.position.z < GAP_2_START_Z and world_aabb.end.z > GAP_2_END_Z)
		or overlaps_gap_1
		or overlaps_gap_2
	)
	var partial_gap_overlap := (
		(world_aabb.position.z <= GAP_1_START_Z and world_aabb.end.z >= GAP_1_END_Z)
		or (world_aabb.position.z < GAP_1_START_Z and world_aabb.end.z > GAP_1_END_Z)
		or (world_aabb.end.z > GAP_1_END_Z and world_aabb.position.z < GAP_1_START_Z)
		or (world_aabb.position.z <= GAP_2_START_Z and world_aabb.end.z >= GAP_2_END_Z)
		or (world_aabb.end.z > GAP_2_END_Z and world_aabb.position.z < GAP_2_START_Z)
	)

	var named_left_wall := (
		lower_name.contains("wallleft")
		or lower_name.contains("leftwall")
		or lower_name.contains("wall_left")
		or lower_name.contains("left_wall")
	)
	if named_left_wall:
		return true

	var aligned_with_wall_x := absf(center.x - wall_x) <= maxf(thickness * 0.75, 2.5)
	var strictly_left_of_road := world_aabb.end.x <= -1.0
	return aligned_with_wall_x and strictly_left_of_road and (overlaps_either_mouth or partial_gap_overlap)

func _add_split_wall_visual(
	parent: Node3D,
	node_name: String,
	size: Vector3,
	world_center: Vector3,
	mat: Material
) -> void:
	var mesh := BoxMesh.new()
	mesh.size = size
	mesh.material = mat

	var mi := MeshInstance3D.new()
	mi.name = node_name
	mi.mesh = mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.position = parent.to_local(world_center)
	parent.add_child(mi)

func _build_mouth_corner_markers(parent: Node3D, wall_y: float, height: float) -> void:
	var post_h := maxf(height + 0.3, 2.8)
	var post_mat := StandardMaterial3D.new()
	post_mat.albedo_color = COLOR_SIDE
	post_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	var stripe_mat := StandardMaterial3D.new()
	stripe_mat.albedo_color = COLOR_ARROW_WHITE
	stripe_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	var post_mesh := BoxMesh.new()
	post_mesh.size = Vector3(0.42, post_h, 0.42)
	post_mesh.material = post_mat

	var stripe_mesh := BoxMesh.new()
	stripe_mesh.size = Vector3(0.46, 0.38, 0.46)
	stripe_mesh.material = stripe_mat

	var corner_z_positions: Array[float] = [
		GAP_1_START_Z + 0.22,
		GAP_1_END_Z - 0.22,
		GAP_2_START_Z + 0.22,
		GAP_2_END_Z - 0.22,
	]
	var marker_x := _wall_left_inner_x - 0.21
	var base_y := wall_y - height * 0.5 + post_h * 0.5
	for i in corner_z_positions.size():
		var z_pos := corner_z_positions[i]
		var post := MeshInstance3D.new()
		post.name = "MouthCornerPost_%d" % i
		post.mesh = post_mesh
		post.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		post.position = Vector3(marker_x, base_y, z_pos)
		parent.add_child(post)

		var stripe := MeshInstance3D.new()
		stripe.mesh = stripe_mesh
		stripe.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		stripe.position = Vector3(marker_x, base_y + post_h * 0.15, z_pos)
		parent.add_child(stripe)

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
	# Reproduce the full original width while keeping the centre core at
	# WALL_THICKNESS so cross-wall ray probes still detect it cleanly.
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

	for child: Node in ground_body.get_children():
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
		for rect: Rect2 in uncovered:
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

func _build_direct_road_extension() -> void:
	# Ensures visible asphalt continues all the way along the 190 m market road
	# to the drop-off at z = -295 without Z-fighting the existing main road.
	var road_mat := StandardMaterial3D.new()
	road_mat.albedo_color = COLOR_ASPHALT
	road_mat.roughness = 0.95

	var z_start := GAP_1_START_Z
	var z_end := GROUND_REQ_MIN_Z
	var seg_len := absf(z_end - z_start)
	var mesh := BoxMesh.new()
	mesh.size = Vector3(MAIN_ROAD_WIDTH, SIDE_ROAD_HEIGHT, seg_len)
	mesh.material = road_mat

	var inst := MeshInstance3D.new()
	inst.name = "DirectRoadExtension"
	inst.mesh = mesh
	inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	inst.position = Vector3(0.0, SIDE_ROAD_CENTER_Y - 0.004, (z_start + z_end) * 0.5)
	add_child(inst)

func _build_side_road() -> void:
	var road_root := Node3D.new()
	road_root.name = "SideRoad"
	add_child(road_root)

	var road_mat := StandardMaterial3D.new()
	road_mat.albedo_color = COLOR_ASPHALT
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
		disc.position = Vector3(SIDE_ROUTE[i].x, SIDE_ROAD_CENTER_Y - 0.001, SIDE_ROUTE[i].z)
		road_root.add_child(disc)

func _build_junction_aprons() -> void:
	# Fill both 14 m wide openings completely with asphalt so the mouth reads
	# unmistakably as a continuous road departing left rather than a patch of dirt.
	var apron_mat := StandardMaterial3D.new()
	apron_mat.albedo_color = COLOR_ASPHALT
	apron_mat.roughness = 0.95

	var x_hi := _wall_left_inner_x + 0.5
	var x_lo := _wall_left_outer_x - 3.0
	var width_x := x_hi - x_lo
	var center_x := (x_hi + x_lo) * 0.5

	var aprons: Array[Dictionary] = [
		{"name": "SplitMouthApron", "z_hi": GAP_1_START_Z, "z_lo": GAP_1_END_Z},
		{"name": "RejoinMouthApron", "z_hi": GAP_2_START_Z, "z_lo": GAP_2_END_Z},
	]
	for apron: Dictionary in aprons:
		var z_hi: float = apron["z_hi"]
		var z_lo: float = apron["z_lo"]
		var depth_z := z_hi - z_lo
		var mesh := BoxMesh.new()
		mesh.size = Vector3(width_x, SIDE_ROAD_HEIGHT, depth_z)
		mesh.material = apron_mat

		var inst := MeshInstance3D.new()
		inst.name = apron["name"]
		inst.mesh = mesh
		inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		inst.position = Vector3(center_x, SIDE_ROAD_CENTER_Y - 0.002, (z_hi + z_lo) * 0.5)
		add_child(inst)

func _build_side_markings() -> void:
	var markings := Node3D.new()
	markings.name = "SideRoadMarkings"
	add_child(markings)

	var edge_mat := StandardMaterial3D.new()
	edge_mat.albedo_color = Color(0.92, 0.72, 0.30)
	edge_mat.roughness = 0.85

	var edge_offset := SIDE_ROAD_WIDTH * 0.5 - 0.28
	for i in SIDE_ROUTE.size() - 1:
		var a := SIDE_ROUTE[i]
		var b := SIDE_ROUTE[i + 1]
		var seg_len := a.distance_to(b)
		var dir := (b - a).normalized()
		var right := dir.cross(Vector3.UP).normalized()

		var edge_mesh := BoxMesh.new()
		edge_mesh.size = Vector3(0.16, 0.02, seg_len)
		edge_mesh.material = edge_mat

		for side: float in [-1.0, 1.0]:
			var inst := MeshInstance3D.new()
			inst.mesh = edge_mesh
			inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var offset := right * (side * edge_offset)
			inst.transform = _segment_transform(a + offset, b + offset, 0.01)
			markings.add_child(inst)

	var dash_mat := StandardMaterial3D.new()
	dash_mat.albedo_color = COLOR_ARROW_WHITE
	dash_mat.roughness = 0.85

	var dash_mesh := BoxMesh.new()
	dash_mesh.size = Vector3(0.15, 0.02, 3.0)
	dash_mesh.material = dash_mat

	var total_len := measure_polyline(SIDE_ROUTE)
	var s := 14.0
	while s < total_len - 10.0:
		var sample := _sample_polyline(SIDE_ROUTE, s)
		var pos: Vector3 = sample["pos"]
		var dir: Vector3 = sample["dir"]
		var dash := MeshInstance3D.new()
		dash.mesh = dash_mesh
		dash.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		dash.transform = Transform3D(_basis_along(dir), Vector3(pos.x, 0.01, pos.z))
		markings.add_child(dash)
		s += 12.0

func _build_side_walls() -> void:
	var walls := Node3D.new()
	walls.name = "SideRoadWalls"
	add_child(walls)

	var wall_mat := StandardMaterial3D.new()
	wall_mat.albedo_color = COLOR_WALL
	wall_mat.roughness = 0.92

	var n := SIDE_ROUTE.size()
	var seg_dirs: Array[Vector3] = []
	var seg_rights: Array[Vector3] = []
	for i in n - 1:
		var d := (SIDE_ROUTE[i + 1] - SIDE_ROUTE[i]).normalized()
		seg_dirs.append(d)
		seg_rights.append(d.cross(Vector3.UP).normalized())

	# Trim the first and last 13 m so both 14 m junction mouths clear the outer wall face.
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

	# Flared wing walls connect the departing corridor to WallLeft's outer face,
	# leaving the entire 14 m opening unobstructed.
	_add_wall_segment(walls, "FlareSplitOuter", left_pts[0], Vector3(_wall_left_outer_x, 0.0, GAP_1_START_Z), wall_mat, 0.0)
	_add_wall_segment(walls, "FlareSplitInner", right_pts[0], Vector3(_wall_left_outer_x, 0.0, GAP_1_END_Z), wall_mat, 0.0)
	_add_wall_segment(walls, "FlareRejoinInner", right_pts[right_pts.size() - 1], Vector3(_wall_left_outer_x, 0.0, GAP_2_START_Z), wall_mat, 0.0)
	_add_wall_segment(walls, "FlareRejoinOuter", left_pts[left_pts.size() - 1], Vector3(_wall_left_outer_x, 0.0, GAP_2_END_Z), wall_mat, 0.0)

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
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	body.add_child(mi)

	parent.add_child(body)

func _build_advance_gantry() -> void:
	var gantry := Node3D.new()
	gantry.name = "ForkGantry"
	add_child(gantry)

	var frame_mat := StandardMaterial3D.new()
	frame_mat.albedo_color = Color(0.22, 0.24, 0.27)
	frame_mat.roughness = 0.72

	var hazard_mat := StandardMaterial3D.new()
	hazard_mat.albedo_color = COLOR_ARROW_AMBER
	hazard_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	var pillar_mesh := BoxMesh.new()
	pillar_mesh.size = Vector3(0.42, 6.4, 0.42)
	pillar_mesh.material = frame_mat

	var band_mesh := BoxMesh.new()
	band_mesh.size = Vector3(0.48, 0.55, 0.48)
	band_mesh.material = hazard_mat

	var gantry_z := ADVANCE_GANTRY_Z
	for side: float in [-1.0, 1.0]:
		var pillar := MeshInstance3D.new()
		pillar.mesh = pillar_mesh
		pillar.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pillar.position = Vector3(side * 7.25, 3.2, gantry_z)
		gantry.add_child(pillar)

		var band := MeshInstance3D.new()
		band.mesh = band_mesh
		band.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		band.position = Vector3(side * 7.25, 2.2, gantry_z)
		gantry.add_child(band)

	var beam_mesh := BoxMesh.new()
	beam_mesh.size = Vector3(15.2, 0.46, 0.44)
	beam_mesh.material = frame_mat
	var beam := MeshInstance3D.new()
	beam.mesh = beam_mesh
	beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	beam.position = Vector3(0.0, 6.1, gantry_z)
	gantry.add_child(beam)

	# Oversized unshaded panels positioned 60 m ahead of the split (bottom at y = 3.4 m).
	_add_gantry_sign_panel(
		gantry,
		"SideSignPanel",
		Vector3(-2.9, 4.6, gantry_z + 0.30),
		Vector2(5.2, 2.4),
		COLOR_SIDE,
		true,
		"ALT\n326 m"
	)
	_add_gantry_sign_panel(
		gantry,
		"DirectSignPanel",
		Vector3(2.9, 4.6, gantry_z + 0.30),
		Vector2(5.2, 2.4),
		COLOR_DIRECT,
		false,
		"MARKET\n190 m"
	)

func _add_gantry_sign_panel(
	parent: Node3D,
	node_name: String,
	center: Vector3,
	panel_size: Vector2,
	bg_color: Color,
	points_left: bool,
	caption: String
) -> void:
	var panel_depth := 0.16
	var border_mat := StandardMaterial3D.new()
	border_mat.albedo_color = COLOR_ARROW_WHITE
	border_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	var border_mesh := BoxMesh.new()
	border_mesh.size = Vector3(panel_size.x + 0.24, panel_size.y + 0.24, panel_depth)
	border_mesh.material = border_mat

	var panel_root := Node3D.new()
	panel_root.name = node_name
	panel_root.position = center
	parent.add_child(panel_root)

	var border := MeshInstance3D.new()
	border.mesh = border_mesh
	border.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	panel_root.add_child(border)

	var bg_mat := StandardMaterial3D.new()
	bg_mat.albedo_color = bg_color
	bg_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	var bg_mesh := BoxMesh.new()
	bg_mesh.size = Vector3(panel_size.x, panel_size.y, 0.04)
	bg_mesh.material = bg_mat

	var bg := MeshInstance3D.new()
	bg.mesh = bg_mesh
	bg.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	bg.position = Vector3(0.0, 0.0, panel_depth * 0.5 + 0.02)
	panel_root.add_child(bg)

	var face_z := panel_depth * 0.5 + 0.06
	var arrow_mat := StandardMaterial3D.new()
	arrow_mat.albedo_color = COLOR_ARROW_WHITE
	arrow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	if points_left:
		_add_panel_arrow_left(panel_root, Vector3(-panel_size.x * 0.28, 0.0, face_z), arrow_mat, 1.0)
	else:
		_add_panel_arrow_up(panel_root, Vector3(-panel_size.x * 0.28, 0.0, face_z), arrow_mat, 1.0)

	var label := Label3D.new()
	label.text = caption
	label.font_size = 64
	label.pixel_size = 0.0095
	label.outline_size = 10
	label.outline_modulate = Color(0.06, 0.06, 0.06)
	label.modulate = COLOR_ARROW_WHITE
	label.shaded = false
	label.double_sided = false
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.position = Vector3(panel_size.x * 0.16, 0.0, face_z + 0.02)
	panel_root.add_child(label)

func _add_panel_arrow_left(parent: Node3D, origin: Vector3, mat: Material, scale_factor: float) -> void:
	var arrow_root := Node3D.new()
	arrow_root.position = origin
	arrow_root.scale = Vector3.ONE * scale_factor
	parent.add_child(arrow_root)

	var shaft_mesh := BoxMesh.new()
	shaft_mesh.size = Vector3(1.15, 0.30, 0.04)
	shaft_mesh.material = mat
	var shaft := MeshInstance3D.new()
	shaft.mesh = shaft_mesh
	shaft.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	shaft.position = Vector3(0.20, 0.0, 0.0)
	arrow_root.add_child(shaft)

	var wing_mesh := BoxMesh.new()
	wing_mesh.size = Vector3(0.82, 0.28, 0.04)
	wing_mesh.material = mat

	for sign_y: float in [-1.0, 1.0]:
		var wing := MeshInstance3D.new()
		wing.mesh = wing_mesh
		wing.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		wing.position = Vector3(-0.34, sign_y * 0.26, 0.0)
		wing.rotation.z = sign_y * deg_to_rad(42.0)
		arrow_root.add_child(wing)

func _add_panel_arrow_up(parent: Node3D, origin: Vector3, mat: Material, scale_factor: float) -> void:
	var arrow_root := Node3D.new()
	arrow_root.position = origin
	arrow_root.scale = Vector3.ONE * scale_factor
	parent.add_child(arrow_root)

	var shaft_mesh := BoxMesh.new()
	shaft_mesh.size = Vector3(0.30, 1.15, 0.04)
	shaft_mesh.material = mat
	var shaft := MeshInstance3D.new()
	shaft.mesh = shaft_mesh
	shaft.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	shaft.position = Vector3(0.0, -0.22, 0.0)
	arrow_root.add_child(shaft)

	var wing_mesh := BoxMesh.new()
	wing_mesh.size = Vector3(0.28, 0.82, 0.04)
	wing_mesh.material = mat

	for sign_x: float in [-1.0, 1.0]:
		var wing := MeshInstance3D.new()
		wing.mesh = wing_mesh
		wing.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		wing.position = Vector3(sign_x * 0.26, 0.34, 0.0)
		wing.rotation.z = sign_x * deg_to_rad(42.0)
		arrow_root.add_child(wing)

func _build_mouth_signage() -> void:
	var root := Node3D.new()
	root.name = "SplitMouthSignage"
	add_child(root)

	# Confirmation sign mounted above the north wall edge just ahead of the opening.
	var post_mat := StandardMaterial3D.new()
	post_mat.albedo_color = Color(0.22, 0.24, 0.27)
	post_mat.roughness = 0.75

	var post_mesh := BoxMesh.new()
	post_mesh.size = Vector3(0.22, 2.2, 0.22)
	post_mesh.material = post_mat
	var post := MeshInstance3D.new()
	post.mesh = post_mesh
	post.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	post.position = Vector3(_wall_left_inner_x - 1.2, 2.5, GAP_1_START_Z + 0.3)
	root.add_child(post)

	_add_gantry_sign_panel(
		root,
		"MouthLeftSign",
		Vector3(_wall_left_inner_x - 1.2, 3.6, GAP_1_START_Z + 0.45),
		Vector2(3.6, 1.7),
		COLOR_SIDE,
		true,
		"LEFT\n326 m"
	)

	# Exit chevron bars on the far edge of the opening draw the eye left into the mouth.
	var chev_mat := StandardMaterial3D.new()
	chev_mat.albedo_color = COLOR_ARROW_AMBER
	chev_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	var bar_mesh := BoxMesh.new()
	bar_mesh.size = Vector3(0.22, 0.95, 0.08)
	bar_mesh.material = chev_mat

	for i in 3:
		var chev_x := _wall_left_inner_x - 0.8 - float(i) * 1.15
		var chev_root := Node3D.new()
		chev_root.position = Vector3(chev_x, 1.35, GAP_1_END_Z - 0.12)
		root.add_child(chev_root)
		for sign_y: float in [-1.0, 1.0]:
			var bar := MeshInstance3D.new()
			bar.mesh = bar_mesh
			bar.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			bar.position = Vector3(0.0, sign_y * 0.34, 0.0)
			bar.rotation.z = sign_y * deg_to_rad(-38.0)
			chev_root.add_child(bar)

func _build_road_arrows() -> void:
	var arrows := Node3D.new()
	arrows.name = "PaintedRoadArrows"
	add_child(arrows)

	var straight_mat := StandardMaterial3D.new()
	straight_mat.albedo_color = COLOR_ARROW_WHITE
	straight_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	var left_mat := StandardMaterial3D.new()
	left_mat.albedo_color = COLOR_ARROW_AMBER
	left_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	var straight_dir := Vector3(0.0, 0.0, -1.0)
	var left_dir := (SIDE_ROUTE[1] - SIDE_ROUTE[0]).normalized()

	# Early road arrows just beyond the 60 m advance gantry (9 m past z = -45.0).
	_add_painted_arrow_straight(arrows, "EarlyStraightArrow", Vector3(1.8, 0.018, -54.0), straight_dir, straight_mat, 1.0)
	_add_painted_arrow_left_turn(arrows, "EarlyLeftArrow", Vector3(-1.8, 0.018, -54.0), left_mat, 1.0)

	# Split-mouth road arrows: straight on market branch, left-turn into alternative mouth.
	_add_painted_arrow_straight(arrows, "MouthStraightArrow", Vector3(1.8, 0.018, -104.0), straight_dir, straight_mat, 1.15)
	_add_painted_arrow_straight(arrows, "DirectCommitArrow", Vector3(1.2, 0.018, -118.0), straight_dir, straight_mat, 1.0)
	_add_painted_arrow_left_turn(arrows, "MouthLeftArrow", Vector3(-2.0, 0.018, -104.0), left_mat, 1.15)

	# Arrow inside the wall opening pointing cleanly down the departing 80-deg side road.
	var mouth_sample := _sample_polyline(SIDE_ROUTE, 8.0)
	var mouth_pos: Vector3 = mouth_sample["pos"]
	_add_painted_arrow_straight(
		arrows,
		"SideMouthForwardArrow",
		Vector3(mouth_pos.x, 0.018, mouth_pos.z),
		left_dir,
		left_mat,
		1.15
	)

func _add_painted_arrow_straight(
	parent: Node3D,
	node_name: String,
	pos: Vector3,
	dir: Vector3,
	mat: Material,
	scale_factor: float
) -> void:
	var root := Node3D.new()
	root.name = node_name
	root.transform = Transform3D(_basis_along(dir), pos)
	root.scale = Vector3(scale_factor, 1.0, scale_factor)
	parent.add_child(root)

	var shaft_mesh := BoxMesh.new()
	shaft_mesh.size = Vector3(0.46, 0.02, 3.2)
	shaft_mesh.material = mat
	var shaft := MeshInstance3D.new()
	shaft.mesh = shaft_mesh
	shaft.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	shaft.position = Vector3(0.0, 0.0, 0.6)
	root.add_child(shaft)

	var wing_mesh := BoxMesh.new()
	wing_mesh.size = Vector3(0.42, 0.02, 1.95)
	wing_mesh.material = mat
	for sign_x: float in [-1.0, 1.0]:
		var wing := MeshInstance3D.new()
		wing.mesh = wing_mesh
		wing.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		wing.position = Vector3(sign_x * 0.60, 0.0, -1.05)
		wing.rotation.y = -sign_x * deg_to_rad(38.0)
		root.add_child(wing)

func _add_painted_arrow_left_turn(
	parent: Node3D,
	node_name: String,
	pos: Vector3,
	mat: Material,
	scale_factor: float
) -> void:
	var root := Node3D.new()
	root.name = node_name
	root.position = pos
	root.scale = Vector3(scale_factor, 1.0, scale_factor)
	parent.add_child(root)

	# Stem approaching from +Z, elbow turning sharply left (-X), arrowhead pointing -X.
	var stem_mesh := BoxMesh.new()
	stem_mesh.size = Vector3(0.48, 0.02, 2.2)
	stem_mesh.material = mat
	var stem := MeshInstance3D.new()
	stem.mesh = stem_mesh
	stem.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	stem.position = Vector3(0.55, 0.0, 1.05)
	root.add_child(stem)

	var arm_mesh := BoxMesh.new()
	arm_mesh.size = Vector3(2.2, 0.02, 0.48)
	arm_mesh.material = mat
	var arm := MeshInstance3D.new()
	arm.mesh = arm_mesh
	arm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	arm.position = Vector3(-0.35, 0.0, -0.05)
	root.add_child(arm)

	var wing_mesh := BoxMesh.new()
	wing_mesh.size = Vector3(1.65, 0.02, 0.40)
	wing_mesh.material = mat
	for sign_z: float in [-1.0, 1.0]:
		var wing := MeshInstance3D.new()
		wing.mesh = wing_mesh
		wing.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		wing.position = Vector3(-1.35, 0.0, -0.05 + sign_z * 0.50)
		wing.rotation.y = sign_z * deg_to_rad(38.0)
		root.add_child(wing)

func _build_route_pads() -> void:
	var pads := Node3D.new()
	pads.name = "RoutePads"
	add_child(pads)

	# Colored threshold strips sit past the open mouth inside each branch entry,
	# matching the physical lock zones in RouteController.
	var direct_mat := StandardMaterial3D.new()
	direct_mat.albedo_color = COLOR_DIRECT
	direct_mat.roughness = 0.85
	var direct_mesh := BoxMesh.new()
	direct_mesh.size = Vector3(7.2, 0.016, 2.6)
	direct_mesh.material = direct_mat
	var direct_pad := MeshInstance3D.new()
	direct_pad.name = "DirectRoutePad"
	direct_pad.mesh = direct_mesh
	direct_pad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	direct_pad.position = Vector3(0.0, 0.008, -123.0)
	pads.add_child(direct_pad)

	var side_sample := _sample_polyline(SIDE_ROUTE, 14.0)
	var side_pos: Vector3 = side_sample["pos"]
	var side_dir: Vector3 = side_sample["dir"]

	var side_mat := StandardMaterial3D.new()
	side_mat.albedo_color = COLOR_SIDE
	side_mat.roughness = 0.85
	var side_mesh := BoxMesh.new()
	side_mesh.size = Vector3(5.2, 0.016, 2.6)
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