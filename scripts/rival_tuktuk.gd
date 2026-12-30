class_name RivalTuktuk
extends Node3D

## Part 3 of T04: primitive-built rival tuk-tuk with zero collision nodes.
## Waits at (0, 0, -95) facing -Z until Phase.RIDE_ACTIVE, drives straight
## along the direct lane at 7.0 m/s, emits rival_arrived once within 5.0 m
## horizontally of DropoffMarker, then parks at (3.0, 0, -224) and stops.

signal rival_arrived

const START_POSITION := Vector3(0.0, 0.0, -95.0)
const FORK_EXIT_POSITION := Vector3(0.0, 0.0, -205.0)
const DEFAULT_DROPOFF_POSITION := Vector3(0.0, 0.0, -220.0)
const PARK_POSITION := Vector3(3.0, 0.0, -224.0)

const SPEED := 7.0
const ARRIVAL_RADIUS := 5.0

@export var ride_manager_path: NodePath = ^"../RideManager"
@export var dropoff_marker_path: NodePath = ^"../DropoffMarker"

var rival_arrived_first: bool = false

var _ride_manager: Node = null
var _dropoff_marker: Node3D = null

var _phase_waiting: int = 0
var _phase_offer: int = 1
var _phase_active: int = 3
var _phase_result: int = 4

var _waypoints: Array[Vector3] = []
var _waypoint_index: int = 1
var _active: bool = false
var _arrived: bool = false
var _body_built: bool = false

func _ready() -> void:
	_build_body()
	_resolve_nodes()
	_resolve_phase_constants()
	_connect_signals()
	reset_rival()

func _physics_process(delta: float) -> void:
	advance(delta)

func advance(delta: float) -> void:
	if not _active or _arrived or delta <= 0.0:
		return

	var dropoff: Vector3 = _get_dropoff_position()
	_sync_final_waypoint(dropoff)

	var remaining: float = SPEED * delta
	var pos: Vector3 = global_position if is_inside_tree() else position

	while remaining > 0.0 and _waypoint_index < _waypoints.size():
		var target: Vector3 = _waypoints[_waypoint_index]
		var to_target: Vector3 = Vector3(target.x - pos.x, 0.0, target.z - pos.z)
		var dist: float = to_target.length()
		if dist <= 0.0001:
			_waypoint_index += 1
			continue

		var dir: Vector3 = to_target / dist
		var step: float = minf(remaining, dist)
		pos.x += dir.x * step
		pos.z += dir.z * step
		remaining -= step
		rotation = Vector3(0.0, atan2(-dir.x, -dir.z), 0.0)

		if dist - step <= 0.0001:
			_waypoint_index += 1

		if _horizontal_distance(pos, dropoff) <= ARRIVAL_RADIUS:
			_complete_arrival()
			return

	_set_world_pos(pos)

	if _horizontal_distance(pos, dropoff) <= ARRIVAL_RADIUS:
		_complete_arrival()

func start_race() -> void:
	if _arrived:
		return
	var dropoff: Vector3 = _get_dropoff_position()
	_rebuild_waypoints(dropoff)
	_active = true

func reset_rival() -> void:
	_active = false
	_arrived = false
	rival_arrived_first = false
	_waypoint_index = 1
	_rebuild_waypoints(_get_dropoff_position())
	_set_world_pos(START_POSITION)
	rotation = Vector3.ZERO

func is_moving() -> bool:
	return _active and not _arrived

func has_arrived() -> bool:
	return _arrived

func _complete_arrival() -> void:
	if _arrived:
		return
	_arrived = true
	_active = false
	rival_arrived_first = true
	_set_world_pos(PARK_POSITION)
	rotation = Vector3.ZERO
	rival_arrived.emit()

