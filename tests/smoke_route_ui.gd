extends Node

## Headless smoke test for RouteUI (reads global rects after container layout
## rather than raw offsets, verifying separation below RideUI/DistanceHUD).

const DRIVING_SCENE_PATH := "res://scenes/driving.tscn"

const MIN_DISTANCE_HUD_GAP := 8.0
const MIN_STACK_GAP := 4.0

var _failures: int = 0
var _checks: int = 0

var _scene: Node = null
var _ride_manager: Node = null
var _route_controller: RouteController = null
var _rival: RivalTuktuk = null
var _player: Node3D = null
var _route_ui: RouteUI = null

var _phase_waiting: int = 0
var _phase_offer: int = 1
var _phase_active: int = 3
var _phase_result: int = 4

func _ready() -> void:
	var packed: PackedScene = load(DRIVING_SCENE_PATH) as PackedScene
	if packed == null:
		printerr("FAIL load_driving_scene")
		get_tree().quit(1)
		return

	_scene = packed.instantiate()
	add_child(_scene)

	_ride_manager = _scene.find_child("RideManager", true, false)
	_route_controller = _scene.find_child("RouteController", true, false) as RouteController
	_rival = _scene.find_child("RivalTuktuk", true, false) as RivalTuktuk
	_route_ui = _scene.find_child("RouteUI", true, false) as RouteUI
	_player = _find_player()

	if _ride_manager == null or _route_controller == null or _rival == null or _route_ui == null:
		printerr("FAIL missing required nodes in driving.tscn")
		get_tree().quit(1)
		return

	_rival.set_physics_process(false)
	_resolve_phase_constants()

	_run_tests()

func _find_player() -> Node3D:
	if _ride_manager != null:
		var tp_val: Variant = _ride_manager.get("tuktuk_path")
		if tp_val is NodePath and not (tp_val as NodePath).is_empty():
			var from_rm: Node3D = _ride_manager.get_node_or_null(tp_val as NodePath) as Node3D
			if from_rm != null:
				return from_rm
	for candidate: String in ["Tuktuk", "Player", "TuktukBody"]:
		var found: Node3D = _scene.find_child(candidate, true, false) as Node3D
		if found != null:
			return found
	return null

func _resolve_phase_constants() -> void:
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

func _set_phase(phase: int) -> void:
	_ride_manager.set("trip_phase", phase)
	if _ride_manager.has_signal("phase_changed"):
		_ride_manager.emit_signal("phase_changed", phase)
	_route_ui.refresh_ui()

func _settle_layout() -> void:
	await get_tree().process_frame
	await get_tree().process_frame

func _run_tests() -> void:
	await _check_layer_font_and_mouse_filter_ignore()
	_check_hidden_before_ride_active()
	await _check_prompt_visible_pre_fork()
	_check_prompt_hidden_past_fork_cutoff()
	_check_selected_route_direct_and_side()
	await _check_outcome_player_first_and_rival_first()
	_check_resets_on_new_ride()

	if _failures == 0:
		print("PASS: smoke_route_ui (%d/%d)" % [_checks, _checks])
		get_tree().quit(0)
	else:
		printerr("FAIL: smoke_route_ui (%d/%d failed)" % [_failures, _checks])
		get_tree().quit(1)

func _check_layer_font_and_mouse_filter_ignore() -> void:
	var ctrls: Array[Control] = []
	var bad_filters: Array[String] = []
	_collect_controls(_route_ui, ctrls, bad_filters)

	var prompt: Label = _route_ui.get_prompt_label()
	var selected: Label = _route_ui.get_selected_label()
	var outcome: Label = _route_ui.get_outcome_label()
	var distance_hud: Control = _scene.find_child("DistanceHUD", true, false) as Control

	var font_ok: bool = (
		prompt != null
		and selected != null
		and outcome != null
		and prompt.get_theme_font("font") != null
		and selected.get_theme_font("font") != null
		and outcome.get_theme_font("font") != null
	)

	var top_band_ok: bool = false
	var detail_rects: String = ""
	if prompt != null and selected != null and outcome != null:
		prompt.visible = true
		selected.visible = false
		outcome.visible = false
		await _settle_layout()
		var prompt_rect: Rect2 = prompt.get_global_rect()

		prompt.visible = false
		selected.visible = true
		outcome.visible = true
		await _settle_layout()
		var selected_rect: Rect2 = selected.get_global_rect()
		var outcome_rect: Rect2 = outcome.get_global_rect()

		var dist_bottom: float = distance_hud.get_global_rect().end.y if distance_hud != null else 148.0
		top_band_ok = (
			prompt_rect.position.y >= dist_bottom + MIN_DISTANCE_HUD_GAP
			and selected_rect.position.y >= dist_bottom + MIN_DISTANCE_HUD_GAP
			and outcome_rect.position.y >= selected_rect.end.y + MIN_STACK_GAP
			and prompt_rect.end.y <= 320.0
			and outcome_rect.end.y <= 360.0
		)
		detail_rects = " dist_end=%.1f prompt=%s selected=%s outcome=%s" % [
			dist_bottom,
			str(prompt_rect),
			str(selected_rect),
			str(outcome_rect),
		]
		_route_ui.refresh_ui()

	var ok: bool = _route_ui.layer == 3 and ctrls.size() >= 6 and bad_filters.is_empty() and font_ok and top_band_ok
	_record(
		ok,
		"layer_font_and_mouse_filter_ignore",
		"layer=%d ctrls=%d bad_filters=%s font=%s top_band=%s%s" % [_route_ui.layer, ctrls.size(), str(bad_filters), str(font_ok), str(top_band_ok), detail_rects]
	)

