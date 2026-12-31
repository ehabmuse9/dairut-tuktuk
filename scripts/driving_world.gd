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
const PEDESTRIAN_COUNT := 14
const SHOPKEEPER_COUNT := 8
const FORK_VISIBILITY_END := 70.0
const SIGN_VISIBILITY_END := 70.0
const RIVAL_RESOLVE_RETRY_INTERVAL := 0.5

var _vc_matte_material: StandardMaterial3D
var _iron_material: StandardMaterial3D
var _palette_materials: Array[StandardMaterial3D] = []
var _sign_dark_material: StandardMaterial3D
var _player_panel_material: StandardMaterial3D
var _rival_panel_material: StandardMaterial3D

# Preallocated character animation buffers (zero per-frame allocation).
var _char_heads_mm: MultiMesh
var _char_torsos_mm: MultiMesh
var _char_legs_mm: MultiMesh
var _char_count := 0
var _char_base_pos: PackedVector3Array = PackedVector3Array()
var _char_base_yaw: PackedFloat32Array = PackedFloat32Array()
var _char_scale: PackedFloat32Array = PackedFloat32Array()
var _char_phase: PackedFloat32Array = PackedFloat32Array()
var _char_bob_amp: PackedFloat32Array = PackedFloat32Array()
var _char_sway_rad: PackedFloat32Array = PackedFloat32Array()
var _char_freq_omega: PackedFloat32Array = PackedFloat32Array()
var _char_anim_time := 0.0

# Cosmetic tuk-tuk follower rigs (no physics bodies, read-only transform copies).
var _player_kit: Node3D
var _rival_kit: Node3D
var _player_target: Node3D
var _rival_target: Node3D
var _rival_resolve_cooldown := 0.0
var _dressing_root: Node3D

func _ready() -> void:
	_build_street_dressing()
	if tuktuk == null:
		push_error("DrivingWorld: tuktuk not found at %s" % tuktuk_path)
	if ride_manager != null:
		ride_manager.modal_state_changed.connect(_on_modal_state_changed)

func _physics_process(delta: float) -> void:
	if tuktuk != null:
		if ride_manager != null and ride_manager.is_driving_blocked():
			tuktuk.set_throttle(false)
			tuktuk.set_brake(false)
			tuktuk.set_steer(0.0)
		else:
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

	if _rival_resolve_cooldown > 0.0:
		_rival_resolve_cooldown = maxf(0.0, _rival_resolve_cooldown - delta)

	_sync_tuktuk_kits(true)
	_sync_tuktuk_kits.call_deferred(false)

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

func _process(delta: float) -> void:
	if _char_count > 0:
		_update_characters(delta)

	_sync_tuktuk_kits(false)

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

func _sync_tuktuk_kits(allow_rival_search: bool = false) -> void:
	if _player_kit != null and is_instance_valid(_player_kit):
		if _player_target == null or not is_instance_valid(_player_target):
			_player_target = _resolve_player_target()
		if _player_target != null and is_instance_valid(_player_target):
			_player_kit.visible = true
			_player_kit.global_transform = _player_target.global_transform
		else:
			_player_kit.visible = false

	if _rival_kit != null and is_instance_valid(_rival_kit):
		if _rival_target == null or not is_instance_valid(_rival_target):
			_rival_target = null
			_rival_kit.visible = false
			if allow_rival_search and _rival_resolve_cooldown <= 0.0:
				_rival_resolve_cooldown = RIVAL_RESOLVE_RETRY_INTERVAL
				_rival_target = _resolve_rival_target()
		if _rival_target != null and is_instance_valid(_rival_target):
			_rival_kit.visible = true
			_rival_kit.global_transform = _rival_target.global_transform
		else:
			_rival_kit.visible = false

func _resolve_player_target() -> Node3D:
	if tuktuk == null or not is_instance_valid(tuktuk):
		return null
	var body := tuktuk.get_node_or_null("Body") as Node3D
	if body != null and is_instance_valid(body):
		return body
	return tuktuk

func _resolve_rival_target() -> Node3D:
	for candidate_name in ["RivalTuktuk", "Rival", "RivalTukTuk", "RivalVehicle"]:
		var node := get_node_or_null(candidate_name) as Node3D
		if node != null and is_instance_valid(node) and node != tuktuk:
			return node

	for child in find_children("*", "Node3D", true, false):
		var n3d := child as Node3D
		if n3d == null or not is_instance_valid(n3d) or n3d == tuktuk:
			continue
		if _dressing_root != null and (_dressing_root == n3d or _dressing_root.is_ancestor_of(n3d)):
			continue
		var script_res: Script = n3d.get_script() as Script
		if script_res != null and script_res.resource_path.to_lower().contains("rival_tuktuk"):
			return n3d
		if n3d.name.to_lower().contains("rival") and n3d.get_parent() == self:
			return n3d

	return null

func _update_characters(delta: float) -> void:
	if _char_heads_mm == null or _char_torsos_mm == null or _char_legs_mm == null:
		return
	_char_anim_time += delta
	var count := mini(
		_char_count,
		mini(_char_heads_mm.instance_count, mini(_char_torsos_mm.instance_count, _char_legs_mm.instance_count))
	)
	for i in count:
		var base := _char_base_pos[i]
		if absf(base.x) < 5.5:
			continue
		var phase := _char_anim_time * _char_freq_omega[i] + _char_phase[i]
		var bob := sin(phase) * _char_bob_amp[i]
		var sway := sin(phase * 0.5) * _char_sway_rad[i]
		var s := _char_scale[i]
		var yaw := _char_base_yaw[i]
		var yaw_basis := Basis.IDENTITY.rotated(Vector3.UP, yaw)
		var scale_basis := Basis.IDENTITY.scaled(Vector3(s, s, s))

		var leg_basis := yaw_basis * scale_basis
		_char_legs_mm.set_instance_transform(
			i,
			Transform3D(leg_basis, Vector3(base.x, 0.36 * s, base.z))
		)

		var body_basis := yaw_basis * Basis.IDENTITY.rotated(Vector3.FORWARD, sway) * scale_basis
		_char_torsos_mm.set_instance_transform(
			i,
			Transform3D(body_basis, Vector3(base.x, 1.01 * s + bob, base.z))
		)
		_char_heads_mm.set_instance_transform(
			i,
			Transform3D(body_basis, Vector3(base.x, 1.46 * s + bob * 1.15, base.z))
		)

