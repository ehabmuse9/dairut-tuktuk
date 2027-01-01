extends Node3D

## End-to-end contact test (A02-1 diagnosis).
##
## Real driving scene, real player, real rival, real BlockerProxy. apply_impact()
## is never called anywhere in this file: the only way an impact can happen here
## is a real collision with the rival's proxy, which is exactly the gap the
## other suites leave open.
##
## Run:  godot --headless --path . tests/smoke_real_contact.tscn

const DRIVING_SCENE := "res://scenes/driving.tscn"
const APPROACH_GAP := 8.0          ## m behind the rival at the start
const MAX_APPROACH_FRAMES := 420   ## give up looking for contact after 7 s
const HOLD_FRAMES := 120           ## keep the throttle down for 2 s after contact
const ESCAPE_FRAMES := 150         ## then brake for 2.5 s and try to leave
const HEAD_ON_GAP := 40.0          ## m in front of the rival for the head-on run

var scene: Node
var tuktuk: TuktukDriver
var rival: RivalTuktuk
var throttle: TouchControlButton
var brake: TouchControlButton

var _frame: int = 0
var _phase: int = 0
var _impacts: int = 0
var _impact_frames: Array[int] = []
var _prev_player: Vector3
var _prev_rival: Vector3
var _trace: Array[String] = []

# before contact
var _approach_motion: float = 0.0
var _approach_frames: int = 0

# at contact
var _contact: bool = false
var _contact_frame: int = -1
var _speed_at: float = 0.0
var _real_vel_at: Vector3 = Vector3.ZERO
var _platform_vel_at: Vector3 = Vector3.ZERO
var _moved_at: Vector3 = Vector3.ZERO
var _on_floor_at: bool = false
var _on_wall_at: bool = false
var _collider_at: String = ""
var _normal_at: Vector3 = Vector3.ZERO
var _blocker_on_at: bool = false
var _blocker_pos_at: Vector3 = Vector3.ZERO
var _armed_at: Variant = null
var _cooldown_at: Variant = null
var _approach_at: float = 0.0
var _closing_at: float = 0.0
var _reaction_at: float = 0.0
var _dist_at: float = 0.0

# after
var _root_motion_after: float = 0.0
var _pos_at_contact: Vector3 = Vector3.ZERO
var _away_30: float = 0.0
var _wall_clear_frame: int = -1
var _rival_travel_after: float = 0.0
var _min_dist_hold: float = 999.0
var _max_dist_hold: float = 0.0
var _max_reaction: float = 0.0
var _impacts_while_held: int = 0
var _escaped: bool = false
var _escape_reason: String = ""
var _min_speed_after: float = 0.0
var _max_dist_after: float = 0.0

var _scenario: int = 1
var _min_speed_seen: float = 99.0
var _wall_frames: int = 0
var _passed: int = 0
var _failures: int = 0

func _ready() -> void:
	var packed: PackedScene = load(DRIVING_SCENE) as PackedScene
	if packed == null:
		printerr("FAIL: driving.tscn did not load")
		get_tree().quit(1)
		return
	scene = packed.instantiate()
	add_child(scene)
	tuktuk = scene.get_node_or_null("Tuktuk") as TuktukDriver
	rival = scene.get_node_or_null("RivalTuktuk") as RivalTuktuk
	throttle = scene.get_node_or_null("HUD/ThrottleButton") as TouchControlButton
	brake = scene.get_node_or_null("HUD/BrakeButton") as TouchControlButton
	if tuktuk == null or rival == null:
		printerr("FAIL: Tuktuk or RivalTuktuk missing from driving.tscn")
		get_tree().quit(1)
		return
	rival.impact_occurred.connect(_on_impact)
	_start_scenario(1)

func _start_scenario(n: int) -> void:
	_scenario = n
	_phase = 0
	_contact = false
	_contact_frame = -1
	_frame = 0
	_impacts = 0
	_impact_frames.clear()
	_approach_motion = 0.0
	_approach_frames = 0
	_root_motion_after = 0.0
	_away_30 = 0.0
	_wall_clear_frame = -1
	_rival_travel_after = 0.0
	_min_dist_hold = 999.0
	_max_dist_hold = 0.0
	_min_speed_seen = 99.0
	_wall_frames = 0
	_max_reaction = 0.0
	_min_speed_after = 0.0
	_max_dist_after = 0.0
	_escaped = false
	_escape_reason = ""
	_hold_frames = 0
	_escape_frames = 0
	_impacts_while_held = 0
	if brake != null:
		brake.is_held = false
	print("")
	var names := {1: "rear-end catch-up", 2: "head-on", 3: "ordinary side wall", 4: "contact while reversing"}
	print("=========== SCENARIO %d: %s ===========" % [n, names.get(n, "?")])
	if n == 1:
		_setup_rear_end()
	elif n == 2:
		_setup_head_on()
	elif n == 3:
		_setup_wall()
	else:
		_setup_reversing()

