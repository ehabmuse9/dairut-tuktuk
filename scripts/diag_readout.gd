class_name DiagReadout
extends CanvasLayer

## Diagnostic-only collision & recoil readout for T04.
## Read-only instrument: compares RivalTuktuk.impact_occurred (Source A)
## against displacement-based hard stops observed on Tuktuk (Source B).

const FONT_PATH: String = "res://assets/fonts/Tajawal-Regular.ttf"
const FONT_SIZE: int = 20
const PANEL_WIDTH_PX: float = 470.0
const RIGHT_MARGIN_PX: float = 24.0
const TOP_OFFSET_PX: float = 100.0
const PANEL_PADDING_PX: float = 12.0
const ROW_SEPARATION_PX: int = 4
const PANEL_BG_COLOR: Color = Color(0.0, 0.0, 0.0, 0.55)
const TEXT_COLOR: Color = Color(1.0, 1.0, 1.0, 1.0)

const PHASE_WAITING_FOR_PICKUP: int = 0
const PHASE_RIDE_ACTIVE: int = 3

const MPS_TO_KMH: float = 3.6
const M_TO_CM: float = 100.0
const MIN_SPEED_WINDOW_S: float = 0.30
const HARD_STOP_MIN_INTENDED_M: float = 0.02
const HARD_STOP_MAX_ACTUAL_RATIO: float = 0.40
const PIN_HISTORY_FRAMES: int = 30
const UI_REFRESH_INTERVAL_S: float = 0.10
const DASH: String = "-"

const ROW_TITLES: Array[String] = [
	"تصادمات الخصم",
	"عداد الخصم الداخلي",
	"آخر قوة",
	"سرعة أ / سرعة ب",
	"أدنى سرعة بعد أ",
	"توقفات حقيقية",
	"آخر جسم أوقفك",
	"مسافة أ / مسافة ب",
	"سرعة أ / سرعة ب",
	"مؤقت الارتداد عندها / الآن",
	"مخفف / ثابت",
]

@export var tuktuk_path: NodePath = ^"../Tuktuk"
@export var rival_path: NodePath = ^"../RivalTuktuk"
@export var ride_manager_path: NodePath = ^"../RideManager"

var _tuktuk: Node = null
var _tuktuk_body: CharacterBody3D = null
var _rival: Node = null
var _ride_manager: Node = null

var _value_labels: Array[Label] = []
var _last_phase: int = -1
var _ui_refresh_accum: float = 0.0

var _has_prev_speed: bool = false
var _prev_speed_mps: float = 0.0
var _has_prev_pos: bool = false
var _prev_pos: Vector3 = Vector3.ZERO

# Source A: RivalTuktuk.impact_occurred
var _a_count: int = 0
var _a_has_event: bool = false
var _a_last_strength: float = 0.0
var _a_has_before: bool = false
var _a_speed_before_mps: float = 0.0
var _a_has_after: bool = false
var _a_speed_after_mps: float = 0.0
var _a_min_speed_mps: float = 0.0
var _a_window_remaining: float = 0.0
var _a_has_timer: bool = false
var _a_timer_at_event: float = 0.0
var _a_pending_frame_capture: bool = false

# Source B: slide collision + actual planar displacement < 40% of intended (>= 0.02 m)
var _b_count: int = 0
var _b_has_event: bool = false
var _b_last_collider: String = DASH
var _b_actual_move_m: float = 0.0
var _b_intended_move_m: float = 0.0
var _b_has_before: bool = false
var _b_speed_before_mps: float = 0.0
var _b_speed_after_mps: float = 0.0
var _b_has_timer: bool = false
var _b_timer_at_event: float = 0.0

# Ring buffer tracking pinned frames across the last 30 physics ticks.
var _pin_ring: PackedByteArray = PackedByteArray()
var _pin_ring_idx: int = 0
var _pin_count_in_window: int = 0

func _ready() -> void:
	layer = 20
	process_physics_priority = 100
	_pin_ring.resize(PIN_HISTORY_FRAMES)
	_pin_ring.fill(0)
	_build_panel()
	_resolve_nodes()
	_connect_signals()
	_last_phase = _read_trip_phase()
	_refresh_labels()