func _get_vc_matte_material() -> StandardMaterial3D:
	if _vc_matte_material == null:
		_vc_matte_material = StandardMaterial3D.new()
		_vc_matte_material.albedo_color = Color.WHITE
		_vc_matte_material.vertex_color_use_as_albedo = true
		_vc_matte_material.roughness = 0.9
	return _vc_matte_material

func _get_iron_material() -> StandardMaterial3D:
	if _iron_material == null:
		_iron_material = StandardMaterial3D.new()
		_iron_material.albedo_color = Color(0.14, 0.14, 0.14)
		_iron_material.roughness = 0.55
		_iron_material.metallic = 0.55
	return _iron_material

func _resolve_existing_font() -> Font:
	for root_name in ["RideUI", "HUD"]:
		var ui_root := get_node_or_null(root_name)
		if ui_root == null:
			continue
		var nodes := ui_root.find_children("*", "Control", true, false)
		if ui_root is Control:
			nodes.push_front(ui_root)
		for node in nodes:
			var ctrl := node as Control
			if ctrl == null:
				continue
			if ctrl.has_theme_font_override("font"):
				var override_font := ctrl.get_theme_font("font")
				if override_font != null:
					return override_font
			if ctrl is Label:
				var lbl := ctrl as Label
				if lbl.label_settings != null and lbl.label_settings.font != null:
					return lbl.label_settings.font
			if ctrl.theme != null and ctrl.theme.default_font != null:
				return ctrl.theme.default_font

	var project_theme := ThemeDB.get_project_theme()
	if project_theme != null and project_theme.default_font != null:
		return project_theme.default_font

	if speed_label != null:
		var label_font := speed_label.get_theme_font("font")
		if label_font != null:
			return label_font

	return ThemeDB.fallback_font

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

## Road markings, painted kerbs, ground verges, streetlamps, trees, utility
## poles/wires, buildings, shopfronts, characters, tuk-tuk kits, fork dressing,
## and atmosphere are built here.
func _build_street_dressing() -> void:
	if _dressing_root != null and is_instance_valid(_dressing_root):
		var prev_parent := _dressing_root.get_parent()
		if prev_parent != null:
			prev_parent.remove_child(_dressing_root)
		_dressing_root.queue_free()
		_dressing_root = null
	var existing_root := get_node_or_null("T05Dressing")
	if existing_root != null:
		remove_child(existing_root)
		existing_root.queue_free()

	_char_heads_mm = null
	_char_torsos_mm = null
	_char_legs_mm = null
	_char_count = 0
	_player_kit = null
	_rival_kit = null
	_player_target = null
	_rival_target = null
	_rival_resolve_cooldown = 0.0

	var dressing_root := Node3D.new()
	dressing_root.name = "T05Dressing"
	add_child(dressing_root)
	_dressing_root = dressing_root

	_build_road_markings(dressing_root)
	_build_kerbs_and_ground(dressing_root)
	_build_roadside_props(dressing_root)
	_build_utility_lines(dressing_root)
	_build_buildings(dressing_root)
	_build_shops(dressing_root)
	_build_characters(dressing_root)
	_build_tuktuk_kits(dressing_root)
	_build_fork_area(dressing_root)
	_build_atmosphere(dressing_root)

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

func _intersects_side_corridor(pos: Vector3, half_extents: Vector3) -> bool:
	return (
		pos.x + half_extents.x >= SIDE_CORRIDOR_MIN_X
		and pos.x - half_extents.x <= SIDE_CORRIDOR_MAX_X
		and pos.z + half_extents.z >= SIDE_CORRIDOR_MIN_Z
		and pos.z - half_extents.z <= SIDE_CORRIDOR_MAX_Z
	)

