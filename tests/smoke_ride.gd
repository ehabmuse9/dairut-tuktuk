extends Node

const DRIVING_SCENE_PATH: String = "res://scenes/driving.tscn"

var _driving_scene: PackedScene
var _world: Node
var _ride_manager: RideManager
var _ride_ui: RideUI
var _tuktuk: TuktukDriver
var _passenger: Node3D
var _dropoff_marker: Node3D
var _wait_ring: Node3D
var _offer_overlay: Control
var _result_overlay: Control
var _distance_hud: Control
var _distance_label: Label
var _result_fare_label: Label
var _ride_button: TouchActionButton
var _haggle_button: TouchActionButton
var _leave_button: TouchActionButton
var _replay_button: TouchActionButton
var _throttle_btn: Control
var _brake_btn: Control
var _steer_left_btn: Control
var _steer_right_btn: Control
var _tuktuk_base_y: float = 0.0

var _pass_count: int = 0
var _fail_count: int = 0


func _ready() -> void:
	call_deferred("_run_tests")


func _run_tests() -> void:
	_driving_scene = load(DRIVING_SCENE_PATH) as PackedScene
	if not _assert_true(_driving_scene != null, "Load res://scenes/driving.tscn"):
		_finish()
		return

	if not await _mount_fresh_scene():
		_finish()
		return
	# T03.2 makes the haggle a single random attempt. This suite exercises the
	# old flow, so pin the odds: the haggle here always succeeds.
	if "haggle_accept_chance" in _ride_manager:
		_ride_manager.haggle_accept_chance = 1.0

	# 1. Initial state
	_assert_true(
		_ride_manager.trip_phase == RideManager.Phase.WAITING_FOR_PICKUP
		and _passenger.visible
		and not _dropoff_marker.visible
		and _distance_hud.visible
		and _distance_label.text.begins_with("وقت الشفت ")
		and not _offer_overlay.visible
		and not _result_overlay.visible
		and not _ride_manager.fare_paid
		and _ride_manager.completion_count == 0
		and _ride_manager.agreed_fare == 0
		and not _ride_button.enabled
		and not _haggle_button.enabled
		and not _leave_button.enabled
		and not _replay_button.enabled,
		"1 initial state: WAITING_FOR_PICKUP, passenger visible, marker/HUD/overlays hidden, fare_paid false"
	)
	if _wait_ring != null:
		_assert_true(_wait_ring.visible, "1b passenger WaitRing visible initially")

	# 2. Driving past the passenger fast does not open the offer
	var fast_speed := maxf(_ride_manager.stop_speed_threshold + 7.5, 8.0)
	_place_tuktuk(_passenger.global_position, fast_speed)
	var stayed_waiting := true
	for _i in range(3):
		await get_tree().physics_frame
		if _ride_manager.trip_phase != RideManager.Phase.WAITING_FOR_PICKUP or _offer_overlay.visible:
			stayed_waiting = false
	_assert_true(
		stayed_waiting,
		"2 passing passenger fast does not open offer"
	)

	# 3. Stopping beside the passenger opens OFFER_OPEN and the overlay is visible
	var pickup_stop_pos := _passenger.global_position + Vector3(-1.5, 0.0, 0.0)
	_place_tuktuk(pickup_stop_pos, 0.0)
	await _step_physics(3)
	_assert_true(
		_ride_manager.trip_phase == RideManager.Phase.OFFER_OPEN
		and _offer_overlay.visible
		and not _result_overlay.visible
		and _distance_hud.visible
		and _distance_label.text.begins_with("وقت الشفت ")
		and _ride_button.enabled
		and _haggle_button.enabled
		and _leave_button.enabled
		and not _replay_button.enabled,
		"3 stopping beside passenger opens OFFER_OPEN and shows overlay"
	)
	if _wait_ring != null:
		_assert_true(not _wait_ring.visible, "3b passenger WaitRing hidden when offer window opens")

	# 4. While OFFER_OPEN, real screen touches on throttle and steer do not move the tuktuk
	var pos_before_hold := _tuktuk.global_position
	var rot_before_hold := _tuktuk.rotation.y
	var throttle_pos := _button_center(_throttle_btn)
	var steer_left_pos := _button_center(_steer_left_btn)
	_send_screen_touch(0, true, throttle_pos)
	_send_screen_touch(1, true, steer_left_pos)
	await _step_physics(2)
	var recorded_touches_while_open := (
		bool(_throttle_btn.get("is_held"))
		and bool(_steer_left_btn.get("is_held"))
	)
	await _step_physics(15)
	_assert_true(
		recorded_touches_while_open
		and _tuktuk.global_position.distance_to(pos_before_hold) < 0.05
		and absf(_tuktuk.rotation.y - rot_before_hold) < 0.01
		and absf(_tuktuk.speed) < 0.05,
		"4 while OFFER_OPEN, holding throttle and steer does not move tuktuk"
	)

	# 5. request_leave() -> PICKUP_LOCKOUT, buttons cleared through modal_state_changed, overlay hidden, passenger visible, no reopen or stale movement in radius
	_ride_manager.request_leave()
	var cleared_on_leave := (
		not bool(_throttle_btn.get("is_held"))
		and not bool(_steer_left_btn.get("is_held"))
	)
	await _step_physics(15)
	var stayed_stopped_after_leave := (
		not bool(_throttle_btn.get("is_held"))
		and not bool(_steer_left_btn.get("is_held"))
		and _tuktuk.global_position.distance_to(pos_before_hold) < 0.05
		and absf(_tuktuk.speed) < 0.05
	)
	_send_screen_touch(0, false, throttle_pos)
	_send_screen_touch(1, false, steer_left_pos)
	_assert_true(
		cleared_on_leave
		and stayed_stopped_after_leave
		and _ride_manager.trip_phase == RideManager.Phase.PICKUP_LOCKOUT
		and not _offer_overlay.visible
		and _passenger.visible
		and not _ride_button.enabled
		and not _haggle_button.enabled
		and not _leave_button.enabled,
		"5 request_leave -> PICKUP_LOCKOUT, clears buttons, hides overlay, keeps passenger visible, stays locked inside radius"
	)

	# 6. Moving beyond rearm_distance returns to WAITING_FOR_PICKUP, stopping again reopens offer
	var rearm_pos := _passenger.global_position + Vector3(-1.5, 0.0, _ride_manager.rearm_distance + 2.0)
	_place_tuktuk(rearm_pos, 0.0)
	await _step_physics(3)
	var rearmed := _ride_manager.trip_phase == RideManager.Phase.WAITING_FOR_PICKUP and not _offer_overlay.visible
	_place_tuktuk(pickup_stop_pos, 0.0)
	await _step_physics(3)
	_assert_true(
		rearmed
		and _ride_manager.trip_phase == RideManager.Phase.OFFER_OPEN
		and _offer_overlay.visible,
		"6 moving beyond rearm_distance rearms WAITING_FOR_PICKUP and stopping reopens offer"
	)

	# 7. request_accept_ride() -> RIDE_ACTIVE, agreed_fare 20, duplicate request_haggle() ignored
	_ride_manager.request_accept_ride()
	await _step_process(2)
	var accept_ok := (
		_ride_manager.trip_phase == RideManager.Phase.RIDE_ACTIVE
		and _ride_manager.agreed_fare == 20
		and not _passenger.visible
		and _dropoff_marker.visible
		and _distance_hud.visible
		and not _offer_overlay.visible
		and not _result_overlay.visible
		and _distance_label.text.begins_with("فاضل ")
		and _distance_label.text.contains(" متر | ")
	)
	_ride_manager.request_haggle()
	await _step_process(1)
	_assert_true(
		accept_ok
		and _ride_manager.trip_phase == RideManager.Phase.RIDE_ACTIVE
		and _ride_manager.agreed_fare == 20,
		"7 request_accept_ride -> RIDE_ACTIVE (fare 20), hides passenger, shows marker/HUD, ignores duplicate haggle"
	)

	# 8. Fresh run: request_haggle() gives agreed_fare 25
	if not await _mount_fresh_scene():
		_finish()
		return
	# T03.2 makes the haggle a single random attempt. This suite exercises the
	# old flow, so pin the odds: the haggle here always succeeds.
	if "haggle_accept_chance" in _ride_manager:
		_ride_manager.haggle_accept_chance = 1.0
	var completed_counter := {"count": 0, "fare": -1}
	_ride_manager.ride_completed.connect(func(fare: int) -> void:
		completed_counter["count"] = int(completed_counter["count"]) + 1
		completed_counter["fare"] = fare
	)
	pickup_stop_pos = _passenger.global_position + Vector3(-1.5, 0.0, 0.0)
	_place_tuktuk(pickup_stop_pos, 0.0)
	await _step_physics(3)
	_ride_manager.request_haggle()
	await _step_process(2)
	_assert_true(
		_ride_manager.trip_phase == RideManager.Phase.RIDE_ACTIVE
		and _ride_manager.agreed_fare == 25
		and not _passenger.visible
		and _dropoff_marker.visible
		and _distance_hud.visible,
		"8 fresh run request_haggle -> RIDE_ACTIVE with agreed_fare 25"
	)

	# 9. distance_remaining decreases as the tuktuk moves toward the marker
	var d_start := _ride_manager.get_distance_remaining()
	var mid_z := lerpf(_tuktuk.global_position.z, _dropoff_marker.global_position.z, 0.5)
	_place_tuktuk(Vector3(_dropoff_marker.global_position.x, _tuktuk_base_y, mid_z), 0.0)
	await _step_process(2)
	var d_mid := _ride_manager.get_distance_remaining()
	var near_z := lerpf(_tuktuk.global_position.z, _dropoff_marker.global_position.z, 0.75)
	_place_tuktuk(Vector3(_dropoff_marker.global_position.x, _tuktuk_base_y, near_z), 0.0)
	await _step_process(2)
	var d_near := _ride_manager.get_distance_remaining()
	var expected_distance_text := "فاضل %d متر" % maxi(0, int(roundf(d_near)))
	_assert_true(
		d_mid < d_start
		and d_near < d_mid
		and _distance_label.text.begins_with(expected_distance_text)
		and _distance_label.text.contains(" | "),
		"9 distance_remaining decreases approaching marker and DistanceLabel matches"
	)

	# 10. Passing through drop-off zone fast does not complete the ride
	_place_tuktuk(_dropoff_marker.global_position, fast_speed)
	var stayed_active := true
	for _i in range(3):
		await get_tree().physics_frame
		if _ride_manager.trip_phase != RideManager.Phase.RIDE_ACTIVE or _ride_manager.fare_paid:
			stayed_active = false
	_assert_true(
		stayed_active
		and _ride_manager.completion_count == 0
		and not _result_overlay.visible,
		"10 passing drop-off zone fast does not complete ride"
	)

	# 10b. Creeping in reverse inside drop-off zone (abs(speed) <= 0.5) does not complete ride
	var stayed_active_reverse := true
	for _i in range(6):
		_place_tuktuk(_dropoff_marker.global_position, -0.3)
		await get_tree().physics_frame
		if _ride_manager.trip_phase != RideManager.Phase.RIDE_ACTIVE or _ride_manager.fare_paid:
			stayed_active_reverse = false
	_assert_true(
		stayed_active_reverse
		and _ride_manager.completion_count == 0
		and not _result_overlay.visible,
		"10b creeping in reverse inside drop-off zone does not complete ride"
	)

	# 11. Stopping inside zone completes exactly once and further ticks do not pay again
	_place_tuktuk(_dropoff_marker.global_position, 0.0)
	await _step_physics(3)
	await _step_process(1)
	var completed_once := (
		_ride_manager.trip_phase == RideManager.Phase.RIDE_RESULT
		and _ride_manager.fare_paid
		and _ride_manager.fare_earned == _ride_manager.agreed_fare
		and _ride_manager.completion_count == 1
		and int(completed_counter["count"]) == 1
		and int(completed_counter["fare"]) == _ride_manager.agreed_fare
		and _result_overlay.visible
		and _distance_hud.visible
		and not _offer_overlay.visible
		and not _dropoff_marker.visible
		and _replay_button.enabled
		and _result_fare_label.text.begins_with("كسبت %d جنيه" % _ride_manager.agreed_fare)
		and _result_fare_label.text.contains("إجمالي الشفت")
	)
	await _step_physics(20)
	_assert_true(
		completed_once
		and _ride_manager.trip_phase == RideManager.Phase.RIDE_RESULT
		and _ride_manager.completion_count == 1
		and _ride_manager.fare_earned == 25
		and int(completed_counter["count"]) == 1,
		"11 stopping in drop-off completes exactly once (fare 25) and extra physics ticks do not pay again"
	)

	# 12. Stale touch held before offer opens does not accelerate after accept until released and pressed again
	if not await _mount_fresh_scene():
		_finish()
		return
	# T03.2 makes the haggle a single random attempt. This suite exercises the
	# old flow, so pin the odds: the haggle here always succeeds.
	if "haggle_accept_chance" in _ride_manager:
		_ride_manager.haggle_accept_chance = 1.0
	var touch_pos := _button_center(_throttle_btn)
	_send_screen_touch(0, true, touch_pos)
	await _step_physics(2)
	var held_before_offer := bool(_throttle_btn.get("is_held"))
	pickup_stop_pos = _passenger.global_position + Vector3(-1.5, 0.0, 0.0)
	_place_tuktuk(pickup_stop_pos, 0.0)
	await _step_physics(3)
	var cleared_on_open := (
		_ride_manager.trip_phase == RideManager.Phase.OFFER_OPEN
		and not bool(_throttle_btn.get("is_held"))
	)
	_ride_manager.request_accept_ride()
	await _step_physics(25)
	var no_stale_accel := (
		_ride_manager.trip_phase == RideManager.Phase.RIDE_ACTIVE
		and not bool(_throttle_btn.get("is_held"))
		and absf(_tuktuk.speed) < 0.05
	)
	_send_screen_touch(0, false, touch_pos)
	await _step_physics(3)
	var still_stopped_after_release := (
		not bool(_throttle_btn.get("is_held"))
		and absf(_tuktuk.speed) < 0.05
	)
	_send_screen_touch(0, true, touch_pos)
	await _step_physics(15)
	var accelerates_on_repress := (
		bool(_throttle_btn.get("is_held"))
		and _tuktuk.speed > 0.1
	)
	_send_screen_touch(0, false, touch_pos)
	_assert_true(
		held_before_offer
		and cleared_on_open
		and no_stale_accel
		and still_stopped_after_release
		and accelerates_on_repress,
		"12 stale touch before offer is cleared and does not accelerate until released and pressed again"
	)

	_finish()