func _physics_process(delta: float) -> void:
	var phase: int = _read_trip_phase()
	if phase != _last_phase:
		_handle_phase_changed(phase)

	var has_speed: bool = false
	var cur_speed: float = 0.0
	if _tuktuk != null:
		var raw_speed: Variant = _tuktuk.get("speed")
		var speed_type: int = typeof(raw_speed)
		if speed_type == TYPE_FLOAT or speed_type == TYPE_INT:
			cur_speed = float(raw_speed)
			has_speed = true

	var has_timer: bool = false
	var cur_timer: float = 0.0
	if _tuktuk != null:
		var raw_timer: Variant = _tuktuk.get("_impact_timer")
		var timer_type: int = typeof(raw_timer)
		if timer_type == TYPE_FLOAT or timer_type == TYPE_INT:
			cur_timer = float(raw_timer)
			has_timer = true

	var has_pos: bool = false
	var cur_pos: Vector3 = Vector3.ZERO
	var slide_count: int = 0
	if _tuktuk_body != null:
		cur_pos = _tuktuk_body.global_position
		has_pos = true
		slide_count = _tuktuk_body.get_slide_collision_count()

	# Finalize Source A capture if RivalTuktuk emitted during this physics frame.
	if _a_pending_frame_capture:
		_a_pending_frame_capture = false
		if has_speed:
			_a_has_after = true
			_a_speed_after_mps = cur_speed
			_a_min_speed_mps = cur_speed
		if has_timer:
			_a_has_timer = true
			_a_timer_at_event = cur_timer

	# Update 0.30 s minimum speed window for Source A.
	if _a_has_event and _a_window_remaining > 0.0:
		if has_speed and (not _a_has_after or cur_speed < _a_min_speed_mps):
			_a_min_speed_mps = cur_speed
		_a_window_remaining = maxf(0.0, _a_window_remaining - delta)

	# Source B: compare actual planar displacement against intended movement.
	var actual_move_m: float = 0.0
	var intended_move_m: float = 0.0
	var is_hard_stop: bool = false
	if has_pos and _has_prev_pos and has_speed:
		var dx: float = cur_pos.x - _prev_pos.x
		var dz: float = cur_pos.z - _prev_pos.z
		actual_move_m = sqrt(dx * dx + dz * dz)
		intended_move_m = absf(cur_speed) * delta
		is_hard_stop = (
			slide_count > 0
			and intended_move_m >= HARD_STOP_MIN_INTENDED_M
			and actual_move_m < intended_move_m * HARD_STOP_MAX_ACTUAL_RATIO
		)

	var old_pin: int = int(_pin_ring[_pin_ring_idx])
	var new_pin: int = 1 if is_hard_stop else 0
	_pin_ring[_pin_ring_idx] = new_pin
	_pin_count_in_window += new_pin - old_pin
	_pin_ring_idx = (_pin_ring_idx + 1) % PIN_HISTORY_FRAMES

	if is_hard_stop:
		_b_count += 1
		_b_has_event = true
		_b_actual_move_m = actual_move_m
		_b_intended_move_m = intended_move_m
		_b_has_before = _has_prev_speed
		_b_speed_before_mps = _prev_speed_mps
		_b_speed_after_mps = cur_speed
		_b_has_timer = has_timer
		_b_timer_at_event = cur_timer
		_b_last_collider = _extract_collider_name(_tuktuk_body.get_slide_collision(0))

	if has_speed:
		_prev_speed_mps = cur_speed
		_has_prev_speed = true
	else:
		_has_prev_speed = false

	if has_pos:
		_prev_pos = cur_pos
		_has_prev_pos = true
	else:
		_has_prev_pos = false

	_ui_refresh_accum += delta
	if _ui_refresh_accum >= UI_REFRESH_INTERVAL_S:
		_ui_refresh_accum = 0.0
		_refresh_labels()

func _build_panel() -> void:
	var font_res: Font = null
	if ResourceLoader.exists(FONT_PATH):
		var loaded: Resource = load(FONT_PATH)
		font_res = loaded as Font

	var panel: PanelContainer = PanelContainer.new()
	panel.name = "DiagPanel"
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.anchor_left = 1.0
	panel.anchor_right = 1.0
	panel.anchor_top = 0.0
	panel.anchor_bottom = 0.0
	panel.offset_right = -RIGHT_MARGIN_PX
	panel.offset_left = -(RIGHT_MARGIN_PX + PANEL_WIDTH_PX)
	panel.offset_top = TOP_OFFSET_PX
	panel.offset_bottom = TOP_OFFSET_PX
	panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	panel.grow_vertical = Control.GROW_DIRECTION_END
	panel.custom_minimum_size = Vector2(PANEL_WIDTH_PX, 0.0)

	var style: StyleBoxFlat = StyleBoxFlat.new()
	style.bg_color = PANEL_BG_COLOR
	style.content_margin_left = PANEL_PADDING_PX
	style.content_margin_right = PANEL_PADDING_PX
	style.content_margin_top = PANEL_PADDING_PX
	style.content_margin_bottom = PANEL_PADDING_PX
	panel.add_theme_stylebox_override("panel", style)

	var vbox: VBoxContainer = VBoxContainer.new()
	vbox.name = "Rows"
	vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_theme_constant_override("separation", ROW_SEPARATION_PX)
	panel.add_child(vbox)

	_value_labels.clear()
	for i: int in range(ROW_TITLES.size()):
		var row: HBoxContainer = HBoxContainer.new()
		row.name = "Row_%d" % i
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_theme_constant_override("separation", 12)
		vbox.add_child(row)

		var val_label: Label = Label.new()
		val_label.name = "Value"
		val_label.text = DASH
		val_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		val_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		val_label.text_direction = Control.TEXT_DIRECTION_LTR
		val_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		val_label.add_theme_font_size_override("font_size", FONT_SIZE)
		val_label.add_theme_color_override("font_color", TEXT_COLOR)
		if font_res != null:
			val_label.add_theme_font_override("font", font_res)
		row.add_child(val_label)
		_value_labels.append(val_label)

		var title_label: Label = Label.new()
		title_label.name = "Title"
		title_label.text = ROW_TITLES[i]
		title_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		title_label.text_direction = Control.TEXT_DIRECTION_RTL
		title_label.add_theme_font_size_override("font_size", FONT_SIZE)
		title_label.add_theme_color_override("font_color", TEXT_COLOR)
		if font_res != null:
			title_label.add_theme_font_override("font", font_res)
		row.add_child(title_label)

	add_child(panel)

