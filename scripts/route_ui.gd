class_name RouteUI
extends CanvasLayer

## Part 5 of T04: non-modal Arabic route HUD on layer 3.
## Shows the pre-fork prompt, the locked route label, and the additive
## rival outcome line at RIDE_RESULT. Every Control uses MOUSE_FILTER_IGNORE.

const PROMPT_TEXT := "اختر الطريق: مباشر أمام / جانبي يسار"
const ROUTE_DIRECT_TEXT := "الطريق: مباشر"
const ROUTE_SIDE_TEXT := "الطريق: جانبي"
const RIVAL_FIRST_TEXT := "المنافس وصل أولاً"
const PLAYER_FIRST_TEXT := "وصلت أولاً"

const FORK_PROMPT_CUTOFF_Z := -105.0

const COLOR_PROMPT := Color(1.0, 0.92, 0.52)
const COLOR_DIRECT := Color(0.32, 0.92, 0.56)
const COLOR_SIDE := Color(1.0, 0.72, 0.28)
const COLOR_PLAYER_FIRST := Color(0.32, 0.95, 0.58)
const COLOR_RIVAL_FIRST := Color(1.0, 0.42, 0.36)

const STACK_PREFIX := "RouteHudRoot/RouteLabelsMargin/RouteLabelsStack/"

@export var ride_manager_path: NodePath = ^"../RideManager"
@export var route_controller_path: NodePath = ^"../RouteController"
@export var rival_tuktuk_path: NodePath = ^"../RivalTuktuk"
@export var player_path: NodePath = ^"../Tuktuk"
@export var prompt_label_path: NodePath = ^"RouteHudRoot/RouteLabelsMargin/RouteLabelsStack/RoutePromptLabel"
@export var selected_label_path: NodePath = ^"RouteHudRoot/RouteLabelsMargin/RouteLabelsStack/SelectedRouteLabel"
@export var outcome_label_path: NodePath = ^"RouteHudRoot/RouteLabelsMargin/RouteLabelsStack/RivalOutcomeLabel"

var _ride_manager: Node = null
var _route_controller: RouteController = null
var _rival_tuktuk: Node = null
var _player: Node3D = null

var _hud_root: Control = null
var _prompt_label: Label = null
var _selected_label: Label = null
var _outcome_label: Label = null

var _phase_waiting: int = 0
var _phase_offer: int = 1
var _phase_active: int = 3
var _phase_result: int = 4
var _current_phase: int = 0

var _route_locked: bool = false
var _selected_route: int = RouteController.Route.NONE
var _rival_arrived: bool = false
var _has_outcome: bool = false
var _player_first: bool = false

func _ready() -> void:
	layer = 3
	_resolve_nodes()
	_resolve_phase_constants()
	_configure_labels()
	_enforce_ignore_mouse_filter(self)
	_connect_signals()
	_sync_from_sources()
	refresh_ui()

func _process(_delta: float) -> void:
	if _current_phase == _phase_active and not _route_locked:
		_update_prompt_visibility()

func refresh_ui() -> void:
	_update_prompt_visibility()
	_update_selected_visibility()
	_update_outcome_visibility()

func get_prompt_label() -> Label:
	return _prompt_label

func get_selected_label() -> Label:
	return _selected_label

func get_outcome_label() -> Label:
	return _outcome_label

func is_prompt_visible() -> bool:
	return _prompt_label != null and _prompt_label.visible

func is_selected_visible() -> bool:
	return _selected_label != null and _selected_label.visible

func is_outcome_visible() -> bool:
	return _outcome_label != null and _outcome_label.visible

func _resolve_nodes() -> void:
	_ride_manager = get_node_or_null(ride_manager_path)
	if _ride_manager == null and get_parent() != null:
		_ride_manager = get_parent().find_child("RideManager", true, false)

	_route_controller = get_node_or_null(route_controller_path) as RouteController
	if _route_controller == null and get_parent() != null:
		_route_controller = get_parent().find_child("RouteController", true, false) as RouteController

	if not rival_tuktuk_path.is_empty():
		_rival_tuktuk = get_node_or_null(rival_tuktuk_path)
	if _rival_tuktuk == null and get_parent() != null:
		_rival_tuktuk = get_parent().find_child("RivalTuktuk", true, false)

	_player = _resolve_player()

	_hud_root = get_node_or_null("RouteHudRoot") as Control
	_prompt_label = _find_label(prompt_label_path, "RoutePromptLabel")
	_selected_label = _find_label(selected_label_path, "SelectedRouteLabel")
	_outcome_label = _find_label(outcome_label_path, "RivalOutcomeLabel")

	if _ride_manager == null:
		push_error("RouteUI: RideManager not found at '%s'" % ride_manager_path)
	if _route_controller == null:
		push_error("RouteUI: RouteController not found at '%s'" % route_controller_path)
	if _prompt_label == null:
		push_error("RouteUI: RoutePromptLabel not found (export='%s')" % prompt_label_path)
	if _selected_label == null:
		push_error("RouteUI: SelectedRouteLabel not found (export='%s')" % selected_label_path)
	if _outcome_label == null:
		push_error("RouteUI: RivalOutcomeLabel not found (export='%s')" % outcome_label_path)

