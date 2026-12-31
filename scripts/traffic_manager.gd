class_name TrafficManager
extends Node3D

## Part B of T04: lightweight, deterministic congestion system.
## Manages 6 vehicles on the market road (DIRECT) and 2 on the alternative
## road (SIDE) with precomputed 2 m polyline samples, ping-pong motion with
## 2.0 s end pauses, a dodgeability yield invariant (>= 1.4 m lateral gap),
## real solid collision bodies on layer 1, and player speed clamping during
## RIDE_ACTIVE only. Zero per-frame heap allocations in _physics_process.

const LANE_OFFSETS: Dictionary = {
	RouteController.Route.DIRECT: [-2.4, 0.0, 2.4],
	RouteController.Route.SIDE: [-1.4, 1.4],
}
const PASS_GAP_M: float = 1.4
const AHEAD_WINDOW_M: float = 12.0
const SLOW_CAP_MPS: float = 3.2

const VEHICLE_WIDTH: float = 1.6
const VEHICLE_HALF_WIDTH: float = VEHICLE_WIDTH * 0.5
const VEHICLE_HEIGHT: float = 1.4
const VEHICLE_LENGTH: float = 3.6
const VEHICLE_HALF_LENGTH: float = VEHICLE_LENGTH * 0.5

const DIRECT_HALF_ROAD_WIDTH: float = 4.5
const SIDE_HALF_ROAD_WIDTH: float = 3.0

const FORK_EXCLUSION_M: float = 25.0
const DROPOFF_EXCLUSION_M: float = 12.0
const END_PAUSE_S: float = 2.0
const GAP_WINDOW_M: float = 20.0
const MAX_HOLD_LAG_M: float = 25.0
const POLYLINE_SAMPLE_STEP_M: float = 2.0
const PLAYER_SPAWN_CLEARANCE_M: float = 6.0
const SPEED_HEADROOM_MPS: float = 1.5
const SPEED_HARD_CEIL_MPS: float = 8.0
const DEFAULT_FREE_SPEED_MPS: float = 14.0
const VEHICLE_COUNT: int = 8
const DIRECT_VEHICLE_COUNT: int = 6
const SIDE_VEHICLE_COUNT: int = 2
const INTERVAL_EPS: float = 0.0001

@export var ride_manager_path: NodePath = ^"../RideManager"
@export var route_controller_path: NodePath = ^"../RouteController"
@export var player_path: NodePath = ^"../Tuktuk"
@export var fork_geometry_path: NodePath = ^"../ForkGeometry"
@export var initial_seed: int = 1

var _initialized: bool = false
var _bodies_built: bool = false
var _seed: int = 1

var _direct_length: float = 0.0
var _side_length: float = 0.0
var _direct_sample_pos: PackedVector3Array = PackedVector3Array()
var _direct_sample_dir: PackedVector3Array = PackedVector3Array()
var _direct_sample_right: PackedVector3Array = PackedVector3Array()
var _side_sample_pos: PackedVector3Array = PackedVector3Array()
var _side_sample_dir: PackedVector3Array = PackedVector3Array()
var _side_sample_right: PackedVector3Array = PackedVector3Array()

# Precomputed segment data for zero-allocation SIDE polyline projection.
var _side_seg_a: PackedVector3Array = PackedVector3Array()
var _side_seg_dir: PackedVector3Array = PackedVector3Array()
var _side_seg_right: PackedVector3Array = PackedVector3Array()
var _side_seg_len: PackedFloat32Array = PackedFloat32Array()
var _side_seg_s0: PackedFloat32Array = PackedFloat32Array()

# Flat vehicle state arrays (indices 0..5 DIRECT, 6..7 SIDE).
var _v_route: PackedInt32Array = PackedInt32Array()
var _v_s: PackedFloat32Array = PackedFloat32Array()
var _v_lat: PackedFloat32Array = PackedFloat32Array()
var _v_speed: PackedFloat32Array = PackedFloat32Array()
var _v_dir: PackedInt32Array = PackedInt32Array()
var _v_pause: PackedFloat32Array = PackedFloat32Array()
var _v_held: PackedInt32Array = PackedInt32Array()
var _v_s_min: PackedFloat32Array = PackedFloat32Array()
var _v_s_max: PackedFloat32Array = PackedFloat32Array()

