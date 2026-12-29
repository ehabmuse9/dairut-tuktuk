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

func _ready() -> void:
	motion_mode = CharacterBody3D.MOTION_MODE_GROUNDED
	floor_snap_length = 0.1
	floor_max_angle = deg_to_rad(50.0)
	rotation.y = heading
	_prev_speed = speed

func set_throttle(held: bool) -> void:
	_throttle = held

func set_brake(held: bool) -> void:
	_brake = held
	if not held:
		_brake_hold = 0.0

## -1 steer left, 0 straight, +1 steer right. Opposites cancel.
func set_steer(value: float) -> void:
	steer_input = clampf(value, -1.0, 1.0)

func _physics_process(delta: float) -> void:
	_update_steering(delta)
	_update_speed(delta)
	_update_heading(delta)
	_update_visuals(delta)
	_apply_motion(delta)
	_prev_speed = speed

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

	body.rotation.z = lerpf(body.rotation.z, deg_to_rad(roll_target), 1.0 - exp(-roll_response * delta))
	body.rotation.x = lerpf(body.rotation.x, deg_to_rad(pitch_target), 1.0 - exp(-pitch_response * delta))

	if front_wheel:
		front_wheel.rotation.y = deg_to_rad(-steer_smoothed * 22.0)

func _apply_motion(delta: float) -> void:
	# Root basis is yaw only, so the forward vector stays horizontal.
	var forward := -global_transform.basis.z
	velocity.x = forward.x * speed
	velocity.z = forward.z * speed
	if is_on_floor():
		velocity.y = -0.5
	else:
		velocity.y -= _gravity * delta
	move_and_slide()

## Current roll of the visual body, in degrees, for tests and HUD.
func body_roll_degrees() -> float:
	return rad_to_deg(body.rotation.z)

## Current pitch of the visual body, in degrees, for tests and HUD.
func body_pitch_degrees() -> float:
	return rad_to_deg(body.rotation.x)
