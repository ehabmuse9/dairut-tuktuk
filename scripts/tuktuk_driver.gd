class_name TuktukDriver
extends CharacterBody3D

## Arcade movement for the T02 prototype: a three-wheeler on a flat street.
##
## The root node stays upright and only yaws; the visual child "Body" carries
## roll (from lateral acceleration) and pitch (acceleration squat / brake dive).
## That separation matters: leaning the CharacterBody3D itself would tilt the
## basis the velocity is derived from and feed vertical motion into
## move_and_slide().
##
## Numbers come from the T02 movement design, revised after DeepSeek's review
## (acceleration taper, gentler braking, earlier steering authority, roll from
## lateral acceleration instead of steer x speed, camera closer and less laggy).

@export_group("Speed")
@export var max_speed := 14.0           ## m/s, about 50 km/h
@export var accel_base := 8.5           ## m/s^2 at standstill
@export var accel_top := 3.5            ## m/s^2 near top speed (taper kills the "wall")
@export var brake_decel := 15.0         ## m/s^2
@export var coast_drag := 3.0           ## m/s^2 when nothing is pressed
@export var max_reverse_speed := 4.0    ## m/s, only after holding brake at a standstill
@export var reverse_accel := 3.5        ## m/s^2
@export var reverse_hold_delay := 0.25  ## s of brake at standstill before reversing

@export_group("Steering")
@export var max_yaw_rate := 1.7         ## rad/s at full authority
@export var steer_response := 10.0      ## 1/s, steering smoothing
@export var steer_speed_full := 3.0     ## m/s at which steering reaches full authority
@export var top_speed_yaw_scale := 0.5  ## yaw multiplier at top speed (~16.5 m radius at 14 m/s)

@export_group("Body")
@export var max_roll_deg := 12.0        ## outward roll at ~10 m/s^2 lateral
@export var roll_response := 11.0       ## 1/s
@export var max_dive_deg := 3.0         ## nose down under braking
@export var max_squat_deg := 1.8        ## nose up under acceleration
@export var pitch_response := 8.0       ## 1/s
@export var lean_into_turn := false     ## true flips the roll to motorcycle style

const LAT_REFERENCE := 10.0             ## m/s^2 of lateral acceleration for full roll
const IMPACT_DURATION := 0.30           ## s total duration of the recoil transient
const IMPACT_PITCH_DEG := 6.0           ## deg extra nose dive at full strength
const IMPACT_ROLL_DEG := 7.0            ## deg extra roll away from impact at full strength
const IMPACT_KNOCKBACK_SPEED := 2.2     ## m/s transient backward speed offset at full strength
const IMPACT_MAX_PITCH_DEG := 12.0      ## deg clamp on combined visual pitch
const IMPACT_MAX_ROLL_DEG := 20.0       ## deg clamp on combined visual roll
const IMPACT_SPEED_LOSS := 3.5           ## m/s taken off speed outright at full strength
const IMPACT_RECOVERY_TIME := 0.60       ## s window over which that lost speed may be rebuilt
const IMPACT_RECOIL_IMPULSE := 1.4       ## m/s horizontal push on the root body at full strength
const IMPACT_MAX_SPEED_LOSS_FRACTION := 0.5  ## a hit never takes more than this share of the current speed
const PROXY_BOUNCE_SPEED := 4.0                 ## m/s reverse bounce on a genuine head-on proxy hit
const PROXY_THROTTLE_CUT_TIME := 0.25           ## s the throttle is ignored so the bounce survives
const PROXY_BOUNCE_MIN_CLOSING := 2.0           ## m/s of motion into the surface before a bounce is justified
const PROXY_BOUNCE_MIN_COS_ANGLE := 0.70710678  ## cos(45 deg): how far off head-on still counts as longitudinal
const PROXY_REARM_CLEAR_FRAMES := 12            ## frames clear of the proxy before a new hit may bounce

@onready var body: Node3D = $Body
@onready var front_wheel: Node3D = $Body/FrontWheel

var speed := 0.0                        ## signed m/s, negative only while reversing
var heading := 0.0                      ## radians, 0 faces -Z
var steer_input := 0.0                  ## -1 left .. +1 right
var steer_smoothed := 0.0
var yaw_rate := 0.0                     ## rad/s actually applied this frame