# Natural (unheld) tracking for the 25 m max-lag rule.
var _v_nat_s: PackedFloat32Array = PackedFloat32Array()
var _v_nat_dir: PackedInt32Array = PackedInt32Array()
var _v_nat_pause: PackedFloat32Array = PackedFloat32Array()
var _v_nat_travel: PackedFloat32Array = PackedFloat32Array()
var _v_act_travel: PackedFloat32Array = PackedFloat32Array()

# Preallocated interval scratch buffers for zero-allocation gap checks.
var _iv_starts: PackedFloat32Array = PackedFloat32Array()
var _iv_ends: PackedFloat32Array = PackedFloat32Array()

# Preallocated sample scratch vectors (zero allocation per transform update).
var _tmp_pos: Vector3 = Vector3.ZERO
var _tmp_dir: Vector3 = Vector3.ZERO
var _tmp_right: Vector3 = Vector3.ZERO
var _tmp_proj_s: float = 0.0
var _tmp_proj_lat: float = 0.0

var _bodies: Array[AnimatableBody3D] = []
var _shared_mesh: BoxMesh = null
var _shared_material: StandardMaterial3D = null
var _shared_shape: BoxShape3D = null

var _ride_manager: Node = null
var _route_controller: Node = null
var _player: Node3D = null
var _last_phase: int = -1

var _forced_slowdown_count: int = 0
var _player_delay_seconds: float = 0.0
var _observed_free_speed: float = 0.0

func _ready() -> void:
	_ensure_initialized()
	_build_vehicle_bodies()
	_resolve_nodes()
	_connect_signals()
	_sync_phase_immediate()

func _physics_process(delta: float) -> void:
	var phase: int = _get_trip_phase()
	if phase != _last_phase:
		_on_phase_transition(phase)
		_last_phase = phase

	if phase != RideManager.Phase.RIDE_ACTIVE:
		return

	step(delta)
	_apply_player_clamp(delta)

func set_seed(seed_value: int) -> void:
	_ensure_initialized()
	_seed = seed_value
	_reset_vehicles_to_seed()
	_reset_counters()
	if _bodies_built:
		_sync_all_transforms()

func get_route_length(route_id: int) -> float:
	_ensure_initialized()
	if route_id == RouteController.Route.DIRECT:
		return _direct_length
	if route_id == RouteController.Route.SIDE:
		return _side_length
	return 0.0

func get_vehicle_count(route_id: int) -> int:
	_ensure_initialized()
	if route_id == RouteController.Route.DIRECT:
		return DIRECT_VEHICLE_COUNT
	if route_id == RouteController.Route.SIDE:
		return SIDE_VEHICLE_COUNT
	return 0

func get_vehicles() -> Array[Dictionary]:
	_ensure_initialized()
	var result: Array[Dictionary] = []
	for i: int in range(VEHICLE_COUNT):
		var entry: Dictionary = {
			"route_id": int(_v_route[i]),
			"s": float(_v_s[i]),
			"lateral": float(_v_lat[i]),
			"speed": float(_v_speed[i]),
			"direction": int(_v_dir[i]),
			"held": _v_held[i] != 0,
		}
		result.append(entry)
	return result

