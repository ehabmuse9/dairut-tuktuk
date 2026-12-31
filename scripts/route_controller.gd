class_name RouteController
extends Node

## Part A of T04: locks the player's route only after they physically leave the
## open junction mouth and enter one of the two branches (never on the centre
## line inside the split), enforces a one-shot lock, resets on new trips, and
## emits route and rival-outcome signals without modifying RideManager.

signal route_locked(route_id: int)
signal rival_outcome(player_first: bool)

enum Route {
	NONE = 0,
	DIRECT = 1,
	SIDE = 2,
}

# Alternative (left, ~326 m) entry: strictly past WallLeft's outer face (-10.5)
# along the departing side corridor.
const SIDE_ENTRY_MIN_X := -96.0
const SIDE_ENTRY_MAX_X := -11.5
const SIDE_ENTRY_MAX_Z := ForkGeometry.GAP_1_START_Z + 1.0
const SIDE_ENTRY_MIN_Z := ForkGeometry.GAP_2_START_Z - 6.0

# Market (straight, 190 m) entry: strictly past the entire 14 m open junction
# mouth (GAP_1_END_Z = -114.0) so turning left anywhere in the mouth stays unlocked.
const DIRECT_ENTRY_MIN_X := -4.5
const DIRECT_ENTRY_MAX_X := 4.5
const DIRECT_ENTRY_MAX_Z := ForkGeometry.GAP_1_END_Z - 8.0
const DIRECT_ENTRY_MIN_Z := -295.0

const FORK_PAST_Z := -135.0
const SIDE_CORRIDOR_MAX_X := -10.5

@export var ride_manager_path: NodePath = ^"../RideManager"
@export var player_path: NodePath = ^"../Tuktuk"
@export var fork_geometry_path: NodePath = ^"../ForkGeometry"
@export var rival_tuktuk_path: NodePath = ^"../RivalTuktuk"

var selected_route: int = Route.NONE
var is_route_locked: bool = false
var player_arrived_first: bool = false

var _ride_manager: RideManager = null
var _standin_manager: Node = null
var _player: Node3D = null
var _rival_tuktuk: Node = null
var _locking_enabled: bool = false

var _current_phase: int = RideManager.Phase.WAITING_FOR_PICKUP

var _rival_arrived_first: bool = false
var _outcome_emitted: bool = false

func _ready() -> void:
	_resolve_nodes()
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
	if x >= SIDE_ENTRY_MIN_X and x <= SIDE_ENTRY_MAX_X and z <= SIDE_ENTRY_MAX_Z and z >= SIDE_ENTRY_MIN_Z:
		_lock_route(Route.SIDE)
	elif x >= DIRECT_ENTRY_MIN_X and x <= DIRECT_ENTRY_MAX_X and z <= DIRECT_ENTRY_MAX_Z and z >= DIRECT_ENTRY_MIN_Z:
		_lock_route(Route.DIRECT)
	elif z < FORK_PAST_Z:
		_lock_route(Route.SIDE if x <= SIDE_CORRIDOR_MAX_X else Route.DIRECT)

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
	if target == Route.SIDE:
		return ForkGeometry.SIDE_ROUTE.duplicate()
	return ForkGeometry.DIRECT_ROUTE.duplicate()

func get_route_length(route_id: int = -1) -> float:
	var waypoints: Array[Vector3] = get_route_waypoints(route_id)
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
	if _ride_manager != null:
		return _ride_manager.trip_phase
	if _standin_manager != null:
		return int(_standin_manager.get("trip_phase"))
	return _current_phase

func _lock_route(route_id: int) -> void:
	if is_route_locked or not _locking_enabled:
		return
	selected_route = route_id
	is_route_locked = true
	route_locked.emit(route_id)

func _resolve_nodes() -> void:
	var candidate: Node = get_node_or_null(ride_manager_path)
	if candidate == null and get_parent() != null:
		candidate = get_parent().find_child("RideManager", true, false)

	_ride_manager = candidate as RideManager
	_standin_manager = null
	if _ride_manager != null:
		_locking_enabled = true
	elif _is_valid_standin_manager(candidate):
		_standin_manager = candidate
		_locking_enabled = true
	else:
		_locking_enabled = false
		push_error("RouteController: RideManager not found (or invalid) at '%s'; route locking disabled" % ride_manager_path)

	_player = _resolve_player()
	if _player == null:
		push_error("RouteController: player node not found at %s" % player_path)

	if not rival_tuktuk_path.is_empty():
		_rival_tuktuk = get_node_or_null(rival_tuktuk_path)
	if _rival_tuktuk == null and get_parent() != null:
		_rival_tuktuk = get_parent().find_child("RivalTuktuk", true, false)

func _is_valid_standin_manager(node: Node) -> bool:
	return (
		node != null
		and node.get("trip_phase") != null
		and node.has_signal("phase_changed")
		and node.has_signal("ride_completed")
	)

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

func _connect_signals() -> void:
	if _ride_manager != null:
		if not _ride_manager.phase_changed.is_connected(_on_phase_changed):
			_ride_manager.phase_changed.connect(_on_phase_changed)
		if not _ride_manager.ride_completed.is_connected(_on_ride_completed):
			_ride_manager.ride_completed.connect(_on_ride_completed)
	elif _standin_manager != null:
		if not _standin_manager.is_connected("phase_changed", _on_standin_phase_changed):
			_standin_manager.connect("phase_changed", _on_standin_phase_changed)
		if not _standin_manager.is_connected("ride_completed", _on_ride_completed):
			_standin_manager.connect("ride_completed", _on_ride_completed)
	if _rival_tuktuk != null:
		if _rival_tuktuk.has_signal("rival_arrived") and not _rival_tuktuk.is_connected("rival_arrived", _on_rival_arrived):
			_rival_tuktuk.connect("rival_arrived", _on_rival_arrived)

func _sync_initial_phase() -> void:
	if _ride_manager != null:
		_current_phase = _ride_manager.trip_phase
	elif _standin_manager != null:
		_current_phase = int(_standin_manager.get("trip_phase"))

func _is_ride_active() -> bool:
	if not _locking_enabled:
		return false
	if _ride_manager != null:
		return _ride_manager.trip_phase == RideManager.Phase.RIDE_ACTIVE
	if _standin_manager != null:
		return int(_standin_manager.get("trip_phase")) == RideManager.Phase.RIDE_ACTIVE
	return false

func _on_phase_changed(new_phase: RideManager.Phase) -> void:
	_handle_phase_changed(new_phase)

func _on_standin_phase_changed(new_phase: int) -> void:
	_handle_phase_changed(new_phase)

func _handle_phase_changed(new_phase: int) -> void:
	_current_phase = new_phase
	if new_phase == RideManager.Phase.WAITING_FOR_PICKUP or new_phase == RideManager.Phase.OFFER_OPEN:
		reset_for_new_trip()

func _on_rival_arrived() -> void:
	notify_rival_arrived()

func _on_ride_completed(_fare: int) -> void:
	if _outcome_emitted:
		return
	_outcome_emitted = true
	player_arrived_first = not _rival_arrived_first
	rival_outcome.emit(player_arrived_first)