var _throttle := false
var _brake := false
var _brake_hold := 0.0
var _prev_speed := 0.0
var _gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity", 9.8)
var _base_roll_rad: float = 0.0
var _base_pitch_rad: float = 0.0
var _impact_timer: float = 0.0
var _impact_strength: float = 0.0
var _impact_roll_side: float = 1.0
var _impact_speed_offset: float = 0.0
var _impact_push_dir := Vector3.ZERO
var _impact_recovery_loss: float = 0.0
var _impact_recovery_timer: float = 0.0
var _impact_recovery_floor_speed: float = 0.0
var _proxy_throttle_cut_timer: float = 0.0
var _proxy_contact_latched := false
var _proxy_clear_frames: int = 0

## ---- Step 0 contact probe. Read-only instrumentation: it observes the frame
## ---- and never changes speed, velocity or the contact response.
const PROBE_FRAMES := 60            ## physics frames recorded after a proxy contact
const PROBE_SHOWN := 8              ## rows shown in the on-screen readout
var _probe_rows: Array = []
var _probe_frames_left := 0
var _probe_t := 0
var _probe_hits := 0
var _probe_label: Label = null
var _probe_bg: ColorRect = null
var _probe_rival: Node3D = null
var _probe_rival_hist: Array[Vector3] = []

func _ready() -> void:
	motion_mode = CharacterBody3D.MOTION_MODE_GROUNDED
	floor_snap_length = 0.1
	floor_max_angle = deg_to_rad(50.0)
	rotation.y = heading
	_prev_speed = speed
	_base_roll_rad = body.rotation.z
	_base_pitch_rad = body.rotation.x
	_build_probe_overlay()

func set_throttle(held: bool) -> void:
	_throttle = held

func set_brake(held: bool) -> void:
	_brake = held
	if not held:
		_brake_hold = 0.0

## -1 steer left, 0 straight, +1 steer right. Opposites cancel.
func set_steer(value: float) -> void:
	steer_input = clampf(value, -1.0, 1.0)

func apply_impact(strength: float, approach_dir: Vector3) -> void:
	if is_nan(strength):
		return
	var clamped: float = clampf(strength, 0.0, 1.0)
	if clamped <= 0.0:
		return
	var current_env: float = _impact_envelope()
	if clamped >= current_env:
		var horiz_dir := Vector3(approach_dir.x, 0.0, approach_dir.z)
		if horiz_dir.length_squared() > 0.000001:
			horiz_dir = horiz_dir.normalized()
		else:
			var fwd := Vector3(-global_transform.basis.z.x, 0.0, -global_transform.basis.z.z)
			horiz_dir = fwd.normalized() if fwd.length_squared() > 0.000001 else Vector3.FORWARD
		var local_dir: Vector3 = global_transform.basis.inverse() * horiz_dir
		_impact_roll_side = 1.0 if local_dir.x >= 0.0 else -1.0
		_impact_strength = clamped
		_impact_timer = IMPACT_DURATION
		_impact_push_dir = -horiz_dir
		# The crash costs real speed in either direction, but never so much that
		# the player is left unable to steer away from it.
		var raw_loss: float = IMPACT_SPEED_LOSS * clamped
		var mag: float = absf(speed)
		var speed_loss: float = minf(raw_loss, mag * IMPACT_MAX_SPEED_LOSS_FRACTION)
		var post_speed_mag: float = maxf(0.0, mag - speed_loss)
		if mag > 0.0:
			speed = signf(speed) * post_speed_mag
		var current_deficit: float = _impact_recovery_deficit()
		var new_deficit: float = maxf(current_deficit, speed_loss)
		_impact_recovery_loss = new_deficit
		_impact_recovery_floor_speed = minf(post_speed_mag, maxf(0.0, max_speed - new_deficit))
		_impact_recovery_timer = IMPACT_RECOVERY_TIME


func _physics_process(delta: float) -> void:
	_update_steering(delta)
	_update_speed(delta)
	_update_heading(delta)
	_update_visuals(delta)
	_apply_motion(delta)
	_prev_speed = speed
	_advance_impact(delta)