func step(delta: float) -> void:
	_ensure_initialized()
	if delta <= 0.0:
		return

	# Pass 1: advance natural (unheld) positions for all vehicles.
	for i: int in range(VEHICLE_COUNT):
		var n_pause: float = _v_nat_pause[i]
		if n_pause > 0.0:
			n_pause -= delta
			if n_pause <= 0.0:
				_v_nat_pause[i] = 0.0
				_v_nat_dir[i] = -_v_nat_dir[i]
			else:
				_v_nat_pause[i] = n_pause
			continue

		var n_s: float = _v_nat_s[i]
		var n_dir: int = _v_nat_dir[i]
		var s_min: float = _v_s_min[i]
		var s_max: float = _v_s_max[i]
		var next_n_s: float = n_s + float(n_dir) * _v_speed[i] * delta
		var n_hit_end: bool = false
		if next_n_s >= s_max:
			next_n_s = s_max
			n_hit_end = true
		elif next_n_s <= s_min:
			next_n_s = s_min
			n_hit_end = true

		_v_nat_travel[i] = _v_nat_travel[i] + absf(next_n_s - n_s)
		_v_nat_s[i] = next_n_s
		if n_hit_end:
			_v_nat_pause[i] = END_PAUSE_S

	# Pass 2: advance actual positions, yielding if moving would close the last open lane.
	for i: int in range(VEHICLE_COUNT):
		var pause: float = _v_pause[i]
		if pause > 0.0:
			pause -= delta
			_v_held[i] = 0
			if pause <= 0.0:
				_v_pause[i] = 0.0
				_v_dir[i] = -_v_dir[i]
			else:
				_v_pause[i] = pause
			continue

		var cur_s: float = _v_s[i]
		var dir: int = _v_dir[i]
		var s_min: float = _v_s_min[i]
		var s_max: float = _v_s_max[i]
		var cand_s: float = cur_s + float(dir) * _v_speed[i] * delta
		var hit_end: bool = false
		if cand_s >= s_max:
			cand_s = s_max
			hit_end = true
		elif cand_s <= s_min:
			cand_s = s_min
			hit_end = true

		var lag: float = _v_nat_travel[i] - _v_act_travel[i]
		var should_hold: bool = lag < MAX_HOLD_LAG_M and _would_violate_gap(_v_route[i], i, cur_s, cand_s)
		if should_hold:
			_v_held[i] = 1
		else:
			_v_act_travel[i] = _v_act_travel[i] + absf(cand_s - cur_s)
			_v_s[i] = cand_s
			_v_held[i] = 0
			if hit_end:
				_v_pause[i] = END_PAUSE_S

	if _bodies_built:
		_sync_all_transforms()

func get_passable_gap(route_id: int, s_from: float, s_to: float) -> float:
	_ensure_initialized()
	var lo: float = s_from if s_from <= s_to else s_to
	var hi: float = s_to if s_from <= s_to else s_from
	return _compute_gap_no_alloc(route_id, lo, hi, -1, 0.0)

func get_forced_slowdown_count() -> int:
	return _forced_slowdown_count

func get_player_delay_seconds() -> float:
	return _player_delay_seconds

func _ensure_initialized() -> void:
	if _initialized:
		return
	_initialized = true
	_seed = initial_seed

	_direct_length = ForkGeometry.measure_polyline(ForkGeometry.DIRECT_ROUTE)
	_side_length = ForkGeometry.measure_polyline(ForkGeometry.SIDE_ROUTE)

	_bake_polyline(
		ForkGeometry.DIRECT_ROUTE,
		_direct_length,
		_direct_sample_pos,
		_direct_sample_dir,
		_direct_sample_right
	)
	_bake_polyline(
		ForkGeometry.SIDE_ROUTE,
		_side_length,
		_side_sample_pos,
		_side_sample_dir,
		_side_sample_right
	)
	_bake_side_segments(ForkGeometry.SIDE_ROUTE)

	_v_route.resize(VEHICLE_COUNT)
	_v_s.resize(VEHICLE_COUNT)
	_v_lat.resize(VEHICLE_COUNT)
	_v_speed.resize(VEHICLE_COUNT)
	_v_dir.resize(VEHICLE_COUNT)
	_v_pause.resize(VEHICLE_COUNT)
	_v_held.resize(VEHICLE_COUNT)
	_v_s_min.resize(VEHICLE_COUNT)
	_v_s_max.resize(VEHICLE_COUNT)

	_v_nat_s.resize(VEHICLE_COUNT)
	_v_nat_dir.resize(VEHICLE_COUNT)
	_v_nat_pause.resize(VEHICLE_COUNT)
	_v_nat_travel.resize(VEHICLE_COUNT)
	_v_act_travel.resize(VEHICLE_COUNT)

	_iv_starts.resize(VEHICLE_COUNT)
	_iv_ends.resize(VEHICLE_COUNT)

	_reset_vehicles_to_seed()
	_reset_counters()

