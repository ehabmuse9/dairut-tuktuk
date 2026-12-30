extends Node

## Headless smoke test for Part 5 of T04 (RouteUI).
## Verifies layer 3 non-modal setup, MOUSE_FILTER_IGNORE on all Controls,
## pre-fork prompt gating, selected-route persistence through RIDE_RESULT,
## player-first / rival-first Arabic outcome text, and zero side effects on
## RideManager modal state, RideUI overlays, or driving buttons.

const DRIVING_SCENE_PATH := "res://scenes/driving.tscn"
const PROMPT_TEXT := "اختر الطريق: مباشر أمام / جانبي يسار"
const ROUTE_DIRECT_TEXT := "الطريق: مباشر"
const ROUTE_SIDE_TEXT := "الطريق: جانبي"
const RIVAL_FIRST_TEXT := "المنافس وصل أولاً"
const PLAYER_FIRST_TEXT := "وصلت أولاً"

const DIRECT_GATE_POS := Vector3(0.0, 0.0, -112.0)
const SIDE_GATE_POS := Vector3(-10.0, 0.0, -114.0)

var _passed: int = 0
var _failures: int = 0

func _ready() -> void:
	_run()

func _run() -> void:
	await _test_layer_font_and_mouse_filter()
	await _test_prompt_only_ride_active_before_fork()
	await _test_selected_label_direct_and_result()
	await _test_selected_label_side_and_result()
	await _test_outcome_player_first_and_rival_first()
	await _test_no_modal_or_hud_side_effects()
	await _test_reset_hides_all_labels()

	print("SUMMARY: %d/%d passed" % [_passed, _passed + _failures])
	get_tree().quit(0 if _failures == 0 else 1)

func _spawn_scene() -> Dictionary:
	var packed: PackedScene = load(DRIVING_SCENE_PATH) as PackedScene
	if packed == null:
		return {}
	var scene: Node = packed.instantiate()
	add_child(scene)
	await _step_physics(2)

	var rm: RideManager = scene.get_node_or_null("RideManager") as RideManager
	var rc: RouteController = scene.get_node_or_null("RouteController") as RouteController
	var rival: RivalTuktuk = scene.get_node_or_null("RivalTuktuk") as RivalTuktuk
	var ui: RouteUI = scene.get_node_or_null("RouteUI") as RouteUI
	var ride_ui: RideUI = scene.get_node_or_null("RideUI") as RideUI
	var tuktuk: TuktukDriver = null
	var passenger: Node3D = null
	var dropoff: Node3D = null
	if rm != null:
		tuktuk = rm.get_node_or_null(rm.tuktuk_path) as TuktukDriver
		passenger = rm.get_node_or_null(rm.passenger_path) as Node3D
		dropoff = rm.get_node_or_null(rm.dropoff_marker_path) as Node3D

	return {
		"scene": scene,
		"rm": rm,
		"rc": rc,
		"rival": rival,
		"ui": ui,
		"ride_ui": ride_ui,
		"tuktuk": tuktuk,
		"passenger": passenger,
		"dropoff": dropoff,
	}

func _cleanup_scene(ctx: Dictionary) -> void:
	if ctx.has("scene") and ctx["scene"] != null:
		var scene: Node = ctx["scene"] as Node
		scene.queue_free()
	await _step_physics(1)

func _test_layer_font_and_mouse_filter() -> void:
	var ctx: Dictionary = await _spawn_scene()
	var ui: RouteUI = ctx.get("ui") as RouteUI
	var ok: bool = false
	var detail: String = "RouteUI missing"

	if ui != null:
		var prompt: Label = ui.get_prompt_label()
		var selected: Label = ui.get_selected_label()
		var outcome: Label = ui.get_outcome_label()
		var bad_filters: Array[String] = []
		var ctrl_count: int = _check_mouse_filters(ui, bad_filters)

		var font_ok: bool = (
			_uses_tajawal(prompt)
			and _uses_tajawal(selected)
			and _uses_tajawal(outcome)
		)
		var top_band_ok: bool = (
			prompt != null and prompt.offset_bottom <= 200.0
			and selected != null and selected.offset_bottom <= 200.0
			and outcome != null and outcome.offset_bottom <= 200.0
		)
		ok = ui.layer == 3 and ctrl_count >= 4 and bad_filters.is_empty() and font_ok and top_band_ok
		detail = "layer=%d ctrls=%d bad_filters=%s font=%s top_band=%s" % [
			ui.layer, ctrl_count, str(bad_filters), str(font_ok), str(top_band_ok)
		]

	_record("layer_font_and_mouse_filter_ignore", ok, detail)
	await _cleanup_scene(ctx)

