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

const SIDE_CORRIDOR_MIN_X := -38.0
const SIDE_CORRIDOR_MAX_X := -7.0
const SIDE_CORRIDOR_MIN_Z := -206.0
const SIDE_CORRIDOR_MAX_Z := -104.0

var _vc_matte_material: StandardMaterial3D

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

func _get_vc_matte_material() -> StandardMaterial3D:
	if _vc_matte_material == null:
		_vc_matte_material = StandardMaterial3D.new()
		_vc_matte_material.albedo_color = Color.WHITE
		_vc_matte_material.vertex_color_use_as_albedo = true
		_vc_matte_material.roughness = 0.9
	return _vc_matte_material

func _create_multimesh_instance(
	node_name: String,
	mesh: Mesh,
	transforms: Array[Transform3D],
	shadow_mode: GeometryInstance3D.ShadowCastingSetting,
	colors: Array[Color] = []
) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = not colors.is_empty()
	mm.mesh = mesh
	mm.instance_count = transforms.size()
	for i in transforms.size():
		mm.set_instance_transform(i, transforms[i])
	if mm.use_colors:
		for i in mini(transforms.size(), colors.size()):
			mm.set_instance_color(i, colors[i].srgb_to_linear())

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

	var vc_mat := _get_vc_matte_material()

	var dash_mesh := BoxMesh.new()
	dash_mesh.size = Vector3(0.15, 0.02, 3.0)
	dash_mesh.material = vc_mat

	var dash_count_clamped := maxi(dash_count, 0)
	var dash_transforms: Array[Transform3D] = []
	var dash_colors: Array[Color] = []
	dash_transforms.resize(dash_count_clamped)
	dash_colors.resize(dash_count_clamped)
	var dash_color := Color(0.9, 0.88, 0.78)
	for i in dash_count_clamped:
		dash_transforms[i] = Transform3D(
			Basis.IDENTITY,
			Vector3(0.0, 0.01, -5.0 - float(i) * dash_spacing)
		)
		dash_colors[i] = dash_color
	dashes.add_child(
		_create_multimesh_instance(
			"Dashes",
			dash_mesh,
			dash_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			dash_colors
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

	var kerb_mesh := BoxMesh.new()
	kerb_mesh.size = Vector3(0.42, 0.29, 2.8)
	kerb_mesh.material = _get_vc_matte_material()

	var amber_color := Color(0.88, 0.68, 0.2)
	var cream_color := Color(0.88, 0.86, 0.8)

	var amber_transforms: Array[Transform3D] = []
	var amber_colors: Array[Color] = []
	var cream_transforms: Array[Transform3D] = []
	var cream_colors: Array[Color] = []
	amber_transforms.resize(total)
	amber_colors.resize(total)
	cream_transforms.resize(total)
	cream_colors.resize(total)

	var idx := 0
	for side: float in [-1.0, 1.0]:
		for i in count_per_side:
			var z_base := 6.0 - float(i) * segment_spacing
			amber_transforms[idx] = Transform3D(
				Basis.IDENTITY,
				Vector3(side * 4.75, 0.145, z_base)
			)
			amber_colors[idx] = amber_color
			cream_transforms[idx] = Transform3D(
				Basis.IDENTITY,
				Vector3(side * 4.75, 0.145, z_base - 3.0)
			)
			cream_colors[idx] = cream_color
			idx += 1

	kerbs.add_child(
		_create_multimesh_instance(
			"AmberKerbs",
			kerb_mesh,
			amber_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			amber_colors
		)
	)
	kerbs.add_child(
		_create_multimesh_instance(
			"CreamKerbs",
			kerb_mesh,
			cream_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			cream_colors
		)
	)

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

	var vc_mat := _get_vc_matte_material()

	var soil_mesh := BoxMesh.new()
	soil_mesh.size = Vector3(1.0, 0.012, 1.0)
	soil_mesh.material = vc_mat

	var sand_mesh := BoxMesh.new()
	sand_mesh.size = Vector3(1.0, 0.016, 1.0)
	sand_mesh.material = vc_mat

	var soil_color := Color(0.36, 0.29, 0.2)
	var sand_color := Color(0.55, 0.45, 0.3)

	var patch_count := 80
	var soil_transforms: Array[Transform3D] = []
	var soil_colors: Array[Color] = []
	var sand_transforms: Array[Transform3D] = []
	var sand_colors: Array[Color] = []

	var rng := RandomNumberGenerator.new()
	rng.seed = 42

	for i in patch_count:
		var side_a := -1.0 if i % 2 == 0 else 1.0
		var sx_a := rng.randf_range(5.0, 18.0)
		var sz_a := rng.randf_range(6.0, 22.0)
		var p_a := Vector3(side_a * rng.randf_range(16.0, 95.0), -0.024, rng.randf_range(-420.0, 40.0))
		if not _intersects_side_corridor(p_a, Vector3(sx_a * 0.5, 0.0, sz_a * 0.5)):
			soil_transforms.append(Transform3D(Basis.IDENTITY.scaled(Vector3(sx_a, 1.0, sz_a)), p_a))
			soil_colors.append(soil_color)

		var side_b := 1.0 if i % 2 == 0 else -1.0
		var sx_b := rng.randf_range(4.0, 16.0)
		var sz_b := rng.randf_range(5.0, 18.0)
		var p_b := Vector3(side_b * rng.randf_range(15.0, 90.0), -0.02, rng.randf_range(-420.0, 40.0))
		if not _intersects_side_corridor(p_b, Vector3(sx_b * 0.5, 0.0, sz_b * 0.5)):
			sand_transforms.append(Transform3D(Basis.IDENTITY.scaled(Vector3(sx_b, 1.0, sz_b)), p_b))
			sand_colors.append(sand_color)

	detail.add_child(
		_create_multimesh_instance(
			"SoilPatches",
			soil_mesh,
			soil_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			soil_colors
		)
	)
	detail.add_child(
		_create_multimesh_instance(
			"SandPatches",
			sand_mesh,
			sand_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			sand_colors
		)
	)

func _build_roadside_props(parent: Node3D) -> void:
	var props := Node3D.new()
	props.name = "RoadsideProps"
	parent.add_child(props)

	var vc_mat := _get_vc_matte_material()

	var lamp_mat := StandardMaterial3D.new()
	lamp_mat.albedo_color = Color(0.95, 0.9, 0.74)
	lamp_mat.roughness = 0.4

	var pole_mesh := BoxMesh.new()
	pole_mesh.size = Vector3(0.14, 4.8, 0.14)
	pole_mesh.material = vc_mat

	var arm_mesh := BoxMesh.new()
	arm_mesh.size = Vector3(1.1, 0.1, 0.12)
	arm_mesh.material = vc_mat

	var head_mesh := BoxMesh.new()
	head_mesh.size = Vector3(0.4, 0.12, 0.22)
	head_mesh.material = lamp_mat

	var pole_color := Color(0.22, 0.24, 0.27)
	var pole_transforms: Array[Transform3D] = []
	var pole_colors: Array[Color] = []
	var arm_transforms: Array[Transform3D] = []
	var arm_colors: Array[Color] = []
	var head_transforms: Array[Transform3D] = []

	var lamp_pairs := 16
	for i in lamp_pairs:
		var z_pos := -10.0 - float(i) * 24.0
		for side: float in [-1.0, 1.0]:
			var pole_pos := Vector3(side * 7.25, 2.4, z_pos)
			if _intersects_side_corridor(pole_pos, Vector3(0.07, 0.0, 0.07)):
				continue

			pole_transforms.append(Transform3D(Basis.IDENTITY, pole_pos))
			pole_colors.append(pole_color)
			arm_transforms.append(Transform3D(Basis.IDENTITY, Vector3(side * 6.7, 4.75, z_pos)))
			arm_colors.append(pole_color)
			head_transforms.append(Transform3D(Basis.IDENTITY, Vector3(side * 6.22, 4.66, z_pos)))

	props.add_child(
		_create_multimesh_instance(
			"LampPoles",
			pole_mesh,
			pole_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON,
			pole_colors
		)
	)
	props.add_child(
		_create_multimesh_instance(
			"LampArms",
			arm_mesh,
			arm_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON,
			arm_colors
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

	var trunk_mesh := CylinderMesh.new()
	trunk_mesh.top_radius = 0.14
	trunk_mesh.bottom_radius = 0.2
	trunk_mesh.height = 2.2
	trunk_mesh.radial_segments = 6
	trunk_mesh.material = vc_mat

	var canopy_mesh_a := SphereMesh.new()
	canopy_mesh_a.radius = 1.45
	canopy_mesh_a.height = 2.5
	canopy_mesh_a.radial_segments = 8
	canopy_mesh_a.rings = 4
	canopy_mesh_a.material = vc_mat

	var canopy_mesh_b := SphereMesh.new()
	canopy_mesh_b.radius = 1.3
	canopy_mesh_b.height = 2.2
	canopy_mesh_b.radial_segments = 8
	canopy_mesh_b.rings = 4
	canopy_mesh_b.material = vc_mat

	var trunk_color := Color(0.36, 0.25, 0.16)
	var canopy_color_a := Color(0.28, 0.42, 0.2)
	var canopy_color_b := Color(0.34, 0.46, 0.22)

	var trunk_transforms: Array[Transform3D] = []
	var trunk_colors: Array[Color] = []
	var canopy_a_transforms: Array[Transform3D] = []
	var canopy_a_colors: Array[Color] = []
	var canopy_b_transforms: Array[Transform3D] = []
	var canopy_b_colors: Array[Color] = []

	var tree_pairs := 14
	for i in tree_pairs:
		var z_pos := -18.0 - float(i) * 26.0
		for side: float in [-1.0, 1.0]:
			var offset_z := 0.0 if side < 0.0 else -11.0
			var tree_pos := Vector3(side * 9.8, 1.1, z_pos + offset_z)
			if _intersects_side_corridor(tree_pos, Vector3(1.45, 0.0, 1.45)):
				continue

			trunk_transforms.append(Transform3D(Basis.IDENTITY, tree_pos))
			trunk_colors.append(trunk_color)
			var canopy_xf := Transform3D(Basis.IDENTITY, Vector3(side * 9.8, 3.0, z_pos + offset_z))
			if (i + int(side > 0.0)) % 2 == 0:
				canopy_a_transforms.append(canopy_xf)
				canopy_a_colors.append(canopy_color_a)
			else:
				canopy_b_transforms.append(canopy_xf)
				canopy_b_colors.append(canopy_color_b)

	props.add_child(
		_create_multimesh_instance(
			"TreeTrunks",
			trunk_mesh,
			trunk_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON,
			trunk_colors
		)
	)
	props.add_child(
		_create_multimesh_instance(
			"TreeCanopiesA",
			canopy_mesh_a,
			canopy_a_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON,
			canopy_a_colors
		)
	)
	props.add_child(
		_create_multimesh_instance(
			"TreeCanopiesB",
			canopy_mesh_b,
			canopy_b_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON,
			canopy_b_colors
		)
	)

func _build_buildings(parent: Node3D) -> void:
	var buildings := Node3D.new()
	buildings.name = "Buildings"
	parent.add_child(buildings)

	var vc_mat := _get_vc_matte_material()

	# Five shared Dairut plaster/brick/concrete palette materials.
	var palette: Array[Color] = [
		Color(0.82, 0.75, 0.62), # sunlit cream
		Color(0.75, 0.65, 0.50), # sand
		Color(0.68, 0.52, 0.35), # dusty ochre
		Color(0.58, 0.32, 0.24), # faded brick
		Color(0.52, 0.52, 0.50), # concrete grey
	]
	var palette_materials: Array[StandardMaterial3D] = []
	for color: Color in palette:
		var material := StandardMaterial3D.new()
		material.albedo_color = color
		material.roughness = 0.88
		palette_materials.append(material)

	var glass_mat := StandardMaterial3D.new()
	glass_mat.albedo_color = Color(0.10, 0.13, 0.16)
	glass_mat.roughness = 0.22

	var iron_mat := StandardMaterial3D.new()
	iron_mat.albedo_color = Color(0.14, 0.14, 0.14)
	iron_mat.roughness = 0.55
	iron_mat.metallic = 0.55

	var dish_mat := StandardMaterial3D.new()
	dish_mat.albedo_color = Color(0.70, 0.71, 0.73)
	dish_mat.roughness = 0.45
	dish_mat.metallic = 0.35

	var shutter_teal_color := Color(0.18, 0.32, 0.34)
	var shutter_brown_color := Color(0.28, 0.20, 0.14)
	var tank_cream_color := Color(0.80, 0.78, 0.68)
	var tank_black_color := Color(0.12, 0.12, 0.13)
	var stand_iron_color := Color(0.14, 0.14, 0.14)

	var right_zs: Array[float] = [
		-18.0, -32.0, -46.0, -60.0, -74.0, -88.0, -102.0,
		-116.0, -130.0, -144.0, -158.0, -172.0, -186.0, -200.0,
	]
	var left_zs: Array[float] = [
		-18.0, -32.0, -46.0, -60.0, -74.0, -88.0,
		-214.0, -228.0, -242.0, -256.0,
	]
	var heights: Array[float] = [6.2, 7.4, 8.4, 10.6]
	var dish_indices := [0, 1, 3, 4, 6, 8, 9, 11, 13, 14, 16, 18, 20, 22]

	var lot_depth_x := 8.0
	var lot_width_z := 12.0
	var center_x_abs := 16.5
	var facade_x_abs := 12.5
	var floor_height := 3.0

	var building_meshes: Dictionary = {}

	var window_transforms: Array[Transform3D] = []
	var shutter_teal_transforms: Array[Transform3D] = []
	var shutter_teal_colors: Array[Color] = []
	var shutter_brown_transforms: Array[Transform3D] = []
	var shutter_brown_colors: Array[Color] = []
	var balcony_slab_transforms: Array[Transform3D] = []
	var balcony_rail_transforms: Array[Transform3D] = []
	var parapet_transforms: Array[Transform3D] = []
	var parapet_colors: Array[Color] = []
	var tank_transforms: Array[Transform3D] = []
	var tank_colors: Array[Color] = []
	var stand_transforms: Array[Transform3D] = []
	var stand_colors: Array[Color] = []
	var dish_transforms: Array[Transform3D] = []

	var win_idx := 0
	var b_idx := 0

	var placements: Array[Vector2] = []
	for z_val: float in right_zs:
		placements.append(Vector2(1.0, z_val))
	for z_val: float in left_zs:
		placements.append(Vector2(-1.0, z_val))

	for entry: Vector2 in placements:
		var side := entry.x
		var z_center := entry.y
		var height_idx := b_idx % heights.size()
		var height := heights[height_idx]
		var color_idx := b_idx % palette.size()
		var b_color := palette[color_idx]
		var b_pos := Vector3(side * center_x_abs, height * 0.5, z_center)

		if _intersects_side_corridor(b_pos, Vector3(lot_depth_x * 0.5, 0.0, lot_width_z * 0.5)):
			b_idx += 1
			continue

		var mesh_key := height_idx * palette_materials.size() + color_idx
		var box: BoxMesh = building_meshes.get(mesh_key) as BoxMesh
		if box == null:
			box = BoxMesh.new()
			box.size = Vector3(lot_depth_x, height, lot_width_z)
			box.material = palette_materials[color_idx]
			building_meshes[mesh_key] = box

		var body := MeshInstance3D.new()
		body.mesh = box
		body.position = b_pos
		buildings.add_child(body)

		# Parapets: 4 thin boxes per building (0.35 m high, 0.15 m thick, matching building color).
		var p_y := height + 0.175
		var p_specs: Array = [
			[Vector3(b_pos.x - side * 3.925, p_y, z_center), Vector3(0.15, 0.35, lot_width_z)],
			[Vector3(b_pos.x + side * 3.925, p_y, z_center), Vector3(0.15, 0.35, lot_width_z)],
			[Vector3(b_pos.x, p_y, z_center + 5.925), Vector3(lot_depth_x - 0.3, 0.35, 0.15)],
			[Vector3(b_pos.x, p_y, z_center - 5.925), Vector3(lot_depth_x - 0.3, 0.35, 0.15)],
		]
		for spec in p_specs:
			var p_pos: Vector3 = spec[0]
			var p_scale: Vector3 = spec[1]
			if not _intersects_side_corridor(p_pos, p_scale * 0.5):
				parapet_transforms.append(Transform3D(Basis.IDENTITY.scaled(p_scale), p_pos))
				parapet_colors.append(b_color)

		# Windows (3 per floor, spaced 2.4 m along z, sill 1.0 m above floor) and shutters (60%).
		var floor_count := 2 if height < 8.0 else 3
		var win_x := side * (facade_x_abs - 0.04)
		var shutter_x := side * (facade_x_abs - 0.055)
		var use_teal := b_idx % 2 == 0

		for fl in floor_count:
			var win_y := float(fl) * floor_height + 1.0 + 0.6
			for slot in [-1, 0, 1]:
				var win_z := z_center + float(slot) * 2.4
				var win_pos := Vector3(win_x, win_y, win_z)
				if not _intersects_side_corridor(win_pos, Vector3(0.04, 0.0, 0.45)):
					window_transforms.append(Transform3D(Basis.IDENTITY, win_pos))

				var mod5 := win_idx % 5
				if mod5 == 0 or mod5 == 2 or mod5 == 4:
					for dir_z: float in [-1.0, 1.0]:
						var s_pos := Vector3(shutter_x, win_y, win_z + dir_z * 0.675)
						if not _intersects_side_corridor(s_pos, Vector3(0.025, 0.0, 0.225)):
							var s_xf := Transform3D(Basis.IDENTITY, s_pos)
							if use_teal:
								shutter_teal_transforms.append(s_xf)
								shutter_teal_colors.append(shutter_teal_color)
							else:
								shutter_brown_transforms.append(s_xf)
								shutter_brown_colors.append(shutter_brown_color)
				win_idx += 1

		# Balconies: 18 total (6 buildings at 7.4 m get 1 balcony; 6 at 10.6 m get 2 balconies).
		var balcony_floors: Array[int] = []
		if height_idx == 1:
			balcony_floors.append(1)
		elif height_idx == 3:
			balcony_floors.append(1)
			balcony_floors.append(2)

		for b_fl: int in balcony_floors:
			var floor_y := float(b_fl) * floor_height
			var slab_pos := Vector3(side * (facade_x_abs - 0.55), floor_y + 0.075, z_center)
			if not _intersects_side_corridor(slab_pos, Vector3(0.55, 0.0, 1.1)):
				balcony_slab_transforms.append(Transform3D(Basis.IDENTITY, slab_pos))
				var rail_y := floor_y + 0.15 + 0.45
				var r_specs: Array = [
					[Vector3(side * (facade_x_abs - 1.075), rail_y, z_center), Vector3(0.05, 0.9, 2.2)],
					[Vector3(side * (facade_x_abs - 0.55), rail_y, z_center - 1.075), Vector3(1.1, 0.9, 0.05)],
					[Vector3(side * (facade_x_abs - 0.55), rail_y, z_center + 1.075), Vector3(1.1, 0.9, 0.05)],
				]
				for r_spec in r_specs:
					var r_pos: Vector3 = r_spec[0]
					var r_scale: Vector3 = r_spec[1]
					if not _intersects_side_corridor(r_pos, r_scale * 0.5):
						balcony_rail_transforms.append(Transform3D(Basis.IDENTITY.scaled(r_scale), r_pos))

		# Rooftop water tank: 1 per building (24 total), radius 0.45 m, height 1.0 m, on a 0.3 m stand.
		var tank_off_x := 1.4 if b_idx % 2 == 0 else -1.4
		var tank_off_z := 2.5 if (b_idx >> 1) % 2 == 0 else -2.5
		var tank_pos := Vector3(b_pos.x + tank_off_x, height + 0.3 + 0.5, z_center + tank_off_z)
		if not _intersects_side_corridor(tank_pos, Vector3(0.45, 0.0, 0.45)):
			tank_transforms.append(Transform3D(Basis.IDENTITY, tank_pos))
			tank_colors.append(tank_cream_color if b_idx % 3 != 0 else tank_black_color)
			stand_transforms.append(
				Transform3D(Basis.IDENTITY, Vector3(tank_pos.x, height + 0.15, tank_pos.z))
			)
			stand_colors.append(stand_iron_color)

		# Satellite dishes: 14 total, tilted 25 degrees.
		if b_idx in dish_indices:
			var dish_off_x := -1.8 if b_idx % 2 == 0 else 1.8
			var dish_off_z := -3.0 if (b_idx >> 1) % 2 == 0 else 3.0
			var dish_pos := Vector3(b_pos.x + dish_off_x, height + 0.35, z_center + dish_off_z)
			if not _intersects_side_corridor(dish_pos, Vector3(0.35, 0.0, 0.35)):
				var dish_basis := Basis.IDENTITY.rotated(Vector3.RIGHT, deg_to_rad(25.0))
				var yaw := deg_to_rad(float((b_idx * 17) % 30) - 15.0)
				dish_basis = Basis.IDENTITY.rotated(Vector3.UP, yaw) * dish_basis
				dish_transforms.append(Transform3D(dish_basis, dish_pos))

		b_idx += 1

	var window_mesh := BoxMesh.new()
	window_mesh.size = Vector3(0.08, 1.2, 0.9)
	window_mesh.material = glass_mat

	var shutter_mesh := BoxMesh.new()
	shutter_mesh.size = Vector3(0.05, 1.2, 0.45)
	shutter_mesh.material = vc_mat

	var balcony_slab_mesh := BoxMesh.new()
	balcony_slab_mesh.size = Vector3(1.1, 0.15, 2.2)
	balcony_slab_mesh.material = iron_mat

	var unit_iron_mesh := BoxMesh.new()
	unit_iron_mesh.size = Vector3(1.0, 1.0, 1.0)
	unit_iron_mesh.material = iron_mat

	var unit_parapet_mesh := BoxMesh.new()
	unit_parapet_mesh.size = Vector3(1.0, 1.0, 1.0)
	unit_parapet_mesh.material = vc_mat

	var tank_mesh := CylinderMesh.new()
	tank_mesh.top_radius = 0.45
	tank_mesh.bottom_radius = 0.45
	tank_mesh.height = 1.0
	tank_mesh.radial_segments = 8
	tank_mesh.material = vc_mat

	var stand_mesh := BoxMesh.new()
	stand_mesh.size = Vector3(0.7, 0.3, 0.7)
	stand_mesh.material = vc_mat

	var dish_mesh := CylinderMesh.new()
	dish_mesh.top_radius = 0.35
	dish_mesh.bottom_radius = 0.06
	dish_mesh.height = 0.06
	dish_mesh.radial_segments = 8
	dish_mesh.material = dish_mat

	buildings.add_child(
		_create_multimesh_instance(
			"Windows",
			window_mesh,
			window_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)
	)
	buildings.add_child(
		_create_multimesh_instance(
			"ShuttersTeal",
			shutter_mesh,
			shutter_teal_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			shutter_teal_colors
		)
	)
	buildings.add_child(
		_create_multimesh_instance(
			"ShuttersBrown",
			shutter_mesh,
			shutter_brown_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			shutter_brown_colors
		)
	)
	buildings.add_child(
		_create_multimesh_instance(
			"BalconySlabs",
			balcony_slab_mesh,
			balcony_slab_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)
	)
	buildings.add_child(
		_create_multimesh_instance(
			"BalconyRailings",
			unit_iron_mesh,
			balcony_rail_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)
	)
	buildings.add_child(
		_create_multimesh_instance(
			"Parapets",
			unit_parapet_mesh,
			parapet_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			parapet_colors
		)
	)
	buildings.add_child(
		_create_multimesh_instance(
			"WaterTanks",
			tank_mesh,
			tank_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			tank_colors
		)
	)
	buildings.add_child(
		_create_multimesh_instance(
			"TankStands",
			stand_mesh,
			stand_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			stand_colors
		)
	)
	buildings.add_child(
		_create_multimesh_instance(
			"SatelliteDishes",
			dish_mesh,
			dish_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)
	)