func _setup_rear_end() -> void:
	rival.start_race()
	# Player behind the rival, both facing -Z, so the player has to catch up.
	rival.global_position = RivalTuktuk.START_POSITION
	tuktuk.global_position = RivalTuktuk.START_POSITION + Vector3(0.0, 0.0, APPROACH_GAP)
	tuktuk.speed = 0.0
	tuktuk.velocity = Vector3.ZERO
	tuktuk.heading = 0.0
	tuktuk.rotation.y = 0.0
	_prev_player = tuktuk.global_position
	_prev_rival = rival.global_position
	_dist_at = APPROACH_GAP
	if throttle != null:
		throttle.is_held = true
	print("SETUP: player at %s, rival at %s, throttle held" % [tuktuk.global_position, rival.global_position])

func _setup_head_on() -> void:
	rival.start_race()
	# Player ahead of the rival on the same lane, facing back up it (+Z), so the
	# two close on each other. This is the case the study's arithmetic is about.
	rival.global_position = RivalTuktuk.START_POSITION
	tuktuk.global_position = RivalTuktuk.START_POSITION + Vector3(0.0, 0.0, -HEAD_ON_GAP)
	tuktuk.speed = 0.0
	tuktuk.velocity = Vector3.ZERO
	tuktuk.heading = PI
	tuktuk.rotation.y = PI
	_prev_player = tuktuk.global_position
	_prev_rival = rival.global_position
	_dist_at = HEAD_ON_GAP
	if throttle != null:
		throttle.is_held = true
	print("SETUP: player at %s facing +Z, rival at %s, throttle held" % [tuktuk.global_position, rival.global_position])

func _on_impact(strength: float, _dir: Vector3) -> void:
	_impacts += 1
	_impact_frames.append(_frame)
	print("EVENT: impact_occurred #%d at frame %d, strength %.3f" % [_impacts, _frame, strength])

func _setup_wall() -> void:
	# Drive into the level's side wall, which is not the proxy: this must never bounce.
	rival.start_race()
	tuktuk.global_position = Vector3(-2.6, 0.0, -100.0)
	tuktuk.speed = 0.0
	tuktuk.velocity = Vector3.ZERO
	tuktuk.heading = PI * 0.5
	tuktuk.rotation.y = PI * 0.5
	_prev_player = tuktuk.global_position
	_prev_rival = rival.global_position
	if throttle != null:
		throttle.is_held = true
	print("SETUP: player at %s driving at the side wall" % tuktuk.global_position)

func _setup_reversing() -> void:
	# Player ahead of the rival, reversing back into the proxy. A reversing player
	# must never be flipped into forward motion by contact.
	rival.start_race()
	rival.global_position = RivalTuktuk.START_POSITION
	tuktuk.global_position = RivalTuktuk.START_POSITION + Vector3(0.0, 0.0, -3.6)
	tuktuk.speed = 0.0
	tuktuk.velocity = Vector3.ZERO
	tuktuk.heading = 0.0
	tuktuk.rotation.y = 0.0
	_prev_player = tuktuk.global_position
	_prev_rival = rival.global_position
	if brake != null:
		brake.is_held = true
	print("SETUP: player at %s reversing into the rival" % tuktuk.global_position)

