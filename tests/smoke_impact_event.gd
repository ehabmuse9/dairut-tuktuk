extends Node3D

## Smoke test for the impact event (T04.5).
## The player's driver is frozen and never learns it hit something, so the hit is
## signalled by RivalTuktuk.impact_occurred. This suite checks that the event
## FIRES on a real approach at several closing speeds, and does NOT fire on slow
## contact, on a parked player being run into, or repeatedly while the player is
## held against the rival.

const TUKTUK_SCENE_PATH := "res://scenes/tuktuk.tscn"

class StubRideManager extends Node:
	signal phase_changed(new_phase: int)
	enum Phase { WAITING_FOR_PICKUP, OFFER_OPEN, OFFER_DECLINED, RIDE_ACTIVE, RIDE_RESULT }
	var trip_phase: int = Phase.WAITING_FOR_PICKUP
	var tuktuk_path: NodePath = ^"../Tuktuk"

var _failures: int = 0
var _checks: int = 0
var _impact_count: int = 0
var _last_strength: float = -1.0
var _strengths: Array[float] = []
var _ramp: Array[float] = []

var _rival: RivalTuktuk = null
var _player: CharacterBody3D = null
var _drive_player: bool = false
var _player_target_velocity: Vector3 = Vector3.ZERO

func _ready() -> void:
	_build_world()
	_run_tests()

func _physics_process(_delta: float) -> void:
	if _drive_player and _player != null:
		_player.velocity = _player_target_velocity
		_player.move_and_slide()

func _build_world() -> void:
	var road := StaticBody3D.new()
	road.name = "Road"
	road.collision_layer = 1
	road.collision_mask = 1
	var road_col := CollisionShape3D.new()
	var road_box := BoxShape3D.new()
	road_box.size = Vector3(40.0, 1.0, 300.0)
	road_col.shape = road_box
	road_col.position = Vector3(0.0, -0.5, -140.0)
	road.add_child(road_col)
	add_child(road)

	var rm := StubRideManager.new()
	rm.name = "RideManager"
	add_child(rm)

	var drop := Node3D.new()
	drop.name = "DropoffMarker"
	drop.position = RivalTuktuk.DEFAULT_DROPOFF_POSITION
	add_child(drop)

	var ps: PackedScene = load(TUKTUK_SCENE_PATH) as PackedScene
	_player = ps.instantiate() as CharacterBody3D
	_player.name = "Tuktuk"
	_player.set_physics_process(false)
	_player.set_process(false)
	add_child(_player)

	_rival = RivalTuktuk.new()
	_rival.name = "RivalTuktuk"
	add_child(_rival)
	_rival.impact_occurred.connect(_on_impact)

func _on_impact(strength: float, _dir: Vector3) -> void:
	_impact_count += 1
	_last_strength = strength
	_strengths.append(strength)

func _run_tests() -> void:
	# Rear-end approaches: the player is behind the rival and faster, so the
	# closing speed is the player's speed minus the rival's 7 m/s.
	await _case_rear_end(9.0, "rear-end at 9 m/s (2 m/s closing)")
	await _case_rear_end(11.0, "rear-end at 11 m/s (4 m/s closing)")
	# Head-on: both close on each other, so strength saturates.
	await _case_head_on(6.0, "head-on at 6 m/s")
	await _case_strength_increases()
	await _case_slow_contact_is_silent()
	await _case_parked_player_is_silent()
	await _case_no_repeat_while_held()
	_finish()

func _reset_pair(player_pos: Vector3, rival_pos: Vector3) -> void:
	_drive_player = false
	_impact_count = 0
	_last_strength = -1.0
	_strengths.clear()
	_rival.reset_rival()
	_rival.global_position = rival_pos
	_rival.rotation = Vector3.ZERO
	_player.velocity = Vector3.ZERO
	_player.global_position = player_pos
	_player.rotation = Vector3.ZERO
	_rival.start_race()
	_drive_player = true