func _bake_polyline(
	points: Array[Vector3],
	total_len: float,
	out_pos: PackedVector3Array,
	out_dir: PackedVector3Array,
	out_right: PackedVector3Array
) -> void:
	out_pos.clear()
	out_dir.clear()
	out_right.clear()

	var count: int = int(ceilf(total_len / POLYLINE_SAMPLE_STEP_M)) + 1
	var seg_idx: int = 0
	var seg_s0: float = 0.0
	var seg_count: int = points.size() - 1

	for i: int in range(count):
		var target_s: float = minf(float(i) * POLYLINE_SAMPLE_STEP_M, total_len)
		while seg_idx < seg_count - 1:
			var seg_len_check: float = points[seg_idx].distance_to(points[seg_idx + 1])
			if seg_s0 + seg_len_check >= target_s:
				break
			seg_s0 += seg_len_check
			seg_idx += 1

		var a: Vector3 = points[seg_idx]
		var b: Vector3 = points[seg_idx + 1]
		var seg_len: float = a.distance_to(b)
		var t: float = 0.0
		if seg_len > 0.0001:
			t = clampf((target_s - seg_s0) / seg_len, 0.0, 1.0)
		var dir: Vector3 = Vector3(b.x - a.x, 0.0, b.z - a.z).normalized()
		var right: Vector3 = dir.cross(Vector3.UP).normalized()
		out_pos.append(a.lerp(b, t))
		out_dir.append(dir)
		out_right.append(right)

func _bake_side_segments(points: Array[Vector3]) -> void:
	_side_seg_a.clear()
	_side_seg_dir.clear()
	_side_seg_right.clear()
	_side_seg_len.clear()
	_side_seg_s0.clear()

	var accum: float = 0.0
	for i: int in range(points.size() - 1):
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		var seg_len: float = a.distance_to(b)
		var dir: Vector3 = Vector3(b.x - a.x, 0.0, b.z - a.z).normalized()
		var right: Vector3 = dir.cross(Vector3.UP).normalized()
		_side_seg_a.append(a)
		_side_seg_dir.append(dir)
		_side_seg_right.append(right)
		_side_seg_len.append(seg_len)
		_side_seg_s0.append(accum)
		accum += seg_len

func _reset_vehicles_to_seed() -> void:
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = _seed

	var d_min: float = FORK_EXCLUSION_M + VEHICLE_HALF_LENGTH
	var d_max: float = _direct_length - DROPOFF_EXCLUSION_M - VEHICLE_HALF_LENGTH
	var s_min: float = FORK_EXCLUSION_M + VEHICLE_HALF_LENGTH
	var s_max: float = _side_length - DROPOFF_EXCLUSION_M - VEHICLE_HALF_LENGTH

	# Market road: 4 same-direction (1.5, 1.7, 1.9, 2.1 m/s) in lane 0.0
	# ordered slowest-leading so all 4 stay same-direction across the run,
	# delivering ~28 s straight-line delay at 14 m/s while leaving both outer
	# lanes open for dodging; 2 opposite-direction (3.5, 4.0 m/s) on -2.4/+2.4.
	var d_speeds: PackedFloat32Array = PackedFloat32Array([2.1, 1.9, 1.7, 1.5, 3.5, 4.0])
	var d_dirs: PackedInt32Array = PackedInt32Array([1, 1, 1, 1, -1, -1])
	var d_lats: PackedFloat32Array = PackedFloat32Array([0.0, 0.0, 0.0, 0.0, -2.4, 2.4])
	var d_starts: PackedFloat32Array = PackedFloat32Array([
		clampf(30.0 + rng.randf_range(-1.2, 1.2), d_min, d_max),
		clampf(53.0 + rng.randf_range(-1.2, 1.2), d_min, d_max),
		clampf(76.0 + rng.randf_range(-1.2, 1.2), d_min, d_max),
		clampf(99.0 + rng.randf_range(-1.2, 1.2), d_min, d_max),
		clampf(135.0 + rng.randf_range(-5.0, 5.0), d_min, d_max),
		clampf(166.0 + rng.randf_range(-5.0, 5.0), d_min, d_max),
	])
	if d_starts[5] - d_starts[4] < GAP_WINDOW_M + 1.0:
		d_starts[5] = minf(d_max, d_starts[4] + GAP_WINDOW_M + 1.0)

	for i: int in range(DIRECT_VEHICLE_COUNT):
		_init_vehicle(i, RouteController.Route.DIRECT, d_starts[i], d_lats[i], d_speeds[i], d_dirs[i], d_min, d_max)

	# Alternative road: 1 same-direction at 5.5 m/s (+1.4), 1 opposite at 4.5 m/s (-1.4).
	var side_start_0: float = clampf(45.0 + rng.randf_range(-12.0, 12.0), s_min, s_max)
	var side_start_1: float = clampf(292.0 + rng.randf_range(-15.0, 15.0), s_min, s_max)
	_init_vehicle(6, RouteController.Route.SIDE, side_start_0, 1.4, 5.5, 1, s_min, s_max)
	_init_vehicle(7, RouteController.Route.SIDE, side_start_1, -1.4, 4.5, -1, s_min, s_max)

