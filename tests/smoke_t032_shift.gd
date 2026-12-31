extends Node

## Acceptance suite for T03.2: one haggle, the shift clock, chained rides and
## the shift result. One world, driven through the real RideManager.

var world: Node3D
var ride: Node
var tuktuk: TuktukDriver
var passenger: Node3D
var marker: Node3D

var _passed: int = 0
var _failures: int = 0
var _completed: Array[int] = []

func _ready() -> void:
	var packed := load("res://scenes/driving.tscn") as PackedScene
	if packed == null:
		_fail("driving.tscn did not load")
		return
	world = packed.instantiate() as Node3D
	add_child(world)
	ride = world.get_node_or_null("RideManager")
	tuktuk = world.get_node_or_null("Tuktuk") as TuktukDriver
	passenger = world.get_node_or_null("Passenger") as Node3D
	marker = world.get_node_or_null("Dropoff") as Node3D
	if marker == null:
		marker = world.get_node_or_null("DropoffMarker") as Node3D
	if ride == null or tuktuk == null or passenger == null:
		_fail("RideManager, Tuktuk or Passenger missing")
		return
	ride.connect("ride_completed", _on_ride_completed)
	await get_tree().process_frame
	await _run()

func _on_ride_completed(fare: int) -> void:
	_completed.append(fare)

func _run() -> void:
	_check_contract()
	await _check_refused_haggle()
	await _check_second_haggle_is_inert()
	await _check_chained_rides()
	await _check_shift_expiry()
	await _check_offer_abandoned_at_zero()
	await _check_accepted_ride_finishes_past_zero()
	_finish()

func _check_contract() -> void:
	_check(ride.has_method("request_next_ride"), "RideManager exposes request_next_ride", "")
	_check(ride.has_method("request_haggle"), "RideManager exposes request_haggle", "")
	_check("shift_remaining" in ride, "RideManager owns a shift clock", "")
	_check(ride.has_signal("shift_ended"), "RideManager emits shift_ended", "")

func _open_offer() -> void:
	tuktuk.global_position = passenger.global_position
	for i: int in range(12):
		await get_tree().physics_frame

func _complete_ride() -> void:
	if marker != null:
		tuktuk.global_position = marker.global_position
	for i: int in range(45):
		await get_tree().physics_frame
		if int(ride.get("trip_phase")) == 4:
			return

func _check_refused_haggle() -> void:
	ride.set("haggle_accept_chance", 0.0)
	await _open_offer()
	_check(int(ride.get("trip_phase")) == 1, "stopping at the passenger opens the offer", "phase %d" % int(ride.get("trip_phase")))
	ride.call("request_haggle")
	await get_tree().physics_frame
	var refused: bool = bool(ride.get("haggle_refused"))
	var spent: bool = bool(ride.get("haggle_attempted"))
	var base: int = int(ride.get("base_fare"))
	_check(refused and base == 20, "a refused haggle holds the offer at 20", "refused=%s base=%d" % [str(refused), base])
	_check(spent and int(ride.get("trip_phase")) == 1, "a refusal keeps the offer open with the attempt spent", "spent=%s" % str(spent))

func _check_second_haggle_is_inert() -> void:
	ride.set("haggle_accept_chance", 1.0)
	var phase_before: int = int(ride.get("trip_phase"))
	ride.call("request_haggle")
	await get_tree().physics_frame
	_check(int(ride.get("trip_phase")) == phase_before and int(ride.get("agreed_fare")) == 0,
		"a second haggle cannot start the ride or raise the fare", "phase %d agreed %d" % [int(ride.get("trip_phase")), int(ride.get("agreed_fare"))])

func _check_chained_rides() -> void:
	var manager_id: int = ride.get_instance_id()
	var passenger_id: int = passenger.get_instance_id()
	_completed.clear()
	# Ride one: accept the held offer at 20.
	ride.call("request_accept_ride")
	await get_tree().physics_frame
	_check(int(ride.get("agreed_fare")) == 20, "accepting the held offer pays 20", "agreed %d" % int(ride.get("agreed_fare")))
	await _complete_ride()
	_check(int(ride.get("trip_phase")) == 4, "the first ride completes", "phase %d" % int(ride.get("trip_phase")))
	# Ride two: next ride in the same scene, haggle accepted at 25.
	ride.call("request_next_ride")
	await get_tree().physics_frame
	ride.set("haggle_accept_chance", 1.0)
	await _open_offer()
	ride.call("request_haggle")
	await get_tree().physics_frame
	_check(int(ride.get("agreed_fare")) == 25, "an accepted haggle pays the +5", "agreed %d" % int(ride.get("agreed_fare")))
	await _complete_ride()
	_check(ride.get_instance_id() == manager_id, "the ride manager survives both rides", "instance %d" % manager_id)
	_check(passenger.get_instance_id() == passenger_id, "the passenger node survives both rides", "instance %d" % passenger_id)
	_check(_completed.size() == 2 and _completed[0] == 20 and _completed[1] == 25,
		"two rides completed in one scene with fares 20 and 25", "%s" % str(_completed))
	_check(int(ride.get("shift_total_fare")) == 45, "the shift total accumulates", "total %d" % int(ride.get("shift_total_fare")))