func _collect_controls(node: Node, out_ctrls: Array[Control], bad_filters: Array[String]) -> void:
	if node is Control:
		var ctrl: Control = node as Control
		out_ctrls.append(ctrl)
		if ctrl.mouse_filter != Control.MOUSE_FILTER_IGNORE:
			bad_filters.append(ctrl.name)
	for child: Node in node.get_children():
		_collect_controls(child, out_ctrls, bad_filters)

func _check_hidden_before_ride_active() -> void:
	_set_phase(_phase_waiting)
	var waiting_hidden: bool = not _route_ui.is_prompt_visible() and not _route_ui.is_selected_visible() and not _route_ui.is_outcome_visible()
	_set_phase(_phase_offer)
	var offer_hidden: bool = not _route_ui.is_prompt_visible() and not _route_ui.is_selected_visible() and not _route_ui.is_outcome_visible()
	_record(waiting_hidden and offer_hidden, "hidden_before_ride_active", "waiting=%s offer=%s" % [str(waiting_hidden), str(offer_hidden)])

func _check_prompt_visible_pre_fork() -> void:
	if _player != null:
		_player.global_position = Vector3(0.0, 0.0, -40.0)
	_set_phase(_phase_active)
	await _settle_layout()
	var distance_hud: Control = _scene.find_child("DistanceHUD", true, false) as Control
	var dist_bottom: float = distance_hud.get_global_rect().end.y if distance_hud != null else 148.0
	var prompt: Label = _route_ui.get_prompt_label()
	var below_hud: bool = prompt != null and prompt.get_global_rect().position.y >= dist_bottom + MIN_DISTANCE_HUD_GAP
	var ok: bool = (
		_route_ui.is_prompt_visible()
		and prompt.text == RouteUI.PROMPT_TEXT
		and below_hud
		and not _route_ui.is_selected_visible()
		and not _route_ui.is_outcome_visible()
	)
	_record(ok, "prompt_visible_pre_fork", "prompt_vis=%s below_hud=%s" % [str(_route_ui.is_prompt_visible()), str(below_hud)])

func _check_prompt_hidden_past_fork_cutoff() -> void:
	if _player != null:
		_player.global_position = Vector3(0.0, 0.0, -110.0)
	_route_ui.refresh_ui()
	var ok: bool = not _route_ui.is_prompt_visible()
	_record(ok, "prompt_hidden_past_fork_cutoff", "prompt_vis=%s" % str(_route_ui.is_prompt_visible()))

func _check_selected_route_direct_and_side() -> void:
	_route_controller.emit_signal("route_locked", RouteController.Route.DIRECT)
	var direct_ok: bool = (
		not _route_ui.is_prompt_visible()
		and _route_ui.is_selected_visible()
		and _route_ui.get_selected_label().text == RouteUI.ROUTE_DIRECT_TEXT
	)

	_set_phase(_phase_waiting)
	_set_phase(_phase_active)
	_route_controller.emit_signal("route_locked", RouteController.Route.SIDE)
	var side_ok: bool = (
		not _route_ui.is_prompt_visible()
		and _route_ui.is_selected_visible()
		and _route_ui.get_selected_label().text == RouteUI.ROUTE_SIDE_TEXT
	)

	_record(direct_ok and side_ok, "selected_route_direct_and_side", "direct=%s side=%s" % [str(direct_ok), str(side_ok)])

func _check_outcome_player_first_and_rival_first() -> void:
	# Player finishes first (rival has not arrived).
	_set_phase(_phase_waiting)
	_set_phase(_phase_active)
	_route_controller.emit_signal("route_locked", RouteController.Route.DIRECT)
	_set_phase(_phase_result)
	_ride_manager.emit_signal("ride_completed", 20)
	await _settle_layout()
	var selected_rect: Rect2 = _route_ui.get_selected_label().get_global_rect()
	var outcome_rect: Rect2 = _route_ui.get_outcome_label().get_global_rect()
	var stacked_ok: bool = outcome_rect.position.y >= selected_rect.end.y + MIN_STACK_GAP
	var player_first: bool = (
		_route_ui.is_outcome_visible()
		and _route_ui.get_outcome_label().text == RouteUI.PLAYER_FIRST_TEXT
		and stacked_ok
	)

	# Rival finishes first via deterministic advance(delta).
	_set_phase(_phase_waiting)
	_set_phase(_phase_active)
	for _i: int in range(30):
		_rival.advance(1.0)
		if _rival.has_arrived():
			break
	_set_phase(_phase_result)
	_ride_manager.emit_signal("ride_completed", 20)
	var rival_first: bool = (
		_rival.has_arrived()
		and _route_ui.is_outcome_visible()
		and _route_ui.get_outcome_label().text == RouteUI.RIVAL_FIRST_TEXT
	)

	_record(player_first and rival_first, "outcome_player_first_and_rival_first", "player_first=%s rival_first=%s stacked=%s" % [str(player_first), str(rival_first), str(stacked_ok)])

func _check_resets_on_new_ride() -> void:
	_set_phase(_phase_waiting)
	var ok: bool = (
		not _route_ui.is_prompt_visible()
		and not _route_ui.is_selected_visible()
		and not _route_ui.is_outcome_visible()
	)
	_record(ok, "resets_on_new_ride", "all_hidden=%s" % str(ok))

func _record(ok: bool, label: String, detail: String) -> void:
	_checks += 1
	if ok:
		print("PASS %s (%s)" % [label, detail])
	else:
		_failures += 1
		printerr("FAIL %s (%s)" % [label, detail])