func _init_vehicle(
	idx: int,
	route_id: int,
	start_s: float,
	lateral: float,
	speed: float,
	direction: int,
	s_min: float,
	s_max: float
) -> void:
	_v_route[idx] = route_id
	_v_s[idx] = start_s
	_v_lat[idx] = lateral
	_v_speed[idx] = speed
	_v_dir[idx] = direction
	_v_pause[idx] = 0.0
	_v_held[idx] = 0
	_v_s_min[idx] = s_min
	_v_s_max[idx] = s_max

	_v_nat_s[idx] = start_s
	_v_nat_dir[idx] = direction
	_v_nat_pause[idx] = 0.0
	_v_nat_travel[idx] = 0.0
	_v_act_travel[idx] = 0.0

func _reset_counters() -> void:
	_forced_slowdown_count = 0
	_player_delay_seconds = 0.0
	_observed_free_speed = 0.0

func _build_vehicle_bodies() -> void:
	if _bodies_built:
		return
	_bodies_built = true

	var box_size: Vector3 = Vector3(VEHICLE_WIDTH, VEHICLE_HEIGHT, VEHICLE_LENGTH)

	_shared_material = StandardMaterial3D.new()
	_shared_material.albedo_color = Color(0.76, 0.30, 0.22)
	_shared_material.roughness = 0.65

	_shared_mesh = BoxMesh.new()
	_shared_mesh.size = box_size
	_shared_mesh.material = _shared_material

	_shared_shape = BoxShape3D.new()
	_shared_shape.size = box_size

	_bodies.clear()
	for i: int in range(VEHICLE_COUNT):
		var body: AnimatableBody3D = AnimatableBody3D.new()
		body.name = "TrafficVehicle_%d" % i
		body.collision_layer = 0
		body.collision_mask = 0
		body.sync_to_physics = false
		body.visible = false

		var cs: CollisionShape3D = CollisionShape3D.new()
		cs.shape = _shared_shape
		body.add_child(cs)

		var mi: MeshInstance3D = MeshInstance3D.new()
		mi.mesh = _shared_mesh
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		body.add_child(mi)

		add_child(body)
		_bodies.append(body)

	_sync_all_transforms()

func _set_pool_active(active: bool) -> void:
	var layer: int = 1 if active else 0
	for i: int in range(_bodies.size()):
		var body: AnimatableBody3D = _bodies[i]
		body.visible = active
		body.collision_layer = layer

func _sync_all_transforms() -> void:
	for i: int in range(_bodies.size()):
		_sample_route(_v_route[i], _v_s[i])
		var pos: Vector3 = Vector3(
			_tmp_pos.x + _tmp_right.x * _v_lat[i],
			VEHICLE_HEIGHT * 0.5,
			_tmp_pos.z + _tmp_right.z * _v_lat[i]
		)
		var forward: Vector3 = _tmp_dir if _v_dir[i] >= 0 else -_tmp_dir
		var right: Vector3 = forward.cross(Vector3.UP).normalized()
		var back: Vector3 = -forward
		_bodies[i].transform = Transform3D(Basis(right, Vector3.UP, back), pos)