func _update_steering(delta: float) -> void:
	var blend := 1.0 - exp(-steer_response * delta)
	steer_smoothed = lerpf(steer_smoothed, steer_input, blend)

func _update_speed(delta: float) -> void:
	var speed_ratio := clampf(absf(speed) / max_speed, 0.0, 1.0)

	if _throttle and not _brake:
		# The throttle is ignored during the cut, so a bounce cannot be eaten on
		# the frame it is applied or on the ones right after it.
		if _proxy_throttle_cut_timer <= 0.0:
			var accel := lerpf(accel_base, accel_top, speed_ratio)
			speed += accel * delta
		_brake_hold = 0.0
	elif _brake:
		if speed > 0.0:
			speed = maxf(0.0, speed - brake_decel * delta)
			_brake_hold = 0.0
		elif _proxy_throttle_cut_timer > 0.0:
			# Braking during the cut brings a bouncing vehicle to rest instead
			# of pushing it further into reverse.
			speed = move_toward(speed, 0.0, brake_decel * delta)
			_brake_hold = 0.0
		else:
			# Holding brake at a standstill reverses slowly, so the driver can
			# always back out of a corner instead of restarting the app.
			_brake_hold += delta
			if _brake_hold >= reverse_hold_delay:
				speed = maxf(-max_reverse_speed, speed - reverse_accel * delta)
	else:
		speed = move_toward(speed, 0.0, coast_drag * delta)
		_brake_hold = 0.0

	speed = clampf(speed, -max_reverse_speed, max_speed)
	# The latch: the ceiling climbs from the speed the crash left behind to
	# max_speed across the recovery window, so the throttle cannot rebuild the
	# lost speed in a frame. At full strength from 14 m/s the vehicle is still
	# below 14 m/s at 0.3 s and only reaches it when the window closes.
	var ceiling: float = _impact_recovery_ceiling()
	if _impact_recovery_timer > 0.0 and speed > ceiling:
		speed = ceiling

	if _impact_timer > 0.0 and speed > 0.0:
		var knockback: float = IMPACT_KNOCKBACK_SPEED * _impact_envelope()
		_impact_speed_offset = -minf(knockback, speed)
	else:
		_impact_speed_offset = 0.0


func _update_heading(delta: float) -> void:
	var speed_for_steering := clampf(absf(speed) / steer_speed_full, 0.0, 1.0)
	var speed_ratio := clampf(absf(speed) / max_speed, 0.0, 1.0)
	var authority := speed_for_steering * lerpf(1.0, top_speed_yaw_scale, speed_ratio)

	# Godot's forward is -Z, so a positive rotation.y turns left: steer right is negative.
	yaw_rate = -steer_smoothed * max_yaw_rate * authority
	heading += yaw_rate * delta
	heading = wrapf(heading, -PI, PI)
	rotation.y = heading

func _update_visuals(delta: float) -> void:
	var lateral_accel := speed * yaw_rate
	var roll_ratio := clampf(-lateral_accel / LAT_REFERENCE, -1.0, 1.0)
	if lean_into_turn:
		roll_ratio = -roll_ratio
	var roll_target := roll_ratio * max_roll_deg

	var long_accel := (speed - _prev_speed) / maxf(delta, 0.0001)
	var pitch_scale := max_dive_deg if long_accel < 0.0 else max_squat_deg
	var pitch_target := clampf(long_accel / brake_decel, -1.0, 1.0) * pitch_scale

	_base_roll_rad = lerpf(_base_roll_rad, deg_to_rad(roll_target), 1.0 - exp(-roll_response * delta))
	_base_pitch_rad = lerpf(_base_pitch_rad, deg_to_rad(pitch_target), 1.0 - exp(-pitch_response * delta))

	if _impact_timer > 0.0:
		var envelope: float = _impact_envelope()
		var impact_roll_rad: float = deg_to_rad(_impact_roll_side * IMPACT_ROLL_DEG * envelope)
		var impact_pitch_rad: float = deg_to_rad(-IMPACT_PITCH_DEG * envelope)
		var max_roll_rad: float = deg_to_rad(IMPACT_MAX_ROLL_DEG)
		var max_pitch_rad: float = deg_to_rad(IMPACT_MAX_PITCH_DEG)
		body.rotation.z = clampf(_base_roll_rad + impact_roll_rad, -max_roll_rad, max_roll_rad)
		body.rotation.x = clampf(_base_pitch_rad + impact_pitch_rad, -max_pitch_rad, max_pitch_rad)
	else:
		body.rotation.z = _base_roll_rad
		body.rotation.x = _base_pitch_rad

	if front_wheel:
		front_wheel.rotation.y = deg_to_rad(-steer_smoothed * 22.0)