func _physics_process(delta: float) -> void:
	if tuktuk == null:
		return
	_frame += 1
	_min_speed_seen = minf(_min_speed_seen, tuktuk.speed)
	if tuktuk.is_on_wall():
		_wall_frames += 1
	var ppos: Vector3 = tuktuk.global_position
	var rpos: Vector3 = rival.global_position
	var moved: Vector3 = ppos - _prev_player
	var rival_moved: Vector3 = rpos - _prev_rival
	var dist: float = Vector2(ppos.x - rpos.x, ppos.z - rpos.z).length()

	if _scenario >= 3:
		# gate scenarios: run a fixed window and judge by what the speed did
		_trace_line(moved, rival_moved, dist, "GATE")
		if _frame >= 150:
			_finish_gate()
			return
		_prev_player = ppos
		_prev_rival = rpos
		return

	if _phase == 0:
		if not _contact:
			_approach_motion += moved.length()
			_approach_frames += 1
		_probe_contact(moved, rival_moved, dist, delta)
		if _contact:
			_phase = 1
			_hold_frames = 0
		elif _frame > MAX_APPROACH_FRAMES:
			print("NO CONTACT within %d frames" % MAX_APPROACH_FRAMES)
			_finish()
			return
	elif _phase == 1:
		_hold_frames += 1
		_root_motion_after += moved.length()
		_min_dist_hold = minf(_min_dist_hold, dist)
		_max_dist_hold = maxf(_max_dist_hold, dist)
		_rival_travel_after += rival_moved.length()
		if _frame - _contact_frame == 30:
			_away_30 = (tuktuk.global_position - _pos_at_contact).dot(_normal_at)
		if _wall_clear_frame < 0 and not tuktuk.is_on_wall():
			_wall_clear_frame = _frame - _contact_frame
		_max_reaction = maxf(_max_reaction, float(tuktuk.impact_reaction().get("strength", 0.0)))
		if _frame - _contact_frame <= 12 or _hold_frames % 20 == 0:
			_trace_line(moved, rival_moved, dist, "HOLD")
		if _hold_frames >= HOLD_FRAMES:
			_impacts_while_held = _impacts
			if throttle != null:
				throttle.is_held = false
			if brake != null:
				brake.is_held = true
			_phase = 2
			_escape_frames = 0
	elif _phase == 2:
		_escape_frames += 1
		_min_speed_after = minf(_min_speed_after, tuktuk.speed)
		_max_dist_after = maxf(_max_dist_after, dist)
		if _frame - _contact_frame <= 40 or _escape_frames % 30 == 0:
			_trace_line(moved, rival_moved, dist, "ESCAPE")
		if _escape_frames >= ESCAPE_FRAMES:
			_escaped = (_max_dist_after - _dist_at) > 0.20 or tuktuk.speed < -0.05
			_escape_reason = "distance grew %.2f m, min speed %.2f m/s" % [_max_dist_after - _dist_at, _min_speed_after]
			_finish()
			return

	_prev_player = ppos
	_prev_rival = rpos

var _hold_frames: int = 0
var _escape_frames: int = 0

func _probe_contact(moved: Vector3, rival_moved: Vector3, dist: float, delta: float) -> void:
	var count: int = tuktuk.get_slide_collision_count()
	var hit_name := ""
	var hit_normal := Vector3.ZERO
	for i: int in count:
		var col: KinematicCollision3D = tuktuk.get_slide_collision(i)
		var other: Object = col.get_collider()
		var nm := ""
		if other is Node:
			nm = (other as Node).name
		if nm == "BlockerProxy":
			hit_name = nm
			hit_normal = col.get_normal()
	if hit_name == "":
		return
	_contact = true
	_contact_frame = _frame
	_speed_at = tuktuk.speed
	_real_vel_at = tuktuk.get_real_velocity()
	_platform_vel_at = tuktuk.get_platform_velocity()
	_moved_at = moved
	_on_floor_at = tuktuk.is_on_floor()
	_on_wall_at = tuktuk.is_on_wall()
	_collider_at = hit_name
	_normal_at = hit_normal
	var blocker: Variant = rival.get("_blocker")
	if blocker is StaticBody3D and is_instance_valid(blocker):
		var sb: StaticBody3D = blocker as StaticBody3D
		_blocker_on_at = sb.collision_layer != 0
		_blocker_pos_at = sb.global_position
	_armed_at = rival.get("_impact_armed")
	_cooldown_at = rival.get("_impact_cooldown_timer")
	_dist_at = dist
	_pos_at_contact = tuktuk.global_position
	var to_rival: Vector3 = Vector3(rival.global_position.x - tuktuk.global_position.x, 0.0, rival.global_position.z - tuktuk.global_position.z)
	if to_rival.length_squared() > 0.000001:
		var n: Vector3 = to_rival.normalized()
		var inv: float = 1.0 / maxf(delta, 0.0001)
		_approach_at = moved.dot(n) * inv
		_closing_at = (moved - rival_moved).dot(n) * inv
	_reaction_at = float(tuktuk.impact_reaction().get("strength", 0.0))
	print("CONTACT at frame %d" % _frame)
	print("  speed scalar      : %.3f m/s" % _speed_at)
	print("  get_real_velocity : %s (%.3f m/s)" % [_real_vel_at, _real_vel_at.length()])
	print("  get_platform_vel  : %s (%.3f m/s)" % [_platform_vel_at, _platform_vel_at.length()])
	print("  tick movement     : %s (%.4f m)" % [_moved_at, _moved_at.length()])
	print("  is_on_floor/wall  : %s / %s" % [_on_floor_at, _on_wall_at])
	print("  slide collider    : %s normal %s" % [_collider_at, _normal_at])
	print("  blocker enabled   : %s at %s" % [_blocker_on_at, _blocker_pos_at])
	print("  impact armed/cd   : %s / %s" % [_armed_at, _cooldown_at])
	print("  player_approach   : %.3f m/s (recomputed with the rival's formula)" % _approach_at)
	print("  relative_closing  : %.3f m/s (recomputed)" % _closing_at)
	print("  impact_reaction   : %.3f" % _reaction_at)