func _sample_route(route_id: int, s: float) -> void:
	var positions: PackedVector3Array = _direct_sample_pos
	var dirs: PackedVector3Array = _direct_sample_dir
	var rights: PackedVector3Array = _direct_sample_right
	var total_len: float = _direct_length
	if route_id == RouteController.Route.SIDE:
		positions = _side_sample_pos
		dirs = _side_sample_dir
		rights = _side_sample_right
		total_len = _side_length

	var last_idx: int = positions.size() - 1
	if last_idx <= 0:
		_tmp_pos = Vector3.ZERO
		_tmp_dir = Vector3(0.0, 0.0, -1.0)
		_tmp_right = Vector3(1.0, 0.0, 0.0)
		return

	var clamped_s: float = clampf(s, 0.0, total_len)
	var f_idx: float = clamped_s / POLYLINE_SAMPLE_STEP_M
	var i0: int = clampi(int(f_idx), 0, last_idx)
	var i1: int = mini(i0 + 1, last_idx)
	var t: float = clampf(f_idx - float(i0), 0.0, 1.0)

	var p0: Vector3 = positions[i0]
	var p1: Vector3 = positions[i1]
	_tmp_pos = Vector3(
		p0.x + (p1.x - p0.x) * t,
		0.0,
		p0.z + (p1.z - p0.z) * t
	)
	var d0: Vector3 = dirs[i0]
	var d1: Vector3 = dirs[i1]
	var dx: float = d0.x + (d1.x - d0.x) * t
	var dz: float = d0.z + (d1.z - d0.z) * t
	var d_len: float = sqrt(dx * dx + dz * dz)
	if d_len > 0.0001:
		dx /= d_len
		dz /= d_len
	else:
		dx = 0.0
		dz = -1.0
	_tmp_dir = Vector3(dx, 0.0, dz)
	_tmp_right = Vector3(-dz, 0.0, dx)

func _would_violate_gap(route_id: int, moving_idx: int, cur_s: float, cand_s: float) -> bool:
	var min_after: float = _min_gap_around_station(route_id, cand_s, moving_idx, cand_s)
	if min_after >= PASS_GAP_M:
		return false
	var min_before: float = _min_gap_around_station(route_id, cur_s, -1, 0.0)
	return min_before >= PASS_GAP_M or min_after < min_before

func _min_gap_around_station(route_id: int, station_s: float, override_idx: int, override_s: float) -> float:
	var best_min: float = _route_half_width(route_id) * 2.0
	for j: int in range(VEHICLE_COUNT):
		if _v_route[j] != route_id:
			continue
		var sj: float = override_s if j == override_idx else _v_s[j]

		var w0_lo: float = sj
		var w0_hi: float = sj + GAP_WINDOW_M
		if station_s >= w0_lo - INTERVAL_EPS and station_s <= w0_hi + INTERVAL_EPS:
			var g0: float = _compute_gap_no_alloc(route_id, w0_lo, w0_hi, override_idx, override_s)
			if g0 < best_min:
				best_min = g0

		var w1_lo: float = sj - GAP_WINDOW_M
		var w1_hi: float = sj
		if station_s >= w1_lo - INTERVAL_EPS and station_s <= w1_hi + INTERVAL_EPS:
			var g1: float = _compute_gap_no_alloc(route_id, w1_lo, w1_hi, override_idx, override_s)
			if g1 < best_min:
				best_min = g1
	return best_min

func _route_half_width(route_id: int) -> float:
	if route_id == RouteController.Route.SIDE:
		return SIDE_HALF_ROAD_WIDTH
	return DIRECT_HALF_ROAD_WIDTH