func _apply_motion(delta: float) -> void:
	# Root basis is yaw only, so the forward vector stays horizontal.
	var probe_speed_in: float = speed
	var forward := -global_transform.basis.z
	var effective_speed: float = speed if _impact_speed_offset == 0.0 else speed + _impact_speed_offset
	velocity.x = forward.x * effective_speed
	velocity.z = forward.z * effective_speed
	# The recoil lives on the root body, so the camera that follows the root
	# moves with it instead of playing a separate animation.
	if _impact_timer > 0.0 and _impact_push_dir.length_squared() > 0.000001:
		var recoil_speed: float = IMPACT_RECOIL_IMPULSE * _impact_envelope()
		velocity.x += _impact_push_dir.x * recoil_speed
		velocity.z += _impact_push_dir.z * recoil_speed
	if is_on_floor():
		velocity.y = -0.5
	else:
		velocity.y -= _gravity * delta

	# move_and_slide() overwrites velocity with the slide result, so the speed we
	# were actually commanding has to be captured before the call.
	var commanded := velocity
	move_and_slide()
	_respond_to_proxy_contact(forward, commanded)
	_probe_frame(commanded, probe_speed_in)

## A genuine head-on hit on the rival's proxy pushes the player back, once per
## contact. Ordinary walls, glancing contact and a player who is already
## reversing never trigger it.
func _respond_to_proxy_contact(forward: Vector3, commanded: Vector3) -> void:
	var hit_proxy := false
	var bounced := false
	var flat_cmd := Vector3(commanded.x, 0.0, commanded.z)
	var cmd_speed: float = flat_cmd.length()
	for i: int in get_slide_collision_count():
		var col: KinematicCollision3D = get_slide_collision(i)
		if col == null:
			continue
		# One collision can carry several contacts; the proxy may not be the
		# first one, so every contact has to be looked at.
		for j: int in col.get_collision_count():
			var other: Object = col.get_collider(j)
			if not (other is StaticBody3D) or not is_instance_valid(other):
				continue
			if (other as Node).name != "BlockerProxy":
				continue   # gate 1: level geometry never bounces the player
			hit_proxy = true
			if bounced or cmd_speed <= 0.000001:
				continue
			var n: Vector3 = col.get_normal(j)
			n.y = 0.0
			if n.length_squared() < 0.000001:
				continue
			n = n.normalized()
			var into_surface: Vector3 = -n
			var closing: float = flat_cmd.dot(into_surface)
			var cos_angle: float = closing / cmd_speed
			# gate 4: only a player who is actually going forward
			if speed <= 0.0:
				continue
			# gate 3: real motion into the surface, gate 2: roughly head-on
			if closing < PROXY_BOUNCE_MIN_CLOSING or cos_angle < PROXY_BOUNCE_MIN_COS_ANGLE:
				continue
			# gate 5: one bounce per contact
			if _proxy_contact_latched:
				continue
			_proxy_contact_latched = true
			_proxy_clear_frames = 0
			_proxy_throttle_cut_timer = PROXY_THROTTLE_CUT_TIME
			# gate 6: the bounce is the player's own speed, inside the existing
			# reverse clamp, so it survives the next frame's velocity rebuild.
			speed = -minf(PROXY_BOUNCE_SPEED, max_reverse_speed)
			velocity.x = forward.x * speed
			velocity.z = forward.z * speed
			bounced = true
	if hit_proxy:
		_proxy_clear_frames = 0
		return
	# Re-arm only after the player has been clear of the proxy for a few frames,
	# so one contact cannot produce a second bounce a frame later.
	_proxy_clear_frames += 1
	if _proxy_clear_frames >= PROXY_REARM_CLEAR_FRAMES:
		_proxy_contact_latched = false