func _case_rear_end(player_speed: float, label: String) -> void:
	# Player behind the rival (higher z), both heading -z, the player faster.
	_reset_pair(Vector3(0.0, 0.0, -89.0), Vector3(0.0, 0.0, -95.0))
	_player_target_velocity = Vector3(0.0, 0.0, -player_speed)
	for _i: int in range(240):
		await get_tree().physics_frame
		if _impact_count > 0:
			break
	_assert(_impact_count == 1, "impact fires once at %s (got %d)" % [label, _impact_count])
	_assert(_last_strength > 0.0 and _last_strength <= 1.0, "impact strength in range at %s (got %.2f)" % [label, _last_strength])
	_ramp.append(_last_strength)

func _case_head_on(player_speed: float, label: String) -> void:
	# Player ahead of the rival (lower z) driving back up the lane at +z.
	_reset_pair(Vector3(0.0, 0.0, -120.0), Vector3(0.0, 0.0, -95.0))
	_player_target_velocity = Vector3(0.0, 0.0, player_speed)
	for _i: int in range(150):
		await get_tree().physics_frame
		if _impact_count > 0:
			break
	_assert(_impact_count == 1, "impact fires once at %s (got %d)" % [label, _impact_count])
	_assert(_last_strength > 0.0 and _last_strength <= 1.0, "impact strength in range at %s (got %.2f)" % [label, _last_strength])
	_ramp.append(_last_strength)

func _case_strength_increases() -> void:
	# The three runs above are ordered by closing speed; strength must not fall.
	var ok: bool = _ramp.size() >= 3
	if ok:
		ok = _ramp[0] < _ramp[1] + 0.001 and _ramp[1] < _ramp[2] + 0.001 and _ramp[0] < _ramp[1]
	_assert(ok, "impact strength grows with closing speed (got %s)" % str(_ramp))

func _case_slow_contact_is_silent() -> void:
	# Creep into the rival at 7.4 m/s: only 0.4 m/s closing, under the 1.0 m/s floor.
	_reset_pair(Vector3(0.0, 0.0, -89.0), Vector3(0.0, 0.0, -95.0))
	_player_target_velocity = Vector3(0.0, 0.0, -7.4)
	for _i: int in range(240):
		await get_tree().physics_frame
	_assert(_impact_count == 0, "no impact on slow contact (got %d)" % _impact_count)

func _case_parked_player_is_silent() -> void:
	# Player parked in the lane, rival drives into him: the rival hit the player,
	# the player did not hit the rival, so the player-impact event must stay quiet.
	_reset_pair(Vector3(0.0, 0.0, -140.0), Vector3(0.0, 0.0, -130.0))
	_player_target_velocity = Vector3.ZERO
	for _i: int in range(120):
		await get_tree().physics_frame
	_assert(_impact_count == 0, "no impact event when the rival runs into a parked player (got %d)" % _impact_count)

func _case_no_repeat_while_held() -> void:
	# Hold the throttle into the rival for two seconds after the first hit.
	_reset_pair(Vector3(0.0, 0.0, -85.0), Vector3(0.0, 0.0, -95.0))
	_player_target_velocity = Vector3(0.0, 0.0, -11.0)
	for _i: int in range(120):
		await get_tree().physics_frame
	_assert(_impact_count == 1, "impact does not repeat while the player is held against the rival (got %d)" % _impact_count)

func _assert(condition: bool, label: String) -> void:
	_checks += 1
	if condition:
		print("PASS: %s" % label)
	else:
		_failures += 1
		printerr("FAIL: %s" % label)

func _finish() -> void:
	_drive_player = false
	if _failures == 0:
		print("PASS: smoke_impact_event (%d checks, 0 failures)" % _checks)
		get_tree().quit(0)
	else:
		printerr("FAIL: smoke_impact_event (%d/%d failed)" % [_failures, _checks])
		get_tree().quit(1)