func _compute_gap_no_alloc(
	route_id: int,
	s_from: float,
	s_to: float,
	override_idx: int,
	override_s: float
) -> float:
	var half_w: float = _route_half_width(route_id)
	var count: int = 0

	for i: int in range(VEHICLE_COUNT):
		if _v_route[i] != route_id:
			continue
		var s: float = override_s if i == override_idx else _v_s[i]
		if s < s_from - INTERVAL_EPS or s > s_to + INTERVAL_EPS:
			continue
		var lat: float = _v_lat[i]
		var a: float = maxf(-half_w, lat - VEHICLE_HALF_WIDTH)
		var b: float = minf(half_w, lat + VEHICLE_HALF_WIDTH)
		if b <= a:
			continue
		_iv_starts[count] = a
		_iv_ends[count] = b
		count += 1

	if count == 0:
		return half_w * 2.0

	# Insertion sort in place (count <= 6, zero allocation).
	for i: int in range(1, count):
		var key_a: float = _iv_starts[i]
		var key_b: float = _iv_ends[i]
		var j: int = i - 1
		while j >= 0 and _iv_starts[j] > key_a:
			_iv_starts[j + 1] = _iv_starts[j]
			_iv_ends[j + 1] = _iv_ends[j]
			j -= 1
		_iv_starts[j + 1] = key_a
		_iv_ends[j + 1] = key_b

	var max_gap: float = _iv_starts[0] - (-half_w)
	var cur_end: float = _iv_ends[0]
	for i: int in range(1, count):
		var next_start: float = _iv_starts[i]
		var next_end: float = _iv_ends[i]
		if next_start > cur_end:
			var gap: float = next_start - cur_end
			if gap > max_gap:
				max_gap = gap
			cur_end = next_end
		elif next_end > cur_end:
			cur_end = next_end

	var trailing_gap: float = half_w - cur_end
	if trailing_gap > max_gap:
		max_gap = trailing_gap
	return max_gap

func _apply_player_clamp(delta: float) -> void:
	if _player == null:
		return
	var raw_speed: Variant = _player.get("speed")
	var speed_type: int = typeof(raw_speed)
	if speed_type != TYPE_FLOAT and speed_type != TYPE_INT:
		return
	var cur_speed: float = float(raw_speed)
	if cur_speed <= 0.0:
		return

	var p_pos: Vector3 = _player.global_position
	var route_id: int = _get_player_route_id(p_pos)
	_project_onto_route(route_id, p_pos)
	var p_s: float = _tmp_proj_s
	var p_lat: float = _tmp_proj_lat

	var nearest_dist: float = AHEAD_WINDOW_M + 1.0
	var blocker_speed: float = -1.0

	for i: int in range(VEHICLE_COUNT):
		if _v_route[i] != route_id:
			continue
		if _v_dir[i] != 1:
			continue
		var ahead: float = _v_s[i] - p_s
		if ahead <= 0.0 or ahead > AHEAD_WINDOW_M:
			continue
		var lat_gap: float = absf(p_lat - _v_lat[i])
		if lat_gap >= PASS_GAP_M:
			continue
		if ahead < nearest_dist:
			nearest_dist = ahead
			blocker_speed = _v_speed[i]

	if blocker_speed < 0.0:
		if cur_speed > _observed_free_speed:
			_observed_free_speed = cur_speed
		return

	var cap: float = minf(SLOW_CAP_MPS, minf(SPEED_HARD_CEIL_MPS, blocker_speed + SPEED_HEADROOM_MPS))
	if cur_speed > cap + 0.001:
		var ref_speed: float = maxf(_observed_free_speed, cur_speed)
		if ref_speed < DEFAULT_FREE_SPEED_MPS and _observed_free_speed <= 0.0:
			ref_speed = DEFAULT_FREE_SPEED_MPS
		_player.set("speed", cap)
		_forced_slowdown_count += 1
		if ref_speed > 0.001:
			_player_delay_seconds += delta * maxf(0.0, 1.0 - cap / ref_speed)

func _get_player_route_id(pos: Vector3) -> int:
	if _route_controller != null:
		var raw_sel: Variant = _route_controller.get("selected_route")
		if typeof(raw_sel) == TYPE_INT:
			var sel: int = int(raw_sel)
			if sel == RouteController.Route.SIDE:
				return RouteController.Route.SIDE
			if sel == RouteController.Route.DIRECT:
				return RouteController.Route.DIRECT
	if pos.x <= ForkGeometry.DEFAULT_WALL_OUTER_X:
		return RouteController.Route.SIDE
	return RouteController.Route.DIRECT

