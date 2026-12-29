class_name RideManager
extends Node

enum Phase { WAITING_FOR_PICKUP, OFFER_OPEN, PICKUP_LOCKOUT, RIDE_ACTIVE, RIDE_RESULT }

signal phase_changed(phase: Phase)
signal modal_state_changed(is_modal: bool)
signal distance_updated(distance_meters: float)
signal ride_completed(fare_earned: int)

@export var tuktuk_path: NodePath
@export var passenger_path: NodePath
@export var dropoff_marker_path: NodePath
@export var base_fare: int = 20
@export var haggle_fare: int = 25
@export var pickup_radius: float = 4.5
@export var rearm_distance: float = 7.0
@export var stop_speed_threshold: float = 0.5
@export var reverse_speed_tolerance: float = 0.05
@export var dropoff_stop_frames_required: int = 3
@export var dropoff_half_width: float = 4.5
@export var dropoff_half_length: float = 5.0
@export var post_modal_unlock_delay: float = 0.15

var trip_phase: Phase = Phase.WAITING_FOR_PICKUP
var agreed_fare: int = 0
var fare_earned: int = 0
var fare_paid: bool = false
var passenger_available: bool = true
var retry_armed: bool = true
var dropoff_active: bool = false
var completion_count: int = 0

var _tuktuk: TuktukDriver
var _passenger: Node3D
var _dropoff_marker: Node3D
var _nodes_ready: bool = false
var _post_modal_unlock_timer: float = 0.0
var _last_reported_distance: float = -1.0
var _reloading: bool = false
var _dropoff_stop_frames: int = 0
var _has_dropoff_sample: bool = false
var _last_dropoff_pos: Vector3 = Vector3.ZERO


func _ready() -> void:
	_tuktuk = get_node_or_null(tuktuk_path) as TuktukDriver
	_passenger = get_node_or_null(passenger_path) as Node3D
	_dropoff_marker = get_node_or_null(dropoff_marker_path) as Node3D

	if _tuktuk == null:
		push_error("RideManager: TuktukDriver not found at '%s'" % tuktuk_path)
	if _passenger == null:
		push_error("RideManager: passenger Node3D not found at '%s'" % passenger_path)
	if _dropoff_marker == null:
		push_error("RideManager: dropoff marker Node3D not found at '%s'" % dropoff_marker_path)

	_nodes_ready = (_tuktuk != null and _passenger != null and _dropoff_marker != null)
	_apply_phase_visibility()


func _physics_process(delta: float) -> void:
	if _post_modal_unlock_timer > 0.0:
		_post_modal_unlock_timer = maxf(0.0, _post_modal_unlock_timer - delta)

	if not _nodes_ready:
		return

	match trip_phase:
		Phase.WAITING_FOR_PICKUP:
			if (
				passenger_available
				and retry_armed
				and absf(_tuktuk.speed) <= stop_speed_threshold
				and _horizontal_distance_to(_passenger) <= pickup_radius
			):
				_set_phase(Phase.OFFER_OPEN)
		Phase.PICKUP_LOCKOUT:
			if _horizontal_distance_to(_passenger) > rearm_distance:
				retry_armed = true
				_set_phase(Phase.WAITING_FOR_PICKUP)
		Phase.RIDE_ACTIVE:
			if not fare_paid and _is_genuinely_stopped_in_dropoff(delta):
				_complete_ride()
		_:
			pass


func _process(_delta: float) -> void:
	if not _nodes_ready or trip_phase != Phase.RIDE_ACTIVE:
		return

	var rounded_distance := roundf(get_distance_remaining())
	if rounded_distance != _last_reported_distance:
		_last_reported_distance = rounded_distance
		distance_updated.emit(rounded_distance)


func is_modal() -> bool:
	return trip_phase == Phase.OFFER_OPEN or trip_phase == Phase.RIDE_RESULT


func is_driving_blocked() -> bool:
	return is_modal() or _post_modal_unlock_timer > 0.0


func get_distance_remaining() -> float:
	if _tuktuk == null or _dropoff_marker == null:
		return 0.0
	return _horizontal_distance_to(_dropoff_marker)


func request_accept_ride() -> void:
	if trip_phase != Phase.OFFER_OPEN:
		return
	_accept_with_fare(base_fare)


