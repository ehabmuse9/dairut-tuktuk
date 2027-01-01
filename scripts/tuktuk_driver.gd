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

func _ready() -> void:
	motion_mode = CharacterBody3D.MOTION_MODE_GROUNDED
	floor_snap_length = 0.1
	floor_max_angle = deg_to_rad(50.0)
	rotation.y = heading
	_prev_speed = speed
	_base_roll_rad = body.rotation.z
	_base_pitch_rad = body.rotation.x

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
		var local_dir: Vector3 = global_transform.basis.inverse() * horiz_dir
		_impact_roll_side = 1.0 if local_dir.x >= 0.0 else -1.0
		_impact_strength = clamped
		_impact_timer = IMPACT_DURATION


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
		var accel := lerpf(accel_base, accel_top, speed_ratio)
		speed += accel * delta
		_brake_hold = 0.0
	elif _brake:
		if speed > 0.0:
			speed = maxf(0.0, speed - brake_decel * delta)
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
	var forward := -global_transform.basis.z
	var effective_speed: float = speed if _impact_speed_offset == 0.0 else speed + _impact_speed_offset
	velocity.x = forward.x * effective_speed
	velocity.z = forward.z * effective_speed
	if is_on_floor():
		velocity.y = -0.5
	else:
		velocity.y -= _gravity * delta
	move_and_slide()

func _impact_envelope() -> float:
	if _impact_timer <= 0.0 or _impact_strength <= 0.0:
		return 0.0
	var ratio: float = clampf(_impact_timer / IMPACT_DURATION, 0.0, 1.0)
	return ratio * ratio * _impact_strength

func _advance_impact(delta: float) -> void:
	if _impact_timer <= 0.0:
		return
	_impact_timer = maxf(0.0, _impact_timer - maxf(delta, 0.0))
	if _impact_timer == 0.0:
		_impact_strength = 0.0

## Current roll of the visual body, in degrees, for tests and HUD.
func body_roll_degrees() -> float:
	return rad_to_deg(body.rotation.z)

## Current pitch of the visual body, in degrees, for tests and HUD.
func body_pitch_degrees() -> float:
	return rad_to_deg(body.rotation.x)