func _build_body() -> void:
	if _body_built:
		return
	_body_built = true

	var body_mat := StandardMaterial3D.new()
	body_mat.albedo_color = Color(0.82, 0.12, 0.12)
	body_mat.roughness = 0.55

	var roof_mat := StandardMaterial3D.new()
	roof_mat.albedo_color = Color(0.7, 0.08, 0.08)
	roof_mat.roughness = 0.6

	var glass_mat := StandardMaterial3D.new()
	glass_mat.albedo_color = Color(0.14, 0.18, 0.24)
	glass_mat.roughness = 0.25

	var wheel_mat := StandardMaterial3D.new()
	wheel_mat.albedo_color = Color(0.1, 0.1, 0.1)
	wheel_mat.roughness = 0.9

	var beacon_mat := StandardMaterial3D.new()
	beacon_mat.albedo_color = Color(1.0, 0.1, 0.1)
	beacon_mat.emission_enabled = true
	beacon_mat.emission = Color(1.0, 0.12, 0.12)
	beacon_mat.emission_energy_multiplier = 1.6
	beacon_mat.roughness = 0.3

	var chassis_mesh := BoxMesh.new()
	chassis_mesh.size = Vector3(1.4, 0.7, 2.5)
	chassis_mesh.material = body_mat
	_add_mesh("Chassis", chassis_mesh, Vector3(0.0, 0.55, 0.0), Vector3.ZERO)

	var cabin_mesh := BoxMesh.new()
	cabin_mesh.size = Vector3(1.36, 0.9, 1.8)
	cabin_mesh.material = roof_mat
	_add_mesh("Cabin", cabin_mesh, Vector3(0.0, 1.35, 0.25), Vector3.ZERO)

	var windshield_mesh := BoxMesh.new()
	windshield_mesh.size = Vector3(1.24, 0.45, 0.08)
	windshield_mesh.material = glass_mat
	_add_mesh("Windshield", windshield_mesh, Vector3(0.0, 1.35, -0.66), Vector3.ZERO)

	var wheel_mesh := CylinderMesh.new()
	wheel_mesh.top_radius = 0.26
	wheel_mesh.bottom_radius = 0.26
	wheel_mesh.height = 0.18
	wheel_mesh.radial_segments = 16
	wheel_mesh.material = wheel_mat
	var wheel_rot := Vector3(0.0, 0.0, PI * 0.5)
	_add_mesh("WheelFront", wheel_mesh, Vector3(0.0, 0.26, -1.0), wheel_rot)
	_add_mesh("WheelRearLeft", wheel_mesh, Vector3(-0.68, 0.26, 0.85), wheel_rot)
	_add_mesh("WheelRearRight", wheel_mesh, Vector3(0.68, 0.26, 0.85), wheel_rot)

	var beacon_mesh := BoxMesh.new()
	beacon_mesh.size = Vector3(0.34, 0.22, 0.34)
	beacon_mesh.material = beacon_mat
	_add_mesh("RoofBeacon", beacon_mesh, Vector3(0.0, 1.91, 0.15), Vector3.ZERO)

func _add_mesh(node_name: String, mesh: Mesh, pos: Vector3, rot: Vector3) -> void:
	var inst := MeshInstance3D.new()
	inst.name = node_name
	inst.mesh = mesh
	inst.position = pos
	inst.rotation = rot
	add_child(inst)

func _resolve_nodes() -> void:
	_ride_manager = get_node_or_null(ride_manager_path)
	if _ride_manager == null and get_parent() != null:
		_ride_manager = get_parent().find_child("RideManager", true, false)
	if _ride_manager == null:
		push_error("RivalTuktuk: RideManager not found at %s" % ride_manager_path)

	if not dropoff_marker_path.is_empty():
		_dropoff_marker = get_node_or_null(dropoff_marker_path) as Node3D
	if _dropoff_marker == null and get_parent() != null:
		_dropoff_marker = get_parent().find_child("DropoffMarker", true, false) as Node3D

func _resolve_phase_constants() -> void:
	if _ride_manager == null:
		return
	var script: Script = _ride_manager.get_script() as Script
	if script == null:
		return
	var constants: Dictionary = script.get_script_constant_map()
	if constants.has("Phase") and constants["Phase"] is Dictionary:
		var phase_enum: Dictionary = constants["Phase"] as Dictionary
		if phase_enum.has("WAITING_FOR_PICKUP"):
			_phase_waiting = int(phase_enum["WAITING_FOR_PICKUP"])
		if phase_enum.has("OFFER_OPEN"):
			_phase_offer = int(phase_enum["OFFER_OPEN"])
		if phase_enum.has("RIDE_ACTIVE"):
			_phase_active = int(phase_enum["RIDE_ACTIVE"])
		if phase_enum.has("RIDE_RESULT"):
			_phase_result = int(phase_enum["RIDE_RESULT"])

func _connect_signals() -> void:
	if _ride_manager == null:
		return
	if _ride_manager.has_signal("phase_changed") and not _ride_manager.is_connected("phase_changed", _on_phase_changed):
		_ride_manager.connect("phase_changed", _on_phase_changed)

func _on_phase_changed(new_phase: int) -> void:
	if new_phase == _phase_waiting or new_phase == _phase_offer:
		reset_rival()
	elif new_phase == _phase_active:
		start_race()
	elif new_phase == _phase_result:
		_active = false

func _rebuild_waypoints(dropoff: Vector3) -> void:
	_waypoints = [
		START_POSITION,
		FORK_EXIT_POSITION,
		Vector3(dropoff.x, 0.0, dropoff.z),
	]

func _sync_final_waypoint(dropoff: Vector3) -> void:
	if _waypoints.size() < 3:
		_rebuild_waypoints(dropoff)
		return
	_waypoints[2] = Vector3(dropoff.x, 0.0, dropoff.z)

func _get_dropoff_position() -> Vector3:
	if _dropoff_marker != null:
		var p: Vector3 = _dropoff_marker.global_position if _dropoff_marker.is_inside_tree() else _dropoff_marker.position
		return Vector3(p.x, 0.0, p.z)
	return DEFAULT_DROPOFF_POSITION

func _set_world_pos(pos: Vector3) -> void:
	if is_inside_tree():
		global_position = pos
	else:
		position = pos

func _horizontal_distance(a: Vector3, b: Vector3) -> float:
	var dx: float = a.x - b.x
	var dz: float = a.z - b.z
	return sqrt(dx * dx + dz * dz)