func _mount_fresh_scene() -> bool:
	if _world != null and is_instance_valid(_world):
		remove_child(_world)
		_world.queue_free()
		_world = null
		await _step_physics(1)
		await _step_process(1)

	_world = _driving_scene.instantiate()
	add_child(_world)
	await _step_process(2)
	await _step_physics(2)

	_ride_manager = _world.get_node_or_null("RideManager") as RideManager
	_ride_ui = _world.get_node_or_null("RideUI") as RideUI
	if _ride_manager == null:
		return _assert_true(false, "Setup: RideManager node found")
	if _ride_ui == null:
		return _assert_true(false, "Setup: RideUI node found")

	_tuktuk = _ride_manager.get_node_or_null(_ride_manager.tuktuk_path) as TuktukDriver
	_passenger = _ride_manager.get_node_or_null(_ride_manager.passenger_path) as Node3D
	_dropoff_marker = _ride_manager.get_node_or_null(_ride_manager.dropoff_marker_path) as Node3D
	_wait_ring = _passenger.get_node_or_null("WaitRing") as Node3D if _passenger != null else null

	_offer_overlay = _ride_ui.get_node_or_null(_ride_ui.offer_overlay_path) as Control
	_result_overlay = _ride_ui.get_node_or_null(_ride_ui.result_overlay_path) as Control
	_distance_hud = _ride_ui.get_node_or_null(_ride_ui.distance_hud_path) as Control
	_distance_label = _ride_ui.get_node_or_null(_ride_ui.distance_label_path) as Label
	_result_fare_label = _ride_ui.get_node_or_null(_ride_ui.result_fare_label_path) as Label
	_ride_button = _ride_ui.get_node_or_null(_ride_ui.ride_button_path) as TouchActionButton
	_haggle_button = _ride_ui.get_node_or_null(_ride_ui.haggle_button_path) as TouchActionButton
	_leave_button = _ride_ui.get_node_or_null(_ride_ui.leave_button_path) as TouchActionButton
	_replay_button = _ride_ui.get_node_or_null(_ride_ui.replay_button_path) as TouchActionButton

	_throttle_btn = _find_control_button("throttle_button", "ThrottleButton")
	_brake_btn = _find_control_button("brake_button", "BrakeButton")
	_steer_left_btn = _find_control_button("steer_left_button", "SteerLeftButton")
	_steer_right_btn = _find_control_button("steer_right_button", "SteerRightButton")

	var ok := (
		_tuktuk != null
		and _passenger != null
		and _dropoff_marker != null
		and _offer_overlay != null
		and _result_overlay != null
		and _distance_hud != null
		and _distance_label != null
		and _result_fare_label != null
		and _ride_button != null
		and _haggle_button != null
		and _leave_button != null
		and _replay_button != null
		and _throttle_btn != null
		and _brake_btn != null
		and _steer_left_btn != null
		and _steer_right_btn != null
	)
	if ok:
		_tuktuk_base_y = _tuktuk.global_position.y
	else:
		_assert_true(false, "Setup: all required Ride/UI/T02 button nodes resolved")
	return ok