func _impact_envelope() -> float:
	if _impact_timer <= 0.0 or _impact_strength <= 0.0:
		return 0.0
	var ratio: float = clampf(_impact_timer / IMPACT_DURATION, 0.0, 1.0)
	return ratio * ratio * _impact_strength

## How much of the crash speed loss still applies. Linear from the full loss at
## the moment of impact to exactly zero when IMPACT_RECOVERY_TIME runs out.
func _impact_recovery_deficit() -> float:
	if _impact_recovery_timer <= 0.0 or _impact_recovery_loss <= 0.0 or IMPACT_RECOVERY_TIME <= 0.0:
		return 0.0
	var ramp: float = clampf(_impact_recovery_timer / IMPACT_RECOVERY_TIME, 0.0, 1.0)
	return _impact_recovery_loss * ramp

## The speed the latch currently allows: from the post-crash speed at the moment
## of impact back up to max_speed when the recovery window closes.
func _impact_recovery_ceiling() -> float:
	if _impact_recovery_timer <= 0.0 or IMPACT_RECOVERY_TIME <= 0.0:
		return max_speed
	var progress: float = clampf(1.0 - (_impact_recovery_timer / IMPACT_RECOVERY_TIME), 0.0, 1.0)
	return lerpf(_impact_recovery_floor_speed, max_speed, progress)

## What the player is currently feeling from a hit, for the chase camera.
func impact_reaction() -> Dictionary:
	var active: bool = _impact_timer > 0.0 and _impact_strength > 0.0
	var remaining: float = maxf(_impact_timer, 0.0) if active else 0.0
	var elapsed: float = clampf(IMPACT_DURATION - remaining, 0.0, IMPACT_DURATION) if active else 0.0
	return {
		"strength": _impact_strength if active else 0.0,
		"remaining": remaining,
		"elapsed": elapsed,
		"push_dir": _impact_push_dir,
	}


func _advance_impact(delta: float) -> void:
	var step: float = maxf(delta, 0.0)
	if _impact_timer > 0.0:
		_impact_timer = maxf(0.0, _impact_timer - step)
		if _impact_timer == 0.0:
			_impact_strength = 0.0
			_impact_push_dir = Vector3.ZERO
	if _impact_recovery_timer > 0.0:
		_impact_recovery_timer = maxf(0.0, _impact_recovery_timer - step)
		if _impact_recovery_timer == 0.0:
			_impact_recovery_loss = 0.0
			_impact_recovery_floor_speed = 0.0
	_proxy_throttle_cut_timer = maxf(0.0, _proxy_throttle_cut_timer - step)


## Current roll of the visual body, in degrees, for tests and HUD.
func body_roll_degrees() -> float:
	return rad_to_deg(body.rotation.z)

## Current pitch of the visual body, in degrees, for tests and HUD.
func body_pitch_degrees() -> float:
	return rad_to_deg(body.rotation.x)


## ------------------------------------------------------------------ Step 0 probe
## Records what the driver commands, what the body actually did, and where the
## rival is, for the frames around a BlockerProxy contact. Nothing here writes
## to speed, velocity or any contact state.
func _probe_frame(commanded: Vector3, speed_in: float) -> void:
	var contact := false
	var normal := Vector3.ZERO
	for i: int in get_slide_collision_count():
		var col: KinematicCollision3D = get_slide_collision(i)
		if col == null:
			continue
		for j: int in col.get_collision_count():
			var other: Object = col.get_collider(j)
			if other is Node and is_instance_valid(other) and (other as Node).name == "BlockerProxy":
				contact = true
				normal = col.get_normal(j)
	if contact and _probe_frames_left <= 0:
		_probe_rows.clear()
		_probe_t = 0
		_probe_hits += 1
		if _probe_bg != null:
			_probe_bg.visible = true
		if _probe_label != null:
			_probe_label.visible = true
	if contact:
		_probe_frames_left = PROBE_FRAMES
	if _probe_frames_left <= 0:
		return
	var real := get_real_velocity()
	var plat := get_platform_velocity()
	_probe_rows.append({
		"f": _probe_t,
		"hit": contact,
		"in": speed_in,
		"out": speed,
		"real": Vector2(real.x, real.z).length(),
		"plat": Vector2(plat.x, plat.z).length(),
		"riv": _probe_rival_speed(),
		"n": normal,
	})
	_probe_t += 1
	_probe_frames_left -= 1
	var row: Dictionary = _probe_rows[-1]
	print("[PROBE] hit%d f%02d in=%.2f out=%.2f real=%.2f plat=%.2f rival=%.2f n=(%.2f,%.2f,%.2f)" % [
		_probe_hits, row.f, row["in"], row.out, row.real, row.plat, row.riv, row.n.x, row.n.y, row.n.z])
	if _probe_frames_left == 0:
		print("[PROBE] verdict %s" % _probe_verdict())
	_refresh_probe_label()


