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

func _create_multimesh_instance(
	node_name: String,
	mesh: Mesh,
	transforms: Array[Transform3D],
	shadow_mode: GeometryInstance3D.ShadowCastingSetting
) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = transforms.size()
	for i in transforms.size():
		mm.set_instance_transform(i, transforms[i])

	var inst := MultiMeshInstance3D.new()
	inst.name = node_name
	inst.multimesh = mm
	inst.cast_shadow = shadow_mode
	return inst

## Road markings, painted kerbs, ground verges, streetlamps, trees, and
## buildings are built from primitives here to keep the scene file readable.
func _build_street_dressing() -> void:
	var dressing_root := Node3D.new()
	dressing_root.name = "T05Dressing"
	add_child(dressing_root)

	_build_road_markings(dressing_root)
	_build_painted_kerbs(dressing_root)
	_build_ground_detail(dressing_root)
	_build_roadside_props(dressing_root)
	_build_buildings(dressing_root)

func _build_road_markings(parent: Node3D) -> void:
	var dashes := Node3D.new()
	dashes.name = "CenterDashes"
	parent.add_child(dashes)

	var dash_mesh := BoxMesh.new()
	dash_mesh.size = Vector3(0.15, 0.02, 3.0)
	var dash_material := StandardMaterial3D.new()
	dash_material.albedo_color = Color(0.9, 0.88, 0.78)
	dash_material.roughness = 0.9
	dash_mesh.material = dash_material

	var dash_transforms: Array[Transform3D] = []
	dash_transforms.resize(maxi(dash_count, 0))
	for i in maxi(dash_count, 0):
		dash_transforms[i] = Transform3D(
			Basis.IDENTITY,
			Vector3(0.0, 0.01, -5.0 - float(i) * dash_spacing)
		)
	dashes.add_child(
		_create_multimesh_instance(
			"Dashes",
			dash_mesh,
			dash_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)
	)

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

func _build_painted_kerbs(parent: Node3D) -> void:
	var kerbs := Node3D.new()
	kerbs.name = "PaintedKerbs"
	parent.add_child(kerbs)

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

	var amber_transforms: Array[Transform3D] = []
	var cream_transforms: Array[Transform3D] = []
	amber_transforms.resize(total)
	cream_transforms.resize(total)

	var idx := 0
	for side: float in [-1.0, 1.0]:
		for i in count_per_side:
			var z_base := 6.0 - float(i) * segment_spacing
			amber_transforms[idx] = Transform3D(
				Basis.IDENTITY,
				Vector3(side * 4.75, 0.145, z_base)
			)
			cream_transforms[idx] = Transform3D(
				Basis.IDENTITY,
				Vector3(side * 4.75, 0.145, z_base - 3.0)
			)
			idx += 1

	kerbs.add_child(
		_create_multimesh_instance(
			"AmberKerbs",
			amber_mesh,
			amber_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)
	)
	kerbs.add_child(
		_create_multimesh_instance(
			"CreamKerbs",
			cream_mesh,
			cream_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)
	)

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

func _build_ground_detail(parent: Node3D) -> void:
	var detail := Node3D.new()
	detail.name = "GroundDetail"
	parent.add_child(detail)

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

	detail.add_child(
		_create_multimesh_instance(
			"SoilPatches",
			soil_mesh,
			soil_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)
	)
	detail.add_child(
		_create_multimesh_instance(
			"SandPatches",
			sand_mesh,
			sand_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)
	)