func _test_prompt_only_ride_active_before_fork() -> void:
	var ctx: Dictionary = await _spawn_scene()
	var rm: RideManager = ctx["rm"] as RideManager
	var ui: RouteUI = ctx["ui"] as RouteUI
	var tuktuk: TuktukDriver = ctx["tuktuk"] as TuktukDriver
	var passenger: Node3D = ctx["passenger"] as Node3D

	var hidden_waiting: bool = not ui.is_prompt_visible()
	await _reach_offer(rm, tuktuk, passenger)
	var hidden_offer: bool = not ui.is_prompt_visible()

	rm.request_leave()
	await _step_physics(2)
	var hidden_lockout: bool = not ui.is_prompt_visible()

	# Rearm, re-offer, accept ride.
	_place_stopped(tuktuk, Vector3(passenger.global_position.x, tuktuk.global_position.y, passenger.global_position.z + rm.rearm_distance + 3.0))
	await _step_physics(3)
	await _reach_offer(rm, tuktuk, passenger)
	rm.request_accept_ride()
	_place_stopped(tuktuk, Vector3(0.0, tuktuk.global_position.y, -60.0))
	await _step_frames(2)

	var prompt_label: Label = ui.get_prompt_label()
	var shown_before_fork: bool = ui.is_prompt_visible() and prompt_label != null and prompt_label.text == PROMPT_TEXT

	# Move past z = -105 (still before lock gate).
	_place_stopped(tuktuk, Vector3(0.0, tuktuk.global_position.y, -106.0))
	await _step_frames(2)
	var hidden_past_cutoff: bool = not ui.is_prompt_visible()

	_record(
		"prompt_only_ride_active_before_fork",
		hidden_waiting and hidden_offer and hidden_lockout and shown_before_fork and hidden_past_cutoff,
		"wait=%s offer=%s lockout=%s shown=%s past=%s" % [
			str(hidden_waiting), str(hidden_offer), str(hidden_lockout), str(shown_before_fork), str(hidden_past_cutoff)
		]
	)
	await _cleanup_scene(ctx)

func _test_selected_label_direct_and_result() -> void:
	var ctx: Dictionary = await _spawn_scene()
	var rm: RideManager = ctx["rm"] as RideManager
	var ui: RouteUI = ctx["ui"] as RouteUI
	var tuktuk: TuktukDriver = ctx["tuktuk"] as TuktukDriver
	var passenger: Node3D = ctx["passenger"] as Node3D
	var dropoff: Node3D = ctx["dropoff"] as Node3D

	await _reach_offer(rm, tuktuk, passenger)
	rm.request_accept_ride()
	await _step_physics(1)
	var hidden_before_lock: bool = not ui.is_selected_visible()

	_place_stopped(tuktuk, Vector3(DIRECT_GATE_POS.x, tuktuk.global_position.y, DIRECT_GATE_POS.z))
	await _step_physics(2)
	await _step_frames(1)
	var selected: Label = ui.get_selected_label()
	var active_ok: bool = ui.is_selected_visible() and not ui.is_prompt_visible() and selected != null and selected.text == ROUTE_DIRECT_TEXT

	await _stop_at_dropoff(rm, tuktuk, dropoff)
	await _step_frames(1)
	var result_ok: bool = rm.trip_phase == RideManager.Phase.RIDE_RESULT and ui.is_selected_visible() and selected != null and selected.text == ROUTE_DIRECT_TEXT

	_record(
		"selected_label_direct_and_result",
		hidden_before_lock and active_ok and result_ok,
		"before=%s active=%s result=%s text=%s" % [
			str(hidden_before_lock), str(active_ok), str(result_ok), selected.text if selected != null else ""
		]
	)
	await _cleanup_scene(ctx)

func _test_selected_label_side_and_result() -> void:
	var ctx: Dictionary = await _spawn_scene()
	var rm: RideManager = ctx["rm"] as RideManager
	var ui: RouteUI = ctx["ui"] as RouteUI
	var tuktuk: TuktukDriver = ctx["tuktuk"] as TuktukDriver
	var passenger: Node3D = ctx["passenger"] as Node3D
	var dropoff: Node3D = ctx["dropoff"] as Node3D

	await _reach_offer(rm, tuktuk, passenger)
	rm.request_haggle()
	await _step_physics(1)

	_place_stopped(tuktuk, Vector3(SIDE_GATE_POS.x, tuktuk.global_position.y, SIDE_GATE_POS.z))
	await _step_physics(2)
	await _step_frames(1)
	var selected: Label = ui.get_selected_label()
	var active_ok: bool = ui.is_selected_visible() and not ui.is_prompt_visible() and selected != null and selected.text == ROUTE_SIDE_TEXT

	await _stop_at_dropoff(rm, tuktuk, dropoff)
	await _step_frames(1)
	var result_ok: bool = rm.trip_phase == RideManager.Phase.RIDE_RESULT and ui.is_selected_visible() and selected != null and selected.text == ROUTE_SIDE_TEXT

	_record(
		"selected_label_side_and_result",
		active_ok and result_ok,
		"active=%s result=%s text=%s" % [str(active_ok), str(result_ok), selected.text if selected != null else ""]
	)
	await _cleanup_scene(ctx)