func _probe_rival_speed() -> float:
	if _probe_rival == null or not is_instance_valid(_probe_rival):
		var scene := get_tree().current_scene
		_probe_rival = scene.find_child("RivalTuktuk", true, false) as Node3D if scene != null else null
		_probe_rival_hist.clear()
	if _probe_rival == null:
		return 0.0
	_probe_rival_hist.append(_probe_rival.global_position)
	if _probe_rival_hist.size() > 8:
		_probe_rival_hist.pop_front()
	if _probe_rival_hist.size() < 2:
		return 0.0
	# The rival moves on its own schedule, so a single-frame delta reads 0 on
	# alternate ticks; average across the window instead.
	var first: Vector3 = _probe_rival_hist[0]
	var last: Vector3 = _probe_rival_hist[-1]
	var span: float = (1.0 / float(Engine.physics_ticks_per_second)) * float(_probe_rival_hist.size() - 1)
	var v: float = Vector2(last.x - first.x, last.z - first.z).length() / span
	if v > 30.0:
		# A teleport in the test setup, not travel.
		_probe_rival_hist.clear()
		return 0.0
	return v


## Did he end up stopped, or carried along at the rival's speed?
func _probe_verdict() -> String:
	if _probe_rows.is_empty():
		return "no data"
	var last: Dictionary = _probe_rows[-1]
	var real: float = last.real
	var riv: float = last.riv
	if real < 1.0:
		return "STOPPED  real %.2f  rival %.2f" % [real, riv]
	if riv > 1.0 and absf(real - riv) < 1.5:
		return "AT RIVAL SPEED  real %.2f  rival %.2f" % [real, riv]
	return "MOVING FREE  real %.2f  rival %.2f" % [real, riv]


func _refresh_probe_label() -> void:
	if _probe_label == null:
		return
	if _probe_rows.is_empty():
		_probe_label.text = "PROBE waiting for a proxy hit"
		return
	var lines: Array = ["PROBE hit %d  f  in  out real plat riv" % _probe_hits]
	var shown: Array = []
	var n: int = _probe_rows.size()
	if n <= PROBE_SHOWN:
		shown = _probe_rows
	else:
		for i: int in PROBE_SHOWN:
			shown.append(_probe_rows[i])
		shown.append(_probe_rows[-1])
	for row: Dictionary in shown:
		lines.append("%s%02d %5.1f %5.1f %5.1f %4.1f %4.1f" % [
			"*" if row.hit else " ", row.f, row["in"], row.out, row.real, row.plat, row.riv])
	lines.append(_probe_verdict())
	_probe_label.text = "\n".join(lines)


func _build_probe_overlay() -> void:
	if DisplayServer.get_name() == "headless":
		return
	var layer := CanvasLayer.new()
	layer.name = "ContactProbeLayer"
	layer.layer = 5
	add_child(layer)
	_probe_bg = ColorRect.new()
	_probe_bg.color = Color(0.0, 0.0, 0.0, 0.62)
	_probe_bg.position = Vector2(2.0, 54.0)
	_probe_bg.size = Vector2(236.0, 112.0)
	_probe_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_probe_bg.visible = false
	layer.add_child(_probe_bg)
	_probe_label = Label.new()
	_probe_label.position = Vector2(5.0, 56.0)
	_probe_label.add_theme_font_size_override("font_size", 8)
	_probe_label.add_theme_color_override("font_color", Color(0.85, 1.0, 0.85))
	_probe_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_probe_label.text = "PROBE waiting for a proxy hit"
	_probe_label.visible = false
	layer.add_child(_probe_label)