func _project_onto_route(route_id: int, pos: Vector3) -> void:
	if route_id == RouteController.Route.DIRECT:
		_tmp_proj_s = ForkGeometry.DIRECT_ROUTE[0].z - pos.z
		_tmp_proj_lat = pos.x
		return

	var best_dist_sq: float = 1.0e20
	var best_s: float = 0.0
	var best_lat: float = 0.0
	var seg_count: int = _side_seg_len.size()

	for i: int in range(seg_count):
		var a: Vector3 = _side_seg_a[i]
		var dir: Vector3 = _side_seg_dir[i]
		var right: Vector3 = _side_seg_right[i]
		var seg_len: float = _side_seg_len[i]
		var dx: float = pos.x - a.x
		var dz: float = pos.z - a.z
		var proj: float = clampf(dx * dir.x + dz * dir.z, 0.0, seg_len)
		var cx: float = a.x + dir.x * proj
		var cz: float = a.z + dir.z * proj
		var rx: float = pos.x - cx
		var rz: float = pos.z - cz
		var dist_sq: float = rx * rx + rz * rz
		if dist_sq < best_dist_sq:
			best_dist_sq = dist_sq
			best_s = _side_seg_s0[i] + proj
			best_lat = rx * right.x + rz * right.z

	_tmp_proj_s = best_s
	_tmp_proj_lat = best_lat

func _enforce_player_spawn_clearance() -> void:
	if _player == null:
		return
	var p_pos: Vector3 = _player.global_position
	var min_sq: float = PLAYER_SPAWN_CLEARANCE_M * PLAYER_SPAWN_CLEARANCE_M

	for i: int in range(VEHICLE_COUNT):
		var route_id: int = _v_route[i]
		_sample_route(route_id, _v_s[i])
		var vx: float = _tmp_pos.x + _tmp_right.x * _v_lat[i]
		var vz: float = _tmp_pos.z + _tmp_right.z * _v_lat[i]
		var dx: float = vx - p_pos.x
		var dz: float = vz - p_pos.z
		if dx * dx + dz * dz >= min_sq:
			continue
		var s_min: float = _v_s_min[i]
		var s_max: float = _v_s_max[i]
		var nudged: float = _v_s[i] + PLAYER_SPAWN_CLEARANCE_M + VEHICLE_LENGTH
		if nudged > s_max:
			nudged = maxf(s_min, _v_s[i] - PLAYER_SPAWN_CLEARANCE_M - VEHICLE_LENGTH)
		_v_s[i] = nudged
		_v_nat_s[i] = nudged

func _on_phase_transition(new_phase: int) -> void:
	if new_phase == RideManager.Phase.WAITING_FOR_PICKUP or new_phase == RideManager.Phase.OFFER_OPEN:
		_reset_vehicles_to_seed()
		_reset_counters()
		_sync_all_transforms()
		_set_pool_active(false)
	elif new_phase == RideManager.Phase.PICKUP_LOCKOUT:
		_set_pool_active(false)
	elif new_phase == RideManager.Phase.RIDE_ACTIVE:
		_enforce_player_spawn_clearance()
		_sync_all_transforms()
		_set_pool_active(true)
	# On RIDE_RESULT, leave vehicles visible and stationary where they are.

func _sync_phase_immediate() -> void:
	var phase: int = _get_trip_phase()
	_last_phase = phase
	_on_phase_transition(phase)

func _on_phase_changed(new_phase: int) -> void:
	if new_phase != _last_phase:
		_last_phase = new_phase
		_on_phase_transition(new_phase)

func _get_trip_phase() -> int:
	if _ride_manager == null:
		return RideManager.Phase.WAITING_FOR_PICKUP
	var raw_phase: Variant = _ride_manager.get("trip_phase")
	if typeof(raw_phase) == TYPE_INT:
		return int(raw_phase)
	return RideManager.Phase.WAITING_FOR_PICKUP

func _resolve_nodes() -> void:
	var parent: Node = get_parent()
	_ride_manager = get_node_or_null(ride_manager_path)
	if _ride_manager == null and parent != null:
		_ride_manager = parent.find_child("RideManager", true, false)

	_route_controller = get_node_or_null(route_controller_path)
	if _route_controller == null and parent != null:
		_route_controller = parent.find_child("RouteController", true, false)

	_player = get_node_or_null(player_path) as Node3D
	if _player == null and parent != null:
		_player = parent.find_child("Tuktuk", true, false) as Node3D

func _connect_signals() -> void:
	if _ride_manager != null and _ride_manager.has_signal("phase_changed"):
		if not _ride_manager.is_connected("phase_changed", _on_phase_changed):
			_ride_manager.connect("phase_changed", _on_phase_changed)