func _find_control_button(prop_name: String, fallback_node_name: String) -> Control:
	var btn := _world.get(prop_name) as Control
	if btn != null:
		return btn
	return _world.find_child(fallback_node_name, true, false) as Control


func _button_center(button: Control) -> Vector2:
	return button.get_global_transform_with_canvas() * (button.size * 0.5)


func _place_tuktuk(world_pos: Vector3, speed_value: float) -> void:
	_tuktuk.global_position = Vector3(world_pos.x, _tuktuk_base_y, world_pos.z)
	_tuktuk.rotation = Vector3.ZERO
	_tuktuk.velocity = Vector3.ZERO
	_tuktuk.speed = speed_value


func _send_screen_touch(index: int, pressed: bool, pos: Vector2) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.pressed = pressed
	event.position = pos
	get_viewport().push_input(event, true)


func _step_physics(frames: int) -> void:
	for _i in range(frames):
		await get_tree().physics_frame


func _step_process(frames: int) -> void:
	for _i in range(frames):
		await get_tree().process_frame


func _assert_true(condition: bool, label: String) -> bool:
	if condition:
		_pass_count += 1
		print("PASS: %s" % label)
		return true
	_fail_count += 1
	print("FAIL: %s" % label)
	return false


func _finish() -> void:
	if _world != null and is_instance_valid(_world):
		remove_child(_world)
		_world.queue_free()
		_world = null
	print("SUMMARY: %d passed, %d failed" % [_pass_count, _fail_count])
	if _fail_count > 0:
		get_tree().quit(1)
	else:
		get_tree().quit(0)