func _find_label(export_path: NodePath, node_name: String) -> Label:
	if not export_path.is_empty():
		var direct: Label = get_node_or_null(export_path) as Label
		if direct != null:
			return direct
	var stacked: Label = get_node_or_null(STACK_PREFIX + node_name) as Label
	if stacked != null:
		return stacked
	return find_child(node_name, true, false) as Label

func _resolve_player() -> Node3D:
	var node: Node3D = get_node_or_null(player_path) as Node3D
	if node != null:
		return node
	if _ride_manager != null:
		var tuktuk_path_val: Variant = _ride_manager.get("tuktuk_path")
		if tuktuk_path_val is NodePath:
			var tp: NodePath = tuktuk_path_val as NodePath
			if not tp.is_empty():
				var from_rm: Node3D = _ride_manager.get_node_or_null(tp) as Node3D
				if from_rm != null:
					return from_rm
	var parent: Node = get_parent()
	if parent == null:
		return null
	for candidate_name: String in ["Tuktuk", "Player", "TuktukBody"]:
		var found: Node3D = parent.find_child(candidate_name, true, false) as Node3D
		if found != null:
			return found
	return null

func _resolve_phase_constants() -> void:
	if _ride_manager == null:
		return
	var script: Script = _ride_manager.get_script() as Script
	if script == null:
		return
	var constants: Dictionary = script.get_script_constant_map()
	if constants.has("Phase") and constants["Phase"] is Dictionary:
		var phase_enum: Dictionary = constants["Phase"] as Dictionary
		if phase_enum.has("WAITING_FOR_PICKUP"):
			_phase_waiting = int(phase_enum["WAITING_FOR_PICKUP"])
		if phase_enum.has("OFFER_OPEN"):
			_phase_offer = int(phase_enum["OFFER_OPEN"])
		if phase_enum.has("RIDE_ACTIVE"):
			_phase_active = int(phase_enum["RIDE_ACTIVE"])
		if phase_enum.has("RIDE_RESULT"):
			_phase_result = int(phase_enum["RIDE_RESULT"])

func _configure_labels() -> void:
	if _hud_root != null:
		_hud_root.layout_direction = Control.LAYOUT_DIRECTION_RTL
	var shared_font: Font = null
	for lbl: Label in [_prompt_label, _selected_label, _outcome_label]:
		if lbl != null and lbl.has_theme_font_override("font"):
			shared_font = lbl.get_theme_font("font")
			break
	if _prompt_label != null:
		_prompt_label.text = PROMPT_TEXT
		_prompt_label.text_direction = Control.TEXT_DIRECTION_AUTO
		_prompt_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_prompt_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_prompt_label.add_theme_color_override("font_color", COLOR_PROMPT)
		if shared_font != null and not _prompt_label.has_theme_font_override("font"):
			_prompt_label.add_theme_font_override("font", shared_font)
	if _selected_label != null:
		_selected_label.text_direction = Control.TEXT_DIRECTION_AUTO
		_selected_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_selected_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		if shared_font != null and not _selected_label.has_theme_font_override("font"):
			_selected_label.add_theme_font_override("font", shared_font)
	if _outcome_label != null:
		_outcome_label.text_direction = Control.TEXT_DIRECTION_AUTO
		_outcome_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_outcome_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		if shared_font != null and not _outcome_label.has_theme_font_override("font"):
			_outcome_label.add_theme_font_override("font", shared_font)

func _enforce_ignore_mouse_filter(node: Node) -> void:
	if node is Control:
		var ctrl: Control = node as Control
		ctrl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for child: Node in node.get_children():
		_enforce_ignore_mouse_filter(child)

