extends Node3D

## T02 driving prototype world: wires the four on-screen buttons to the tuktuk,
## builds the street dressing from primitives, and drives the HUD readout.
##
## The buttons reuse scripts/touch_control_button.gd exactly as accepted in T01
## (InputEventScreenTouch per touch index), so the multitouch behaviour that
## passed the phone test is untouched.

@export var tuktuk_path: NodePath = ^"Tuktuk"
@export var dash_count := 40
@export var dash_spacing := 10.0
@export var building_count := 12
@export var building_spacing := 28.0

@onready var tuktuk: TuktukDriver = get_node_or_null(tuktuk_path) as TuktukDriver
@onready var ride_manager: RideManager = get_node_or_null("RideManager") as RideManager
@onready var throttle_button: TouchControlButton = $HUD/ThrottleButton
@onready var brake_button: TouchControlButton = $HUD/BrakeButton
@onready var steer_left_button: TouchControlButton = $HUD/SteerLeftButton
@onready var steer_right_button: TouchControlButton = $HUD/SteerRightButton
@onready var speed_label: Label = $HUD/SpeedLabel
@onready var input_label: Label = $HUD/InputLabel

func _ready() -> void:
	_build_street_dressing()
	if tuktuk == null:
		push_error("DrivingWorld: tuktuk not found at %s" % tuktuk_path)
	if ride_manager != null:
		ride_manager.modal_state_changed.connect(_on_modal_state_changed)

func _physics_process(_delta: float) -> void:
	if tuktuk == null:
		return

	if ride_manager != null and ride_manager.is_driving_blocked():
		tuktuk.set_throttle(false)
		tuktuk.set_brake(false)
		tuktuk.set_steer(0.0)
		return

	var throttle_held := throttle_button.is_held
	var brake_held := brake_button.is_held
	var steer := 0.0
	if steer_left_button.is_held and not steer_right_button.is_held:
		steer = -1.0
	elif steer_right_button.is_held and not steer_left_button.is_held:
		steer = 1.0

	tuktuk.set_throttle(throttle_held)
	tuktuk.set_brake(brake_held)
	tuktuk.set_steer(steer)

func _on_modal_state_changed(_is_modal: bool) -> void:
	_clear_driving_touches()

func _clear_driving_touches() -> void:
	var buttons: Array[TouchControlButton] = [
		throttle_button,
		brake_button,
		steer_left_button,
		steer_right_button,
	]
	for button in buttons:
		if button == null:
			continue
		button.clear_touches()
		if button.is_held:
			button.is_held = false
	if tuktuk != null:
		tuktuk.set_throttle(false)
		tuktuk.set_brake(false)
		tuktuk.set_steer(0.0)

func _process(_delta: float) -> void:
	if tuktuk == null:
		return
	var kmh := roundi(absf(tuktuk.speed) * 3.6)
	var suffix := "  R" if tuktuk.speed < -0.05 else ""
	speed_label.text = "SPEED %d km/h%s" % [kmh, suffix]
	input_label.text = "THROTTLE %s   BRAKE %s   STEER %+.2f" % [
		"ON" if throttle_button.is_held else "OFF",
		"ON" if brake_button.is_held else "OFF",
		tuktuk.steer_smoothed,
	]

## Road markings, painted kerbs, ground verges, streetlamps, trees, and
## buildings are built from primitives here to keep the scene file readable.
func _build_street_dressing() -> void:
	_build_road_markings()
	_build_painted_kerbs()
	_build_ground_detail()
	_build_roadside_props()
	_build_buildings()

func _build_road_markings() -> void:
	var dashes := Node3D.new()
	dashes.name = "CenterDashes"
	add_child(dashes)

	var dash_mesh := BoxMesh.new()
	dash_mesh.size = Vector3(0.15, 0.02, 3.0)
	var dash_material := StandardMaterial3D.new()
	dash_material.albedo_color = Color(0.9, 0.88, 0.78)
	dash_material.roughness = 0.9
	dash_mesh.material = dash_material

	for i in dash_count:
		var dash := MeshInstance3D.new()
		dash.mesh = dash_mesh
		dash.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		dash.position = Vector3(0.0, 0.01, -5.0 - float(i) * dash_spacing)
		dashes.add_child(dash)

	var edge_mesh := BoxMesh.new()
	edge_mesh.size = Vector3(0.14, 0.02, 400.0)
	var edge_material := StandardMaterial3D.new()
	edge_material.albedo_color = Color(0.86, 0.86, 0.82)
	edge_material.roughness = 0.9
	edge_mesh.material = edge_material

	for side: float in [-1.0, 1.0]:
		var edge := MeshInstance3D.new()
		edge.mesh = edge_mesh
		edge.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		edge.position = Vector3(side * 4.22, 0.01, -190.0)
		dashes.add_child(edge)