func _build_kerbs_and_ground(parent: Node3D) -> void:
	var kerbs := Node3D.new()
	kerbs.name = "PaintedKerbs"
	parent.add_child(kerbs)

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

	# Share one MultiMesh for kerbs and ground patches to stay within the 24-MultiMesh budget.
	var unit_mesh := BoxMesh.new()
	unit_mesh.size = Vector3(1.0, 1.0, 1.0)
	unit_mesh.material = _get_vc_matte_material()

	var transforms: Array[Transform3D] = []
	var colors: Array[Color] = []

	var segment_spacing := 6.0
	var count_per_side := 67
	var kerb_scale := Vector3(0.42, 0.29, 2.8)
	var kerb_basis := Basis.IDENTITY.scaled(kerb_scale)
	var amber_color := Color(0.88, 0.68, 0.2)
	var cream_color := Color(0.88, 0.86, 0.8)

	for side: float in [-1.0, 1.0]:
		for i in count_per_side:
			var z_base := 6.0 - float(i) * segment_spacing
			transforms.append(Transform3D(kerb_basis, Vector3(side * 4.75, 0.145, z_base)))
			colors.append(amber_color)
			transforms.append(Transform3D(kerb_basis, Vector3(side * 4.75, 0.145, z_base - 3.0)))
			colors.append(cream_color)

	var soil_color := Color(0.36, 0.29, 0.2)
	var sand_color := Color(0.55, 0.45, 0.3)
	var patch_count := 80
	var rng := RandomNumberGenerator.new()
	rng.seed = 42

	for i in patch_count:
		var side_a := -1.0 if i % 2 == 0 else 1.0
		var sx_a := rng.randf_range(5.0, 18.0)
		var sz_a := rng.randf_range(6.0, 22.0)
		var p_a := Vector3(side_a * rng.randf_range(16.0, 95.0), -0.024, rng.randf_range(-420.0, 40.0))
		if not _intersects_side_corridor(p_a, Vector3(sx_a * 0.5, 0.0, sz_a * 0.5)):
			transforms.append(Transform3D(Basis.IDENTITY.scaled(Vector3(sx_a, 0.012, sz_a)), p_a))
			colors.append(soil_color)

		var side_b := 1.0 if i % 2 == 0 else -1.0
		var sx_b := rng.randf_range(4.0, 16.0)
		var sz_b := rng.randf_range(5.0, 18.0)
		var p_b := Vector3(side_b * rng.randf_range(15.0, 90.0), -0.02, rng.randf_range(-420.0, 40.0))
		if not _intersects_side_corridor(p_b, Vector3(sx_b * 0.5, 0.0, sz_b * 0.5)):
			transforms.append(Transform3D(Basis.IDENTITY.scaled(Vector3(sx_b, 0.016, sz_b)), p_b))
			colors.append(sand_color)

	kerbs.add_child(
		_create_multimesh_instance(
			"KerbsAndPatches",
			unit_mesh,
			transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			colors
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
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			pole_colors
		)
	)
	props.add_child(
		_create_multimesh_instance(
			"LampArms",
			arm_mesh,
			arm_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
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

	var canopy_mesh := SphereMesh.new()
	canopy_mesh.radius = 1.0
	canopy_mesh.height = 2.0
	canopy_mesh.radial_segments = 8
	canopy_mesh.rings = 4
	canopy_mesh.material = vc_mat

	var trunk_color := Color(0.36, 0.25, 0.16)
	var canopy_color_a := Color(0.28, 0.42, 0.2)
	var canopy_color_b := Color(0.34, 0.46, 0.22)
	var canopy_scale_a := Vector3(1.45, 1.25, 1.45)
	var canopy_scale_b := Vector3(1.3, 1.1, 1.3)

	var trunk_transforms: Array[Transform3D] = []
	var trunk_colors: Array[Color] = []
	var canopy_transforms: Array[Transform3D] = []
	var canopy_colors: Array[Color] = []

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
			var canopy_pos := Vector3(side * 9.8, 3.0, z_pos + offset_z)
			if (i + int(side > 0.0)) % 2 == 0:
				canopy_transforms.append(Transform3D(Basis.IDENTITY.scaled(canopy_scale_a), canopy_pos))
				canopy_colors.append(canopy_color_a)
			else:
				canopy_transforms.append(Transform3D(Basis.IDENTITY.scaled(canopy_scale_b), canopy_pos))
				canopy_colors.append(canopy_color_b)

	props.add_child(
		_create_multimesh_instance(
			"TreeTrunks",
			trunk_mesh,
			trunk_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			trunk_colors
		)
	)
	props.add_child(
		_create_multimesh_instance(
			"TreeCanopies",
			canopy_mesh,
			canopy_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			canopy_colors
		)
	)

func _build_utility_lines(parent: Node3D) -> void:
	var utility := Node3D.new()
	utility.name = "UtilityLines"
	parent.add_child(utility)

	var vc_mat := _get_vc_matte_material()

	# 20 poles (10 right, 10 left split around the fork corridor), 28 m spacing, at x = +/-8.8.
	var right_pole_zs: Array[float] = [
		-10.0, -38.0, -66.0, -94.0, -122.0,
		-150.0, -178.0, -206.0, -234.0, -262.0,
	]
	var left_pole_zs_before: Array[float] = [-10.0, -38.0, -66.0, -94.0]
	var left_pole_zs_after: Array[float] = [-210.0, -238.0, -266.0, -294.0, -322.0, -350.0]

	var pole_x_abs := 8.8
	var pole_height := 7.0
	var crossarm_y := 6.2
	var pole_color := Color(0.36, 0.34, 0.30)
	var crossarm_color := Color(0.20, 0.21, 0.22)
	var wire_color := Color(0.08, 0.08, 0.09)

	var pole_transforms: Array[Transform3D] = []
	var pole_colors: Array[Color] = []
	var crossarm_transforms: Array[Transform3D] = []
	var crossarm_colors: Array[Color] = []
	var wire_transforms: Array[Transform3D] = []
	var wire_colors: Array[Color] = []

	var pole_groups: Array = [
		[1.0, right_pole_zs],
		[-1.0, left_pole_zs_before],
		[-1.0, left_pole_zs_after],
	]
	for group in pole_groups:
		var side: float = group[0]
		var z_list: Array[float] = group[1]
		for z_pos: float in z_list:
			var p_pos := Vector3(side * pole_x_abs, pole_height * 0.5, z_pos)
			if not _intersects_side_corridor(p_pos, Vector3(0.08, 0.0, 0.08)):
				pole_transforms.append(Transform3D(Basis.IDENTITY, p_pos))
				pole_colors.append(pole_color)
			var arm_pos := Vector3(side * pole_x_abs, crossarm_y, z_pos)
			if not _intersects_side_corridor(arm_pos, Vector3(0.6, 0.0, 0.06)):
				crossarm_transforms.append(Transform3D(Basis.IDENTITY, arm_pos))
				crossarm_colors.append(crossarm_color)

	# 48 wires: 3 per span, 8 spans per side (3 before + 5 after fork on left; never crossing fork).
	var wire_ys: Array[float] = [6.2, 6.5, 6.8]
	var wire_x_offsets: Array[float] = [-0.45, 0.0, 0.45]
	var wire_sag := 0.18
	var wire_rot := Basis.IDENTITY.rotated(Vector3.RIGHT, PI * 0.5)

	var wire_groups: Array = [
		[1.0, right_pole_zs, 8],
		[-1.0, left_pole_zs_before, 3],
		[-1.0, left_pole_zs_after, 5],
	]
	for w_group in wire_groups:
		var side: float = w_group[0]
		var z_list: Array[float] = w_group[1]
		var span_count: int = w_group[2]
		for s_idx in span_count:
			var z_a := z_list[s_idx]
			var z_b := z_list[s_idx + 1]
			var span_len := absf(z_b - z_a)
			var span_mid_z := (z_a + z_b) * 0.5
			var wire_basis := wire_rot * Basis.IDENTITY.scaled(Vector3(1.0, span_len, 1.0))
			for w_idx in wire_ys.size():
				var w_pos := Vector3(
					side * pole_x_abs + wire_x_offsets[w_idx],
					wire_ys[w_idx] - wire_sag,
					span_mid_z
				)
				if not _intersects_side_corridor(w_pos, Vector3(0.015, 0.0, span_len * 0.5)):
					wire_transforms.append(Transform3D(wire_basis, w_pos))
					wire_colors.append(wire_color)

	var utility_pole_mesh := BoxMesh.new()
	utility_pole_mesh.size = Vector3(0.16, pole_height, 0.16)
	utility_pole_mesh.material = vc_mat

	var crossarm_mesh := BoxMesh.new()
	crossarm_mesh.size = Vector3(1.2, 0.12, 0.12)
	crossarm_mesh.material = vc_mat

	var wire_mesh := CylinderMesh.new()
	wire_mesh.top_radius = 0.015
	wire_mesh.bottom_radius = 0.015
	wire_mesh.height = 1.0
	wire_mesh.radial_segments = 4
	wire_mesh.material = vc_mat

	utility.add_child(
		_create_multimesh_instance(
			"UtilityPoles",
			utility_pole_mesh,
			pole_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			pole_colors
		)
	)
	utility.add_child(
		_create_multimesh_instance(
			"Crossarms",
			crossarm_mesh,
			crossarm_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			crossarm_colors
		)
	)
	utility.add_child(
		_create_multimesh_instance(
			"Wires",
			wire_mesh,
			wire_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			wire_colors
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
	_palette_materials.clear()
	for color: Color in palette:
		var material := StandardMaterial3D.new()
		material.albedo_color = color
		material.roughness = 0.88
		_palette_materials.append(material)

	var glass_mat := StandardMaterial3D.new()
	glass_mat.albedo_color = Color(0.10, 0.13, 0.16)
	glass_mat.roughness = 0.22

	var iron_mat := _get_iron_material()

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
	var rooftop_trim_transforms: Array[Transform3D] = []
	var rooftop_trim_colors: Array[Color] = []
	var tank_transforms: Array[Transform3D] = []
	var tank_colors: Array[Color] = []
	var dish_transforms: Array[Transform3D] = []

	var win_idx := 0
	var b_idx := 0
	var stand_scale := Vector3(0.7, 0.3, 0.7)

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

		var mesh_key := height_idx * _palette_materials.size() + color_idx
		var box: BoxMesh = building_meshes.get(mesh_key) as BoxMesh
		if box == null:
			box = BoxMesh.new()
			box.size = Vector3(lot_depth_x, height, lot_width_z)
			box.material = _palette_materials[color_idx]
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
				rooftop_trim_transforms.append(Transform3D(Basis.IDENTITY.scaled(p_scale), p_pos))
				rooftop_trim_colors.append(b_color)

		# Windows (3 per floor, spaced 2.4 m along z, sill 1.0 m above floor) and shutters (60%).
		# Embedded 1 cm into the wall face so no back face is coplanar; outer face protrudes cleanly.
		var floor_count := 2 if height < 8.0 else 3
		var win_x := side * (facade_x_abs - 0.03) # depth 0.08 -> 7 cm proud, 1 cm inside wall
		var shutter_x := side * (facade_x_abs - 0.035) # depth 0.05 -> 6 cm proud, no coplanar face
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
			rooftop_trim_transforms.append(
				Transform3D(
					Basis.IDENTITY.scaled(stand_scale),
					Vector3(tank_pos.x, height + 0.15, tank_pos.z)
				)
			)
			rooftop_trim_colors.append(stand_iron_color)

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

	var unit_trim_mesh := BoxMesh.new()
	unit_trim_mesh.size = Vector3(1.0, 1.0, 1.0)
	unit_trim_mesh.material = vc_mat

	var tank_mesh := CylinderMesh.new()
	tank_mesh.top_radius = 0.45
	tank_mesh.bottom_radius = 0.45
	tank_mesh.height = 1.0
	tank_mesh.radial_segments = 8
	tank_mesh.material = vc_mat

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
			"ParapetsAndStands",
			unit_trim_mesh,
			rooftop_trim_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			rooftop_trim_colors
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
			"SatelliteDishes",
			dish_mesh,
			dish_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)
	)

func _build_shops(parent: Node3D) -> void:
	var shops_root := Node3D.new()
	shops_root.name = "Shops"
	parent.add_child(shops_root)

	var shop_props := Node3D.new()
	shop_props.name = "ShopProps"
	parent.add_child(shop_props)

	var vc_mat := _get_vc_matte_material()
	var sign_font := _resolve_existing_font()

	var sign_cream_color := Color(0.92, 0.86, 0.72)
	var sign_dark_color := Color(0.12, 0.10, 0.08)

	var sign_cream_mat := StandardMaterial3D.new()
	sign_cream_mat.albedo_color = sign_cream_color
	sign_cream_mat.roughness = 0.78

	_sign_dark_material = StandardMaterial3D.new()
	_sign_dark_material.albedo_color = sign_dark_color
	_sign_dark_material.roughness = 0.78

	var sign_cream_mesh := BoxMesh.new()
	sign_cream_mesh.size = Vector3(0.10, 0.6, 3.6)
	sign_cream_mesh.material = sign_cream_mat

	var sign_dark_mesh := BoxMesh.new()
	sign_dark_mesh.size = Vector3(0.10, 0.6, 3.6)
	sign_dark_mesh.material = _sign_dark_material

	var opening_color := Color(0.05, 0.04, 0.04)
	var counter_colors: Array[Color] = [
		Color(0.42, 0.28, 0.16),
		Color(0.50, 0.46, 0.38),
	]
	var crate_colors: Array[Color] = [
		Color(0.36, 0.24, 0.14),
		Color(0.16, 0.34, 0.58),
		Color(0.18, 0.42, 0.24),
		Color(0.62, 0.18, 0.14),
	]
	var awning_colors: Array[Color] = [
		Color(0.70, 0.16, 0.12), # red
		Color(0.16, 0.40, 0.22), # green
		Color(0.16, 0.34, 0.55), # blue
		Color(0.80, 0.62, 0.18), # yellow
	]
	var stripe_white := Color(0.95, 0.93, 0.88)

	# 10 shops: 7 on the right, 3 on the left (clear of fork corridor).
	var shop_defs: Array = [
		[1.0, -28.0, "كشري", 0],
		[1.0, -60.0, "مخبز", 1],
		[1.0, -92.0, "بقالة", 2],
		[1.0, -124.0, "موبايلات", 3],
		[1.0, -156.0, "قهوة", 0],
		[1.0, -188.0, "خياط", 1],
		[1.0, -212.0, "صيدلية", 2],
		[-1.0, -28.0, "فول وطعمية", 3],
		[-1.0, -60.0, "بقالة", 0],
		[-1.0, -92.0, "مخبز", 1],
	]

	var facade_x_abs := 12.5
	var fixture_transforms: Array[Transform3D] = []
	var fixture_colors: Array[Color] = []

	# Consolidate all four striped awning colours into one vertex-coloured MultiMesh
	# so adding the three character MultiMeshes keeps total MultiMeshInstance3D <= 24.
	var awning_transforms: Array[Transform3D] = []
	var awning_cols: Array[Color] = []

	# Sunk 5 cm below pavement so no gap can open under a shopfront.
	var opening_scale := Vector3(0.16, 2.25, 3.2)
	var counter_scale := Vector3(0.5, 0.95, 2.8)
	var crate_z_offsets: Array[float] = [-1.65, -1.25, 1.55]
	var crate_scales: Array[Vector3] = [
		Vector3(0.45, 0.36, 0.45),
		Vector3(0.42, 0.44, 0.42),
		Vector3(0.48, 0.38, 0.46),
	]
	var stripe_z_offsets: Array[float] = [-1.1, 0.0, 1.1]
	var slab_scale_basis := Basis.IDENTITY.scaled(Vector3(1.4, 0.08, 4.0))
	var stripe_scale_basis := Basis.IDENTITY.scaled(Vector3(1.42, 0.09, 0.36))

	for i in shop_defs.size():
		var def: Array = shop_defs[i]
		var side: float = def[0]
		var z_center: float = def[1]
		var label_text: String = def[2]
		var awning_idx: int = def[3]

		var shop_pos := Vector3(side * facade_x_abs, 0.0, z_center)
		if _intersects_side_corridor(shop_pos, Vector3(1.4, 0.0, 2.0)):
			continue

		var shop_node := Node3D.new()
		shop_node.name = "Shop_%d" % i
		shop_node.position = shop_pos
		shops_root.add_child(shop_node)

		# Dark opening: embedded 5 cm into wall, protruding 11 cm proud, sunk 5 cm below pavement.
		var open_pos := Vector3(side * (facade_x_abs - 0.03), 1.075, z_center)
		if not _intersects_side_corridor(open_pos, opening_scale * 0.5):
			fixture_transforms.append(Transform3D(Basis.IDENTITY.scaled(opening_scale), open_pos))
			fixture_colors.append(opening_color)

		# Counter: 2.8 x 0.95 x 0.5 m at y = 0.425 (sunk 5 cm below pavement, top at 0.90).
		var counter_pos := Vector3(side * (facade_x_abs - 0.35), 0.425, z_center)
		if not _intersects_side_corridor(counter_pos, counter_scale * 0.5):
			fixture_transforms.append(Transform3D(Basis.IDENTITY.scaled(counter_scale), counter_pos))
			fixture_colors.append(counter_colors[i % counter_colors.size()])

		# Three small goods crates or display boxes per shop, sunk 5 cm below pavement.
		for c_idx in crate_z_offsets.size():
			var base_scale := crate_scales[(i + c_idx) % crate_scales.size()]
			var c_scale := Vector3(base_scale.x, base_scale.y + 0.05, base_scale.z)
			var c_pos := Vector3(
				side * (facade_x_abs - 0.35 - (0.05 if c_idx == 1 else 0.0)),
				base_scale.y * 0.5 - 0.025,
				z_center + crate_z_offsets[c_idx]
			)
			if not _intersects_side_corridor(c_pos, c_scale * 0.5):
				fixture_transforms.append(Transform3D(Basis.IDENTITY.scaled(c_scale), c_pos))
				fixture_colors.append(crate_colors[(i * 3 + c_idx) % crate_colors.size()])

		# Awning: anchored ~3 cm into the tilted shopfront face (no floating gap at 14 deg tilt).
		var awning_center := Vector3(side * (facade_x_abs - 0.65), 2.7, z_center)
		if not _intersects_side_corridor(awning_center, Vector3(0.7, 0.0, 2.0)):
			var tilt_basis := Basis.IDENTITY.rotated(Vector3.BACK, side * deg_to_rad(14.0))
			awning_transforms.append(Transform3D(tilt_basis * slab_scale_basis, awning_center))
			awning_cols.append(awning_colors[awning_idx])
			for sz: float in stripe_z_offsets:
				var st_pos := awning_center + tilt_basis * Vector3(0.0, 0.015, sz)
				if not _intersects_side_corridor(st_pos, Vector3(0.71, 0.0, 0.18)):
					awning_transforms.append(Transform3D(tilt_basis * stripe_scale_basis, st_pos))
					awning_cols.append(stripe_white)

		# Sign board (3.6 x 0.6 x 0.10 m at y = 3.35 m), anchored into the facade/balcony rail.
		var use_dark_board := i % 2 == 1
		var sign_world_x := side * (11.36 if is_equal_approx(z_center, -60.0) else (facade_x_abs - 0.03))
		var sign_local_x := sign_world_x - shop_pos.x
		var sign_world_pos := Vector3(sign_world_x, 3.35, z_center)
		if not _intersects_side_corridor(sign_world_pos, Vector3(0.05, 0.0, 1.8)):
			var sign_board := MeshInstance3D.new()
			sign_board.name = "SignBoard"
			sign_board.mesh = sign_dark_mesh if use_dark_board else sign_cream_mesh
			sign_board.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			sign_board.position = Vector3(sign_local_x, 3.35, 0.0)
			shop_node.add_child(sign_board)

			var sign_label := Label3D.new()
			sign_label.name = "SignLabel"
			sign_label.text = label_text
			sign_label.font = sign_font
			sign_label.font_size = 64
			sign_label.fixed_size = false
			sign_label.pixel_size = 0.008
			sign_label.outline_size = 0
			sign_label.billboard = BaseMaterial3D.BILLBOARD_DISABLED
			sign_label.double_sided = false
			sign_label.text_direction = TextServer.DIRECTION_RTL
			sign_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			sign_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			sign_label.modulate = sign_cream_color if use_dark_board else sign_dark_color
			sign_label.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			sign_label.visibility_range_end = SIGN_VISIBILITY_END
			sign_label.position = Vector3(sign_local_x - side * 0.07, 3.35, 0.0)
			sign_label.rotation = Vector3(0.0, -side * PI * 0.5, 0.0)
			shop_node.add_child(sign_label)

	var unit_vc_mesh := BoxMesh.new()
	unit_vc_mesh.size = Vector3(1.0, 1.0, 1.0)
	unit_vc_mesh.material = vc_mat

	shop_props.add_child(
		_create_multimesh_instance(
			"ShopFixtures",
			unit_vc_mesh,
			fixture_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			fixture_colors
		)
	)
	shop_props.add_child(
		_create_multimesh_instance(
			"Awnings",
			unit_vc_mesh,
			awning_transforms,
			GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
			awning_cols
		)
	)

func _build_characters(parent: Node3D) -> void:
	var chars_root := Node3D.new()
	chars_root.name = "Characters"
	parent.add_child(chars_root)

	var vc_mat := _get_vc_matte_material()

	var skin_colors: Array[Color] = [
		Color(0.76, 0.56, 0.40),
		Color(0.68, 0.48, 0.34),
		Color(0.60, 0.42, 0.28),
		Color(0.80, 0.62, 0.46),
	]
	var ped_torso_colors: Array[Color] = [
		Color(0.86, 0.84, 0.78),
		Color(0.24, 0.38, 0.54),
		Color(0.58, 0.28, 0.22),
		Color(0.32, 0.46, 0.34),
		Color(0.68, 0.58, 0.42),
		Color(0.28, 0.30, 0.34),
		Color(0.76, 0.60, 0.26),
	]
	var ped_leg_colors: Array[Color] = [
		Color(0.18, 0.22, 0.30),
		Color(0.24, 0.22, 0.20),
		Color(0.34, 0.26, 0.20),
		Color(0.82, 0.80, 0.74),
	]
	var keeper_torso_colors: Array[Color] = [
		Color(0.88, 0.86, 0.82),
		Color(0.20, 0.44, 0.32),
		Color(0.22, 0.36, 0.56),
		Color(0.62, 0.24, 0.18),
	]
	var keeper_leg_colors: Array[Color] = [
		Color(0.18, 0.18, 0.20),
		Color(0.24, 0.22, 0.18),
	]

	# 14 pedestrians: 7 right, 7 left (split around the fork corridor), all abs(x) >= 5.5.
	var ped_defs: Array = [
		[1.0, -20.0], [1.0, -44.0], [1.0, -68.0], [1.0, -92.0],
		[1.0, -116.0], [1.0, -140.0], [1.0, -164.0],
		[-1.0, -20.0], [-1.0, -44.0], [-1.0, -68.0], [-1.0, -92.0],
		[-1.0, -220.0], [-1.0, -244.0], [-1.0, -268.0],
	]
	# 8 shopkeepers: 6 right, 2 left (clear of the fork corridor), all abs(x) >= 5.5.
	var keeper_defs: Array = [
		[1.0, -28.0], [1.0, -60.0], [1.0, -92.0],
		[1.0, -124.0], [1.0, -156.0], [1.0, -188.0],
		[-1.0, -28.0], [-1.0, -60.0],
	]

	var char_half := Vector3(0.3, 0.0, 0.3)
	var ped_x_abs := 8.0
	var keeper_x_abs := 11.7
	var ped_omega := TAU * 0.6
	var keeper_omega := TAU * 0.25
	var ped_sway := deg_to_rad(2.0)
	var keeper_sway := deg_to_rad(1.2)

	var head_colors: Array[Color] = []
	var torso_colors: Array[Color] = []
	var leg_colors: Array[Color] = []
	var head_transforms: Array[Transform3D] = []
	var torso_transforms: Array[Transform3D] = []
	var leg_transforms: Array[Transform3D] = []

	_char_base_pos.clear()
	_char_base_yaw.clear()
	_char_scale.clear()
	_char_phase.clear()
	_char_bob_amp.clear()
	_char_sway_rad.clear()
	_char_freq_omega.clear()

	for i in ped_defs.size():
		var def: Array = ped_defs[i]
		var side: float = def[0]
		var z_pos: float = def[1]
		var c_pos := Vector3(side * ped_x_abs, 0.0, z_pos)
		if absf(c_pos.x) < 5.5 or _intersects_side_corridor(c_pos, char_half):
			continue
		var c_yaw := 0.0 if i % 2 == 0 else PI
		var c_scale := 0.94 + float(i % 5) * 0.035
		var c_phase := float(i) * 0.9
		var c_bob := sin(c_phase) * 0.03
		var c_sway := sin(c_phase * 0.5) * ped_sway
		var yaw_basis := Basis.IDENTITY.rotated(Vector3.UP, c_yaw)
		var scale_basis := Basis.IDENTITY.scaled(Vector3(c_scale, c_scale, c_scale))
		var body_basis := yaw_basis * Basis.IDENTITY.rotated(Vector3.FORWARD, c_sway) * scale_basis

		_char_base_pos.append(c_pos)
		_char_base_yaw.append(c_yaw)
		_char_scale.append(c_scale)
		_char_phase.append(c_phase)
		_char_bob_amp.append(0.03)
		_char_sway_rad.append(ped_sway)
		_char_freq_omega.append(ped_omega)
		head_colors.append(skin_colors[i % skin_colors.size()])
		torso_colors.append(ped_torso_colors[i % ped_torso_colors.size()])
		leg_colors.append(ped_leg_colors[i % ped_leg_colors.size()])
		leg_transforms.append(Transform3D(yaw_basis * scale_basis, Vector3(c_pos.x, 0.36 * c_scale, c_pos.z)))
		torso_transforms.append(Transform3D(body_basis, Vector3(c_pos.x, 1.01 * c_scale + c_bob, c_pos.z)))
		head_transforms.append(Transform3D(body_basis, Vector3(c_pos.x, 1.46 * c_scale + c_bob * 1.15, c_pos.z)))

	for i in keeper_defs.size():
		var def: Array = keeper_defs[i]
		var side: float = def[0]
		var z_pos: float = def[1]
		var c_pos := Vector3(side * keeper_x_abs, 0.0, z_pos)
		if absf(c_pos.x) < 5.5 or _intersects_side_corridor(c_pos, char_half):
			continue
		var c_yaw := -side * PI * 0.5
		var c_scale := 0.96 + float(i % 4) * 0.03
		var c_phase := float(i) * 1.15
		var c_bob := sin(c_phase) * 0.01
		var c_sway := sin(c_phase * 0.5) * keeper_sway
		var yaw_basis := Basis.IDENTITY.rotated(Vector3.UP, c_yaw)
		var scale_basis := Basis.IDENTITY.scaled(Vector3(c_scale, c_scale, c_scale))
		var body_basis := yaw_basis * Basis.IDENTITY.rotated(Vector3.FORWARD, c_sway) * scale_basis

		_char_base_pos.append(c_pos)
		_char_base_yaw.append(c_yaw)
		_char_scale.append(c_scale)
		_char_phase.append(c_phase)
		_char_bob_amp.append(0.01)
		_char_sway_rad.append(keeper_sway)
		_char_freq_omega.append(keeper_omega)
		head_colors.append(skin_colors[(i + 1) % skin_colors.size()])
		torso_colors.append(keeper_torso_colors[i % keeper_torso_colors.size()])
		leg_colors.append(keeper_leg_colors[i % keeper_leg_colors.size()])
		leg_transforms.append(Transform3D(yaw_basis * scale_basis, Vector3(c_pos.x, 0.36 * c_scale, c_pos.z)))
		torso_transforms.append(Transform3D(body_basis, Vector3(c_pos.x, 1.01 * c_scale + c_bob, c_pos.z)))
		head_transforms.append(Transform3D(body_basis, Vector3(c_pos.x, 1.46 * c_scale + c_bob * 1.15, c_pos.z)))

	_char_count = _char_base_pos.size()

	var head_mesh := SphereMesh.new()
	head_mesh.radius = 0.13
	head_mesh.height = 0.26
	head_mesh.radial_segments = 8
	head_mesh.rings = 4
	head_mesh.material = vc_mat

	var torso_mesh := CapsuleMesh.new()
	torso_mesh.radius = 0.17
	torso_mesh.height = 0.62
	torso_mesh.radial_segments = 6
	torso_mesh.rings = 2
	torso_mesh.material = vc_mat

	var legs_mesh := BoxMesh.new()
	legs_mesh.size = Vector3(0.26, 0.72, 0.18)
	legs_mesh.material = vc_mat

	var heads_inst := _create_multimesh_instance(
		"CharacterHeads",
		head_mesh,
		head_transforms,
		GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
		head_colors
	)
	var torsos_inst := _create_multimesh_instance(
		"CharacterTorsos",
		torso_mesh,
		torso_transforms,
		GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
		torso_colors
	)
	var legs_inst := _create_multimesh_instance(
		"CharacterLegs",
		legs_mesh,
		leg_transforms,
		GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
		leg_colors
	)

	chars_root.add_child(heads_inst)
	chars_root.add_child(torsos_inst)
	chars_root.add_child(legs_inst)

	_char_heads_mm = heads_inst.multimesh
	_char_torsos_mm = torsos_inst.multimesh
	_char_legs_mm = legs_inst.multimesh
	_char_anim_time = 0.0

func _build_tuktuk_kits(parent: Node3D) -> void:
	var kits_root := Node3D.new()
	kits_root.name = "TukTukKits"
	parent.add_child(kits_root)

	var iron_mat := _get_iron_material()

	var canvas_mat := StandardMaterial3D.new()
	canvas_mat.albedo_color = Color(0.14, 0.14, 0.16)
	canvas_mat.roughness = 0.92

	_player_panel_material = StandardMaterial3D.new()
	_player_panel_material.albedo_color = Color(0.88, 0.68, 0.10)
	_player_panel_material.roughness = 0.45
	_player_panel_material.metallic = 0.15

	_rival_panel_material = StandardMaterial3D.new()
	_rival_panel_material.albedo_color = Color(0.12, 0.46, 0.56)
	_rival_panel_material.roughness = 0.45
	_rival_panel_material.metallic = 0.15

	var canopy_mesh := BoxMesh.new()
	canopy_mesh.size = Vector3(1.30, 0.12, 1.80)
	canopy_mesh.material = canvas_mat

	var player_panel_mesh := BoxMesh.new()
	player_panel_mesh.size = Vector3(0.06, 0.80, 1.60)
	player_panel_mesh.material = _player_panel_material

	var rival_panel_mesh := BoxMesh.new()
	rival_panel_mesh.size = Vector3(0.06, 0.80, 1.60)
	rival_panel_mesh.material = _rival_panel_material

	var post_mesh := BoxMesh.new()
	post_mesh.size = Vector3(0.05, 0.90, 0.05)
	post_mesh.material = iron_mat

	var bench_mesh := BoxMesh.new()
	bench_mesh.size = Vector3(1.10, 0.25, 0.45)
	bench_mesh.material = canvas_mat

	var backrest_mesh := BoxMesh.new()
	backrest_mesh.size = Vector3(1.10, 0.55, 0.12)
	backrest_mesh.material = canvas_mat

	var bumper_mesh := BoxMesh.new()
	bumper_mesh.size = Vector3(1.20, 0.12, 0.10)
	bumper_mesh.material = iron_mat

	_player_kit = _create_tuktuk_kit_rig(
		"PlayerTukTukKit",
		canopy_mesh,
		player_panel_mesh,
		post_mesh,
		bench_mesh,
		backrest_mesh,
		bumper_mesh
	)
	_rival_kit = _create_tuktuk_kit_rig(
		"RivalTukTukKit",
		canopy_mesh,
		rival_panel_mesh,
		post_mesh,
		bench_mesh,
		backrest_mesh,
		bumper_mesh
	)
	kits_root.add_child(_player_kit)
	kits_root.add_child(_rival_kit)

	_player_target = _resolve_player_target()
	_rival_target = _resolve_rival_target()
	_rival_resolve_cooldown = RIVAL_RESOLVE_RETRY_INTERVAL if _rival_target == null else 0.0
	_sync_tuktuk_kits(false)

func _create_tuktuk_kit_rig(
	rig_name: String,
	canopy_mesh: Mesh,
	panel_mesh: Mesh,
	post_mesh: Mesh,
	bench_mesh: Mesh,
	backrest_mesh: Mesh,
	bumper_mesh: Mesh
) -> Node3D:
	var rig := Node3D.new()
	rig.name = rig_name
	rig.top_level = true

	# Exactly 10 cosmetic MeshInstance3D primitives per rig; canopy top = 1.91 m (< 2.0 m), no shadows.
	var parts: Array = [
		["Canopy", canopy_mesh, Vector3(0.0, 1.85, 0.0)],
		["SidePanelLeft", panel_mesh, Vector3(-0.70, 0.90, 0.0)],
		["SidePanelRight", panel_mesh, Vector3(0.70, 0.90, 0.0)],
		["PostFrontLeft", post_mesh, Vector3(-0.62, 1.38, -0.78)],
		["PostFrontRight", post_mesh, Vector3(0.62, 1.38, -0.78)],
		["PostRearLeft", post_mesh, Vector3(-0.62, 1.38, 0.78)],
		["PostRearRight", post_mesh, Vector3(0.62, 1.38, 0.78)],
		["RearBench", bench_mesh, Vector3(0.0, 0.65, 0.70)],
		["RearBackrest", backrest_mesh, Vector3(0.0, 0.98, 0.88)],
		["RearBumper", bumper_mesh, Vector3(0.0, 0.42, 0.96)],
	]

	for part in parts:
		var inst := MeshInstance3D.new()
		inst.name = part[0]
		inst.mesh = part[1]
		inst.position = part[2]
		inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		rig.add_child(inst)

	return rig

func _build_fork_area(parent: Node3D) -> void:
	var fork_root := Node3D.new()
	fork_root.name = "ForkArea"
	parent.add_child(fork_root)

	# Four low buildings framing the fork outside the corridor (no pedestrians, no crossing wires).
	var fork_buildings: Array = [
		["ForkBuilding_0", Vector3(-26.0, 2.6, -97.0), Vector3(10.0, 5.2, 8.0), 0],
		["ForkBuilding_1", Vector3(-37.5, 2.4, -97.0), Vector3(9.0, 4.8, 8.0), 2],
		["ForkBuilding_2", Vector3(-26.0, 2.5, -213.0), Vector3(10.0, 5.0, 8.0), 1],
		["ForkBuilding_3", Vector3(-37.5, 2.8, -213.0), Vector3(9.0, 5.6, 8.0), 3],
	]
	for b_def in fork_buildings:
		var b_pos: Vector3 = b_def[1]
		var b_size: Vector3 = b_def[2]
		if _intersects_side_corridor(b_pos, b_size * 0.5):
			continue
		var mat_idx: int = b_def[3]
		var b_mesh := BoxMesh.new()
		b_mesh.size = b_size
		b_mesh.material = _palette_materials[mat_idx % _palette_materials.size()]
		var b_inst := MeshInstance3D.new()
		b_inst.name = b_def[0]
		b_inst.mesh = b_mesh
		b_inst.position = b_pos
		b_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		b_inst.visibility_range_end = FORK_VISIBILITY_END
		fork_root.add_child(b_inst)

	# Two primitive shopfronts facing the fork (anchored into wall, sunk 5 cm below pavement, no Label3D).
	var opening_mesh := BoxMesh.new()
	opening_mesh.size = Vector3(3.0, 2.25, 0.14)
	opening_mesh.material = _sign_dark_material

	var awning_mesh_a := BoxMesh.new()
	awning_mesh_a.size = Vector3(3.6, 0.08, 1.24)
	awning_mesh_a.material = _player_panel_material

	var awning_mesh_b := BoxMesh.new()
	awning_mesh_b.size = Vector3(3.6, 0.08, 1.24)
	awning_mesh_b.material = _rival_panel_material

	var counter_mesh_a := BoxMesh.new()
	counter_mesh_a.size = Vector3(2.6, 0.90, 0.45)
	counter_mesh_a.material = _palette_materials[2]

	var counter_mesh_b := BoxMesh.new()
	counter_mesh_b.size = Vector3(2.6, 0.90, 0.45)
	counter_mesh_b.material = _palette_materials[3]

	var fork_shops: Array = [
		["ForkShop_0", -26.0, -101.0, -1.0, awning_mesh_a, counter_mesh_a],
		["ForkShop_1", -26.0, -209.0, 1.0, awning_mesh_b, counter_mesh_b],
	]
	for s_def in fork_shops:
		var shop_x: float = s_def[1]
		var facade_z: float = s_def[2]
		var out_dir: float = s_def[3]
		var shop_root := Node3D.new()
		shop_root.name = s_def[0]
		shop_root.position = Vector3(shop_x, 0.0, facade_z)
		fork_root.add_child(shop_root)

		var shop_parts: Array = [
			["Opening", opening_mesh, Vector3(0.0, 1.075, out_dir * 0.05), Vector3(1.5, 1.125, 0.07)],
			["Awning", s_def[4], Vector3(0.0, 2.65, out_dir * 0.59), Vector3(1.8, 0.04, 0.62)],
			["Counter", s_def[5], Vector3(0.0, 0.40, out_dir * 0.35), Vector3(1.3, 0.45, 0.225)],
		]
		for sp in shop_parts:
			var local_pos: Vector3 = sp[2]
			var world_pos := shop_root.position + local_pos
			var half_ext: Vector3 = sp[3]
			if _intersects_side_corridor(world_pos, half_ext):
				continue
			var part_inst := MeshInstance3D.new()
			part_inst.name = sp[0]
			part_inst.mesh = sp[1]
			part_inst.position = local_pos
			part_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			part_inst.visibility_range_end = FORK_VISIBILITY_END
			shop_root.add_child(part_inst)

	# One lone pole framing the fork entrance outside the corridor, with no crossing wires.
	var fork_pole_pos := Vector3(-19.5, 3.5, -101.5)
	if not _intersects_side_corridor(fork_pole_pos, Vector3(0.08, 0.0, 0.08)):
		var fork_pole_mesh := BoxMesh.new()
		fork_pole_mesh.size = Vector3(0.16, 7.0, 0.16)
		fork_pole_mesh.material = _get_iron_material()
		var fork_pole := MeshInstance3D.new()
		fork_pole.name = "ForkPole"
		fork_pole.mesh = fork_pole_mesh
		fork_pole.position = fork_pole_pos
		fork_pole.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		fork_pole.visibility_range_end = FORK_VISIBILITY_END
		fork_root.add_child(fork_pole)

func _build_atmosphere(parent: Node3D) -> void:
	var env_node: WorldEnvironment = null
	var existing_envs := find_children("*", "WorldEnvironment", true, false)
	if not existing_envs.is_empty():
		env_node = existing_envs[0] as WorldEnvironment
	else:
		env_node = WorldEnvironment.new()
		env_node.name = "WorldEnvironment"
		parent.add_child(env_node)

	var env := env_node.environment
	if env == null:
		env = Environment.new()
		env_node.environment = env

	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.72, 0.84, 0.90)
	sky_mat.sky_horizon_color = Color(0.82, 0.75, 0.60)
	sky_mat.ground_bottom_color = Color(0.45, 0.38, 0.28)
	sky_mat.ground_horizon_color = Color(0.80, 0.72, 0.56)

	var sky := Sky.new()
	sky.sky_material = sky_mat

	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.55, 0.50, 0.42)
	env.ambient_light_energy = 0.85
	env.fog_enabled = true
	env.fog_mode = Environment.FOG_MODE_DEPTH
	env.fog_light_color = Color(0.82, 0.75, 0.60)
	env.fog_depth_begin = 60.0
	env.fog_depth_end = 260.0
	env.fog_density = 0.42
	env.fog_sky_affect = 0.25
	env.volumetric_fog_enabled = false
	env.ssao_enabled = false
	env.glow_enabled = false

	var sun: DirectionalLight3D = null
	var existing_lights := find_children("*", "DirectionalLight3D", true, false)
	if not existing_lights.is_empty():
		sun = existing_lights[0] as DirectionalLight3D
	else:
		sun = DirectionalLight3D.new()
		sun.name = "SunLight"
		sun.rotation_degrees = Vector3(-48.0, 32.0, 0.0)
		sun.shadow_enabled = true
		parent.add_child(sun)

	sun.light_color = Color(1.0, 0.88, 0.70)
	sun.light_energy = 1.1