func _check_shift_expiry() -> void:
	var manager_id: int = ride.get_instance_id()
	# The clock is held while the ride result card is up (by design), so leave
	# the card first and then run the clock down.
	if int(ride.get("trip_phase")) == 4:
		ride.call("request_next_ride")
		await get_tree().physics_frame
	ride.set("shift_remaining", 0.05)
	var ended: bool = false
	for i: int in range(60):
		await get_tree().physics_frame
		if int(ride.get("trip_phase")) == 5:
			ended = true
			break
	_check(ended, "the shift ends when the clock reaches zero", "phase %d" % int(ride.get("trip_phase")))
	_check(ride.get_instance_id() == manager_id, "the shift end does not reload the scene", "")
	_check(float(ride.get("shift_remaining")) <= 0.0, "the clock stops at zero", "%.3f" % float(ride.get("shift_remaining")))

## The reviewer's note: the zero-boundary paths were not covered.
func _fresh_shift() -> void:
	if int(ride.get("trip_phase")) == 5:
		ride.call("request_restart_shift")
		await get_tree().physics_frame
		await get_tree().physics_frame
	if int(ride.get("trip_phase")) != 0:
		ride.call("request_next_ride")
		await get_tree().physics_frame
	ride.set("shift_remaining", 180.0)

func _check_offer_abandoned_at_zero() -> void:
	await _fresh_shift()
	var total_before: int = int(ride.get("shift_total_fare"))
	ride.set("haggle_accept_chance", 0.0)
	await _open_offer()
	var offered: bool = int(ride.get("trip_phase")) == 1
	ride.set("shift_remaining", 0.05)
	var ended: bool = false
	for i: int in range(40):
		await get_tree().physics_frame
		if int(ride.get("trip_phase")) == 5:
			ended = true
			break
	_check(offered, "an offer is open before the clock runs out", "phase %d" % int(ride.get("trip_phase")))
	_check(ended, "an offer still open at zero is closed by the shift end", "phase %d" % int(ride.get("trip_phase")))
	_check(int(ride.get("abandoned_offers")) >= 1, "the abandoned offer is counted", "abandoned %d" % int(ride.get("abandoned_offers")))
	_check(int(ride.get("shift_total_fare")) == total_before, "an abandoned offer pays nothing", "total %d (was %d)" % [int(ride.get("shift_total_fare")), total_before])

func _check_accepted_ride_finishes_past_zero() -> void:
	await _fresh_shift()
	var total_before: int = int(ride.get("shift_total_fare"))
	await _open_offer()
	ride.call("request_accept_ride")
	await get_tree().physics_frame
	var accepted: bool = int(ride.get("trip_phase")) == 3
	ride.set("shift_remaining", 0.05)
	for i: int in range(20):
		await get_tree().physics_frame
	var still_driving: bool = int(ride.get("trip_phase")) == 3
	await _complete_ride()
	var paid: bool = int(ride.get("shift_total_fare")) == total_before + 20
	var phase_after: int = int(ride.get("trip_phase"))
	_check(accepted, "a ride accepted before zero starts", "phase %d" % int(ride.get("trip_phase")))
	_check(still_driving, "an accepted ride keeps driving past zero", "phase %d" % int(ride.get("trip_phase")))
	_check(paid, "that ride pays its fare", "total %d (was %d)" % [int(ride.get("shift_total_fare")), total_before])
	_check(phase_after == 5, "the shift result follows that ride without a tap", "phase %d" % phase_after)

func _finish() -> void:
	if _failures == 0:
		print("PASS: smoke_t032_shift (%d checks, 0 failures)" % _passed)
	else:
		printerr("FAIL: smoke_t032_shift (%d checks, %d failures)" % [_passed, _failures])
	get_tree().quit(0 if _failures == 0 else 1)

func _check(condition: bool, label: String, detail: String) -> void:
	if condition:
		_passed += 1
		print("PASS: %s (%s)" % [label, detail])
	else:
		_failures += 1
		printerr("FAIL: %s (%s)" % [label, detail])

func _fail(label: String) -> void:
	_failures += 1
	printerr("FAIL: %s" % label)
	get_tree().quit(1)