func _connect_signals() -> void:
	if _ride_manager != null:
		if _ride_manager.has_signal("phase_changed") and not _ride_manager.is_connected("phase_changed", _on_phase_changed):
			_ride_manager.connect("phase_changed", _on_phase_changed)
		if _ride_manager.has_signal("ride_completed") and not _ride_manager.is_connected("ride_completed", _on_ride_completed):
			_ride_manager.connect("ride_completed", _on_ride_completed)
	if _route_controller != null:
		if _route_controller.has_signal("route_locked") and not _route_controller.is_connected("route_locked", _on_route_locked):
			_route_controller.connect("route_locked", _on_route_locked)
		if _route_controller.has_signal("rival_outcome") and not _route_controller.is_connected("rival_outcome", _on_rival_outcome):
			_route_controller.connect("rival_outcome", _on_rival_outcome)
	if _rival_tuktuk != null:
		if _rival_tuktuk.has_signal("rival_arrived") and not _rival_tuktuk.is_connected("rival_arrived", _on_rival_arrived):
			_rival_tuktuk.connect("rival_arrived", _on_rival_arrived)

func _sync_from_sources() -> void:
	if _ride_manager != null:
		var phase_val: Variant = _ride_manager.get("trip_phase")
		if phase_val != null:
			_current_phase = int(phase_val)
	if _route_controller != null:
		_route_locked = _route_controller.is_route_locked
		_selected_route = _route_controller.selected_route
		if _route_controller.is_rival_arrived_first():
			_rival_arrived = true
		if _route_controller.has_rival_outcome():
			_has_outcome = true
			_player_first = _route_controller.is_player_arrived_first()

func _reset_state() -> void:
	_route_locked = false
	_selected_route = RouteController.Route.NONE
	_rival_arrived = false
	_has_outcome = false
	_player_first = false

func _update_prompt_visibility() -> void:
	if _prompt_label == null:
		return
	var show_prompt: bool = false
	if _current_phase == _phase_active and not _route_locked:
		if _player == null:
			_player = _resolve_player()
		if _player != null:
			show_prompt = _player.global_position.z > FORK_PROMPT_CUTOFF_Z
	_prompt_label.visible = show_prompt

func _update_selected_visibility() -> void:
	if _selected_label == null:
		return
	var show_selected: bool = (
		_route_locked
		and (_current_phase == _phase_active or _current_phase == _phase_result)
		and _selected_route != RouteController.Route.NONE
	)
	_selected_label.visible = show_selected
	if not show_selected:
		return
	if _selected_route == RouteController.Route.DIRECT:
		_selected_label.text = ROUTE_DIRECT_TEXT
		_selected_label.add_theme_color_override("font_color", COLOR_DIRECT)
	elif _selected_route == RouteController.Route.SIDE:
		_selected_label.text = ROUTE_SIDE_TEXT
		_selected_label.add_theme_color_override("font_color", COLOR_SIDE)

func _update_outcome_visibility() -> void:
	if _outcome_label == null:
		return
	var show_outcome: bool = _current_phase == _phase_result and _has_outcome
	_outcome_label.visible = show_outcome
	if not show_outcome:
		return
	if _player_first:
		_outcome_label.text = PLAYER_FIRST_TEXT
		_outcome_label.add_theme_color_override("font_color", COLOR_PLAYER_FIRST)
	else:
		_outcome_label.text = RIVAL_FIRST_TEXT
		_outcome_label.add_theme_color_override("font_color", COLOR_RIVAL_FIRST)

func _on_phase_changed(new_phase: int) -> void:
	_current_phase = new_phase
	if new_phase == _phase_waiting or new_phase == _phase_offer:
		_reset_state()
	refresh_ui()

func _on_route_locked(route_id: int) -> void:
	_route_locked = true
	_selected_route = route_id
	refresh_ui()

func _on_rival_arrived() -> void:
	_rival_arrived = true
	refresh_ui()

func _on_rival_outcome(player_first: bool) -> void:
	_has_outcome = true
	_player_first = player_first
	refresh_ui()

func _on_ride_completed(_fare: int) -> void:
	if _route_controller != null and _route_controller.has_rival_outcome():
		_has_outcome = true
		_player_first = _route_controller.is_player_arrived_first()
	elif not _has_outcome:
		var rival_first: bool = _rival_arrived
		if _route_controller != null and _route_controller.is_rival_arrived_first():
			rival_first = true
		_has_outcome = true
		_player_first = not rival_first
	refresh_ui()