func _build_painted_kerbs() -> void:
	var kerbs := Node3D.new()
	kerbs.name = "PaintedKerbs"
	add_child(kerbs)

	var segment_spacing := 6.0
	var count_per_side := 67
	var total := count_per_side * 2

	var amber_mat := StandardMaterial3D.new()
	amber_mat.albedo_color = Color(0.88, 0.68, 0.2)
	amber_mat.roughness = 0.85

	var cream_mat := StandardMaterial3D.new()
	cream_mat.albedo_color = Color(0.88, 0.86, 0.8)
	cream_mat.roughness = 0.85

	var amber_mesh := BoxMesh.new()
	amber_mesh.size = Vector3(0.42, 0.29, 2.8)
	amber_mesh.material = amber_mat

	var cream_mesh := BoxMesh.new()
	cream_mesh.size = Vector3(0.42, 0.29, 2.8)
	cream_mesh.material = cream_mat

	var amber_mm := MultiMesh.new()
	amber_mm.transform_format = MultiMesh.TRANSFORM_3D
	amber_mm.mesh = amber_mesh
	amber_mm.instance_count = total

	var cream_mm := MultiMesh.new()
	cream_mm.transform_format = MultiMesh.TRANSFORM_3D
	cream_mm.mesh = cream_mesh
	cream_mm.instance_count = total

	var idx := 0
	for side: float in [-1.0, 1.0]:
		for i in count_per_side:
			var z_base := 6.0 - float(i) * segment_spacing
			amber_mm.set_instance_transform(
				idx,
				Transform3D(Basis.IDENTITY, Vector3(side * 4.75, 0.145, z_base))
			)
			cream_mm.set_instance_transform(
				idx,
				Transform3D(Basis.IDENTITY, Vector3(side * 4.75, 0.145, z_base - 3.0))
			)
			idx += 1

	var amber_inst := MultiMeshInstance3D.new()
	amber_inst.multimesh = amber_mm
	amber_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	kerbs.add_child(amber_inst)

	var cream_inst := MultiMeshInstance3D.new()
	cream_inst.multimesh = cream_mm
	cream_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	kerbs.add_child(cream_inst)

const SIDE_CORRIDOR_MIN_X := -38.0
const SIDE_CORRIDOR_MAX_X := -7.0
const SIDE_CORRIDOR_MIN_Z := -206.0
const SIDE_CORRIDOR_MAX_Z := -104.0

func _intersects_side_corridor(pos: Vector3, half_extents: Vector3) -> bool:
	return (
		pos.x + half_extents.x >= SIDE_CORRIDOR_MIN_X
		and pos.x - half_extents.x <= SIDE_CORRIDOR_MAX_X
		and pos.z + half_extents.z >= SIDE_CORRIDOR_MIN_Z
		and pos.z - half_extents.z <= SIDE_CORRIDOR_MAX_Z
	)