func _test_outcome_player_first_and_rival_first() -> void:
	# Player first.
	var ctx1: Dictionary = await _spawn_scene()
	var rm1: RideManager = ctx1["rm"] as RideManager
	var ui1: RouteUI = ctx1["ui"] as RouteUI
	var tuktuk1: TuktukDriver = ctx1["tuktuk"] as TuktukDriver
	var passenger1: Node3D = ctx1["passenger"] as Node3D
	var dropoff1: Node3D = ctx1["dropoff"] as Node3D

	await _reach_offer(rm1, tuktuk1, passenger1)
	rm1.request_accept_ride()
	await _step_physics(1)
	var hidden_active_1: bool = not ui1.is_outcome_visible()
	await _stop_at_dropoff(rm1, tuktuk1, dropoff1)
	await _step_frames(1)
	var out1: Label = ui1.get_outcome_label()
	var player_first_ok: bool = hidden_active_1 and ui1.is_outcome_visible() and out1 != null and out1.text == PLAYER_FIRST_TEXT
	await _cleanup_scene(ctx1)

	# Rival first.
	var ctx2: Dictionary = await _spawn_scene()
	var rm2: RideManager = ctx2["rm"] as RideManager
	var rival2: RivalTuktuk = ctx2["rival"] as RivalTuktuk
	var ui2: RouteUI = ctx2["ui"] as RouteUI
	var tuktuk2: TuktukDriver = ctx2["tuktuk"] as TuktukDriver
	var passenger2: Node3D = ctx2["passenger"] as Node3D
	var dropoff2: Node3D = ctx2["dropoff"] as Node3D

	await _reach_offer(rm2, tuktuk2, passenger2)
	rm2.request_haggle()
	await _step_physics(1)
	rival2.advance(17.5)
	await _step_frames(1)
	var hidden_mid_ride_rival: bool = not ui2.is_outcome_visible()
	await _stop_at_dropoff(rm2, tuktuk2, dropoff2)
	await _step_frames(1)
	var out2: Label = ui2.get_outcome_label()
	var rival_first_ok: bool = hidden_mid_ride_rival and ui2.is_outcome_visible() and out2 != null and out2.text == RIVAL_FIRST_TEXT
	await _cleanup_scene(ctx2)

	_record(
		"outcome_player_first_and_rival_first",
		player_first_ok and rival_first_ok,
		"player_first=%s rival_first=%s" % [str(player_first_ok), str(rival_first_ok)]
	)

func _test_no_modal_or_hud_side_effects() -> void:
	var ctx: Dictionary = await _spawn_scene()
	var scene: Node = ctx["scene"] as Node
	var rm: RideManager = ctx["rm"] as RideManager
	var rc: RouteController = ctx["rc"] as RouteController
	var ui: RouteUI = ctx["ui"] as RouteUI
	var tuktuk: TuktukDriver = ctx["tuktuk"] as TuktukDriver
	var passenger: Node3D = ctx["passenger"] as Node3D

	await _reach_offer(rm, tuktuk, passenger)
	rm.request_accept_ride()
	await _step_physics(1)

	var before_modal: bool = rm.is_modal()
	var before_blocked: bool = rm.is_driving_blocked()
	var before_controls: Dictionary = _snapshot_external_controls(scene, ui)

	# Drive RouteUI refreshes and route/rival notifications directly.
	ui.refresh_ui()
	rc.check_position(DIRECT_GATE_POS)
	ui.refresh_ui()
	rc.notify_rival_arrived()
	ui.refresh_ui()

	var after_modal: bool = rm.is_modal()
	var after_blocked: bool = rm.is_driving_blocked()
	var after_controls: Dictionary = _snapshot_external_controls(scene, ui)

	var modal_unchanged: bool = before_modal == after_modal and before_blocked == after_blocked and not after_modal
	var controls_unchanged: bool = before_controls == after_controls and not before_controls.is_empty()

	_record(
		"no_modal_or_hud_side_effects",
		modal_unchanged and controls_unchanged,
		"modal_ok=%s ctrls=%d unchanged=%s" % [str(modal_unchanged), before_controls.size(), str(controls_unchanged)]
	)
	await _cleanup_scene(ctx)

