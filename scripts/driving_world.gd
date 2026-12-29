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

func _physics_process(_delta: float) -> void:
	if tuktuk == null:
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

## Dashes and buildings are built here instead of being authored node by node:
## they are pure dressing, and code keeps the scene file readable.
func _build_street_dressing() -> void:
	var dashes := Node3D.new()
	dashes.name = "CenterDashes"
	add_child(dashes)

	var dash_mesh := BoxMesh.new()
	dash_mesh.size = Vector3(0.15, 0.02, 3.0)
	var dash_material := StandardMaterial3D.new()
	dash_material.albedo_color = Color(0.85, 0.85, 0.8)
	dash_material.roughness = 0.9
	dash_mesh.material = dash_material

	for i in dash_count:
		var dash := MeshInstance3D.new()
		dash.mesh = dash_mesh
		dash.position = Vector3(0.0, 0.11, -5.0 - i * dash_spacing)
		dashes.add_child(dash)

	var buildings := Node3D.new()
	buildings.name = "Buildings"
	add_child(buildings)

	for i in building_count:
		var side := -1.0 if i % 2 == 0 else 1.0
		var height := 6.0 + float(i % 4) * 2.0
		var body := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = Vector3(8.0, height, 16.0)
		var material := StandardMaterial3D.new()
		var shade := 0.30 + 0.05 * float(i % 5)
		material.albedo_color = Color(shade, shade + 0.02, shade + 0.05)
		material.roughness = 0.85
		box.material = material
		body.mesh = box
		body.position = Vector3(side * 15.0, height * 0.5, -20.0 - float(i) * building_spacing)
		buildings.add_child(body)