func _build_roadside_props(parent: Node3D) -> void:
	var props := Node3D.new()
	props.name = "RoadsideProps"
	parent.add_child(props)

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

	var pole_transforms: Array[Transform3D] = []
	var arm_transforms: Array[Transform3D] = []
	var head_transforms: Array[Transform3D] = []

	var lamp_pairs := 16
	for i in lamp_pairs:
		var z_pos := -10.0 - float(i) * 24.0
		for side: float in [-1.0, 1.0]:
			var pole_pos := Vector3(side * 7.25, 2.4, z_pos)
			if _intersects_side_corridor(pole_pos, Vector3(0.07, 0.0, 0.07)):
				continue

			pole_transforms.append(Transform3D(Basis.IDENTITY, pole_pos))
			arm_transforms.append(Transform3D(Basis.IDENTITY, Vector3(side * 6.7, 4.75, z_pos)))
			head_transforms.append(Transform3D(Basis.IDENTITY, Vector3(side * 6.22, 4.66, z_pos)))

	props.add_child(
		_create_multimesh_instance(
			"LampPoles",
			pole_mesh,
			pole_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		)
	)
	props.add_child(
		_create_multimesh_instance(
			"LampArms",
			arm_mesh,
			arm_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		)
	)
	props.add_child(
		_create_multimesh_instance(
			"LampHeads",
			head_mesh,
			head_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)
	)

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

	var trunk_transforms: Array[Transform3D] = []
	var canopy_a_transforms: Array[Transform3D] = []
	var canopy_b_transforms: Array[Transform3D] = []

	var tree_pairs := 14
	for i in tree_pairs:
		var z_pos := -18.0 - float(i) * 26.0
		for side: float in [-1.0, 1.0]:
			var offset_z := 0.0 if side < 0.0 else -11.0
			var tree_pos := Vector3(side * 9.8, 1.1, z_pos + offset_z)
			if _intersects_side_corridor(tree_pos, Vector3(1.45, 0.0, 1.45)):
				continue

			trunk_transforms.append(Transform3D(Basis.IDENTITY, tree_pos))
			var canopy_xf := Transform3D(Basis.IDENTITY, Vector3(side * 9.8, 3.0, z_pos + offset_z))
			if (i + int(side > 0.0)) % 2 == 0:
				canopy_a_transforms.append(canopy_xf)
			else:
				canopy_b_transforms.append(canopy_xf)

	props.add_child(
		_create_multimesh_instance(
			"TreeTrunks",
			trunk_mesh,
			trunk_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		)
	)
	props.add_child(
		_create_multimesh_instance(
			"TreeCanopiesA",
			canopy_mesh_a,
			canopy_a_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		)
	)
	props.add_child(
		_create_multimesh_instance(
			"TreeCanopiesB",
			canopy_mesh_b,
			canopy_b_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		)
	)

func _build_buildings(parent: Node3D) -> void:
	var buildings := Node3D.new()
	buildings.name = "Buildings"
	parent.add_child(buildings)

	var palette: Array[Color] = [
		Color(0.62, 0.56, 0.48),
		Color(0.56, 0.46, 0.39),
		Color(0.49, 0.52, 0.55),
		Color(0.68, 0.62, 0.52),
		Color(0.52, 0.42, 0.36),
	]

	var palette_materials: Array[StandardMaterial3D] = []
	for color: Color in palette:
		var material := StandardMaterial3D.new()
		material.albedo_color = color
		material.roughness = 0.88
		palette_materials.append(material)

	var building_meshes: Dictionary = {}

	for i in building_count:
		for side: float in [-1.0, 1.0]:
			var idx := i * 2 + (0 if side < 0.0 else 1)
			var height_idx := idx % 4
			var height := 6.0 + float(height_idx) * 2.2
			var color_idx := idx % palette_materials.size()
			var z_offset := 0.0 if side < 0.0 else -10.0
			var b_pos := Vector3(side * 16.5, height * 0.5, -22.0 - float(i) * building_spacing + z_offset)
			if _intersects_side_corridor(b_pos, Vector3(4.0, 0.0, 7.5)):
				continue

			var mesh_key := height_idx * palette_materials.size() + color_idx
			var box: BoxMesh = building_meshes.get(mesh_key) as BoxMesh
			if box == null:
				box = BoxMesh.new()
				box.size = Vector3(8.0, height, 15.0)
				box.material = palette_materials[color_idx]
				building_meshes[mesh_key] = box

			var body := MeshInstance3D.new()
			body.mesh = box
			body.position = b_pos
			buildings.add_child(body)