func _test_reset_hides_all_labels() -> void:
	var ctx: Dictionary = await _spawn_scene()
	var rm: RideManager = ctx["rm"] as RideManager
	var ui: RouteUI = ctx["ui"] as RouteUI
	var tuktuk: TuktukDriver = ctx["tuktuk"] as TuktukDriver
	var passenger: Node3D = ctx["passenger"] as Node3D
	var dropoff: Node3D = ctx["dropoff"] as Node3D

	await _reach_offer(rm, tuktuk, passenger)
	rm.request_accept_ride()
	await _step_physics(1)
	_place_stopped(tuktuk, Vector3(DIRECT_GATE_POS.x, tuktuk.global_position.y, DIRECT_GATE_POS.z))
	await _step_physics(2)
	await _stop_at_dropoff(rm, tuktuk, dropoff)
	await _step_frames(1)
	var shown_at_result: bool = ui.is_selected_visible() and ui.is_outcome_visible()

	rm.phase_changed.emit(RideManager.Phase.WAITING_FOR_PICKUP)
	await _step_frames(1)
	var all_hidden: bool = not ui.is_prompt_visible() and not ui.is_selected_visible() and not ui.is_outcome_visible()

	_record(
		"reset_hides_all_labels",
		shown_at_result and all_hidden,
		"result_shown=%s all_hidden=%s" % [str(shown_at_result), str(all_hidden)]
	)
	await _cleanup_scene(ctx)

func _check_mouse_filters(node: Node, bad: Array[String]) -> int:
	var count: int = 0
	for child: Node in node.get_children():
		if child is Control:
			count += 1
			var ctrl: Control = child as Control
			if ctrl.mouse_filter != Control.MOUSE_FILTER_IGNORE:
				bad.append("%s=%d" % [ctrl.name, ctrl.mouse_filter])
		count += _check_mouse_filters(child, bad)
	return count

func _uses_tajawal(label: Label) -> bool:
	if label == null:
		return false
	var font: Font = label.get_theme_font("font")
	return font != null and font.resource_path.ends_with("Tajawal-Regular.ttf")

func _snapshot_external_controls(root: Node, exclude: Node) -> Dictionary:
	var snap: Dictionary = {}
	_collect_external_controls(root, exclude, snap)
	return snap

func _collect_external_controls(node: Node, exclude: Node, snap: Dictionary) -> void:
	if node == exclude:
		return
	for child: Node in node.get_children():
		if child == exclude:
			continue
		if child is Control:
			var ctrl: Control = child as Control
			snap[str(ctrl.get_path())] = "%s|%d" % [str(ctrl.visible), ctrl.mouse_filter]
		_collect_external_controls(child, exclude, snap)

func _reach_offer(rm: RideManager, tuktuk: TuktukDriver, passenger: Node3D) -> void:
	var target: Vector3 = Vector3(passenger.global_position.x, tuktuk.global_position.y, passenger.global_position.z)
	for i: int in 10:
		_place_stopped(tuktuk, target)
		await get_tree().physics_frame
		if rm.trip_phase == RideManager.Phase.OFFER_OPEN:
			return

func _stop_at_dropoff(rm: RideManager, tuktuk: TuktukDriver, dropoff: Node3D) -> void:
	var target: Vector3 = Vector3(dropoff.global_position.x, tuktuk.global_position.y, dropoff.global_position.z)
	var frames: int = maxi(5, rm.dropoff_stop_frames_required + 2)
	for i: int in frames:
		_place_stopped(tuktuk, target)
		await get_tree().physics_frame

func _place_stopped(tuktuk: TuktukDriver, pos: Vector3) -> void:
	tuktuk.global_position = pos
	tuktuk.speed = 0.0
	if "velocity" in tuktuk:
		tuktuk.set("velocity", Vector3.ZERO)

func _step_physics(count: int) -> void:
	for i: int in count:
		await get_tree().physics_frame

func _step_frames(count: int) -> void:
	for i: int in count:
		await get_tree().process_frame

func _record(label: String, ok: bool, detail: String) -> void:
	if ok:
		_passed += 1
		print("PASS: %s (%s)" % [label, detail])
	else:
		_failures += 1
		print("FAIL: %s (%s)" % [label, detail])