func _resolve_nodes() -> void:
	var parent: Node = get_parent()

	_tuktuk = get_node_or_null(tuktuk_path)
	if _tuktuk == null and parent != null:
		_tuktuk = parent.find_child("Tuktuk", true, false)
	_tuktuk_body = _tuktuk as CharacterBody3D

	_rival = get_node_or_null(rival_path)
	if _rival == null and parent != null:
		_rival = parent.find_child("RivalTuktuk", true, false)

	_ride_manager = get_node_or_null(ride_manager_path)
	if _ride_manager == null and parent != null:
		_ride_manager = parent.find_child("RideManager", true, false)

func _connect_signals() -> void:
	if _rival != null and _rival.has_signal("impact_occurred"):
		if not _rival.is_connected("impact_occurred", _on_rival_impact_occurred):
			_rival.connect("impact_occurred", _on_rival_impact_occurred)

	if _ride_manager != null and _ride_manager.has_signal("phase_changed"):
		if not _ride_manager.is_connected("phase_changed", _on_phase_changed):
			_ride_manager.connect("phase_changed", _on_phase_changed)

func _on_rival_impact_occurred(strength: float, _approach_dir: Vector3) -> void:
	_a_count += 1
	_a_has_event = true
	_a_last_strength = strength
	_a_window_remaining = MIN_SPEED_WINDOW_S
	_a_pending_frame_capture = true

	if _has_prev_speed:
		_a_has_before = true
		_a_speed_before_mps = _prev_speed_mps
	else:
		_a_has_before = false
		_a_speed_before_mps = 0.0

	_a_has_after = false
	_a_speed_after_mps = 0.0
	_a_min_speed_mps = 0.0
	if _tuktuk != null:
		var raw_speed: Variant = _tuktuk.get("speed")
		var speed_type: int = typeof(raw_speed)
		if speed_type == TYPE_FLOAT or speed_type == TYPE_INT:
			var s_now: float = float(raw_speed)
			_a_has_after = true
			_a_speed_after_mps = s_now
			_a_min_speed_mps = s_now

		var raw_timer: Variant = _tuktuk.get("_impact_timer")
		var timer_type: int = typeof(raw_timer)
		if timer_type == TYPE_FLOAT or timer_type == TYPE_INT:
			_a_has_timer = true
			_a_timer_at_event = float(raw_timer)
		else:
			_a_has_timer = false
	else:
		_a_has_timer = false

func _on_phase_changed(new_phase: int) -> void:
	_handle_phase_changed(new_phase)

func _handle_phase_changed(new_phase: int) -> void:
	_last_phase = new_phase
	if new_phase == PHASE_RIDE_ACTIVE or new_phase == PHASE_WAITING_FOR_PICKUP:
		_reset_measurements()
		_refresh_labels()

func _reset_measurements() -> void:
	_has_prev_speed = false
	_prev_speed_mps = 0.0
	_has_prev_pos = false
	_prev_pos = Vector3.ZERO
	_ui_refresh_accum = 0.0

	_a_count = 0
	_a_has_event = false
	_a_last_strength = 0.0
	_a_has_before = false
	_a_speed_before_mps = 0.0
	_a_has_after = false
	_a_speed_after_mps = 0.0
	_a_min_speed_mps = 0.0
	_a_window_remaining = 0.0
	_a_has_timer = false
	_a_timer_at_event = 0.0
	_a_pending_frame_capture = false

	_b_count = 0
	_b_has_event = false
	_b_last_collider = DASH
	_b_actual_move_m = 0.0
	_b_intended_move_m = 0.0
	_b_has_before = false
	_b_speed_before_mps = 0.0
	_b_speed_after_mps = 0.0
	_b_has_timer = false
	_b_timer_at_event = 0.0

	_pin_ring.fill(0)
	_pin_ring_idx = 0
	_pin_count_in_window = 0