func request_haggle() -> void:
	if trip_phase != Phase.OFFER_OPEN:
		return
	_accept_with_fare(haggle_fare)


func request_leave() -> void:
	if trip_phase != Phase.OFFER_OPEN:
		return
	retry_armed = false
	_set_phase(Phase.PICKUP_LOCKOUT)


func request_replay() -> void:
	if trip_phase != Phase.RIDE_RESULT or _reloading:
		return
	_reloading = true
	var tree := get_tree()
	if tree != null:
		tree.reload_current_scene()


func _accept_with_fare(fare: int) -> void:
	agreed_fare = fare
	dropoff_active = true
	fare_paid = false
	passenger_available = false
	_set_phase(Phase.RIDE_ACTIVE)


func _complete_ride() -> void:
	if trip_phase != Phase.RIDE_ACTIVE or fare_paid:
		return
	fare_paid = true
	fare_earned = agreed_fare
	completion_count += 1
	dropoff_active = false
	_reset_dropoff_stop_tracking()
	_set_phase(Phase.RIDE_RESULT)
	ride_completed.emit(fare_earned)


func _is_genuinely_stopped_in_dropoff(delta: float) -> bool:
	var current_pos := _tuktuk.global_position
	var dx := absf(current_pos.x - _dropoff_marker.global_position.x)
	var dz := absf(current_pos.z - _dropoff_marker.global_position.z)
	if dx > dropoff_half_width or dz > dropoff_half_length:
		_reset_dropoff_stop_tracking()
		return false

	# Reject creeping backwards in reverse even when abs(speed) <= stop_speed_threshold.
	if _tuktuk.speed < -reverse_speed_tolerance or _tuktuk.speed > stop_speed_threshold:
		_reset_dropoff_stop_tracking()
		return false

	var required_frames := maxi(1, dropoff_stop_frames_required)
	if not _has_dropoff_sample:
		_has_dropoff_sample = true
		_last_dropoff_pos = current_pos
		_dropoff_stop_frames = 1
		return _dropoff_stop_frames >= required_frames

	if delta > 0.0:
		var displacement := current_pos - _last_dropoff_pos
		var horiz_disp := Vector2(displacement.x, displacement.z)
		var actual_speed := horiz_disp.length() / delta
		var forward_3d := -_tuktuk.global_transform.basis.z
		var forward_xz := Vector2(forward_3d.x, forward_3d.z)
		var forward_speed := 0.0
		if forward_xz.length_squared() > 0.0001:
			forward_speed = horiz_disp.dot(forward_xz.normalized()) / delta
		if actual_speed > stop_speed_threshold or forward_speed < -reverse_speed_tolerance:
			_last_dropoff_pos = current_pos
			_dropoff_stop_frames = 0
			return false

	_last_dropoff_pos = current_pos
	_dropoff_stop_frames += 1
	return _dropoff_stop_frames >= required_frames


func _reset_dropoff_stop_tracking() -> void:
	_dropoff_stop_frames = 0
	_has_dropoff_sample = false


func _set_phase(new_phase: Phase) -> void:
	if new_phase == trip_phase:
		return

	var old_phase := trip_phase
	var was_modal := is_modal()
	trip_phase = new_phase
	var now_modal := is_modal()

	if old_phase == Phase.OFFER_OPEN:
		_post_modal_unlock_timer = maxf(post_modal_unlock_delay, 0.0)

	if trip_phase == Phase.RIDE_ACTIVE:
		_last_reported_distance = -1.0
	_reset_dropoff_stop_tracking()

	_apply_phase_visibility()
	phase_changed.emit(trip_phase)
	if now_modal != was_modal:
		modal_state_changed.emit(now_modal)


func _apply_phase_visibility() -> void:
	var show_passenger := (
		trip_phase == Phase.WAITING_FOR_PICKUP
		or trip_phase == Phase.OFFER_OPEN
		or trip_phase == Phase.PICKUP_LOCKOUT
	)
	var show_marker := trip_phase == Phase.RIDE_ACTIVE

	if _passenger != null:
		_passenger.visible = show_passenger
	if _dropoff_marker != null:
		_dropoff_marker.visible = show_marker


func _horizontal_distance_to(target: Node3D) -> float:
	var dx := _tuktuk.global_position.x - target.global_position.x
	var dz := _tuktuk.global_position.z - target.global_position.z
	return Vector2(dx, dz).length()