func _trace_line(moved: Vector3, rival_moved: Vector3, dist: float, tag: String) -> void:
	print("TRACE %s f=%d speed=%.2f real=%.2f plat=%.2f moved=%.3f rival_moved=%.3f dist=%.2f wall=%s" % [
		tag, _frame, tuktuk.speed, tuktuk.get_real_velocity().length(), tuktuk.get_platform_velocity().length(),
		moved.length(), rival_moved.length(), dist, str(tuktuk.is_on_wall())])

func _check(ok: bool, label: String, detail: String) -> void:
	if ok:
		_passed += 1
		print("PASS: %s (%s)" % [label, detail])
	else:
		_failures += 1
		printerr("FAIL: %s (%s)" % [label, detail])

func _finish_gate() -> void:
	_phase = 3
	if _scenario == 3:
		_check(_wall_frames > 10, "the player really was pressed against the wall", "%d frames on a wall" % _wall_frames)
		_check(_min_speed_seen > -0.01, "an ordinary wall never bounces the player", "lowest speed %.2f m/s over 150 frames" % _min_speed_seen)
	else:
		_check(_min_speed_seen <= 0.0, "the player really was reversing", "lowest speed %.2f m/s" % _min_speed_seen)
		_check(_min_speed_seen > -4.01, "contact never flipped a reversing player forward", "highest low speed %.2f m/s, clamp is -4.0" % _min_speed_seen)
		if throttle != null:
			throttle.is_held = false
		if brake != null:
			brake.is_held = false
	if _scenario == 3:
		_start_scenario(4)
		return
	if _failures == 0:
		print("PASS: smoke_real_contact (%d checks, 0 failures)" % _passed)
	else:
		printerr("FAIL: smoke_real_contact (%d checks, %d failures)" % [_passed, _failures])
	get_tree().quit(0 if _failures == 0 else 1)

func _finish() -> void:
	_phase = 3
	print("---- acceptance ----")
	var pre_motion_ok: bool = _contact and _approach_motion > 0.5
	_check(pre_motion_ok, "real motion before contact", "%.2f m over %d frames" % [_approach_motion, _approach_frames])
	_check(_contact, "a real collision with the rival proxy", "collider %s at frame %d" % [_collider_at, _contact_frame])
	var impact_on_contact: bool = _impacts > 0 and _impact_frames.size() > 0 and absi(_impact_frames[0] - _contact_frame) <= 2
	_check(impact_on_contact, "impact_count rose on the real event", "impacts=%d first at frame %s, contact at %d" % [_impacts, str(_impact_frames), _contact_frame])
	_check(_max_reaction > 0.0 or _reaction_at > 0.0, "non-zero impact_reaction", "peak %.3f" % _max_reaction)
	_check(_root_motion_after > 0.01, "the root body really moved after contact", "%.3f m over %d frames" % [_root_motion_after, HOLD_FRAMES])
	_check(_escaped, "the player could back away or reverse", _escape_reason)
	_check(_away_30 >= 0.6, "the root moved away along the contact normal within 30 frames", "%.2f m along %s" % [_away_30, _normal_at])
	_check(_wall_clear_frame >= 0, "is_on_wall cleared after the bounce", "at frame +%d" % _wall_clear_frame)
	_check(_rival_travel_after > 1.0, "the rival resumed movement", "%.2f m during the hold" % _rival_travel_after)
	_check(_impacts_while_held <= 1, "no unbounded repeat while held", "%d impacts during %d frames of sustained contact" % [_impacts_while_held, HOLD_FRAMES])
	print("while held: distance to the rival stayed between %.2f and %.2f m, speed scalar reached %.2f m/s" % [_min_dist_hold, _max_dist_hold, _speed_at])
	print("---- summary ----")
	print("impacts total=%d frames=%s" % [_impacts, str(_impact_frames)])
	if _scenario < 4:
		if throttle != null:
			throttle.is_held = false
		if brake != null:
			brake.is_held = false
		_start_scenario(_scenario + 1)
		return
	if _failures == 0:
		print("PASS: smoke_real_contact (%d checks, 0 failures)" % _passed)
	else:
		printerr("FAIL: smoke_real_contact (%d checks, %d failures)" % [_passed, _failures])
	get_tree().quit(0 if _failures == 0 else 1)