func _build_ground_detail() -> void:
	var detail := Node3D.new()
	detail.name = "GroundDetail"
	add_child(detail)

	var verge_mat := StandardMaterial3D.new()
	verge_mat.albedo_color = Color(0.36, 0.42, 0.24)
	verge_mat.roughness = 1.0

	var right_verge_mesh := BoxMesh.new()
	right_verge_mesh.size = Vector3(5.5, 0.02, 420.0)
	right_verge_mesh.material = verge_mat
	var right_verge := MeshInstance3D.new()
	right_verge.mesh = right_verge_mesh
	right_verge.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	right_verge.position = Vector3(10.25, -0.015, -190.0)
	detail.add_child(right_verge)

	# Split the left verge around z in [-206, -104] to keep the side corridor clear.
	for span in [Vector2(-104.0, 20.0), Vector2(-400.0, -206.0)]:
		var v_mesh := BoxMesh.new()
		v_mesh.size = Vector3(5.5, 0.02, span.y - span.x)
		v_mesh.material = verge_mat
		var v_inst := MeshInstance3D.new()
		v_inst.mesh = v_mesh
		v_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		v_inst.position = Vector3(-10.25, -0.015, (span.x + span.y) * 0.5)
		detail.add_child(v_inst)

	var soil_mat := StandardMaterial3D.new()
	soil_mat.albedo_color = Color(0.36, 0.29, 0.2)
	soil_mat.roughness = 1.0

	var sand_mat := StandardMaterial3D.new()
	sand_mat.albedo_color = Color(0.55, 0.45, 0.3)
	sand_mat.roughness = 1.0

	var soil_mesh := BoxMesh.new()
	soil_mesh.size = Vector3(1.0, 0.012, 1.0)
	soil_mesh.material = soil_mat

	var sand_mesh := BoxMesh.new()
	sand_mesh.size = Vector3(1.0, 0.016, 1.0)
	sand_mesh.material = sand_mat

	var patch_count := 80
	var soil_transforms: Array[Transform3D] = []
	var sand_transforms: Array[Transform3D] = []

	var rng := RandomNumberGenerator.new()
	rng.seed = 42

	for i in patch_count:
		var side_a := -1.0 if i % 2 == 0 else 1.0
		var sx_a := rng.randf_range(5.0, 18.0)
		var sz_a := rng.randf_range(6.0, 22.0)
		var p_a := Vector3(side_a * rng.randf_range(16.0, 95.0), -0.024, rng.randf_range(-420.0, 40.0))
		if not _intersects_side_corridor(p_a, Vector3(sx_a * 0.5, 0.0, sz_a * 0.5)):
			soil_transforms.append(Transform3D(Basis.IDENTITY.scaled(Vector3(sx_a, 1.0, sz_a)), p_a))

		var side_b := 1.0 if i % 2 == 0 else -1.0
		var sx_b := rng.randf_range(4.0, 16.0)
		var sz_b := rng.randf_range(5.0, 18.0)
		var p_b := Vector3(side_b * rng.randf_range(15.0, 90.0), -0.02, rng.randf_range(-420.0, 40.0))
		if not _intersects_side_corridor(p_b, Vector3(sx_b * 0.5, 0.0, sz_b * 0.5)):
			sand_transforms.append(Transform3D(Basis.IDENTITY.scaled(Vector3(sx_b, 1.0, sz_b)), p_b))

	var soil_mm := MultiMesh.new()
	soil_mm.transform_format = MultiMesh.TRANSFORM_3D
	soil_mm.mesh = soil_mesh
	soil_mm.instance_count = soil_transforms.size()
	for i in soil_transforms.size():
		soil_mm.set_instance_transform(i, soil_transforms[i])

	var sand_mm := MultiMesh.new()
	sand_mm.transform_format = MultiMesh.TRANSFORM_3D
	sand_mm.mesh = sand_mesh
	sand_mm.instance_count = sand_transforms.size()
	for i in sand_transforms.size():
		sand_mm.set_instance_transform(i, sand_transforms[i])

	var soil_inst := MultiMeshInstance3D.new()
	soil_inst.multimesh = soil_mm
	soil_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	detail.add_child(soil_inst)

	var sand_inst := MultiMeshInstance3D.new()
	sand_inst.multimesh = sand_mm
	sand_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	detail.add_child(sand_inst)

