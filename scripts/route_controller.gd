class_name RouteController
extends Node

## Part 2 of T04: checks the two lane decision gates during RIDE_ACTIVE,
## enforces a one-shot route lock, resets on new trips, and emits route
## and rival-outcome signals without modifying RideManager.

signal route_locked(route_id: int)
signal rival_outcome(player_first: bool)

enum Route {
	NONE = 0,
	DIRECT = 1,
	SIDE = 2,
}

const SIDE_GATE_MIN_X := -14.0
const SIDE_GATE_MAX_X := -7.5
const SIDE_GATE_MAX_Z := -112.0
const SIDE_GATE_MIN_Z := -116.0

const DIRECT_GATE_MIN_X := -4.5
const DIRECT_GATE_MAX_X := 4.5
const DIRECT_GATE_MAX_Z := -110.0
const DIRECT_GATE_MIN_Z := -114.0

@export var ride_manager_path: NodePath = ^"../RideManager"
@export var player_path: NodePath = ^"../Tuktuk"
@export var fork_geometry_path: NodePath = ^"../ForkGeometry"
@export var rival_tuktuk_path: NodePath = ^"../RivalTuktuk"

var selected_route: int = Route.NONE
var is_route_locked: bool = false
var player_arrived_first: bool = false

var _ride_manager: Node = null
var _player: Node3D = null
var _rival_tuktuk: Node = null

var _phase_waiting: int = 0
var _phase_offer: int = 1
var _phase_active: int = 3
var _phase_result: int = 4
var _current_phase: int = 0

var _rival_arrived_first: bool = false
var _outcome_emitted: bool = false

func _ready() -> void:
	_resolve_nodes()
	_resolve_phase_constants()
	_connect_signals()
	_sync_initial_phase()

func _physics_process(_delta: float) -> void:
	if is_route_locked or not _is_ride_active():
		return
	if _player == null:
		_player = _resolve_player()
	if _player == null:
		return
	check_position(_player.global_position)

func check_position(pos: Vector3) -> void:
	if is_route_locked or not _is_ride_active():
		return
	var x: float = pos.x
	var z: float = pos.z
	if x >= SIDE_GATE_MIN_X and x <= SIDE_GATE_MAX_X and z <= SIDE_GATE_MAX_Z and z >= SIDE_GATE_MIN_Z:
		_lock_route(Route.SIDE)
	elif x >= DIRECT_GATE_MIN_X and x <= DIRECT_GATE_MAX_X and z <= DIRECT_GATE_MAX_Z and z >= DIRECT_GATE_MIN_Z:
		_lock_route(Route.DIRECT)

func reset_for_new_trip() -> void:
	selected_route = Route.NONE
	is_route_locked = false
	player_arrived_first = false
	_rival_arrived_first = false
	_outcome_emitted = false

func notify_rival_arrived() -> void:
	if not _outcome_emitted:
		_rival_arrived_first = true

func get_route_waypoints(route_id: int = -1) -> Array[Vector3]:
	var target: int = selected_route if route_id == -1 else route_id
	if target == Route.DIRECT:
		return ForkGeometry.DIRECT_ROUTE.duplicate()
	if target == Route.SIDE:
		return ForkGeometry.SIDE_ROUTE.duplicate()
	return []

func get_route_length(route_id: int = -1) -> float:
	var waypoints: Array[Vector3] = get_route_waypoints(route_id)
	if waypoints.is_empty():
		return 0.0
	return ForkGeometry.measure_polyline(waypoints)

func get_selected_route_name() -> String:
	if selected_route == Route.DIRECT:
		return "DIRECT"
	if selected_route == Route.SIDE:
		return "SIDE"
	return "NONE"

func is_rival_arrived_first() -> bool:
	return _rival_arrived_first

func is_player_arrived_first() -> bool:
	return player_arrived_first

func has_rival_outcome() -> bool:
	return _outcome_emitted

func get_current_phase() -> int:
	return _current_phase

func _lock_route(route_id: int) -> void:
	if is_route_locked:
		return
	selected_route = route_id
	is_route_locked = true
	route_locked.emit(route_id)

func _resolve_nodes() -> void:
	_ride_manager = get_node_or_null(ride_manager_path)
	if _ride_manager == null and get_parent() != null:
		_ride_manager = get_parent().find_child("RideManager", true, false)
	if _ride_manager == null:
		push_error("RouteController: RideManager not found at %s" % ride_manager_path)

	_player = _resolve_player()
	if _player == null:
		push_error("RouteController: player node not found at %s" % player_path)

	if not rival_tuktuk_path.is_empty():
		_rival_tuktuk = get_node_or_null(rival_tuktuk_path)
	if _rival_tuktuk == null and get_parent() != null:
		_rival_tuktuk = get_parent().find_child("RivalTuktuk", true, false)

func _resolve_player() -> Node3D:
	var node: Node3D = get_node_or_null(player_path) as Node3D
	if node != null:
		return node
	var parent: Node = get_parent()
	if parent == null:
		return null
	for candidate_name: String in ["Tuktuk", "Player", "TuktukBody"]:
		var found: Node3D = parent.find_child(candidate_name, true, false) as Node3D
		if found != null:
			return found
	var nodes: Array[Node] = parent.find_children("*", "Node3D", true, false)
	for candidate: Node in nodes:
		var script: Script = candidate.get_script() as Script
		if script != null and script.resource_path.contains("tuktuk_driver"):
			return candidate as Node3D
	return null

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
	if _ride_manager != null:
		if _ride_manager.has_signal("phase_changed") and not _ride_manager.is_connected("phase_changed", _on_phase_changed):
			_ride_manager.connect("phase_changed", _on_phase_changed)
		if _ride_manager.has_signal("ride_completed") and not _ride_manager.is_connected("ride_completed", _on_ride_completed):
			_ride_manager.connect("ride_completed", _on_ride_completed)
	if _rival_tuktuk != null:
		if _rival_tuktuk.has_signal("rival_arrived") and not _rival_tuktuk.is_connected("rival_arrived", _on_rival_arrived):
			_rival_tuktuk.connect("rival_arrived", _on_rival_arrived)

func _sync_initial_phase() -> void:
	if _ride_manager == null:
		return
	var phase_val: Variant = _ride_manager.get("trip_phase")
	if phase_val != null:
		_current_phase = int(phase_val)

func _is_ride_active() -> bool:
	if _ride_manager == null:
		return _current_phase == _phase_active
	var phase_val: Variant = _ride_manager.get("trip_phase")
	if phase_val != null:
		return int(phase_val) == _phase_active
	return _current_phase == _phase_active

func _on_phase_changed(new_phase: int) -> void:
	_current_phase = new_phase
	if new_phase == _phase_waiting or new_phase == _phase_offer:
		reset_for_new_trip()

func _on_rival_arrived() -> void:
	notify_rival_arrived()

func _on_ride_completed(_fare: int) -> void:
	if _outcome_emitted:
		return
	_outcome_emitted = true
	player_arrived_first = not _rival_arrived_first
	rival_outcome.emit(player_arrived_first)