func _read_trip_phase() -> int:
	if _ride_manager == null:
		return -1
	var raw_phase: Variant = _ride_manager.get("trip_phase")
	if typeof(raw_phase) == TYPE_INT:
		return int(raw_phase)
	return -1

func _extract_collider_name(collision: KinematicCollision3D) -> String:
	if collision == null:
		return DASH
	var collider_obj: Object = collision.get_collider()
	if collider_obj == null:
		return DASH
	if collider_obj is Node:
		var col_node: Node = collider_obj as Node
		var node_name: String = String(col_node.name)
		if not node_name.is_empty():
			return node_name
	var script_res: Script = collider_obj.get_script() as Script
	if script_res != null:
		var cls_name: String = String(script_res.get_global_name())
		if not cls_name.is_empty():
			return cls_name
	return collider_obj.get_class()

func _refresh_labels() -> void:
	if _value_labels.size() < ROW_TITLES.size():
		return

	# 1. Source A count
	if _rival != null and _rival.has_signal("impact_occurred"):
		_value_labels[0].text = str(_a_count)
	else:
		_value_labels[0].text = DASH

	# 2. Rival internal counter
	var internal_count_text: String = DASH
	if _rival != null and _rival.has_method("get_impact_count"):
		var raw_cnt: Variant = _rival.call("get_impact_count")
		if typeof(raw_cnt) == TYPE_INT:
			internal_count_text = str(int(raw_cnt))
	_value_labels[1].text = internal_count_text

	# 3. Last strength (2 decimals)
	if _a_has_event:
		_value_labels[2].text = "%.2f" % _a_last_strength
	else:
		_value_labels[2].text = DASH

	# 4. A: before / after (km/h)
	if _a_has_event:
		var a_bef_str: String = "%.1f" % (_a_speed_before_mps * MPS_TO_KMH) if _a_has_before else DASH
		var a_aft_str: String = "%.1f" % (_a_speed_after_mps * MPS_TO_KMH) if _a_has_after else DASH
		_value_labels[3].text = "%s / %s" % [a_bef_str, a_aft_str]
	else:
		_value_labels[3].text = DASH

	# 5. A: min speed in 0.30 s (km/h)
	if _a_has_event and _a_has_after:
		_value_labels[4].text = "%.1f" % (_a_min_speed_mps * MPS_TO_KMH)
	else:
		_value_labels[4].text = DASH

	# 6. Source B count (displacement-based)
	if _tuktuk_body != null:
		_value_labels[5].text = str(_b_count)
	else:
		_value_labels[5].text = DASH

	# 7. B: last collider name
	if _b_has_event and not _b_last_collider.is_empty():
		_value_labels[6].text = _b_last_collider
	else:
		_value_labels[6].text = DASH

	# 8. B: actual / intended movement on that frame (cm, 1 decimal)
	if _b_has_event:
		_value_labels[7].text = "%.1f / %.1f" % [
			_b_actual_move_m * M_TO_CM,
			_b_intended_move_m * M_TO_CM,
		]
	else:
		_value_labels[7].text = DASH

	# 9. B: speed before / at stop (km/h)
	if _b_has_event:
		var b_bef_str: String = "%.1f" % (_b_speed_before_mps * MPS_TO_KMH) if _b_has_before else DASH
		var b_aft_str: String = "%.1f" % (_b_speed_after_mps * MPS_TO_KMH)
		_value_labels[8].text = "%s / %s" % [b_bef_str, b_aft_str]
	else:
		_value_labels[8].text = DASH

	# 10. B: _impact_timer at event / _impact_timer now (3 decimals)
	var timer_at_str: String = "%.3f" % _b_timer_at_event if (_b_has_event and _b_has_timer) else DASH
	var timer_now_str: String = DASH
	if _tuktuk != null:
		var raw_timer_now: Variant = _tuktuk.get("_impact_timer")
		var now_type: int = typeof(raw_timer_now)
		if now_type == TYPE_FLOAT or now_type == TYPE_INT:
			timer_now_str = "%.3f" % float(raw_timer_now)
	_value_labels[9].text = "%s / %s" % [timer_at_str, timer_now_str]

	# 11. Pinned frames among the last 30 physics ticks
	if _tuktuk_body != null:
		_value_labels[10].text = "%d / %d" % [_pin_count_in_window, PIN_HISTORY_FRAMES]
	else:
		_value_labels[10].text = DASH