func _build_roadside_props() -> void:
	var props := Node3D.new()
	props.name = "RoadsideProps"
	add_child(props)

	var pole_mat := StandardMaterial3D.new()
	pole_mat.albedo_color = Color(0.22, 0.24, 0.27)
	pole_mat.roughness = 0.75

	var lamp_mat := StandardMaterial3D.new()
	lamp_mat.albedo_color = Color(0.95, 0.9, 0.74)
	lamp_mat.roughness = 0.4

	var pole_mesh := BoxMesh.new()
	pole_mesh.size = Vector3(0.14, 4.8, 0.14)
	pole_mesh.material = pole_mat

	var arm_mesh := BoxMesh.new()
	arm_mesh.size = Vector3(1.1, 0.1, 0.12)
	arm_mesh.material = pole_mat

	var head_mesh := BoxMesh.new()
	head_mesh.size = Vector3(0.4, 0.12, 0.22)
	head_mesh.material = lamp_mat

	var lamp_pairs := 16
	for i in lamp_pairs:
		var z_pos := -10.0 - float(i) * 24.0
		for side: float in [-1.0, 1.0]:
			var pole_pos := Vector3(side * 7.25, 2.4, z_pos)
			if _intersects_side_corridor(pole_pos, Vector3(0.07, 0.0, 0.07)):
				continue

			var pole := MeshInstance3D.new()
			pole.mesh = pole_mesh
			pole.position = pole_pos
			props.add_child(pole)

			var arm := MeshInstance3D.new()
			arm.mesh = arm_mesh
			arm.position = Vector3(side * 6.7, 4.75, z_pos)
			props.add_child(arm)

			var head := MeshInstance3D.new()
			head.mesh = head_mesh
			head.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			head.position = Vector3(side * 6.22, 4.66, z_pos)
			props.add_child(head)

	var trunk_mat := StandardMaterial3D.new()
	trunk_mat.albedo_color = Color(0.36, 0.25, 0.16)
	trunk_mat.roughness = 0.95

	var canopy_mat_a := StandardMaterial3D.new()
	canopy_mat_a.albedo_color = Color(0.28, 0.42, 0.2)
	canopy_mat_a.roughness = 0.95

	var canopy_mat_b := StandardMaterial3D.new()
	canopy_mat_b.albedo_color = Color(0.34, 0.46, 0.22)
	canopy_mat_b.roughness = 0.95

	var trunk_mesh := CylinderMesh.new()
	trunk_mesh.top_radius = 0.14
	trunk_mesh.bottom_radius = 0.2
	trunk_mesh.height = 2.2
	trunk_mesh.radial_segments = 6
	trunk_mesh.material = trunk_mat

	var canopy_mesh_a := SphereMesh.new()
	canopy_mesh_a.radius = 1.45
	canopy_mesh_a.height = 2.5
	canopy_mesh_a.radial_segments = 8
	canopy_mesh_a.rings = 4
	canopy_mesh_a.material = canopy_mat_a

	var canopy_mesh_b := SphereMesh.new()
	canopy_mesh_b.radius = 1.3
	canopy_mesh_b.height = 2.2
	canopy_mesh_b.radial_segments = 8
	canopy_mesh_b.rings = 4
	canopy_mesh_b.material = canopy_mat_b

	var tree_pairs := 14
	for i in tree_pairs:
		var z_pos := -18.0 - float(i) * 26.0
		for side: float in [-1.0, 1.0]:
			var offset_z := 0.0 if side < 0.0 else -11.0
			var tree_pos := Vector3(side * 9.8, 1.1, z_pos + offset_z)
			if _intersects_side_corridor(tree_pos, Vector3(1.45, 0.0, 1.45)):
				continue

			var trunk := MeshInstance3D.new()
			trunk.mesh = trunk_mesh
			trunk.position = tree_pos
			props.add_child(trunk)

			var canopy := MeshInstance3D.new()
			canopy.mesh = canopy_mesh_a if (i + int(side > 0.0)) % 2 == 0 else canopy_mesh_b
			canopy.position = Vector3(side * 9.8, 3.0, z_pos + offset_z)
			props.add_child(canopy)

func _build_buildings() -> void:
	var buildings := Node3D.new()
	buildings.name = "Buildings"
	add_child(buildings)

	var palette := [
		Color(0.62, 0.56, 0.48),
		Color(0.56, 0.46, 0.39),
		Color(0.49, 0.52, 0.55),
		Color(0.68, 0.62, 0.52),
		Color(0.52, 0.42, 0.36),
	]

	for i in building_count:
		for side: float in [-1.0, 1.0]:
			var idx := i * 2 + (0 if side < 0.0 else 1)
			var height := 6.0 + float(idx % 4) * 2.2
			var z_offset := 0.0 if side < 0.0 else -10.0
			var b_pos := Vector3(side * 16.5, height * 0.5, -22.0 - float(i) * building_spacing + z_offset)
			if _intersects_side_corridor(b_pos, Vector3(4.0, 0.0, 7.5)):
				continue

			var body := MeshInstance3D.new()
			var box := BoxMesh.new()
			box.size = Vector3(8.0, height, 15.0)
			var material := StandardMaterial3D.new()
			material.albedo_color = palette[idx % palette.size()]
			material.roughness = 0.88
			box.material = material
			body.mesh = box
			body.position = b_pos
			buildings.add_child(body)
